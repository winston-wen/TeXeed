using System.Collections;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Documents;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using TeXeed.App;
using TeXeed.App.AI;
using TeXeed.App.Controls;
using TeXeed.Core;

internal static partial class Program
{
    private static async Task CheckAiAnnotationTargetsAsync(MainWindow window, string output, bool baseline)
    {
        const string body = "用于回归的原文";
        var path = Path.Combine(output, "annotation-targets.tex");
        File.WriteAllText(path, "\\documentclass{article}\n\\begin{document}\n" + body + "\n\\end{document}");
        string[] titles = ["源会话", "同一标题甲甲", "同一标题甲乙", "第四个会话超长", "🌱第五个会话超长", "关闭的会话"];
        var book = new AiNotebook();
        for (var index = 0; index < titles.Length; index++)
        {
            var conversation = book.NewConversation();
            conversation.Id = "target-" + index;
            conversation.Title = titles[index];
            conversation.Draft = "保留草稿 " + index;
            conversation.Turns.Add(new AiTurn("测试问题", "回答中的实际批注原文。"));
        }
        AiStorage.Save(path, book);
        window.Width = 1200;
        window.Height = 820;
        await CallAsync(window, "OpenAsync", path);
        var editor = (LatexEditor)window.FindName("LeftEditor");
        var tabs = (TabWorkspace)Field(window, "_workspaceTabs")!;
        var panels = (Dictionary<string, AiPanel>)Field(window, "_aiPanels")!;
        for (var index = 0; index < 5; index++)
            await CallAsync(window, "OpenAiConversationAsync", "target-" + index);
        var source = panels["target-0"];
        await CallAsync(window, "OpenAiConversationAsync", source.ConversationId);
        // Expose the source editor and the AI panel simultaneously.
        Invoke(window, "MoveWorkspaceTab", TabWorkspace.AiConversationKey(source.ConversationId), TabSide.Right, int.MaxValue, false);
        await CallAsync(window, "SelectWorkspaceTabAsync", tabs.Owner(path)!.Value, path, false);
        await Idle();

        static void Check(bool passed, string message) { if (!passed) throw new Exception(message); }
        async Task Idle() { window.UpdateLayout(); await window.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle); }
        async Task Open(ContextMenu menu) { menu.IsOpen = true; await Idle(); Check(menu.IsOpen, "Context menu did not open"); }
        static IEnumerable<MenuItem> Items(ItemsControl menu) => menu.Items.OfType<MenuItem>().Where(item => item.Visibility == Visibility.Visible);
        static MenuItem Find(ItemsControl menu, string label) => Items(menu).Single(item => Equals(item.Header, label));
        static void Click(ContextMenu menu, MenuItem item) { menu.IsOpen = false; item.RaiseEvent(new RoutedEventArgs(MenuItem.ClickEvent)); }
        static void CaptureMenu(ContextMenu menu, string file)
        {
            var bitmap = new RenderTargetBitmap((int)Math.Ceiling(menu.ActualWidth), (int)Math.Ceiling(menu.ActualHeight), 96, 96, PixelFormats.Pbgra32);
            bitmap.Render(menu);
            var png = new PngBitmapEncoder(); png.Frames.Add(BitmapFrame.Create(bitmap));
            using var stream = File.Create(file); png.Save(stream);
        }

        var context = editor.ContextMenu;
        var samples = new List<object>();
        for (var i = 0; i < 9; i++)
        {
            var bytes = GC.GetAllocatedBytesForCurrentThread();
            var start = Stopwatch.GetTimestamp();
            await Open(context);
            if (i > 0) samples.Add(new { milliseconds = Stopwatch.GetElapsedTime(start).TotalMilliseconds,
                bytes = GC.GetAllocatedBytesForCurrentThread() - bytes, visible = Items(context).Count() });
            context.IsOpen = false;
            await Idle();
        }
        File.WriteAllText(Path.Combine(output, "annotation-target-menu.json"), JsonSerializer.Serialize(samples));
        if (baseline) return;

