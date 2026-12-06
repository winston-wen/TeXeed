using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using TeXeed.App;
using TeXeed.App.Controls;
using TeXeed.Core;

internal static partial class Program
{
    private static Task CheckTabPaddingDragOnInputDesktopAsync(string output) =>
        RunOnInputDesktopAsync("tab padding drag", "--tab-padding-drag-native", Path.Combine(output, "tab-padding-drag"));

    private static async Task CheckTabPaddingDragAsync(MainWindow window, string output)
    {
        var folder = Directory.CreateDirectory(Path.Combine(output, "tab-padding-drag-" + Guid.NewGuid().ToString("N")[..8])).FullName;
        var main = Path.Combine(folder, "main.tex");
        var chapter = Path.Combine(folder, "chapter.tex");
        File.WriteAllText(main, "\\documentclass{article}\n\\begin{document}\n\\input{chapter}\n\\end{document}\n");
        File.WriteAllText(chapter, "Native source tab drag fixture.\n");
        await CallAsync(window, "OpenAsync", main);
        Invoke(window, "ActivateFile", chapter);
        Invoke(window, "SelectWorkspaceTab", TabSide.Left, main);
        window.Activate();

        var input = new WorkspaceTabInput(window);
        await input.SettleAsync();
        var tabs = (TabWorkspace)Field(window, "_workspaceTabs")!;
        var strip = (EditorTabStrip)window.FindName("FileTabs");
        var otherStrip = (EditorTabStrip)window.FindName("RightFileTabs");
        var tab = WorkspaceTab(window, tabs, chapter);
        var chrome = (Grid)tab.Child;
        var titleButton = (Button)chrome.Children[0];
        var title = (TextBlock)titleButton.Content;
        var close = (Button)chrome.Children[1];
        var eye = (Button)chrome.Children[2];
        var tabLeft = tab.TranslatePoint(new Point(), window).X;
        var titleLeft = title.TranslatePoint(new Point(), window).X;
        var titleCenter = input.Center(title);
        var toDevice = PresentationSource.FromVisual(window)!.CompositionTarget.TransformToDevice;
        var fromDevice = toDevice;
        fromDevice.Invert();
        Point AsPosted(Point point)
        {
            var pixels = toDevice.Transform(point);
            return fromDevice.Transform(new Point((int)pixels.X, (int)pixels.Y));
        }
        DependencyObject? Hit(Point point) => window.InputHitTest(AsPosted(point)) as DependencyObject;
        static bool Within(DependencyObject? element, DependencyObject ancestor)
        {
            for (; element is not null; element = element is Visual ? VisualTreeHelper.GetParent(element) : LogicalTreeHelper.GetParent(element))
                if (ReferenceEquals(element, ancestor)) return true;
            return false;
        }

        var nearTitle = new Point(titleLeft - 3, titleCenter.Y);
        var borderPoints = Enumerable.Range(1, (int)Math.Ceiling(tab.ActualWidth * 4))
            .Select(offset => AsPosted(new Point(tabLeft + offset / 4.0, titleCenter.Y)))
            .Distinct()
            .TakeWhile(point => point.X < titleLeft)
            .Where(point => Within(Hit(point), tab) && !Within(Hit(point), titleButton))
            .ToArray();
        Console.WriteLine($"Tab drag client geometry: scale={toDevice.M11:F2}, tab left={tabLeft:F2}, title left={titleLeft:F2}, near-title={AsPosted(nearTitle)}, Border hits=[{string.Join(", ", borderPoints.Select(point => point.X.ToString("F2")))}]");
        CheckWorkspaceInput(borderPoints.Length > 0 && Within(Hit(nearTitle), tab) && Within(Hit(titleCenter), titleButton),
            $"Cannot identify the title, adjacent blank, and Border-only padding at {toDevice.M11:F2} scale");
        var padding = borderPoints.OrderBy(point => Math.Abs(point.X - nearTitle.X)).First();
        bool nearTitleSelects = Within(Hit(nearTitle), titleButton);
        Console.WriteLine($"Tab start points at scale {toDevice.M11:F2}: title x={titleCenter.X - tabLeft:F2}, blank x={AsPosted(nearTitle).X - tabLeft:F2} (inside title button={nearTitleSelects}), Border-only x={padding.X - tabLeft:F2}; text starts x={titleLeft - tabLeft:F2} DIP");

        await input.LeftClickAsync(padding);
        CheckWorkspaceInput(tabs.Active(TabSide.Left) == main && tabs.Owner(chapter) == TabSide.Left,
            "A light click in Border-only padding selected or removed the background source");
        await input.LeftClickAsync(nearTitle);
        CheckWorkspaceInput(tabs.Active(TabSide.Left) == (nearTitleSelects ? chapter : main),
            "The near-title blank did not behave like the control that actually owns its hit");
        Invoke(window, "SelectWorkspaceTab", TabSide.Left, main);
        await input.SettleAsync();

        DependencyObject? downSource = null;
        var observedMoves = new List<(Point Point, MouseButtonState State)>();
        MouseButtonEventHandler trackDown = (_, args) => downSource = args.OriginalSource as DependencyObject;
        MouseEventHandler trackMove = (_, args) => observedMoves.Add((args.GetPosition(window), args.LeftButton));
        strip.AddHandler(Mouse.PreviewMouseDownEvent, trackDown, handledEventsToo: true);
        strip.AddHandler(Mouse.PreviewMouseMoveEvent, trackMove, handledEventsToo: true);
        var moveDistance = Math.Max(26, SystemParameters.MinimumHorizontalDragDistance + 10);
        async Task CheckDragAsync(string name, Point start, FrameworkElement target, bool canDrag, Point? destination = null, Action? beforeDrop = null)
        {
            downSource = null;
            observedMoves.Clear();
            var end = new Point(start.X + moveDistance, start.Y);
            var sentEnd = AsPosted(end);
            await input.LeftDragAsync(start, end, () =>
            {
                var armed = Equals(Field(strip, "_dragPath"), chapter);
                Console.WriteLine($"Tab drag {name}: down at={AsPosted(start)}, target={downSource?.GetType().Name ?? "<none>"}, armed={armed}");
                CheckWorkspaceInput(Within(downSource, target) && armed == canDrag && !strip.IsDraggingTab,
                    $"Unexpected native press or arming from {name}");
            }, () =>
            {
                var distance = Math.Abs(sentEnd.X - AsPosted(start).X);
                // Updating WPF capture can issue another move. Check that the posted point reached the strip while pressed.
                var received = observedMoves.Any(move => move.State == MouseButtonState.Pressed && (move.Point - sentEnd).Length < 1);
                Console.WriteLine($"Tab drag {name}: sent={sentEnd}, dx={distance:F2} DIP, observed=[{string.Join("; ", observedMoves.Select(move => $"{move.Point}/{move.State}"))}], capture={strip.IsMouseCaptured}, active={strip.IsDraggingTab}");
                CheckWorkspaceInput(received && distance >= SystemParameters.MinimumHorizontalDragDistance,
                    $"Private HWND did not deliver the beyond-threshold pressed move from {name}");
                CheckWorkspaceInput(strip.IsDraggingTab == canDrag && strip.IsMouseCaptured == canDrag,
                    $"Unexpected native drag capture from {name}");
            }, destination, beforeDrop);
            CheckWorkspaceInput(!strip.IsDraggingTab && Field(strip, "_dragPath") is null, $"Mouse release did not clear the drag from {name}");
        }

        await CheckDragAsync("title", titleCenter, titleButton, true);
        await CheckDragAsync("three DIP left of title text", nearTitle, tab, true);
        await CheckDragAsync("preview eye", input.Center(eye), eye, false);
        await CheckDragAsync("close glyph", input.Center(close), close, false);
        CheckWorkspaceInput(tabs.Tabs(TabSide.Left).SequenceEqual([main, chapter]) && tabs.Active(TabSide.Left) == main,
            "A drag control changed the base group or selected its background source");

        var targetPoint = input.Center(otherStrip);
        var cue = (FrameworkElement)window.FindName("DockDropCue");
        string? dropped = null;
        strip.DockDropped += (key, _) => dropped = key;
        await CheckDragAsync("Border-only padding", padding, tab, true, targetPoint, () =>
        {
            Console.WriteLine($"Tab drag destination: sent={AsPosted(targetPoint)}, cue={cue.IsVisible}, source owner={tabs.Owner(chapter)}");
            CheckWorkspaceInput(strip.IsDraggingTab && cue.IsVisible && tabs.Owner(chapter) == TabSide.Left,
                "Crossing into the existing preview grid did not show its cue before dropping");
        });
        Console.WriteLine($"Tab drag release: reported={Path.GetFileName(dropped)}, owner={tabs.Owner(chapter)}, active={Path.GetFileName(tabs.Active(TabSide.Right))}, cue={cue.IsVisible}");
        CheckWorkspaceInput(dropped == chapter && tabs.Owner(chapter) == TabSide.Right && tabs.Active(TabSide.Right) == chapter && !cue.IsVisible,
            "Native drop from the tab Border did not move the source into the existing preview grid");
        Console.WriteLine("PASS: native workspace tab padding: light click, title and blank start, eye/close negatives, capture and cross-grid drop");
    }
}
