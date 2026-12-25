using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Threading;
using TeXeed.App;
using TeXeed.App.AI;
using TeXeed.App.Controls;
using TeXeed.Core;

internal static partial class Program
{
    private sealed record WorkspaceTabFixture(MainWindow Window, WorkspaceTabInput Input, TabWorkspace Tabs, TabSide Dock,
        string Main, string Chapter, string PaperKey, PdfPreview Preview);
    private enum ContextBaseline { LeftEditor, RightEditor, LeftAiSettings, PdfBackdrop }

    private static async Task CheckWorkspaceTabInputAsync(string output)
    {
        var cases = new (string Name, Func<WorkspaceTabFixture, Task> Check)[]
        {
            ("base source", CheckSourceTabInputAsync),
            ("independent PDF", CheckIndependentPdfTabInputAsync),
            ("right source context menu from left editor", fixture => CheckRightTabContextFocusAsync(fixture, ContextBaseline.LeftEditor)),
            ("right source context menu from right editor", fixture => CheckRightTabContextFocusAsync(fixture, ContextBaseline.RightEditor)),
            ("right source context menu from AI settings", fixture => CheckRightTabContextFocusAsync(fixture, ContextBaseline.LeftAiSettings)),
            ("right source context menu from PDF backdrop", fixture => CheckRightTabContextFocusAsync(fixture, ContextBaseline.PdfBackdrop)),
            ("AI connection wizard input", CheckAiConnectionWizardInputAsync),
            ("AI settings", CheckSettingsTabInputAsync)
        };
        var failures = new List<Exception>();
        foreach (var scenario in cases)
        {
            var window = new MainWindow { Width = 1440, Height = 900, WindowStartupLocation = WindowStartupLocation.Manual, Left = 30, Top = 30 };
            window.Show();
            try
            {
                await scenario.Check(await CreateWorkspaceTabFixtureAsync(window, output));
                await CloseAndObserveAsync(window, scenario.Name + " tab input");
            }
            catch (Exception exception)
            {
                Console.Error.WriteLine($"FAIL: workspace tab input ({scenario.Name}): {exception}");
                failures.Add(new InvalidOperationException(scenario.Name + " tab input", exception));
            }
            finally
            {
                if (window.IsVisible)
                {
                    // A failed check must not leave a draft prompt blocking the next independent fixture.
                    typeof(MainWindow).GetField("_allowClose", System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic)!.SetValue(window, true);
                    window.Close();
                }
            }
        }
        if (failures.Count > 0) throw new AggregateException("Workspace tab input regressions failed", failures);
    }

    private static async Task<WorkspaceTabFixture> CreateWorkspaceTabFixtureAsync(MainWindow window, string output)
    {
        var folder = Directory.CreateDirectory(Path.Combine(output, "workspace-tab-input-" + Guid.NewGuid().ToString("N")[..8])).FullName;
        var main = Path.Combine(folder, "main.tex");
        var chapter = Path.Combine(folder, "chapter.tex");
        var paper = Path.Combine(folder, "paper.tex");
        const string original = "Original chapter.\n";
        File.WriteAllText(main, "\\documentclass{article}\n\\begin{document}\n\\input{chapter}\n\\end{document}\n");
        File.WriteAllText(chapter, original);
        File.WriteAllText(paper, "\\documentclass{article}\n\\begin{document}\nSecond preview.\n\\end{document}\n");

        await CallAsync(window, "OpenAsync", main);
        await CallAsync(window, "OpenProjectEntryAsync", paper, false, true, true);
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
        await input.SettleAsync();
        CheckWorkspaceInput(tabs.Tabs(TabSide.Left).SequenceEqual([main]), "Opening a second preview contaminated the base source fixture");
        CheckWorkspaceInput(tabs.Tabs(dock).SequenceEqual([paperKey, TabWorkspace.PreviewKey]) && tabs.Active(dock) == paperKey
            && preview.IsVisible && preview.PageCount == 3, "The two tabs and the rendered PDF are not in the independent fixture grid");
        return new(window, input, tabs, dock, main, chapter, paperKey, preview);
    }