        var offset = editor.Text.IndexOf(body, StringComparison.Ordinal);
        editor.Select(offset, body.Length);
        await Open(context);
        var direct = Items(context).Where(item => (item.Header as string)?.StartsWith("批注到会话“", StringComparison.Ordinal) == true).ToArray();
        var overflow = Find(context, "批注到会话");
        Check(direct.Select(item => item.Header).SequenceEqual(new[] {"批注到会话“源会话”", "批注到会话“同一标题甲”（1）", "批注到会话“同一标题甲”（2）"}),
            "Expected the preferred tab and the next two named targets");
        Check(direct.Skip(1).Select(item => item.ToolTip).SequenceEqual(titles.Skip(1).Take(2)), "Duplicate short labels lost the full names");
        Check(Items(overflow).Select(item => item.Header).SequenceEqual(new[] {"第四个会话", "🌱第五个会"}), "Overflow should contain only the remaining open conversations");
        CaptureMenu(context, Path.Combine(output, "annotation-target-menu.png"));
        overflow.IsSubmenuOpen = true;
        await Idle();
        var fifth = Find(overflow, "🌱第五个会");
        Check(fifth.IsVisible, "The overflow target was not rendered");
        Click(context, fifth);
        var pdfTarget = panels["target-4"];
        Check(pdfTarget.AnnotationEntries.Single().Sources.Single().Text == body && source.AnnotationEntries.Count == 0,
            "Source selection did not reach only the overflow target");
        var sourceLayer = ((Dictionary<LatexEditor, AiAnnotationLayer>)Field(window, "_sourceAnnotations")!)[editor];
        sourceLayer.CloseEditor();

        Invoke(window, "SetAiTarget", source);
        editor.Select(0, 0);
        await Open(context);
        Click(context, Find(context, "批注到会话“同一标题甲”（2）"));
        Check(editor.IsAiMarking, "A named destination without selection must start mark mode");
        Invoke(window, "SetAiTarget", source);
        Invoke(window, "CollectSourceMark", editor, new SourceAiMark(offset, body.Length, false));
        Check(panels["target-2"].AnnotationEntries.Single().Sources.Single().Text == body && source.AnnotationEntries.Count == 0,
            "Mark mode retargeted the selection after a focus change");
        sourceLayer.CloseEditor();
        editor.SetAiMarking(false);

        await CallAsync(window, "OpenAiConversationAsync", source.ConversationId);
        var answer = Descendants<AiTurnView>(source).Single().Answers.Single();
        await answer.RenderTask;
        await Idle();
        var run = ((Paragraph)answer.Document.Blocks.FirstBlock!).Inlines.OfType<Run>().First();
        answer.Selection.Select(run.ContentStart, run.ContentStart.GetPositionAtOffset(4)!);
        await Open(answer.ContextMenu);
        Click(answer.ContextMenu, Find(answer.ContextMenu, "批注到会话“同一标题甲”（1）"));
        var other = panels["target-1"];
        var answerEntry = other.AnnotationEntries.Single();
        Check(answerEntry.AnswerAnchor?.Quote == "回答中的" && source.AnnotationEntries.Count == 0,
            "The answer selection was not routed to the named session");
        var answerLayer = ((Dictionary<MarkdownView, AiAnnotationLayer>)Field(source, "_answerLayers")!)[answer];
        var popup = (Popup)Field(answerLayer, "_popup")!;
        await Idle();
        Check(popup.IsOpen, "Cross-conversation annotation did not open at the source");
        var input = Descendants<TextBox>(popup.Child).Single();
        input.Text = "跨会话批注内容";
        answerLayer.CloseEditor();
        await other.StopAndSaveAsync();

