using System.IO;
using System.Diagnostics;
using System.Reflection;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Threading;
using TeXeed.App;
using TeXeed.App.AI;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static async Task CheckAiBookmarkUiAsync(MainWindow owner, string output)
    {
        var checks = 0;
        void Check(bool value, string message) { checks++; if (!value) throw new Exception(message); }
        async Task Idle() { await owner.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle); owner.UpdateLayout(); }
        IEnumerable<Paragraph> Paragraphs(BlockCollection blocks) => blocks.SelectMany(block => block switch
        { Paragraph paragraph => [paragraph], Section section => Paragraphs(section.Blocks), _ => [] });
        IEnumerable<Run> Runs(InlineCollection inlines) => inlines.SelectMany(i => i is Run r ? [r] : i is Span s ? Runs(s.Inlines) : []);
        AiBookmarkTarget Target(object row) => (AiBookmarkTarget)row.GetType().GetProperty("Target")!.GetValue(row)!;
        var project = Path.Combine(output, "bookmark-ui.tex");
        var panel = new AiPanel(new AiConnection(new AiFakeHandler()));
        panel.InitializeBranchUi();
        var host = new Window { Owner = owner, Content = panel, Width = 680, Height = 560, Title = "AI 书签交互测试" };
        host.Show(); host.Activate();
        try
        {
            await panel.SetProjectAsync(project);
            var book = (AiNotebook)Field(panel, "_book")!;
            const string answerText = "# 相同标题\n\n甲标签正文，用户可选择。\n\n## 相同标题\n\n乙标签正文，用户可选择。\n\n$$a+b$$";
            for (var i = 0; i < 120; i++)
                book.Turns.Add(new AiTurn("测试问题第 " + i + " 轮", answerText) { SentAt = DateTimeOffset.UnixEpoch,
                    Segments = [new AiSegment { Id = "ui-final-" + i, Kind = "final", Text = answerText }] });
            ((TextBox)panel.FindName("Composer")).Text = "用户草稿保留";
            Invoke(panel, "RefreshTranscript"); host.UpdateLayout(); await Idle();
            var originalConversation = book.Active.Id;
            var overlay = (Canvas)Field(panel, "_bookmarkOverlay")!;
            var physical = Environment.GetEnvironmentVariable("TEXEED_BOOKMARK_PHYSICAL") == "1";
            Check(overlay.Children.OfType<Button>().Count() == 0, "A floating button obscures the reading area");
            book.Active.BookmarkBallX = 1; book.Active.BookmarkBallY = 1;
            Check(panel.GetBookmarks().Count == 0, "Headings and formulas must not create bookmarks automatically");

            var performanceBookmarks = Environment.GetEnvironmentVariable("TEXEED_BOOKMARK_PERF_USERS") == "1";
            if (performanceBookmarks)
                foreach (var turn in book.Turns)
                    for (var n = 0; n < 3; n++)
                        book.Active.Bookmarks.Add(new AiUserBookmark { Label = $"{book.Turns.IndexOf(turn) + 1}:{n + 1}",
                            Anchor = new AiAnswerAnchor(turn.Id, turn.Segments[0].Id, 0, 1, "相同标题", AiStorage.Hash(answerText)) });

            var beforeOpen = GC.GetAllocatedBytesForCurrentThread(); var openWatch = Stopwatch.StartNew();
            Invoke(panel, "OpenBookmarkUi", false); host.UpdateLayout(); await Idle(); openWatch.Stop();
            var coldOpenMs = openWatch.Elapsed.TotalMilliseconds;
            var coldOpenBytes = GC.GetAllocatedBytesForCurrentThread() - beforeOpen;
            var initialDefaults = (ListBox)Field(panel, "_userBookmarks")!;
            Check(initialDefaults.Items.Count == (performanceBookmarks ? 360 : 0), "Unexpected bookmark count");
            var realizedRows = Descendants<ListBoxItem>(initialDefaults).Count();
            Check(realizedRows < 60, $"Bookmark menu realizes too many of 360 default rows: {realizedRows}");
            var rowHeights = Descendants<ListBoxItem>(initialDefaults).Select(item => item.ActualHeight).ToArray();
            var controlsOpen = Descendants<Control>(panel).Count();
            var visibleControlsOpen = Descendants<Control>(panel).Count(c => c.IsVisible && VisibleBounds(c, panel) is { Width: > 0, Height: > 0 });
            var searchTiming = new Dictionary<string, List<double>> { ["no_match_ms"] = [], ["clear_ms"] = [], ["no_match_bytes"] = [], ["clear_bytes"] = [] };
            var performanceSearch = (TextBox)Field(panel, "_bookmarkSearch")!;
            for (var i = 0; i < 8; i++)
            foreach (var (text, prefix) in new[] { ("不存在的合成书签", "no_match"), ("", "clear") })
            {
                var allocated = GC.GetAllocatedBytesForCurrentThread(); var watch = Stopwatch.StartNew();
                performanceSearch.Text = text; host.UpdateLayout(); await Idle(); watch.Stop();
                if (i > 0) { searchTiming[prefix + "_ms"].Add(watch.Elapsed.TotalMilliseconds); searchTiming[prefix + "_bytes"].Add(GC.GetAllocatedBytesForCurrentThread() - allocated); }
            }
            File.WriteAllText(Path.Combine(output, "bookmark-ui-performance.json"), JsonSerializer.Serialize(new
            { turns = 120, indexed = initialDefaults.Items.Count, coldOpenMs, coldOpenBytes, realizedRows, rowHeights, controlsOpen, visibleControlsOpen, searchTiming }, new JsonSerializerOptions { WriteIndented = true }));
            ((Button)Field(panel, "_bookmarkButton")!).RaiseEvent(new RoutedEventArgs(ButtonBase.ClickEvent)); await Idle();
            if (performanceBookmarks) book.Active.Bookmarks.Clear();

            if (physical)
            {
                host.Activate(); ((TextBox)panel.FindName("Composer")).Focus();
                var originalLanguage = InputLanguageManager.Current.CurrentInputLanguage;
                try
                {
                    InputLanguageManager.Current.CurrentInputLanguage = System.Globalization.CultureInfo.GetCultureInfo("en-US");
                    keybd_event(0x11, 0, 0, UIntPtr.Zero); keybd_event(0x47, 0, 0, UIntPtr.Zero);
                    keybd_event(0x47, 0, 2, UIntPtr.Zero); keybd_event(0x11, 0, 2, UIntPtr.Zero);
                    await Task.Delay(120); await Idle();
                }
                finally { keybd_event(0x11, 0, 2, UIntPtr.Zero); InputLanguageManager.Current.CurrentInputLanguage = originalLanguage; }
            }
            else { Invoke(panel, "OpenBookmarkUi", true); await Idle(); }
            var surface = (Border)Field(panel, "_bookmarkSurface")!;
            var search = (TextBox)Field(panel, "_bookmarkSearch")!;
            var defaults = (ListBox)Field(panel, "_userBookmarks")!;
            var users = (ListBox)Field(panel, "_userBookmarks")!;
            var order = (ComboBox)Field(panel, "_bookmarkOrder")!;
            Check(surface.IsVisible && (!physical || search.IsKeyboardFocusWithin), "Opening bookmarks did not focus the search field");
            Check(defaults.Items.Count == 0 && users.Items.Count == 0, "Empty conversation unexpectedly has bookmarks");
            var targetTurn = book.Turns[30]; targetTurn.Collapsed = true;
            var outer = FixtureBookmarkTargets(book).Single(t => t.TurnIndex == 30 && t.Label == "31:1");
            var target = FixtureBookmarkTargets(book).Single(t => t.TurnIndex == 30 && t.Label == "31:1.1");
            targetTurn.CollapsedSections[outer.SegmentId + ":" + outer.Position] = true;
            Check(await panel.NavigateBookmarkAsync(target), "Could not prepare offscreen test content");
            Invoke(panel, "CloseBookmarkUi"); host.UpdateLayout(); await Idle();
            Check(!targetTurn.Collapsed && !targetTurn.CollapsedSections[outer.SegmentId + ":" + outer.Position], "Navigation failed to reopen folded ancestors");
            var views = (Dictionary<string, AiTurnView>)Field(panel, "_turnViews")!;
            var view = views[targetTurn.Id].Answers.Single();
            await view.RenderTask; host.UpdateLayout(); await Idle();

            async Task AddLabel(string quote, string label)
            {
                var paragraph = Paragraphs(view.Document.Blocks).Single(p => new TextRange(p.ContentStart, p.ContentEnd).Text.Contains(quote));
                var run = Runs(paragraph.Inlines).Single(r => r.Text.Contains(quote));
                view.Selection.Select(run.ContentStart, run.ContentEnd);
                var menu = view.ContextMenu ?? throw new Exception("Answer has no context menu");
                menu.PlacementTarget = view; menu.IsOpen = true; await Idle();
                var add = menu.Items.OfType<MenuItem>().Single(item => item.Header?.ToString()?.Contains("添加标签") == true);
                Check(add.IsEnabled, "Selected text did not enable the add-bookmark command");
                var completed = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                _ = host.Dispatcher.BeginInvoke(DispatcherPriority.ContextIdle, new Action(() =>
                {
                    try
                    {
                        var dialog = Application.Current.Windows.OfType<Window>().Single(w => w.Title == "添加标签" && w.IsVisible);
                        var input = Descendants<TextBox>(dialog).Single();
                        Check(!input.IsReadOnly, "Bookmark label dialog cannot be edited");
                        input.Text = label;
                        Descendants<Button>(dialog).Single(b => Equals(b.Content, "添加")).RaiseEvent(new RoutedEventArgs(ButtonBase.ClickEvent));
                        completed.SetResult();
                    }
                    catch (Exception ex) { completed.SetException(ex); }
                }));
                add.RaiseEvent(new RoutedEventArgs(MenuItem.ClickEvent));
                await completed.Task.WaitAsync(TimeSpan.FromSeconds(5)); menu.IsOpen = false; await Idle();
            }
            await AddLabel("乙标签正文", "A标签");
            await AddLabel("甲标签正文", "Z标签");
            await AddLabel("甲标签正文", "Z标签");
            Check(book.Active.Bookmarks.Count == 3, "Adding duplicate user labels changed or lost selections");
            ((Button)Field(panel, "_bookmarkButton")!).RaiseEvent(new RoutedEventArgs(ButtonBase.ClickEvent)); await Idle();
            Check(users.Items.Count == 3, "Bookmark menu did not show the user bookmarks");
            Check(users.Items.Cast<object>().Select(Target).Select(t => t.Label).SequenceEqual(["Z标签", "Z标签", "A标签"]), "Document order is incorrect");
            search.Text = "A"; await Idle();
            var tab = CreateKey(host, Key.Tab, Keyboard.PreviewKeyDownEvent); search.RaiseEvent(tab);
            Check(tab.Handled && search.Text == "A标签" && users.Items.Count == 1, "Search did not complete a user bookmark");
            search.Text = ""; await Idle();
            order.SelectedIndex = 1; await Idle();
            Check(book.Active.BookmarkSort == "alphabetical", "Bookmark sort choice was not saved in the session");
            Check(users.Items.Cast<object>().Select(Target).Select(t => t.Label).SequenceEqual(["A标签", "Z标签", "Z标签"]), "Alphabetical order is incorrect");
            Capture(host, Path.Combine(output, "bookmark-menu-wide.png"));
            host.Width = 400; host.UpdateLayout(); await Idle();
            Capture(host, Path.Combine(output, "bookmark-menu-narrow.png"));
            host.Width = 680; host.UpdateLayout(); await Idle();
            var duplicate = users.Items.Cast<object>().First(row => Target(row).Label == "Z标签");
            users.ScrollIntoView(duplicate); host.UpdateLayout(); await Idle();
            var duplicateContainer = (ListBoxItem)users.ItemContainerGenerator.ContainerFromItem(duplicate);
            Descendants<Button>(duplicateContainer).Single(b => Equals(b.Content, "×")).RaiseEvent(new RoutedEventArgs(ButtonBase.ClickEvent));
            await Idle();
            Check(book.Active.Bookmarks.Count == 2 && book.Active.Bookmarks.Count(b => b.Label == "Z标签") == 1, "Deleting one duplicate removed the wrong labels");

            await panel.SaveAsync(); await panel.NewConversationAsync(); host.UpdateLayout(); await Idle();
            Check(!surface.IsVisible && book.Active.Id != originalConversation && book.Active.Bookmarks.Count == 0, "Switching conversation leaked menu or bookmarks");
            ((Button)Field(panel, "_bookmarkButton")!).RaiseEvent(new RoutedEventArgs(ButtonBase.ClickEvent)); await Idle();
            Check(users.Items.Count == 0 && order.SelectedIndex == 0 && book.Active.BookmarkBallX is null, "New conversation inherited old sort or ball position");
            await panel.SelectConversationAsync(originalConversation); host.UpdateLayout(); await Idle();
            Check(!surface.IsVisible && book.Active.Bookmarks.Count == 2 && book.Active.BookmarkSort == "alphabetical" &&
                book.Active.BookmarkBallX == 1, "Returning to a conversation lost its menu state or ball position");
            await panel.SaveAsync(); host.Content = null; panel.Dispose();
            panel = new AiPanel(new AiConnection(new AiFakeHandler())); host.Content = panel; host.UpdateLayout(); await panel.SetProjectAsync(project); await Idle();
            book = (AiNotebook)Field(panel, "_book")!;
            Check(book.Active.Id == originalConversation && book.Active.Bookmarks.Count == 2 && book.Active.BookmarkSort == "alphabetical" && book.Draft == "用户草稿保留", "Reload lost session bookmarks, order, or draft");
            Check(book.Active.BookmarkBallX == 1 && book.Active.BookmarkBallY == 1, "Legacy position data lost");
            Console.WriteLine($"AI bookmark UI: {checks} checks passed ({(physical ? "physical Ctrl+G, " : "")}groups, completion, navigation, labels, sort, isolation and reload).");
        }
        finally
        {
            Mouse.Capture(null);
            panel.Dispose(); host.Close();
        }
    }
}
