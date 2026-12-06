using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Threading;
using TeXeed.App;
using TeXeed.App.AI;
using TeXeed.App.Controls;
using TeXeed.Core;

internal static partial class Program
{
    private static async Task CheckWorkspaceTabInputAsync(MainWindow window, string output)
    {
        var folder = Directory.CreateDirectory(Path.Combine(output, "workspace-tab-input-" + Guid.NewGuid().ToString("N")[..8])).FullName;
        var main = Path.Combine(folder, "main.tex");
        var chapter = Path.Combine(folder, "chapter.tex");
        var paper = Path.Combine(folder, "paper.tex");
        const string original = "Original chapter.\n";
        const string draft = "% Unsaved chapter draft.\n";
        File.WriteAllText(main, "\\documentclass{article}\n\\begin{document}\n\\input{chapter}\n\\end{document}\n");
        File.WriteAllText(chapter, original);
        File.WriteAllText(paper, "\\documentclass{article}\n\\begin{document}\nSecond preview.\n\\end{document}\n");

        await CallAsync(window, "OpenAsync", main);
        await CallAsync(window, "OpenProjectEntryAsync", paper, false, false, true);
        var tabs = (TabWorkspace)Field(window, "_workspaceTabs")!;
        var paperKey = TabWorkspace.PreviewKeyFor(paper);
        Invoke(window, "CreatePreviewDock", paperKey, Dock.Bottom);
        var dock = tabs.ExtraGroups.Single();
        Invoke(window, "MoveWorkspaceTab", TabWorkspace.PreviewKey, dock, int.MaxValue, false);
        await WaitUntilAsync(() => string.Equals(Field(window, "_activePreviewEntry") as string, main, StringComparison.OrdinalIgnoreCase)
            && !(bool)Field(window, "_switchingEntryPreview")!, "Could not stage two previews in the independent group");
        Invoke(window, "SelectWorkspaceTab", dock, paperKey);
        await WaitUntilAsync(() => string.Equals(Field(window, "_activePreviewEntry") as string, paper, StringComparison.OrdinalIgnoreCase)
            && !(bool)Field(window, "_switchingEntryPreview")!, "Second preview did not become active");
        var pdf = Path.Combine(folder, "preview.pdf");
        WriteThemePdf(pdf);
        await CallAsync(window, "LoadActivePreviewAsync", pdf);
        var preview = (PdfPreview)Field(Invoke(window, "EntryState", paper)!, "View")!;

        var input = new WorkspaceTabInput(window);
        window.Activate();
        var editor = (LatexEditor)window.FindName("LeftEditor");
        Invoke(window, "ActivateFile", chapter);
        editor.Document.Insert(editor.Document.TextLength, draft);
        var document = editor.Document;
        Invoke(window, "ActivateFile", main);
        await input.SettleAsync();
        CheckWorkspaceInput(tabs.Active(TabSide.Left) == main && tabs.Owner(chapter) == TabSide.Left
            && tabs.Active(dock) == paperKey && preview.IsVisible && preview.PageCount == 3, "The source and independent PDF fixture is not visible");

        Border Tab(string key) => WorkspaceTab(window, tabs, key);
        Point Title(string key) => input.Center((Button)((Grid)Tab(key).Child).Children[0]);
        await input.MiddleAsync(Title(chapter), null, () =>
            CheckWorkspaceInput(tabs.Active(TabSide.Left) == main && tabs.Owner(chapter) == TabSide.Left && tabs.Active(dock) == paperKey,
                "Middle down selected or prematurely closed the background source"));
        CheckWorkspaceInput(tabs.Owner(chapter) is null && tabs.Active(TabSide.Left) == main && tabs.Active(dock) == paperKey,
            "Middle release did not close just the background source");
        Invoke(window, "ActivateFile", chapter);
        CheckWorkspaceInput(ReferenceEquals(editor.Document, document) && editor.Text.EndsWith(draft, StringComparison.Ordinal)
            && File.ReadAllText(chapter) == original, "Reopening the middle-closed source lost its draft or wrote it to disk");
        Invoke(window, "ActivateFile", main);
        Invoke(window, "SelectWorkspaceTab", dock, paperKey);
        await input.SettleAsync();
        var sourceTab = Tab(chapter);
        bool leftTab = false;
        sourceTab.MouseLeave += (_, _) => leftTab = true;
        await input.MiddleAsync(Title(chapter), input.Center(editor), () =>
        {
            leftTab = false;
            CheckWorkspaceInput(tabs.FocusedSide == TabSide.Left && tabs.FocusedTab == main,
                "Middle down did not transfer grid focus without selecting the background source");
        });
        CheckWorkspaceInput(leftTab && tabs.Owner(chapter) == TabSide.Left && tabs.FocusedTab == main,
            "Dragging the middle button off the source tab and back did not cancel close");
        await input.CloseShortcutAsync();
        CheckWorkspaceInput(tabs.Owner(main) is null && tabs.FocusedTab == chapter && tabs.Active(dock) == paperKey
            && ReferenceEquals(editor.Document, document) && editor.Text.EndsWith(draft, StringComparison.Ordinal),
            "Ctrl+F4 after cancel did not close the base group's active source and preserve the draft");
        editor.Undo();
        CheckWorkspaceInput(File.ReadAllText(chapter) == original && !((Dictionary<string, string>)Field(window, "_changes")!).ContainsKey(chapter),
            "Undo did not leave the fixture clean after verifying the retained draft");

        await CheckSettingsTabInputAsync(window, input, tabs, dock, paperKey, preview);

        await input.LeftClickAsync(Title(chapter));
        CheckWorkspaceInput(tabs.FocusedSide == TabSide.Left, "The base source was not focused before the independent middle click");
        var otherClose = (Button)((Grid)Tab(TabWorkspace.PreviewKey).Child).Children[1];
        await input.MiddleAsync(input.Center(otherClose), null, () =>
            CheckWorkspaceInput(tabs.FocusedSide == dock && tabs.FocusedTab == paperKey && tabs.Owner(TabWorkspace.PreviewKey) == dock,
                "Middle down on the independent grid selected or prematurely closed the background PDF"));
        CheckWorkspaceInput(tabs.Owner(TabWorkspace.PreviewKey) is null && tabs.Active(dock) == paperKey
            && tabs.Active(TabSide.Left) == chapter && preview.IsVisible && preview.PageCount == 3,
            "Middle release in the independent grid changed the active PDF or other grid");
        await input.CloseShortcutAsync();
        CheckWorkspaceInput(tabs.Owner(paperKey) is null && !tabs.ExtraGroups.Contains(dock) && tabs.Active(TabSide.Left) == chapter,
            "Ctrl+F4 after middle-click did not close the independent group's remaining PDF");
        Console.WriteLine("PASS: workspace tab native input: cross-grid middle down/release, pointer-leave cancel, background selection, draft and focused Ctrl+F4");
    }