    private static async Task CheckSourceTabInputAsync(WorkspaceTabFixture fixture)
    {
        var (window, input, tabs, dock, main, chapter, paperKey, _) = fixture;
        var original = File.ReadAllText(chapter);
        const string draft = "% Unsaved chapter draft.\n";
        var editor = (LatexEditor)window.FindName("LeftEditor");
        Invoke(window, "ActivateFile", chapter);
        editor.Document.Insert(editor.Document.TextLength, draft);
        var document = editor.Document;
        Invoke(window, "ActivateFile", main);
        await input.SettleAsync();
        CheckWorkspaceInput(tabs.Tabs(TabSide.Left).SequenceEqual([main, chapter]) && tabs.Active(TabSide.Left) == main,
            "The base group must contain only the active main source and the background chapter");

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
        await input.CloseShortcutAsync("source cancel");
        CheckWorkspaceInput(tabs.Owner(main) is null, "Ctrl+F4 after cancel did not close the focused main source");
        CheckWorkspaceInput(tabs.FocusedTab == chapter && tabs.Active(dock) == paperKey,
            $"Closing the main source left focus at {tabs.FocusedTab ?? "<none>"}, expected the chapter; independent PDF owner is {tabs.Owner(paperKey)}");
        CheckWorkspaceInput(ReferenceEquals(editor.Document, document) && editor.Text.EndsWith(draft, StringComparison.Ordinal),
            "Closing the other source after cancel lost the chapter draft");
        editor.Undo();
        CheckWorkspaceInput(File.ReadAllText(chapter) == original && !((Dictionary<string, string>)Field(window, "_changes")!).ContainsKey(chapter),
            "Undo did not leave the fixture clean after verifying the retained draft");

        Console.WriteLine("PASS: workspace tab native input (base source): background middle close, pointer-leave cancel, preserved draft and focused Ctrl+F4");
    }

    private static async Task CheckIndependentPdfTabInputAsync(WorkspaceTabFixture fixture)
    {
        var (window, input, tabs, dock, main, _, paperKey, preview) = fixture;
        Point Title(string key) => input.Center((Button)((Grid)WorkspaceTab(window, tabs, key).Child).Children[0]);
        await input.LeftClickAsync(Title(main));
        CheckWorkspaceInput(tabs.FocusedSide == TabSide.Left, "The base source was not focused before the independent middle click");
        var otherClose = (Button)((Grid)WorkspaceTab(window, tabs, TabWorkspace.PreviewKey).Child).Children[1];
        await input.MiddleAsync(input.Center(otherClose), null, () =>
            CheckWorkspaceInput(tabs.FocusedSide == dock && tabs.FocusedTab == paperKey && tabs.Owner(TabWorkspace.PreviewKey) == dock,
                "Middle down on the independent grid selected or prematurely closed the background PDF"));
        CheckWorkspaceInput(tabs.Owner(TabWorkspace.PreviewKey) is null && tabs.Active(dock) == paperKey
            && tabs.Active(TabSide.Left) == main && preview.IsVisible && preview.PageCount == 3,
            "Middle release in the independent grid changed the active PDF or other grid");
        await input.CloseShortcutAsync("independent PDF");
        CheckWorkspaceInput(tabs.Owner(paperKey) is null, "Ctrl+F4 did not close the independent group's remaining PDF");
        CheckWorkspaceInput(!tabs.ExtraGroups.Contains(dock) && tabs.FocusedTab == main,
            "Closing the last independent preview did not remove its grid and return focus to the source");
        Console.WriteLine("PASS: workspace tab native input (independent PDF): middle close preserves active preview, focused Ctrl+F4 closes the remaining preview");
    }

