using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using TeXeed.App;
using TeXeed.App.AI;
using TeXeed.App.Controls;
using TeXeed.Core;

internal static partial class Program
{
    private static async Task CheckAiTabRenameInputAsync(MainWindow window, string output)
    {
        var fixture = await CreateWorkspaceTabFixtureAsync(window, output);
        var (_, input, tabs, dock, main, chapter, paperKey, preview) = fixture;
        const string title = "Original synthetic title";
        const string renamed = "Renamed synthetic title";
        const string rightDraft = "Independent right draft";
        const string leftDraft = "Independent left draft";
        var right = new AiConversation { Id = "rename-right", Title = title, Draft = rightDraft };
        var left = new AiConversation { Id = "rename-left", Title = title, Draft = leftDraft };
        var rightKey = TabWorkspace.AiConversationKey(right.Id);
        var leftKey = TabWorkspace.AiConversationKey(left.Id);
        var store = (AiWorkspaceStore)Field(window, "_aiStore")!;
        store.Book.Conversations.AddRange([right, left]);
        await store.SaveAsync();
        await CallAsync(window, "OpenAiConversationAsync", right.Id);
        await CallAsync(window, "OpenAiConversationAsync", left.Id);
        Invoke(window, "MoveWorkspaceTab", leftKey, TabSide.Left, int.MaxValue, false);
        Invoke(window, "ActivateFile", chapter);
        Invoke(window, "MoveWorkspaceTab", chapter, TabSide.Right, int.MaxValue, false);
        Invoke(window, "SelectWorkspaceTab", TabSide.Left, leftKey);
        await input.SettleAsync();
        CheckWorkspaceInput(tabs.Active(TabSide.Left) == leftKey && tabs.Active(TabSide.Right) == chapter && tabs.Owner(rightKey) == TabSide.Right,
            "The two same-name conversations did not start in different grids with the right one in the background");

        var tab = WorkspaceTab(window, tabs, rightKey);
        var strip = (EditorTabStrip)window.FindName("RightFileTabs");
        var button = (Button)((Grid)tab.Child).Children[0];
        var text = (TextBlock)button.Content;
        var titlePoint = input.Center(text);
        var leftEdge = tab.TranslatePoint(new Point(), window).X;
        var toDevice = PresentationSource.FromVisual(window)!.CompositionTarget.TransformToDevice;
        var fromDevice = toDevice;
        fromDevice.Invert();
        bool Within(DependencyObject? element, DependencyObject ancestor)
        {
            for (; element is not null; element = element is Visual ? VisualTreeHelper.GetParent(element) : LogicalTreeHelper.GetParent(element))
                if (ReferenceEquals(element, ancestor)) return true;
            return false;
        }
        Point Posted(Point point)
        {
            var pixel = toDevice.Transform(point);
            return fromDevice.Transform(new Point((int)pixel.X, (int)pixel.Y));
        }
        var padding = Enumerable.Range(1, 16).Select(offset => Posted(new Point(leftEdge + offset / 4.0, titlePoint.Y)))
            .Where(point => window.InputHitTest(point) is DependencyObject hit && Within(hit, tab) && !Within(hit, button))
            .Select(point => (Point?)point).FirstOrDefault() ?? throw new InvalidOperationException("The right conversation has no native Border-only hit point");

        async Task RenameAsync(Point point, bool confirm)
        {
            var events = new List<(int Count, int Timestamp, bool InTitle)>();
            MouseButtonEventHandler record = (_, args) =>
            {
                if (args.ChangedButton == MouseButton.Left && args.OriginalSource is DependencyObject source && Within(source, tab))
                    events.Add((args.ClickCount, args.Timestamp, Within(source, button)));
            };
            async Task InteractWithDialogAsync()
            {
                Window? dialog = null;
                await WaitUntilAsync(() => (dialog = Application.Current.Windows.OfType<Window>().SingleOrDefault(w => w.Owner == window && w.Title == "重命名 AI 对话" && w.IsVisible)) is not null,
                    "The real second press did not open a rename dialog");
                try
                {
                    CheckWorkspaceInput(ComponentDispatcher.IsThreadModal && !Descendants<TextBox>(tab).Any(), "Rename did not open the owned WPF modal");
                    var dialogInput = new WorkspaceTabInput(dialog!);
                    await dialogInput.SettleAsync();
                    var nameBox = Descendants<TextBox>(dialog!).Single();
                    CheckWorkspaceInput(nameBox.Text == title && nameBox.MaxLength == 200 && nameBox.IsKeyboardFocused, "The modal did not focus the full existing title");
                    if (!confirm) CheckWorkspaceInput(tabs.Active(TabSide.Right) == chapter, "Double-clicking Border-only padding selected the background conversation");
                    await dialogInput.TypeAsync(nameBox, nameBox.SelectAll, renamed);
                    var action = Descendants<Button>(dialog!).Single(item => Equals(item.Content, confirm ? "确定" : "取消"));
                    await dialogInput.LeftClickAsync(dialogInput.Center(action));
                    await WaitUntilAsync(() => !dialog!.IsVisible, "Native modal confirmation/cancel did not close the rename window");
                }
                finally { if (dialog is { IsVisible: true }) dialog.Close(); }
            }
            strip.AddHandler(Mouse.PreviewMouseDownEvent, record, handledEventsToo: true);
            try
            {
                var dialogWork = InteractWithDialogAsync();
                await Task.WhenAll(dialogWork, ClickTwiceAsync());
            }
            finally
            {
                strip.RemoveHandler(Mouse.PreviewMouseDownEvent, record);
                var mode = confirm ? "title confirm" : "Border-only cancel";
                Console.WriteLine($"AI tab rename {mode}: sent={Posted(point)}, observed=[{string.Join(", ", events.Select(e => $"{e.Count}/{e.Timestamp}/title={e.InTitle}"))}]");
            }
            CheckWorkspaceInput(events.Select(e => e.Count).SequenceEqual([1, 2]) && events.All(e => e.InTitle == confirm)
                && unchecked((uint)(events[1].Timestamp - events[0].Timestamp)) <= GetDoubleClickTime(),
                "The native WPF route did not see one single and one double-press on the intended hit area");

            async Task ClickTwiceAsync()
            {
                await input.LeftClickAsync(point);
                await input.LeftClickAsync(point);
            }
        }

        void CheckSaved(string expectedRight)
        {
            var saved = AiStorage.Load(store.Project).Conversations;
            var rightSaved = saved.Single(c => c.Id == right.Id);
            var leftSaved = saved.Single(c => c.Id == left.Id);
            CheckWorkspaceInput(rightSaved.Title == expectedRight && rightSaved.Draft == rightDraft
                && leftSaved.Title == title && leftSaved.Draft == leftDraft,
                "Rename crossed the same-title conversation identities or changed a draft");
            CheckWorkspaceInput(tabs.Owner(main) == TabSide.Left && tabs.Active(TabSide.Left) == leftKey && tabs.Active(dock) == paperKey && preview.IsVisible,
                "Rename altered the other grid or independent preview");
        }

        await RenameAsync(padding, confirm: false);
        CheckSaved(title);
        await Task.Delay(TimeSpan.FromMilliseconds(GetDoubleClickTime() + 20));
        await RenameAsync(titlePoint, confirm: true);
        CheckSaved(renamed);
        Console.WriteLine("PASS: native AI tab double-click from Border and title, modal cancel/confirm, same-title identity and independent drafts");
    }
}
