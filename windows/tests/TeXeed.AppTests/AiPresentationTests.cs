using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using TeXeed.App;
using TeXeed.App.AI;
using TeXeed.App.Controls;
using TeXeed.App.Services;
using TeXeed.Core;

internal static partial class Program
{
    private static async Task CheckAnswerNotesAsync(MainWindow owner, string output)
    {
        using var panel = new AiPanel(new AiConnection(new AiFakeHandler()));
        await panel.SetProjectAsync(Path.Combine(output, "notes", "example.tex"));
        var book = (AiNotebook)Field(panel, "_book")!;
        var turn = new AiTurn("这里的推理为什么成立？", "我们先看第一种情况。记住这里固定的是行号，后面的推导会用到这个条件。\n\n接下来比较第二种情况，检查同样的条件是否仍然成立。\n\n最后把两个结果放在一起比较。");
        book.Turns.Add(turn);
        Invoke(panel, "RefreshTranscript");
        var host = new Window { Owner = owner, Width = 1020, Height = 810, Content = new AdornerDecorator { Child = panel } };
        host.Show();
        async Task Settle()
        {
            host.UpdateLayout();
            await host.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            host.UpdateLayout();
        }
        try
        {
            await Settle();
            var view = Descendants<AiTurnView>(panel).Single().Answers.First();
            await view.RenderTask;
            var layers = (Dictionary<MarkdownView, AiAnnotationLayer>)Field(panel, "_answerLayers")!;
            var layer = layers[view];
            var segment = (AiSegment)view.DataContext;
            var entry = new AiEntry { Title = "AI 回答批注", Question = "为什么可以直接固定这一行？如果换成另一行，后面的推导还成立吗？",
                AnswerAnchor = new(turn.Id, segment.Id, 0, 2, "我们", view.Revision) { TextOffset = 0 } };
            panel.AddEntry(entry, false);
            var composer = (TextBox)panel.FindName("Composer");
            composer.Text = "我还有一个问题"; composer.CaretIndex = composer.Text.Length; composer.Focus();
            await Settle();
            Rect Bounds() => ((List<(AiEntry Item, Rect Box)>)Field(layer, "_positions")!).Single(x => x.Item == entry).Box;
            Capture(host, Path.Combine(output, "notes-wide.png"));
            if (host.IsActive && (!composer.IsKeyboardFocused || composer.CaretBrush == Brushes.Transparent)) throw new Exception("Missing native composer caret");
            var side = Bounds();
            Console.WriteLine($"Wide note {side} in {view.RenderSize}, input focus {composer.IsKeyboardFocused}");
            if (side.Width < 160 || side.Left < view.ActualWidth/2) throw new Exception("Missing wide margin note");
            if (view.NoteOwner(entry)!.NextBlock!.ContentStart.GetCharacterRect(LogicalDirection.Forward).Top > side.Bottom)
                throw new Exception("Side note displaced the next paragraph");
            var second = entry.Snapshot(); second.Id = Guid.NewGuid().ToString("N");
            panel.AddEntry(second, false); await Settle();
            var positions = (List<(AiEntry Entry, Rect Box)>)Field(layer, "_positions")!;
            if (positions.Count != 2 || positions[0].Box.IntersectsWith(positions[1].Box) ||
                positions.Max(pos => pos.Box.Bottom) > view.ActualHeight + 1) throw new Exception("Stacked notes overlap or overflow");
            panel.RemoveAnnotation(second); await Settle();
            host.Width = 540; await Settle();
            Capture(host, Path.Combine(output, "notes-narrow.png"));
            ThemeManager.Apply("github-light-default"); await Settle();
            Capture(host, Path.Combine(output, "notes-light.png"));
            ThemeManager.Apply("ristretto"); await Settle();
            var narrow = Bounds();
            var following = view.NoteOwner(entry)!.NextBlock!.ContentStart.GetCharacterRect(LogicalDirection.Forward).Top;
            Console.WriteLine($"Inline note {narrow}, following paragraph {following}");
            if (narrow.Width < 250 || narrow.Bottom > following + 1) throw new Exception("Note overlaps following text");
            layer.HandleNote(entry, new Point(narrow.Right - 12, narrow.Top + 12)); await Settle();
            if (Bounds().Width > 30) throw new Exception("Note did not collapse");
            layer.HandleNote(entry, Bounds().TopLeft); await Settle();
            if (Bounds().Height != narrow.Height) throw new Exception("Note did not reopen");
            entry.Question = new string('甲',149) + "👩‍💻" + new string('乙',100);
            await Settle();
            if (!AiAnnotationLayer.PreviewText(entry.Question, out var more).EndsWith("👩‍💻…") || !more) throw new Exception("Split annotation grapheme");
            var preview = Bounds();
            layer.HandleNote(entry, new Point(preview.Right - 70, preview.Top + 12)); await Settle();
            if (Bounds().Height <= preview.Height) throw new Exception("Note did not expand");
            panel.RemoveAnnotation(entry); await Settle();
            if (view.Padding.Right != 34 || BoundsCount() != 0) throw new Exception("Removed note left space or hit target");
            var source = new LatexEditor { Text = "正在编辑的内容\n第二行\n第三行" };
            host.Content = new AdornerDecorator { Child = source };
            host.Height = 240;
            await Settle();
            source.TextArea.Focus();
            source.CaretOffset = source.Text.Length;
            await Settle();
            Capture(host, Path.Combine(output, "source-focus.png"));
            if (host.IsActive && !Descendants<EditorFocus>(host).Any(a => a.AdornedElement == source))
                throw new Exception("Missing focused source gutter");
            if (source.TextArea.TextView.Layers.OfType<UIElement>().Single(x => x.GetType().Name == "CaretLayer").Opacity != 1)
                throw new Exception("Native source caret hidden");
            System.Windows.Input.Keyboard.ClearFocus(); await Settle();
            Capture(host, Path.Combine(output, "source-blur.png"));
            ThemeManager.Apply("github-light-default"); source.TextArea.Focus(); await Settle();
            Capture(host, Path.Combine(output, "source-light.png"));
            ThemeManager.Apply("ristretto");
            int BoundsCount() => ((System.Collections.ICollection)Field(layer, "_positions")!).Count;
        }
        finally { host.Close(); }
    }