    private static async Task CheckRightTabContextFocusAsync(WorkspaceTabFixture fixture, ContextBaseline baseline)
    {
        var (window, input, tabs, dock, main, chapter, paperKey, preview) = fixture;
        var paper = Path.Combine(Path.GetDirectoryName(main)!, "paper.tex");
        Invoke(window, "ActivateFile", chapter);
        Invoke(window, "MoveWorkspaceTab", chapter, TabSide.Right, int.MaxValue, false);
        Invoke(window, "ActivateFile", paper);
        Invoke(window, "MoveWorkspaceTab", paper, TabSide.Right, int.MaxValue, false);
        Point Title(string key) => input.Center((Button)((Grid)WorkspaceTab(window, tabs, key).Child).Children[0]);
        var leftEditor = (LatexEditor)window.FindName("LeftEditor");
        var rightEditor = (LatexEditor)window.FindName("RightEditor");
        var settings = (AiSettingsPanel)Field(window, "_aiSettings")!;
        var leftActive = main;
        string KeyboardTarget() => leftEditor.IsKeyboardFocusWithin ? "left editor/" + Path.GetFileName(leftEditor.CurrentFilePath)
            : rightEditor.IsKeyboardFocusWithin ? "right editor/" + Path.GetFileName(rightEditor.CurrentFilePath)
            : settings.IsKeyboardFocusWithin ? "AI settings/" + (Keyboard.FocusedElement as FrameworkElement)?.Name
            : preview.IsKeyboardFocusWithin ? "independent PDF/" + Keyboard.FocusedElement?.GetType().Name
            : Keyboard.FocusedElement?.GetType().Name ?? "<none>";

        if (baseline == ContextBaseline.LeftAiSettings)
        {
            new AiCredentials().Save();
            Invoke(window, "OpenAiSettings");
            Invoke(window, "MoveWorkspaceTab", TabWorkspace.AiSettingsKey, TabSide.Left, int.MaxValue, false);
            leftActive = TabWorkspace.AiSettingsKey;
            Invoke(window, "SelectWorkspaceTab", TabSide.Right, paper);
            await input.SettleAsync();
            T Visible<T>(string name) where T : FrameworkElement => Descendants<T>(settings).Single(control => control.Name == name && control.IsVisible);
            await input.LeftClickAsync(input.Center(Visible<Button>("NewConnectionButton")));
            await input.LeftClickAsync(input.Center(Visible<Button>("OAuthChoice")));
            var nameBox = Visible<TextBox>("ConnectionNameBox");
            await input.LeftClickAsync(input.Center(nameBox));
            CheckWorkspaceInput(ReferenceEquals(Keyboard.FocusedElement, nameBox), "The actual AI settings name field did not receive keyboard focus");
        }
        else
        {
            await input.LeftClickAsync(Title(main));
            await input.LeftClickAsync(input.Center(baseline == ContextBaseline.RightEditor ? rightEditor.TextArea : leftEditor.TextArea));
            CheckWorkspaceInput(baseline == ContextBaseline.RightEditor ? rightEditor.IsKeyboardFocusWithin : leftEditor.IsKeyboardFocusWithin,
                "The intended source editor did not receive keyboard focus");
            if (baseline == ContextBaseline.PdfBackdrop) await input.LeftClickAsync(input.Center(preview));
        }
        CheckWorkspaceInput(tabs.Active(TabSide.Left) == leftActive && tabs.Tabs(TabSide.Right).SequenceEqual([chapter, paper])
            && tabs.Active(TabSide.Right) == paper && rightEditor.CurrentFilePath == paper
            && tabs.Active(dock) == paperKey && preview.IsVisible, "Right-click fixture did not start with two visible source grids and an independent PDF");

        var target = WorkspaceTab(window, tabs, chapter);
        var point = Title(chapter);
        var keyboardBefore = Keyboard.FocusedElement;
        void RecordContext(string stage) => Console.WriteLine($"Workspace tab context {baseline} {stage}: focused={tabs.FocusedSide}/{Path.GetFileName(tabs.FocusedTab)}, leftActive={Path.GetFileName(tabs.Active(TabSide.Left))}, rightActive={Path.GetFileName(tabs.Active(TabSide.Right))}, dockActive={tabs.Active(dock) == paperKey}, menu={target.ContextMenu?.IsOpen == true}, keyboard={KeyboardTarget()}, sameKeyboardElement={ReferenceEquals(keyboardBefore, Keyboard.FocusedElement)}");
        RecordContext("before right-button down");
        await input.RightClickAsync(point, () =>
        {
            RecordContext($"down at {point}");
            CheckWorkspaceInput(tabs.FocusedSide == TabSide.Right && tabs.FocusedTab == paper && rightEditor.CurrentFilePath == paper,
                "Right-button down selected the background source or did not focus its grid");
            CheckWorkspaceInput(target.ContextMenu?.IsOpen != true, "Tab menu opened before right-button release");
        });
        var menu = target.ContextMenu;
        CheckWorkspaceInput(menu is { IsOpen: true } && ReferenceEquals(menu.PlacementTarget, target), "Right-button release did not open the background tab's WPF menu");
        try
        {
            var items = menu!.Items.OfType<MenuItem>().ToArray();
            RecordContext("release and popup open");
            Console.WriteLine($"Workspace tab context items: [{string.Join(", ", items.Select(item => $"{item.Header}/{item.IsEnabled}"))}]");
            CheckWorkspaceInput(items.Select(item => item.Header as string).SequenceEqual(["全部关闭", "关闭其他标签", "关闭左侧标签", "关闭右侧标签"])
                && items.Select(item => item.IsEnabled).SequenceEqual([true, true, false, true]), "The context menu did not reflect the background tab's index");
            CheckWorkspaceInput(tabs.Active(TabSide.Right) == paper && tabs.Active(TabSide.Left) == leftActive && tabs.Active(dock) == paperKey,
                "Showing the menu changed a grid's active document");
            var outside = input.Center((FrameworkElement)window.FindName("RightCursorStatus"));
            await input.DismissContextMenuAsync(menu, outside, tryEscape: baseline == ContextBaseline.LeftEditor);
        }
        finally { menu!.IsOpen = false; }
        await input.SettleAsync();
        RecordContext("after dismissal");
        var shortcutTarget = tabs.FocusedTab;
        CheckWorkspaceInput(shortcutTarget == leftActive || shortcutTarget == paper || shortcutTarget == paperKey, "Popup dismissal left no original active tab focused");
        try
        {
            await input.CloseShortcutAsync("right tab context menu");
            await WaitUntilAsync(() => tabs.Owner(shortcutTarget!) is null, "Ctrl+F4 did not finish closing its focused tab");
        }
        finally { Console.WriteLine($"Workspace tab context {baseline} Ctrl+F4 result: beforeTarget={Path.GetFileName(shortcutTarget)}, leftTargetOwner={tabs.Owner(leftActive)}, paperOwner={tabs.Owner(paper)}, backgroundOwner={tabs.Owner(chapter)}, independentPdfOwner={tabs.Owner(paperKey)}"); }
        RecordContext("after Ctrl+F4");
        CheckWorkspaceInput(tabs.Owner(shortcutTarget!) is null && tabs.Owner(chapter) == TabSide.Right,
            "Ctrl+F4 after context dismissal did not close the tab that held logical focus");
        if (shortcutTarget != leftActive) CheckWorkspaceInput(tabs.Owner(leftActive) == TabSide.Left, "Ctrl+F4 disturbed the left workspace");
        if (shortcutTarget != paper) CheckWorkspaceInput(tabs.Owner(paper) == TabSide.Right, "Ctrl+F4 disturbed the right workspace");
        if (shortcutTarget != paperKey) CheckWorkspaceInput(tabs.Active(dock) == paperKey && preview.IsVisible, "Ctrl+F4 disturbed the independent PDF");
        Console.WriteLine($"PASS: workspace tab context observations from {baseline}; active tabs preserved until Ctrl+F4");
    }