    private static async Task CheckSettingsTabInputAsync(MainWindow window, WorkspaceTabInput input, TabWorkspace tabs, TabSide dock, string paperKey, PdfPreview preview)
    {
        new AiCredentials().Save();
        var settings = (AiSettingsPanel)Field(window, "_aiSettings")!;
        var aiMenu = (MenuItem)window.FindName("AiMenuItem");
        var settingsMenu = aiMenu.Items.OfType<MenuItem>().Single(item => Equals(item.Header, "AI 设置"));
        async Task OpenAsync()
        {
            settingsMenu.RaiseEvent(new RoutedEventArgs(MenuItem.ClickEvent));
            await input.SettleAsync();
            CheckWorkspaceInput(settings.IsVisible && tabs.FocusedTab == TabWorkspace.AiSettingsKey && tabs.Active(dock) == paperKey && preview.IsVisible,
                "AI menu did not open the project's settings tab alongside the independent PDF");
        }
        T Control<T>(string name) where T : FrameworkElement =>
            Descendants<T>(settings).Single(control => control.Name == name && control.IsVisible);

        await OpenAsync();
        // Start with no connection, then seed the existing activation without starting a provider call.
        var active = new AiConnectionProfile { Kind = AiConnectionProfile.Magpie, Name = "Existing fixture gateway", BaseUrl = "http://127.0.0.1:9/v1" };
        var saved = new AiCredentials { Profiles = [active], ActiveProfileId = active.Id };
        saved.Save();
        settings.RefreshAccounts();
        CheckWorkspaceInput(settings.WorkspaceLabel == active.Name, "The original activation was not shown in project settings");
        const string name = "Uncommitted fixture gateway";
        const string endpoint = "http://127.0.0.1:9/draft/v1";
        const string password = "mock-gateway-draft";
        await input.LeftClickAsync(input.Center(Control<Button>("NewConnectionButton")));
        await input.LeftClickAsync(input.Center(Control<Button>("MagpieChoice")));
        var nameBox = Control<TextBox>("ConnectionNameBox");
        var endpointBox = Control<TextBox>("MagpieEndpointBox");
        var secretBox = Control<PasswordBox>("SecretBox");
        await input.TypeAsync(nameBox, nameBox.SelectAll, name);
        await input.TypeAsync(endpointBox, endpointBox.SelectAll, endpoint);
        await input.TypeAsync(secretBox, secretBox.SelectAll, password);
        void CheckDraft()
        {
            var credentials = AiCredentials.Load();
            CheckWorkspaceInput(Control<TextBox>("ConnectionNameBox").Text == name
                && Control<TextBox>("MagpieEndpointBox").Text == endpoint && Control<PasswordBox>("SecretBox").Password == password
                && settings.WorkspaceLabel == active.Name && credentials.ActiveProfileId == active.Id
                && credentials.Profiles.Count == 1 && credentials.ActiveProfile?.BaseUrl == active.BaseUrl,
                "Reopening project AI settings lost unsaved fields, committed a draft, or changed activation");
        }
        void CheckClosed() => CheckWorkspaceInput(!settings.IsVisible && tabs.Owner(TabWorkspace.AiSettingsKey) is null
            && tabs.Active(dock) == paperKey && preview.IsVisible,
            "Closing the settings tab hid or closed the independent PDF, or left settings open");

        CheckDraft();
        var tab = WorkspaceTab(window, tabs, TabWorkspace.AiSettingsKey);
        await input.LeftClickAsync(input.Center((Button)((Grid)tab.Child).Children[1]));
        CheckClosed();
        await OpenAsync();
        CheckDraft();
        CheckWorkspaceInput(Keyboard.Focus(Control<TextBox>("ConnectionNameBox")) is TextBox,
            "Reopened settings form did not accept keyboard focus");
        await input.CloseShortcutAsync();
        CheckClosed();
        await OpenAsync();
        CheckDraft();
        Console.WriteLine("PASS: workspace AI settings tab: close button and native Ctrl+F4 reopen unsaved Magpie fields and preserve activation");
    }