    private static async Task CheckAiPresentationAsync(MainWindow owner, string output)
    {
        await CheckAnswerNotesAsync(owner, output);
        var count = 0; void Check(bool condition, string message) { count++; if (!condition) throw new Exception(message); }
        void DoubleClick(UIElement target, RoutedEvent? routed = null)
        {
            var click = new MouseButtonEventArgs(Mouse.PrimaryDevice, Environment.TickCount, MouseButton.Left) { RoutedEvent = routed ?? Mouse.MouseDownEvent };
            typeof(MouseButtonEventArgs).GetProperty("ClickCount")!.SetValue(click, 2); target.RaiseEvent(click);
        }
        var turn = new AiTurn("合成问题：检查排版与交互", "合成答复") { SentAt = DateTimeOffset.UnixEpoch,
            AnsweredAt = DateTimeOffset.UnixEpoch.AddMinutes(1), Segments = [new() { Kind = "activity", Text = "合成工具记录", Details = "参数\n{}\n\n结果\n合成文件：sample.tex" }, new() { Kind = "final", Text = "合成答复。所有资料均为测试生成。" }] };
        var view = new AiTurnView { TurnNumber = 1, Turn = turn }; var host = new Window { Owner = owner, Width = 800, Height = 680, Content = view };
        host.Show(); await host.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle); host.UpdateLayout();
        var sent = Descendants<TextBlock>(view).Single(t => t.Text == turn.SentTime);
        var row = Descendants<AiActivityView>(view).Single(); var header = (TextBlock)row.Header;
        var rich = Descendants<MarkdownView>(view).Where(v => v.IsVisible).ToArray();
        var reply = Descendants<AiReplyStatus>(view).Single(); var stamp = Descendants<TextBlock>(reply).Single();
        Check(sent.FontSize == 13 && header.FontSize == 13 && stamp.FontSize == 13 && rich.All(r => r.FontSize == 18), "Chat reading/metadata sizes diverge");
        var answer = rich.Single(r => r.ChatMode);
        var answerParent = (StackPanel)answer.Parent;
        var separator = answerParent.Children[answerParent.Children.IndexOf(answer) - 1] as Border ?? throw new Exception("Expanded final answer has no top separator");
        Check(separator.Height == 1 && separator.IsVisible && separator.ActualWidth > 100, "Expanded final answer has no full-width top separator");
        Check(answer.Margin.Bottom == 0 && answer.Document.Blocks.LastBlock!.Margin.Bottom == 0 && reply.Margin.Top == 0, "Answer footer spacing is owned by more than one layer");
        var xs = rich.Select(r => r.TranslatePoint(r.Document.Blocks.OfType<Paragraph>().First().ContentStart.GetCharacterRect(LogicalDirection.Forward).TopLeft, view).X)
            .Append(sent.TranslatePoint(new Point(), view).X).Append(header.TranslatePoint(new Point(), view).X).Append(stamp.TranslatePoint(new Point(), view).X).ToArray();
        Console.WriteLine("Chat text left edges: " + string.Join(", ", xs.Select(x => x.ToString("F2"))));
        Check(xs.Max() - xs.Min() < 1, "Chat text left edges are not aligned");
        Check(Math.Abs(xs[0] - 36) < 1, "Reading text does not use the 36px inset");
        var number = Descendants<TextBlock>(view).Single(t => t.Text == "[1]");
        Check(number.FontFamily.Source == rich[0].FontFamily.Source, "Hanging ordinal does not use the body font");
        Check(number.FontSize == 18 && number.FontWeight == FontWeights.Normal &&
            Math.Abs(xs[0] - number.TranslatePoint(new Point(number.ActualWidth, 0), view).X - 10) < 1,
            "Turn number is not 18 DIP regular, hanging 10 DIP left of the answer rule");
        var numberInk = GlyphInk(number, view).Select(i => i.Bounds).Aggregate(Rect.Empty, (a, r) => { a.Union(r); return a; });
        Check(Math.Abs(separator.TranslatePoint(new Point(0, .5), view).Y - numberInk.Top - numberInk.Height / 2) < .5, "Turn number ink axis differs from the answer divider");
        DoubleClick(sent); Check(turn.Collapsed && !row.IsVisible && !separator.IsVisible, "Double-clicking send time does not fold the turn and separator");
        DoubleClick(view.FoldTarget); Check(!turn.Collapsed && separator.IsVisible, "Folded line expansion did not restore the separator");
        foreach (var theme in new[] { "ristretto", "github-light-default" })
        {
            ThemeManager.Apply(theme); row.IsExpanded = true; host.UpdateLayout();
            Check(Descendants<Border>(reply).Single().ActualWidth > 100, "Reply separator does not fill the available width");
            Capture(host, Path.Combine(output, "ai-presentation-" + theme + ".png"));
        }
        host.Close(); ThemeManager.Apply("ristretto");
        var store = (AiWorkspaceStore)Field(owner, "_aiStore")!;
        var conversation = new AiConversation { Id = "rename-fixture-" + Guid.NewGuid().ToString("N"), Title = "Original synthetic title", Draft = "Preserved draft" };
        store.Book.Conversations.Add(conversation); await store.SaveAsync();
        await CallAsync(owner, "OpenAiConversationAsync", conversation.Id); owner.UpdateLayout();
        var tabs = (TabWorkspace)Field(owner, "_workspaceTabs")!; var key = TabWorkspace.AiConversationKey(conversation.Id);
        var strip = (EditorTabStrip)owner.FindName(tabs.Owner(key) == TabSide.Left ? "FileTabs" : "RightFileTabs");
        var tab = ((StackPanel)strip.FindName("Items")).Children.OfType<Border>().Single(b => Equals(b.Tag, key));
        async Task Rename(bool accept)
        {
            var completed = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            _ = owner.Dispatcher.BeginInvoke(DispatcherPriority.ContextIdle, new Action(async () =>
            {
                Window? dialog = null;
                try
                {
                    dialog = Application.Current.Windows.OfType<Window>().Single(w => w.Title == "重命名 AI 对话");
                    Check(dialog.Owner == owner && System.Windows.Interop.ComponentDispatcher.IsThreadModal, "Tab rename is not an owned modal dialog");
                    Check(!Descendants<TextBox>(tab).Any(), "An editor was inserted into the tab");
                    var input = Descendants<TextBox>(dialog).Single();
                    Check(input.Text == conversation.Title && input.MaxLength == 200, "Rename dialog lost the full title or limit");
                    input.Text = "  "; var save = Descendants<Button>(dialog).Single(b => Equals(b.Content, "确定"));
                    Check(!save.IsEnabled, "Blank title may be committed"); input.Text = "Renamed synthetic title";
                    if (accept)
                    {
                        save.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                        for (var i = 0; dialog.IsVisible && i < 100; i++) await Task.Delay(10);
                        Check(!dialog.IsVisible, "Rename dialog did not close after saving");
                    }
                    else dialog.Close();
                    completed.SetResult();
                }
                catch (Exception ex) { dialog?.Close(); completed.SetException(ex); }
            }));
            DoubleClick(tab, UIElement.PreviewMouseLeftButtonDownEvent); await completed.Task;
        }
        await Rename(false); Check(conversation.Title == "Original synthetic title", "Cancel renamed the conversation");
        await Rename(true); owner.UpdateLayout();
        Check(conversation.Title == "Renamed synthetic title" && AiStorage.Load(store.Project).Conversations.Single(c => c.Id == conversation.Id).Title == conversation.Title, "Rename did not persist");
        Check(Equals(tab.ToolTip, conversation.Title), "Tab did not follow dialog rename");
        Check(AiStorage.Load(store.Project).Conversations.Single(c => c.Id == conversation.Id).Draft == "Preserved draft", "Rename lost the saved draft");
        Console.WriteLine($"AI presentation: {count} checks passed (type, hanging number, alignment, time folds, separator, modal rename, persistence and draft).");
    }
}
