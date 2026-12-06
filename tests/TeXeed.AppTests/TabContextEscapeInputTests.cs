using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using TeXeed.App;
using TeXeed.App.Controls;
using TeXeed.Core;

internal static partial class Program
{
    private static async Task CheckTabContextEscapeInputAsync(MainWindow window, string output)
    {
        var fixture = await CreateWorkspaceTabFixtureAsync(window, output);
        var (_, input, tabs, dock, main, chapter, paperKey, preview) = fixture;
        var paper = Path.Combine(Path.GetDirectoryName(main)!, "paper.tex");
        Invoke(window, "ActivateFile", chapter);
        Invoke(window, "MoveWorkspaceTab", chapter, TabSide.Right, int.MaxValue, false);
        Invoke(window, "ActivateFile", paper);
        Invoke(window, "MoveWorkspaceTab", paper, TabSide.Right, int.MaxValue, false);
        var hwnd = new WindowInteropHelper(window).Handle;
        var left = (LatexEditor)window.FindName("LeftEditor");
        var right = (LatexEditor)window.FindName("RightEditor");
        window.Activate();
        await input.SettleAsync();
        CheckWorkspaceInput(hwnd != 0 && window.IsActive && GetForegroundWindow() == hwnd,
            "The native Escape comparison requires its own foreground window on the active Windows input desktop");
        CheckWorkspaceInput(GetCursorPos(out var priorPointer), "Cannot read the Windows input-desktop pointer");
        ContextMenu? menu = null;
        var target = WorkspaceTab(window, tabs, chapter);
        var keyboardTrace = new List<string>();

        void GuardForeground(nint popup = 0)
        {
            var foreground = GetForegroundWindow();
            CheckWorkspaceInput(foreground == hwnd || popup != 0 && foreground == popup, "The native test lost foreground ownership before input");
        }
        void Record(string stage)
        {
            var editor = left.IsKeyboardFocusWithin ? "left editor" : right.IsKeyboardFocusWithin ? "right editor" : Keyboard.FocusedElement?.GetType().Name ?? "<none>";
            Console.WriteLine($"Native tab Escape {stage}: grid={tabs.FocusedSide}, focused={Path.GetFileName(tabs.FocusedTab)}, leftActive={Path.GetFileName(tabs.Active(TabSide.Left))}, rightActive={Path.GetFileName(tabs.Active(TabSide.Right))}, keyboard={editor}, menu={target.ContextMenu?.IsOpen == true}");
        }
        async Task MovePointer(UIElement element, Point within)
        {
            GuardForeground();
            var point = element.PointToScreen(within);
            var x = (int)Math.Round(point.X);
            var y = (int)Math.Round(point.Y);
            CheckWorkspaceInput(SetCursorPos(x, y) && GetCursorPos(out var positioned) && Math.Abs(positioned.X - x) < 2 && Math.Abs(positioned.Y - y) < 2,
                "Could not move the real Windows input-desktop pointer to the fixture");
            await input.SettleAsync();
        }
        KeyEventHandler observe = (sender, args) =>
        {
            if (args.Key is Key.Escape or Key.F4)
                keyboardTrace.Add($"{(ReferenceEquals(sender, window) ? "window" : "menu")}/{args.RoutedEvent.Name}/{args.Key}/{Keyboard.Modifiers}/handled={args.Handled}");
        };
        window.AddHandler(Keyboard.PreviewKeyDownEvent, observe, handledEventsToo: true);
        var rightDown = false;
        try
        {
            await MovePointer(left.TextArea, new Point(left.TextArea.ActualWidth / 2, left.TextArea.ActualHeight / 2));
            GuardForeground();
            mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
            mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
            await WaitUntilAsync(() => tabs.FocusedSide == TabSide.Left && left.IsKeyboardFocusWithin,
                "A system-input click did not focus the left source editor");
            CheckWorkspaceInput(tabs.Active(TabSide.Left) == main && tabs.Active(TabSide.Right) == paper && tabs.Owner(chapter) == TabSide.Right,
                "The required active/behind source tabs were not visible in their own grids");
            Record("before right click");

            var title = (Button)((Grid)target.Child).Children[0];
            await MovePointer(title, new Point(title.ActualWidth / 2, title.ActualHeight / 2));
            GuardForeground();
            mouse_event(0x0008, 0, 0, 0, UIntPtr.Zero);
            rightDown = true;
            await WaitUntilAsync(() => tabs.FocusedSide == TabSide.Right, "A system-input right-button down did not focus the right grid");
            Record("right down");
            CheckWorkspaceInput(target.ContextMenu?.IsOpen != true && tabs.FocusedTab == paper,
                "Right-button down opened the menu early or selected the background chapter");
            GuardForeground();
            mouse_event(0x0010, 0, 0, 0, UIntPtr.Zero);
            rightDown = false;
            await WaitUntilAsync(() => (menu = target.ContextMenu) is { IsOpen: true }, "A system-input right-button up did not open the chapter tab's menu");
            await input.SettleAsync();
            Record("right up");
            CheckWorkspaceInput(tabs.Active(TabSide.Left) == main && tabs.Active(TabSide.Right) == paper, "Opening the right-click menu selected a different tab");
            var popup = (PresentationSource.FromVisual(menu!) as HwndSource)?.Handle ?? 0;
            CheckWorkspaceInput(popup != 0 && popup != hwnd && menu!.IsOpen, "No distinct native popup HWND presented the WPF context menu");
            menu!.AddHandler(Keyboard.PreviewKeyDownEvent, observe, handledEventsToo: true);
            Console.WriteLine($"Native tab Escape input: keyboardIsPopup={GetFocus() == popup}, captureIsPopup={GetCapture() == popup}, managedCapture={Mouse.Captured?.GetType().Name ?? "<none>"}");

            GuardForeground(popup);
            keybd_event(0x1b, 0x01, 0, UIntPtr.Zero);
            keybd_event(0x1b, 0x01, 2, UIntPtr.Zero);
            await WaitUntilAsync(() => !menu.IsOpen, "System input Escape did not close the WPF menu");
            await input.SettleAsync();
            Record("after system Escape");
            var expected = tabs.FocusedTab;
            CheckWorkspaceInput(expected == main || expected == paper, "Escape left neither of the original source tabs focused");

            GuardForeground();
            keybd_event(0x11, 0x1d, 0, UIntPtr.Zero);
            keybd_event(0x73, 0x3e, 0, UIntPtr.Zero);
            keybd_event(0x73, 0x3e, 2, UIntPtr.Zero);
            keybd_event(0x11, 0x1d, 2, UIntPtr.Zero);
            await WaitUntilAsync(() => tabs.Owner(expected!) is null, "System input Ctrl+F4 did not close the focused source after native Escape");
            Record("after system Ctrl+F4");
            CheckWorkspaceInput(tabs.Owner(chapter) == TabSide.Right && tabs.Owner(expected == main ? paper : main) is not null
                && tabs.Active(dock) == paperKey && preview.IsVisible, "Ctrl+F4 disturbed a tab or preview that did not hold logical focus");
            Console.WriteLine($"PASS: system-input Escape dismissed the actual tab menu and system-input Ctrl+F4 closed {Path.GetFileName(expected)}");
        }
        finally
        {
            if (rightDown) mouse_event(0x0010, 0, 0, 0, UIntPtr.Zero);
            window.RemoveHandler(Keyboard.PreviewKeyDownEvent, observe);
            menu?.RemoveHandler(Keyboard.PreviewKeyDownEvent, observe);
            Console.WriteLine($"Native tab Escape keyboard trace: [{string.Join(", ", keyboardTrace)}], menu still open={menu?.IsOpen == true}");
            SetCursorPos(priorPointer.X, priorPointer.Y);
        }
    }
}