        var preview = (PdfPreview)window.FindName("Preview");
        var previewKey = TabWorkspace.PreviewKey;
        await CallAsync(window, "SelectWorkspaceTabAsync", tabs.Owner(previewKey)!.Value, previewKey, false);
        var pdf = Path.Combine(output, "annotation-targets.pdf");
        WriteThemePdf(pdf);
        preview.SetCropOptions(false, false);
        await preview.LoadAsync(pdf);
        await Idle();
        var layout = ((IEnumerable)Field(preview, "_layouts")!).Cast<object>().First();
        var left = (double)layout.GetType().GetProperty("Left")!.GetValue(layout)!;
        var top = (double)layout.GetType().GetProperty("Top")!.GetValue(layout)!;
        typeof(PdfPreview).GetField("_aiSelection", BindingFlags.Instance | BindingFlags.NonPublic)!
            .SetValue(preview, new Rect(left + 25, top + 50, 100, 50));
        await Open(preview.ContextMenu);
        Click(preview.ContextMenu, Find(Find(preview.ContextMenu, "批注到会话"), "🌱第五个会"));
        await WaitUntilAsync(() => pdfTarget.AnnotationEntries.Any(entry => entry.PdfBlocks.Count > 0), "PDF crop was not added to its overflow destination");
        var pdfLayer = ((Dictionary<PdfPreview, AiAnnotationLayer>)Field(window, "_pdfAnnotationLayers")!)[preview];
        pdfLayer.CloseEditor();
        await pdfTarget.StopAndSaveAsync();
        Check(panels["target-3"].AnnotationEntries.Count == 0 && source.AnnotationEntries.Count == 0,
            "An unselected conversation received an annotation");

        var restored = AiStorage.Load(AiStorage.DirectoryKey(path));
        var saved = restored.Conversations.Single(c => c.Id == other.ConversationId);
        var persisted = saved.Entries.Single();
        Check(persisted.Question == "跨会话批注内容" &&
            AiSessionExcerptReferences.TryRead(persisted, out var reference) && reference!.SourceConversationId == source.ConversationId,
            "The persisted answer annotation lost its comment or source conversation");
        Check(restored.Conversations.Where(c => c.Id.StartsWith("target-", StringComparison.Ordinal))
            .All(c => c.Draft == "保留草稿 " + c.Id[^1]), "Existing composer drafts changed");
        var markdown = Path.Combine(output, "matrix.md");
        const string rawTable = "| 名称 | 数量 |\n| --- | --- |\n| 甲 | 5 |";
        File.WriteAllText(markdown, rawTable);
        await CallAsync(window, "OpenAsync", markdown);
        await Idle();
        var activeEditor = (LatexEditor)window.FindName("Editor");
        await SettleMarkdownAsync(window, activeEditor);
        var table = Descendants<MarkdownTableEditor>(activeEditor).Single();
        table.FocusCell(1, 0);
        await Idle();
        var tools = Descendants<MarkdownTableEditor.TableTools>(window).Single();
        Descendants<Button>(tools).Single(b => Equals(b.ToolTip, "更多表格操作")).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        await Idle();
        var tableMenu = (ContextMenu)Field(Field(table, "_tableMenu")!, "_menu")!;
        Check(Items(tableMenu).Take(3).All(item => item.Tag is string) && Items(tableMenu).ElementAt(3).Header as string == "批注到会话",
            "Named table annotation targets must precede editing commands");
        var whole = Find(tableMenu, "AI 圈点整表");
        var destination = Items(whole).Single(i => Equals(i.Tag, "target-3"));
        Click(tableMenu, destination);
        await Idle();
        Check(panels["target-3"].AnnotationEntries.Single().Sources.Single().Text == rawTable &&
            source.AnnotationEntries.Count == 0, "Table annotation did not reach the chosen target");
        ((Dictionary<LatexEditor, AiAnnotationLayer>)Field(window, "_sourceAnnotations")!)[activeEditor].CloseEditor();
        Console.WriteLine("PASS annotation targets: source direct and overflow, mark mode binding, answer owner and source, PDF overflow, persistence and existing drafts.");
    }
}
