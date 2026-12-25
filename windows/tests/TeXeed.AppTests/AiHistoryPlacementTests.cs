using System.Diagnostics;
using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Threading;
using TeXeed.App;
using TeXeed.App.AI;
using TeXeed.App.Controls;
using TeXeed.Core;

internal static partial class Program
{
    private static async Task CheckAiHistoryPlacementAsync(MainWindow window, string output, bool baseline)
    {
        var project = Path.Combine(output, "history-placement.md");
        File.WriteAllText(project, "# 会话历史");
        var book = new AiNotebook();
        for (var i = 0; i < 10; i++)
        {
            var conversation = book.NewConversation();
            conversation.Id = $"history-{i}";
            conversation.Title = $"历史会话 {i}";
            conversation.Draft = $"草稿 {i}";
            conversation.Turns.Add(new AiTurn($"问题 {i}", $"回答 {i}") { SentAt = DateTimeOffset.UtcNow.AddMinutes(-i) });
        }
        AiStorage.Save(project, book);
        window.Width = 1200;
        window.Height = 800;
        await CallAsync(window, "OpenAsync", project);
        var tabs = (TabWorkspace)Field(window, "_workspaceTabs")!;
        var store = (AiWorkspaceStore)Field(window, "_aiStore")!;
        const string historyKey = TabWorkspace.AiHistoryKey;
        var existingKey = TabWorkspace.AiConversationKey("history-0");
        await CallAsync(window, "OpenAiConversationAsync", "history-0");
        var existing = (AiPanel)Field(window, "_aiPanel")!;
        Invoke(window, "OpenAiHistory");
        Invoke(window, "SplitLocalGroup", historyKey, TabSide.Left, Dock.Right, false);
        var custom = tabs.Owner(historyKey)!.Value;
        Invoke(window, "MoveWorkspaceTab", existingKey, custom, int.MaxValue, false);
        Invoke(window, "MoveWorkspaceTab", historyKey, TabSide.Left, int.MaxValue, false);
        var history = (AiHistoryView)Field(window, "_aiHistory")!;
        var list = (ItemsControl)history.FindName("ConversationList");
        var search = (TextBox)history.FindName("SearchBox");
        var samples = new List<object>();

        void Check(bool ok, string message) { if (!ok) throw new Exception(message); }
        Task Idle() => window.Dispatcher.InvokeAsync(() => window.UpdateLayout(), DispatcherPriority.ApplicationIdle).Task;
        void SameTwoPanes() => Check(!tabs.Has(TabSide.Right) && tabs.Has(TabSide.Left) && tabs.ExtraGroups.SequenceEqual([custom]),
            "The two visible panes changed");
        TextBlock HistoryTitle(int i) => (TextBlock)list.Items.Cast<Grid>().Single(row => Equals(row.Tag, $"history-{i}")).Children[1];
        async Task ShowHistory(TabSide side, int i)
        {
            await CallAsync(window, "SelectWorkspaceTabAsync", side, historyKey, false);
            search.Text = $"历史会话 {i}";
            await Idle();
            Check(history.IsVisible, "History tab was not displayed");
        }
        async Task OpenRow(int i, bool click = false)
        {
            var title = HistoryTitle(i);
            var saved = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            var key = TabWorkspace.AiConversationKey($"history-{i}");
            void Completed() { if (tabs.FocusedTab == key) saved.TrySetResult(); }
            store.Changed += Completed;
            try
            {
                if (click)
                    title.RaiseEvent(new MouseButtonEventArgs(Mouse.PrimaryDevice, Environment.TickCount, MouseButton.Left)
                        { RoutedEvent = UIElement.MouseLeftButtonDownEvent });
                else
                    title.RaiseEvent(CreateKey(window, Key.Enter, Keyboard.KeyDownEvent));
                await saved.Task.WaitAsync(TimeSpan.FromSeconds(10));
            }
            finally { store.Changed -= Completed; }
            await Idle();
        }

        for (var i = 1; i <= 8; i++)
        {
            await ShowHistory(TabSide.Left, i);
            SameTwoPanes();
            var bytes = GC.GetTotalAllocatedBytes(precise: true);
            var start = Stopwatch.GetTimestamp();
            await OpenRow(i);
            var sample = new { milliseconds = Stopwatch.GetElapsedTime(start).TotalMilliseconds,
                bytes = GC.GetTotalAllocatedBytes(precise: true) - bytes,
                visible = Descendants<Control>(window).Count(c => c.IsVisible),
                group = tabs.Owner(TabWorkspace.AiConversationKey($"history-{i}")).ToString() };
            samples.Add(sample);
            if (!baseline)
            {
                Check(sample.group == nameof(TabSide.Left), "History filled the inactive default pane instead of the pane containing the history tab");
                SameTwoPanes();
            }
            var key = TabWorkspace.AiConversationKey($"history-{i}");
            Invoke(window, "CloseTabs", key, TabCloseScope.This);
            await WaitUntilAsync(() => tabs.Owner(key) is null && !((HashSet<string>)Field(window, "_closingAi")!).Contains($"history-{i}"),
                "Closed conversation did not finish saving");
        }
        File.WriteAllText(Path.Combine(output, "history-placement.json"), JsonSerializer.Serialize(samples));
        if (baseline) return;

        await ShowHistory(TabSide.Left, 0);
        await OpenRow(0, click: true);
        SameTwoPanes();
        Check(tabs.Owner(existingKey) == custom && ReferenceEquals(Field(window, "_aiPanel"), existing) &&
            ((TextBox)existing.FindName("Composer")).Text == "草稿 0", "History moved or duplicated the conversation already open in another pane");

        Invoke(window, "MoveWorkspaceTab", historyKey, custom, int.MaxValue, false);
        await ShowHistory(custom, 9);
        await OpenRow(9, click: true);
        SameTwoPanes();
        Check(tabs.Owner(TabWorkspace.AiConversationKey("history-9")) == custom, "A history row opened outside the custom pane");

        await CallAsync(window, "SelectWorkspaceTabAsync", TabSide.Left, project, false);
        var aiMenu = (MenuItem)window.FindName("AiMenuItem");
        for (var n = 0; n < 6; n++)
        {
            var before = GC.GetTotalAllocatedBytes(true);
            var stamp = Stopwatch.GetTimestamp();
            aiMenu.IsSubmenuOpen = true;
            await Idle();
            var popup = (System.Windows.Controls.Primitives.Popup)aiMenu.Template.FindName("PART_Popup", aiMenu);
            var visual = (FrameworkElement)popup.Child;
            visual.UpdateLayout();
            var elapsed = Stopwatch.GetElapsedTime(stamp).TotalMilliseconds;
            var allocation = GC.GetTotalAllocatedBytes(true) - before;
            Console.WriteLine($"Menu {n} {elapsed:F3} {allocation} {Descendants<Control>(visual).Count(c => c.IsVisible)}");
            if (n == 1)
            {
                var bitmap = new System.Windows.Media.Imaging.RenderTargetBitmap((int)Math.Ceiling(visual.ActualWidth * 2),
                    (int)Math.Ceiling(visual.ActualHeight * 2), 192, 192, System.Windows.Media.PixelFormats.Pbgra32);
                bitmap.Render(visual);
                var encoder = new System.Windows.Media.Imaging.PngBitmapEncoder();
                encoder.Frames.Add(System.Windows.Media.Imaging.BitmapFrame.Create(bitmap));
                using var file = File.Create(Path.Combine(output, "ai-menu.png"));
                encoder.Save(file);
            }
            aiMenu.IsSubmenuOpen = false;
            await Idle();
        }
        aiMenu.IsSubmenuOpen = true;
        await Idle();
        var recentTitle = book.Conversations.Single(c => c.Id == "history-1").TabTitle;
        var item = aiMenu.Items.OfType<MenuItem>().FirstOrDefault(menu => Equals(menu.Header, recentTitle));
        Check(item is not null, "Recent history had no closed conversation");
        item!.RaiseEvent(new RoutedEventArgs(MenuItem.ClickEvent));
        aiMenu.IsSubmenuOpen = false;
        await WaitUntilAsync(() => tabs.FocusedTab == TabWorkspace.AiConversationKey("history-1"), "Recent conversation did not open");
        SameTwoPanes();
        Check(tabs.FocusedSide == TabSide.Left, "Recent conversation did not use the active pane");
        Capture(window, Path.Combine(output, "history-placement.png"));
        aiMenu.IsSubmenuOpen = true;
        await Idle();
        var other = (MenuItem)window.FindName("AiOtherMenu");
        other.IsSubmenuOpen = true;
        await Idle();
        var older = other.Items.OfType<MenuItem>().Single(m => Equals(m.Tag, "history-6"));
        older.RaiseEvent(new RoutedEventArgs(MenuItem.ClickEvent));
        aiMenu.IsSubmenuOpen = false;
        await WaitUntilAsync(() => tabs.FocusedTab == TabWorkspace.AiConversationKey("history-6"), "Overflow conversation did not open");
        SameTwoPanes();
        Check(tabs.FocusedSide == TabSide.Left && ((TextBox)((AiPanel)Field(window, "_aiPanel")!).FindName("Composer")).Text == "草稿 6",
            "Overflow conversation opened in wrong pane or lost draft");
        Invoke(window, "CloseTabs", historyKey, TabCloseScope.This);
        await WaitUntilAsync(() => tabs.Owner(historyKey) is null, "History did not close");
        await CallAsync(window, "SelectWorkspaceTabAsync", TabSide.Left, project, false);
        aiMenu.IsSubmenuOpen = true;
        await Idle();
        aiMenu.Items.OfType<MenuItem>().Last().RaiseEvent(new RoutedEventArgs(MenuItem.ClickEvent));
        aiMenu.IsSubmenuOpen = false;
        await Idle();
        SameTwoPanes();
        Check(tabs.Owner(historyKey) == TabSide.Left && history.IsVisible, "Opening the history list itself created a third pane");
        Invoke(window, "MoveWorkspaceTab", historyKey, custom, int.MaxValue, false);
        await Idle();
        Check(history.IsVisible, "Moved history view did not show");
        var sibling = Path.Combine(Directory.CreateDirectory(Path.Combine(output, "other")).FullName, "main.md");
        File.WriteAllText(sibling, "# 另一个项目");
        await CallAsync(window, "OpenSeparateProjectAsync", sibling);
        Check(!ReferenceEquals(store, Field(window, "_aiStore")), "Sibling project is still using the original store");
        aiMenu.IsSubmenuOpen = true;
        await Idle();
        Check(!other.IsEnabled && aiMenu.Items.OfType<MenuItem>().Select(m => m.Header)
            .SequenceEqual(new[] { "AI 对话", "AI 设置", "其他", "管理 AI 会话历史" }), "Empty project retained recent titles");
        aiMenu.IsSubmenuOpen = false;
        await CallAsync(window, "OpenAsync", project);
        await Idle();
        Check(Field(window, "_aiHistory") is AiHistoryView { IsVisible: true } && tabs.Owner(historyKey) is { } restored &&
            restored != TabSide.Left && restored != TabSide.Right && tabs.Owner(existingKey) == restored,
            "A history list saved in a custom pane did not reopen there");
        Console.WriteLine("PASS: history titles opened in the same left or custom pane, reused an already open tab, and kept the recent menu in the active pane.");
    }
}