    private static Border WorkspaceTab(MainWindow window, TabWorkspace tabs, string key)
    {
        var side = tabs.Owner(key) ?? throw new InvalidOperationException($"Workspace tab is missing: {key}");
        var strip = (EditorTabStrip)Invoke(window, "GroupStrip", side)!;
        return ((StackPanel)strip.FindName("Items")).Children.OfType<Border>().Single(view => Equals(view.Tag, key));
    }

    private static void CheckWorkspaceInput(bool value, string message)
    {
        if (!value) throw new InvalidOperationException(message);
    }

    private sealed class WorkspaceTabInput(MainWindow window)
    {
        private readonly nint _handle = new WindowInteropHelper(window).Handle;

        internal Point Center(FrameworkElement element)
        {
            CheckWorkspaceInput(element.IsVisible && element.ActualWidth > 0 && element.ActualHeight > 0,
                "The native workspace input target is not visible");
            return element.TranslatePoint(new Point(element.ActualWidth / 2, element.ActualHeight / 2), window);
        }

        internal async Task SettleAsync()
        {
            window.UpdateLayout();
            await window.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            window.UpdateLayout();
        }

        private async Task MouseAsync(uint message, int buttons, Point point)
        {
            var device = PresentationSource.FromVisual(window)!.CompositionTarget.TransformToDevice.Transform(point);
            CheckWorkspaceInput(PostMessage(_handle, message, buttons, CaptionPoint(device)), "Could not queue native mouse input");
            await SettleAsync();
        }

        internal Task LeftClickAsync(Point point) => ClickAsync(point, 1, 1, 0x0201, 0x0202, null, null);
        internal Task MiddleAsync(Point point, Point? detour, Action onDown) => ClickAsync(point, 4, 0x10, 0x0207, 0x0208, detour, onDown);

        private async Task ClickAsync(Point point, int key, int buttons, uint down, uint up, Point? detour, Action? onDown)
        {
            var keys = new byte[256];
            CheckWorkspaceInput(GetKeyboardState(keys), "Could not read the private desktop key state");
            var pressed = (byte[])keys.Clone();
            pressed[key] = 0x80;
            SetCapture(_handle);
            try
            {
                CheckWorkspaceInput(GetCapture() == _handle, "Could not capture mouse input on the private desktop");
                await MouseAsync(0x0200, 0, point);
                CheckWorkspaceInput(SetKeyboardState(pressed), "Could not set native mouse button state");
                await MouseAsync(down, buttons, point);
                onDown?.Invoke();
                if (detour is { } outside)
                {
                    await MouseAsync(0x0200, buttons, outside);
                    await MouseAsync(0x0200, buttons, point);
                }
                SetKeyboardState(keys);
                await MouseAsync(up, 0, point);
            }
            finally
            {
                SetKeyboardState(keys);
                if (GetCapture() == _handle) ReleaseCapture();
            }
        }

        internal async Task TypeAsync(Control target, Action selectAll, string text)
        {
            target.BringIntoView();
            CheckWorkspaceInput(ReferenceEquals(Keyboard.Focus(target), target) && GetFocus() == _handle,
                "The settings field does not own native keyboard focus");
            selectAll();
            foreach (var character in text)
                CheckWorkspaceInput(PostUnicodeInput(_handle, 0x0102, character, 1), "Could not queue native settings text input");
            await SettleAsync();
        }

        internal async Task CloseShortcutAsync()
        {
            const int f4 = 0x73;
            var keys = new byte[256];
            CheckWorkspaceInput(GetFocus() == _handle && GetKeyboardState(keys), "The workspace does not own native keyboard focus");
            var pressed = (byte[])keys.Clone();
            pressed[0x11] = pressed[0xa2] = 0x80;
            try
            {
                CheckWorkspaceInput(SetKeyboardState(pressed) && PostMessage(_handle, 0x0100, f4, 0x003e0001), "Could not queue native Ctrl+F4");
                await SettleAsync();
            }
            finally
            {
                SetKeyboardState(keys);
                PostMessage(_handle, 0x0101, f4, unchecked((int)0xc03e0001));
            }
            await SettleAsync();
        }
    }
}