    private static async Task CheckSettingsTabInputAsync(WorkspaceTabFixture fixture)
    {
        var (window, input, tabs, dock, _, _, paperKey, preview) = fixture;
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
        await input.CloseShortcutAsync("AI settings");
        CheckClosed();
        await OpenAsync();
        CheckDraft();
        Console.WriteLine("PASS: workspace AI settings tab: close button and Ctrl+F4 reopen unsaved Magpie fields and preserve activation");
    }

    private static async Task CheckAiConnectionWizardInputAsync(WorkspaceTabFixture fixture)
    {
        var (window, input, tabs, _, _, _, _, _) = fixture;
        new AiCredentials().Save();
        var credentialsPath = Path.Combine(AiStorage.Home, "credentials.dpapi");
        var credentials = File.ReadAllBytes(credentialsPath);
        var panel = (AiSettingsPanel)Field(window, "_aiSettings")!;
        var aiMenu = (MenuItem)window.FindName("AiMenuItem");
        aiMenu.Items.OfType<MenuItem>().Single(item => Equals(item.Header, "AI 设置")).RaiseEvent(new RoutedEventArgs(MenuItem.ClickEvent));
        await input.SettleAsync();
        CheckWorkspaceInput(tabs.FocusedTab == TabWorkspace.AiSettingsKey && panel.IsVisible && !panel.IsBusy,
            "The actual project settings tab did not open without a connection");

        T? Visible<T>(string name) where T : FrameworkElement =>
            Descendants<T>(panel).SingleOrDefault(control => control.Name == name && control.IsVisible);
        static string FocusName(IInputElement? element) => element is FrameworkElement control
            ? $"{control.GetType().Name}/{control.Name}" : element?.GetType().Name ?? "<none>";
        void RecordFocus(string stage)
        {
            var logical = FocusManager.GetFocusedElement(FocusManager.GetFocusScope(panel));
            var oauth = Visible<Button>("OAuthChoice");
            var name = Visible<TextBox>("ConnectionNameBox");
            Console.WriteLine($"AI wizard {stage}: windowActive={window.IsActive}, hwndOwnsFocus={input.OwnsKeyboardFocus}, keyboard={FocusName(Keyboard.FocusedElement)}, logical={FocusName(logical)}, OAuthVisible={oauth is not null}, OAuthAttached={oauth is not null && PresentationSource.FromVisual(oauth) is not null}, nameVisible={name is not null}");
        }
        async Task ClickObserved(string name, string stage)
        {
            var button = Visible<Button>(name) ?? throw new InvalidOperationException($"AI wizard button is not visible: {name}");
            button.BringIntoView();
            await input.SettleAsync();
            bool received = false;
            RoutedEventHandler observe = (_, _) =>
            {
                received = true;
                RecordFocus(stage + " immediate");
            };
            button.AddHandler(ButtonBase.ClickEvent, observe, handledEventsToo: true);
            try { await input.LeftClickAsync(input.Center(button)); }
            finally { button.RemoveHandler(ButtonBase.ClickEvent, observe); }
            CheckWorkspaceInput(received, $"No native WPF Button.Click after clicking {name}");
            RecordFocus(stage + " idle");
        }

        await ClickObserved("NewConnectionButton", "new connection");
        CheckWorkspaceInput(Visible<Button>("OAuthChoice") is not null && Visible<Button>("MagpieChoice") is not null
            && Visible<Button>("SaveConnectionButton") is null, "Space must start on the type picker before any login action is available");
        await input.PressUnmodifiedSpaceAsync();
        RecordFocus("after Space");
        var kind = Visible<TextBlock>("EditorKind")?.Text;
        Console.WriteLine($"AI wizard Space: editor={kind ?? "<none>"}, nameVisible={Visible<TextBox>("ConnectionNameBox") is not null}");

        if (kind == "Magpie") await ClickObserved("BackButton", "back from Space-selected Magpie");
        if (kind != "ChatGPT OAuth")
        {
            if (Visible<Button>("NewConnectionButton") is not null) await ClickObserved("NewConnectionButton", "return to the type picker for mouse comparison");
            await ClickObserved("OAuthChoice", "OAuth by mouse");
        }
        var nameBox = Visible<TextBox>("ConnectionNameBox") ?? throw new InvalidOperationException("The OAuth editor did not show its connection name");
        CheckWorkspaceInput(Visible<TextBlock>("EditorKind")?.Text == "ChatGPT OAuth", "The editor did not remain on the OAuth form");
        const string draft = "Local focus fixture";
        await input.TypeAsync(nameBox, nameBox.SelectAll, draft);
        CheckWorkspaceInput(nameBox.Text == draft, "The OAuth form did not receive the fixture's name draft");
        await ClickObserved("BackButton", "back to type picker with name draft");
        await ClickObserved("OAuthChoice", "reopen OAuth draft by mouse");
        CheckWorkspaceInput(Visible<TextBox>("ConnectionNameBox")?.Text == draft, "Returning to the type picker lost the unsaved name draft");
        await ClickObserved("BackButton", "back to type picker again");
        await ClickObserved("BackButton", "back to connection list");
        CheckWorkspaceInput(Visible<Button>("NewConnectionButton") is not null && !panel.IsBusy
            && File.ReadAllBytes(credentialsPath).SequenceEqual(credentials), "Wizard input started a request or persisted unsaved credentials");
        Console.WriteLine("PASS: native AI wizard focus observations and Space outcome recorded; returning within the wizard kept the name draft and no account operation started");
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

    private sealed class WorkspaceTabInput(Window window)
    {
        private readonly nint _handle = new WindowInteropHelper(window).Handle;
        internal bool OwnsKeyboardFocus => GetFocus() == _handle;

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
        internal Task RightClickAsync(Point point, Action onDown) => ClickAsync(point, 2, 2, 0x0204, 0x0205, null, onDown);

        internal async Task LeftDragAsync(Point start, Point thresholdPoint, Action afterDown, Action afterThreshold, Point? destination = null, Action? beforeDrop = null)
        {
            var keys = new byte[256];
            CheckWorkspaceInput(GetKeyboardState(keys), "Could not read the private desktop key state");
            var pressed = (byte[])keys.Clone();
            pressed[1] = 0x80;
            bool buttonDown = false;
            var position = start;
            SetCapture(_handle);
            try
            {
                CheckWorkspaceInput(GetCapture() == _handle, "Could not capture native input for the tab drag");
                await MouseAsync(0x0200, 0, start);
                CheckWorkspaceInput(SetKeyboardState(pressed), "Could not set the left button state");
                buttonDown = true;
                await MouseAsync(0x0201, 1, start);
                afterDown();
                position = thresholdPoint;
                await MouseAsync(0x0200, 1, position);
                afterThreshold();
                if (destination is { } target)
                {
                    position = target;
                    await MouseAsync(0x0200, 1, position);
                    beforeDrop?.Invoke();
                }
            }
            finally
            {
                SetKeyboardState(keys);
                if (buttonDown) await MouseAsync(0x0202, 0, position);
                if (GetCapture() == _handle) ReleaseCapture();
            }
        }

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

        internal Task PressUnmodifiedSpaceAsync() => PressUnmodifiedKeyAsync(_handle, window, Key.Space, 0x20, 0x39, "AI wizard Space");

        internal Task PressSourceBackspaceAsync() => PressUnmodifiedKeyAsync(_handle, window, Key.Back, 0x08, 0x0e, "Source Backspace");

        internal async Task DismissContextMenuAsync(ContextMenu menu, Point outside, bool tryEscape)
        {
            var popup = PresentationSource.FromVisual(menu) as HwndSource;
            if (tryEscape && popup is { Handle: not 0 })
            {
                Console.WriteLine($"Workspace tab context Escape targets the popup HWND; native keyboard is in popup={GetFocus() == popup.Handle}");
                await PressUnmodifiedKeyAsync(popup.Handle, menu, Key.Escape, 0x1b, 0x01, "Workspace tab context popup Escape");
                if (!menu.IsOpen)
                {
                    Console.WriteLine("Workspace tab context dismissal: posted Escape to popup HWND");
                    return;
                }
            }

            var capture = GetCapture();
            var popupHasCapture = popup is { Handle: not 0 } && capture == popup.Handle;
            if (capture == 0 || capture == _handle || popupHasCapture)
            {
                var clickTarget = popupHasCapture ? popup!.Handle : _handle;
                var host = (HwndSource)PresentationSource.FromVisual(window)!;
                var hostPoint = host.CompositionTarget.TransformToDevice.Transform(outside);
                var clickPoint = hostPoint;
                if (popup is { RootVisual: UIElement root, CompositionTarget: not null })
                {
                    var popupPoint = root.PointFromScreen(window.PointToScreen(outside));
                    CheckWorkspaceInput(!new Rect(new Point(), root.RenderSize).Contains(popupPoint), "The dismissal point overlaps the actual context popup");
                    if (popupHasCapture) clickPoint = popup.CompositionTarget.TransformToDevice.Transform(popupPoint);
                }
                Console.WriteLine($"Workspace tab context outside click: mainClient={hostPoint}, recipient={(popupHasCapture ? "popup capture HWND" : "main HWND")}, recipientClient={clickPoint}, WpfCapture={Mouse.Captured?.GetType().Name ?? "<none>"}");
                int mainPresses = 0;
                MouseButtonEventHandler observe = (_, _) => mainPresses++;
                window.AddHandler(UIElement.PreviewMouseLeftButtonDownEvent, observe, handledEventsToo: true);
                var keys = new byte[256];
                CheckWorkspaceInput(GetKeyboardState(keys), "Could not read native mouse button state for context dismissal");
                var pressed = (byte[])keys.Clone();
                pressed[1] = 0x80;
                try
                {
                    CheckWorkspaceInput(PostMessage(clickTarget, 0x0200, 0, CaptionPoint(clickPoint)), "Could not queue the outside pointer move");
                    await SettleAsync();
                    CheckWorkspaceInput(SetKeyboardState(pressed) && PostMessage(clickTarget, 0x0201, 1, CaptionPoint(clickPoint)), "Could not queue the outside left-button down");
                    await SettleAsync();
                    Console.WriteLine($"Workspace tab context outside down: open={menu.IsOpen}, downReachedMain={mainPresses > 0}");
                    SetKeyboardState(keys);
                    var releaseInPopup = menu.IsOpen && popupHasCapture && GetCapture() == clickTarget;
                    CheckWorkspaceInput(PostMessage(releaseInPopup ? clickTarget : _handle, 0x0202, 0, CaptionPoint(releaseInPopup ? clickPoint : hostPoint)), "Could not queue the outside left-button up");
                    await SettleAsync();
                }
                finally
                {
                    SetKeyboardState(keys);
                    window.RemoveHandler(UIElement.PreviewMouseLeftButtonDownEvent, observe);
                }
                if (!menu.IsOpen)
                {
                    Console.WriteLine("Workspace tab context dismissal: posted native outside click");
                    return;
                }
            }
            else Console.WriteLine("Workspace tab context outside click withheld: neither the workspace nor this popup owns capture");

            menu.IsOpen = false;
            Console.WriteLine("Workspace tab context dismissal: WPF popup close fallback");
        }

        private async Task PressUnmodifiedKeyAsync(nint target, UIElement observer, Key key, int virtualKey, int scanCode, string stage)
        {
            var keys = new byte[256];
            CheckWorkspaceInput(GetKeyboardState(keys), $"Could not read the private desktop key state for {key}");
            var delivered = new List<string>();
            KeyEventHandler observe = (_, args) =>
            {
                if (args.Key == key) delivered.Add($"{args.RoutedEvent.Name}/{Keyboard.Modifiers}/handled={args.Handled}");
            };
            observer.AddHandler(Keyboard.PreviewKeyDownEvent, observe, handledEventsToo: true);
            observer.AddHandler(Keyboard.PreviewKeyUpEvent, observe, handledEventsToo: true);
            try
            {
                CheckWorkspaceInput(SetKeyboardState(new byte[256]) && Keyboard.Modifiers == ModifierKeys.None,
                    $"Could not prepare unmodified {key} on the private desktop");
                var keyData = scanCode << 16 | 1;
                CheckWorkspaceInput(PostMessage(target, 0x0100, virtualKey, keyData)
                    && PostMessage(target, 0x0101, virtualKey, keyData | unchecked((int)0xc0000000)), $"Could not queue {key} to its actual HWND");
                await SettleAsync();
            }
            finally
            {
                SetKeyboardState(keys);
                observer.RemoveHandler(Keyboard.PreviewKeyDownEvent, observe);
                observer.RemoveHandler(Keyboard.PreviewKeyUpEvent, observe);
            }
            Console.WriteLine($"{stage} posted to HWND: delivered=[{string.Join(", ", delivered)}]");
        }

        internal async Task CloseShortcutAsync(string scenario)
        {
            const int f4 = 0x73;
            var keys = new byte[256];
            CheckWorkspaceInput(GetFocus() == _handle && GetKeyboardState(keys), "The workspace does not own native keyboard focus");
            var pressed = new byte[256];
            pressed[0x11] = pressed[0xa2] = 0x80;
            var observed = new List<(ModifierKeys Modifiers, bool Handled, bool Repeat)>();
            KeyEventHandler observe = (_, args) =>
            {
                if (args.Key == Key.F4 || args.SystemKey == Key.F4)
                    observed.Add((Keyboard.Modifiers, args.Handled, args.IsRepeat));
            };
            window.AddHandler(Keyboard.PreviewKeyDownEvent, observe, handledEventsToo: true);
            try
            {
                CheckWorkspaceInput(SetKeyboardState(pressed) && Keyboard.Modifiers == ModifierKeys.Control,
                    "Could not set Control on the private desktop keyboard thread");
                CheckWorkspaceInput(PostMessage(_handle, 0x0100, f4, 0x003e0001), "Could not queue native Ctrl+F4");
                await SettleAsync();
            }
            finally
            {
                SetKeyboardState(keys);
                PostMessage(_handle, 0x0101, f4, unchecked((int)0xc03e0001));
                window.RemoveHandler(Keyboard.PreviewKeyDownEvent, observe);
            }
            await SettleAsync();
            var trace = observed.Count == 0 ? "no PreviewKeyDown" : string.Join(", ", observed.Select(e => $"{e.Modifiers}/handled={e.Handled}/repeat={e.Repeat}"));
            Console.WriteLine($"Workspace Ctrl+F4 ({scenario}), posted HWND: {trace}");
            if (observed.Any(e => e.Modifiers == ModifierKeys.Control))
            {
                CheckWorkspaceInput(observed.Count == 1 && observed[0].Handled && !observed[0].Repeat,
                    "WPF received native Ctrl+F4 but did not handle exactly one first press");
                return;
            }

            // The hosted private desktop may discard or normalize posted keyboard messages.
            // Use the established WPF route with synchronous modifier state in that case.
            var focused = Keyboard.FocusedElement is UIElement element && window.IsAncestorOf(element) ? element : window;
            RevisionShortcut(window, focused, Key.F4);
            Console.WriteLine($"Workspace Ctrl+F4 ({scenario}), WPF routed command handled");
        }
    }
}
