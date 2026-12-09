using System.Collections;
using System.IO;
using System.Reflection;
using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using TeXeed.App;
using TeXeed.App.Controls;
using TeXeed.Core;

internal static partial class Program
{
    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern nint WindowFromPoint(NativePoint point);
    // Exercises the same physical pointer path used to tear a preview out of its tab strip.
    private static async Task CheckPreviewDockDragAsync(MainWindow window, string root, string output, bool physical, bool gridOnly, bool native)
    {
        static void Check(bool condition, string message) { if (!condition) throw new Exception(message); }
        var folder = Path.Combine(output, "preview-dock-drag-project"); Directory.CreateDirectory(folder);
        var a = Path.Combine(folder, "main.tex"); var b = Path.Combine(folder, "paper.tex");
        File.WriteAllText(a, "\\documentclass{article}\n\\begin{document}\nFirst preview.\n\\end{document}\n");
        File.WriteAllText(b, "\\documentclass{article}\n\\begin{document}\nSecond preview.\\newpage Second page.\n\\end{document}\n");
        Environment.SetEnvironmentVariable("TECTONIC_CACHE_DIR", Path.Combine(root, ".tools", "tectonic", "cache"));
        var settings = new AppSettings { Engine = TexEngine.Tectonic, EnginePath = Path.Combine(root, ".tools", "tectonic", "tectonic.exe"), LivePreview = false, FollowMode = PreviewFollowMode.None };
        typeof(MainWindow).GetField("_settings", BindingFlags.NonPublic | BindingFlags.Instance)!.SetValue(window, settings);
        await CallAsync(window, "OpenAsync", a); await CallAsync(window, "BuildAsync");
        await CallAsync(window, "OpenProjectEntryAsync", b, false, false, true); await CallAsync(window, "BuildAsync");
        var tabs = (TabWorkspace)Field(window, "_workspaceTabs")!;
        var secondKey = TabWorkspace.PreviewKeyFor(b);
        Check(tabs.Owner(TabWorkspace.PreviewKey) == TabSide.Right && tabs.Owner(secondKey) == TabSide.Right,
            "The two previews did not start in the same existing group");
        var overlay = (FrameworkElement)window.FindName("DockDropOverlay");
        var cue = (FrameworkElement)window.FindName("DockDropCue");
        var originalPointer = new NativePoint(); GetCursorPos(out originalPointer); var pressed = false;
        async Task Settle() { await Task.Delay(100); await window.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle); window.UpdateLayout(); }
        IList Docks(MainWindow w) => (IList)Field(w, "_previewDocks")!;
        PdfPreview View(MainWindow w, string path) => (PdfPreview)Field(Invoke(w, "EntryState", path)!, "View")!;
        bool Rendered(PdfPreview view)
        {
            if ((bool)Field(view, "_rendering")! || ((DispatcherTimer)Field(view, "_renderTimer")!).IsEnabled) return false;
            var scroll = (ScrollViewer)Field(view, "_scroll")!; var viewport = new Rect(new Point(), scroll.RenderSize);
            var pages = Descendants<Image>(view).Where(image => image.ActualWidth > 0 && image.ActualHeight > 0 &&
                image.TransformToAncestor(scroll).TransformBounds(new Rect(new Point(), image.RenderSize)).IntersectsWith(viewport)).ToArray();
            return pages.Length > 0 && pages.All(image => image.Source is BitmapSource);
        }
        EditorTabStrip StripFor(string key)
        {
            var side = tabs.Owner(key) ?? throw new Exception("Preview tab has no owner");
            return (EditorTabStrip)Invoke(window, "GroupStrip", side)!;
        }
        Point TabPoint(string key)
        {
            var strip = StripFor(key); var items = (StackPanel)strip.FindName("Items");
            var tab = items.Children.OfType<Border>().Single(x => string.Equals(x.Tag as string, key, StringComparison.OrdinalIgnoreCase));
            var title = (Button)((Grid)tab.Child).Children[0];
            for (var x = title.ActualWidth / 2; x < title.ActualWidth; x += 4)
            {
                var point = title.PointToScreen(new Point(x, title.ActualHeight / 2));
                if (window.InputHitTest(window.PointFromScreen(point)) is DependencyObject hit && (title == hit || title.IsAncestorOf(hit)))
                    return point;
            }
            throw new Exception($"Preview title {key} is not exposed in the tab strip");
        }
        async Task Drag(string key, Point end, bool expectCue = true)
        {
            if (native)
            {
                var source = (System.Windows.Interop.HwndSource)PresentationSource.FromVisual(window)!;
                Invoke(StripFor(key), "Reveal", key);
                await Settle();
                var startPoint = TabPoint(key);
                var state = new byte[256];
                Check(GetKeyboardState(state), "Could not read test keyboard state");
                async Task Send(uint message, bool down, Point where)
                {
                    var keys = (byte[])state.Clone();
                    keys[1] = down ? (byte)128 : (byte)0;
                    SetKeyboardState(keys);
                    var local = source.RootVisual.PointFromScreen(where);
                    Check(PostMessage(source.Handle, message, down ? 1 : 0, CaptionPoint(source.CompositionTarget.TransformToDevice.Transform(local))),
                        "Could not send preview drag mouse input");
                    await window.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
                }
                try
                {
                    SetCapture(source.Handle);
                    await Send(0x200, false, startPoint);
                    await Send(0x201, true, startPoint);
                    await Send(0x200, true, startPoint + new Vector(12, 0));
                    await Send(0x200, true, end);
                    Check(cue.IsVisible && StripFor(key).IsDraggingTab, $"The native drag for {key} did not show a drop cue");
                    await Send(0x202, false, end);
                }
                finally { ReleaseCapture(); SetKeyboardState(state); }
                await Settle();
                return;
            }
            if (!physical)
            {
                Check((bool)Invoke(window, "UpdateDockDrag", key, end)!, "No destination cue appeared during simulated drag");
                if (expectCue) Check(cue.IsVisible, "The destination cue was not visible");
                Invoke(window, "DropWorkspaceTab", key, end); await Settle(); return;
            }
            if (gridOnly)
            {
                Invoke(StripFor(key), "Reveal", key);
                await Settle();
            }
            var start = TabPoint(key);
            Check(SetCursorPos((int)start.X, (int)start.Y), "Cannot position pointer on preview title");
            await Task.Delay(70); GetCursorPos(out var actual);
            Check(Math.Abs(actual.X - start.X) < 4 && Math.Abs(actual.Y - start.Y) < 4, "Pointer moved before preview drag");
            var hwnd = new System.Windows.Interop.WindowInteropHelper(window).Handle;
            Check(WindowFromPoint(actual) == hwnd, $"Cannot drag: tab is covered. Mouse window={WindowFromPoint(actual)}, intended window={hwnd}, foreground={GetForegroundWindow()}");
            mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero); pressed = true; await Task.Delay(80);
            Check(Equals(Field(StripFor(key), "_dragPath"), key), $"Pointer press on {key} did not reach its tab at {start}. Mouse over {Mouse.DirectlyOver}, capture {Mouse.Captured}");
            for (var i = 1; i <= 8; i++)
            {
                var f = i / 8.0;
                Check(SetCursorPos((int)(start.X + (end.X - start.X) * f), (int)(start.Y + (end.Y - start.Y) * f)), "Cannot move pointer while dragging preview");
                await Task.Delay(30);
            }
            if (expectCue)
            {
                GetCursorPos(out var current);
                Check(cue.IsVisible, $"No destination cue for {key} from {start} to {end}, pointer {current.X},{current.Y}, strip dragging={StripFor(key).IsDraggingTab}, active={window.IsActive}");
                Capture(window, Path.Combine(output, "preview-dock-drag-cue.png"));
            }
            mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero); pressed = false; await Settle();
        }
        Point EdgePoint(Dock edge) => overlay.PointToScreen(edge switch
        {
            Dock.Left => new Point(8, overlay.ActualHeight / 2), Dock.Right => new Point(overlay.ActualWidth - 8, overlay.ActualHeight / 2),
            Dock.Top => new Point(overlay.ActualWidth / 2, 8), _ => new Point(overlay.ActualWidth / 2, overlay.ActualHeight - 8)
        });
        async Task ClickView(PdfPreview view, string entry)
        {
            if (physical)
            {
                var point = view.PointToScreen(new Point(view.ActualWidth / 2, view.ActualHeight / 2));
                Check(SetCursorPos((int)point.X, (int)point.Y), "Cannot position pointer on PDF preview");
                mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero); mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
            }
            else view.RaiseEvent(new MouseButtonEventArgs(Mouse.PrimaryDevice, Environment.TickCount, MouseButton.Left) { RoutedEvent = Mouse.PreviewMouseDownEvent });
            await WaitUntilAsync(() => string.Equals(Field(window, "_activePreviewEntry") as string, entry, StringComparison.OrdinalIgnoreCase)
                && !(bool)Field(window, "_switchingEntryPreview")!, "Clicking a visible preview did not activate its own PDF");
        }
        try
        {
            if (physical)
            {
                window.Width = Math.Min(window.Width, SystemParameters.WorkArea.Width - 70);
                window.Height = Math.Min(window.Height, SystemParameters.WorkArea.Height - 70);
                window.Activate();
            }
            await Settle();
            if (gridOnly)
            {
                var c = Path.Combine(folder, "notes.tex"); var d = Path.Combine(folder, "appendix.tex");
                foreach (var path in new[] { c, d })
                {
                    File.WriteAllText(path, File.ReadAllText(a).Replace("First preview.", Path.GetFileNameWithoutExtension(path) + " preview."));
                    await CallAsync(window, "OpenProjectEntryAsync", path, false, false, true);
                    await CallAsync(window, "BuildAsync");
                }
                var entries = new[] { a, b, c, d };
                var keys = new[] { TabWorkspace.PreviewKey, secondKey, TabWorkspace.PreviewKeyFor(c), TabWorkspace.PreviewKeyFor(d) };
                Point Corner(int index) => overlay.PointToScreen(new Point(index % 2 == 0 ? 8 : overlay.ActualWidth - 8,
                    index < 2 ? 8 : overlay.ActualHeight - 8));
                await Drag(keys[0], EdgePoint(Dock.Top));
                for (var i = 0; i < entries.Length; i++)
                {
                    await Drag(keys[i], Corner(i));
                    var side = tabs.Owner(keys[i]);
                    var pane = side is TabSide.Left or TabSide.Right ? (Grid)Invoke(window, "GroupPane", side)! :
                        (Grid)Field(Docks(window).Cast<object>().Single(dock => Equals(Field(dock, "Side"), side)), "Pane")!;
                    var bounds = pane.TransformToVisual(overlay).TransformBounds(new Rect(pane.RenderSize));
                    Check(Math.Abs(bounds.Left + 3 - Canvas.GetLeft(cue)) < 2 && Math.Abs(bounds.Top + 3 - Canvas.GetTop(cue)) < 2 &&
                        Math.Abs(bounds.Width - 6 - cue.Width) < 2 && Math.Abs(bounds.Height - 6 - cue.Height) < 2,
                        $"Drop cue and resulting cell {i} did not coincide");
                }
                async Task CheckFour(MainWindow w)
                {
                    await WaitUntilAsync(() => entries.All(path => View(w, path).IsVisible && Rendered(View(w, path))),
                        "The four grid cells did not render all four PDFs");
                    var boxes = entries.Select(path => View(w, path).TransformToVisual(w).TransformBounds(new Rect(View(w, path).RenderSize))).ToArray();
                    Check(Math.Abs(boxes[0].Left - boxes[2].Left) < 2 && Math.Abs(boxes[0].Top - boxes[1].Top) < 2 &&
                        Math.Abs(boxes[1].Right - boxes[3].Right) < 2 && Math.Abs(boxes[2].Top - boxes[3].Top) < 2 &&
                        boxes[0].Right <= boxes[1].Left && boxes[0].Bottom <= boxes[2].Top &&
                        boxes.All(r => r.Width >= 100 && r.Height >= 100 && r.Right <= w.ActualWidth + 1),
                        "Four different PDF viewports did not occupy the specified quadrants");
                    var model = (TabWorkspace)Field(w, "_workspaceTabs")!;
                    Check(keys.Select(model.Owner).Distinct().Count() == 4, "Two cells shared a tab group");
                }
                await CheckFour(window);
                Capture(window, Path.Combine(output, "four-preview-cells.png"));
                var originalWidth = window.Width;
                window.Width = 700;
                await Settle();
                await CheckFour(window);
                window.Width = originalWidth;
                await Settle();
                // Put the bottom-left PDF in the occupied upper-right cell and then take it back out.
                var upperRight = View(window, b);
                await Drag(keys[2], upperRight.PointToScreen(new Point(upperRight.ActualWidth / 2, upperRight.ActualHeight / 2)));
                Check(tabs.Owner(keys[1]) == tabs.Owner(keys[2]) && !View(window, b).IsVisible && View(window, c).IsVisible,
                    "Dropping another PDF in a cell did not switch its active tab");
                await Drag(keys[2], Corner(2));
                await CheckFour(window);
                var grid = (Grid)window.FindName("Workspace");
                var divider = grid.Children.OfType<GridSplitter>().First(s => s.ResizeDirection == GridResizeDirection.Rows);
                divider.Focus();
                divider.RaiseEvent(new KeyEventArgs(Keyboard.PrimaryDevice, PresentationSource.FromVisual(window), Environment.TickCount, Key.Down)
                    { RoutedEvent = Keyboard.KeyDownEvent });
                await Settle();
                var share = (double)Invoke(window, "PreviewTopShare")!;
                Check(share > .505, "Grid row divider did not resize both columns");
                View(window, b).SetZoom(1.28); View(window, b).ShowLocation(new PdfLocation(2, 0, 0), highlight: false);
                await Settle();
                await CloseAndObserveAsync(window, "four-cell layout");
                var restored = new MainWindow(a) { Left = physical ? 80 : -3000, Top = physical ? 80 : -3000,
                    Width = 1100, Height = 800, ShowActivated = physical, WindowStartupLocation = WindowStartupLocation.Manual };
                restored.Show();
                try
                {
                    await WaitUntilAsync(() => Field(restored, "_project") is TexProject && !(bool)Field(restored, "_transitioning")!, "Grid project did not reopen");
                    await CheckFour(restored);
                    Check(Math.Abs((double)Invoke(restored, "PreviewTopShare")! - share) < .002 &&
                        Math.Abs(View(restored, b).Zoom - 1.28) < .01 && View(restored, b).VisiblePage == 2,
                        "Reopening lost the grid divider, page or zoom");
                    Invoke(restored, "CloseTabs", keys[0], TabCloseScope.This);
                    await WaitUntilAsync(() => Docks(restored).Count == 1 && View(restored, c).ActualHeight > View(restored, b).ActualHeight * 1.5,
                        "Emptying one corner did not release that column's split");
                    Invoke(restored, "CloseTabs", keys[1], TabCloseScope.This);
                    await WaitUntilAsync(() => Docks(restored).Count == 0 && ((Grid)restored.FindName("Workspace")).RowDefinitions.Count == 0,
                        "Removing the final corner did not restore the original columns");
                    await CloseAndObserveAsync(restored, "reopened four-cell layout");
                }
                finally { if (restored.IsVisible) restored.Close(); }
                Console.WriteLine($"PASS: {(native ? "native mouse input" : physical ? "physical" : "simulated")} four-corner docking, four rendered PDFs, merge, resize, reopen and collapse");
                return;
            }
            foreach (var edge in new[] { Dock.Left, Dock.Right, Dock.Top, Dock.Bottom })
            {
                if (edge == Dock.Right)
                {
                    Invoke(window, "SelectWorkspaceTab", TabSide.Right, TabWorkspace.PreviewKey);
                    await WaitUntilAsync(() => string.Equals(Field(window, "_activePreviewEntry") as string, a, StringComparison.OrdinalIgnoreCase)
                        && !(bool)Field(window, "_switchingEntryPreview")!, "Could not activate the first preview before dragging an inactive tab");
                }
                await Drag(secondKey, EdgePoint(edge));
                Check(Docks(window).Count == 1 && (Dock)Field(Docks(window)[0]!, "Edge")! == edge,
                    $"Dragging to {edge} did not create the requested preview area");
                await WaitUntilAsync(() => string.Equals(Field(window, "_activePreviewEntry") as string, b, StringComparison.OrdinalIgnoreCase)
                    && !(bool)Field(window, "_switchingEntryPreview")!, "Dragging the preview did not activate the requested entry");
                Check(tabs.FocusedSide == tabs.Owner(secondKey), "The new preview area did not receive focus");
                await WaitUntilAsync(() => View(window, a).IsVisible && View(window, b).IsVisible && View(window, a).PageCount == 1 && View(window, b).PageCount == 2,
                    $"Two different PDFs were not simultaneously visible after dragging to {edge}");
                var aView = View(window, a); var bView = View(window, b);
                Check(!ReferenceEquals(aView, bView), "Both preview areas used the same PDF control");
                aView.SetZoom(1.1); bView.SetZoom(1.35); bView.ShowLocation(new PdfLocation(2, 0, 0), highlight: false); await Settle();
                Check(Math.Abs(aView.Zoom - 1.1) < .01 && Math.Abs(bView.Zoom - 1.35) < .01 && bView.VisiblePage == 2,
                    "Independent preview zoom or position was lost");
                await WaitUntilAsync(() => Rendered(aView) && Rendered(bView), $"Both PDFs did not render after dragging to {edge}");
                Capture(window, Path.Combine(output, $"preview-dock-{edge.ToString().ToLowerInvariant()}.png"));
                if (edge == Dock.Bottom)
                {
                    await ClickView(aView, a); await ClickView(bView, b);
                    Invoke(window, "SetManualZoom", 1.42); await Settle();
                    Check(Math.Abs(aView.Zoom - 1.1) < .01 && Math.Abs(bView.Zoom - 1.42) < .01,
                        "The global zoom setting did not act on the focused preview");
                    Invoke(window, "SetManualZoom", 1.35); await Settle();
                    if (physical)
                    {
                        var dock = Docks(window)[0]!; var pane = (FrameworkElement)Field(dock, "Pane")!;
                        var split = (Grid)Field(dock, "Split")!; var divider = split.Children.OfType<GridSplitter>().Single();
                        var before = pane.ActualHeight; var start = divider.PointToScreen(new Point(divider.ActualWidth / 2, divider.ActualHeight / 2));
                        var end = divider.PointToScreen(new Point(divider.ActualWidth / 2, divider.ActualHeight / 2 - 70));
                        Check(SetCursorPos((int)start.X, (int)start.Y), "Cannot position pointer on divider");
                        mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero); pressed = true; await Task.Delay(80);
                        for (var step = 1; step <= 8; step++) { var f = step / 8.0; SetCursorPos((int)(start.X + (end.X - start.X) * f), (int)(start.Y + (end.Y - start.Y) * f)); await Task.Delay(35); }
                        mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero); pressed = false; await Settle();
                        Check(pane.ActualHeight > before + 20 && aView.IsVisible && bView.IsVisible,
                            "Dragging the divider did not resize the split while keeping both previews visible");
                        Capture(window, Path.Combine(output, "preview-dock-divider-resized.png"));
                    }
                    break;
                }
                var originalPane = (FrameworkElement)window.FindName("PreviewPane");
                await Drag(secondKey, originalPane.PointToScreen(new Point(originalPane.ActualWidth / 2, originalPane.ActualHeight / 2)));
                Check(Docks(window).Count == 0 && tabs.Owner(secondKey) == TabSide.Right,
                    $"Moving the {edge} preview back did not remove its empty area");
            }
            await CloseAndObserveAsync(window, "preview split project close");
            var reopened = new MainWindow(a) { Width = 1100, Height = 800, Left = physical ? 80 : -3000, Top = physical ? 80 : -3000, ShowActivated = physical, WindowStartupLocation = WindowStartupLocation.Manual };
            reopened.Show();
            try
            {
                await WaitUntilAsync(() => Field(reopened, "_project") is TexProject && !(bool)Field(reopened, "_transitioning")! && Docks(reopened).Count == 1,
                    "Restart did not restore the preview area");
                await WaitUntilAsync(() => View(reopened, a).IsVisible && View(reopened, b).IsVisible && View(reopened, a).PageCount == 1 && View(reopened, b).PageCount == 2,
                    "Restart did not restore both visible PDF previews");
                var restoredA = View(reopened, a); var restoredB = View(reopened, b);
                Check((Dock)Field(Docks(reopened)[0]!, "Edge")! == Dock.Bottom && Math.Abs(restoredA.Zoom - 1.1) < .01 && Math.Abs(restoredB.Zoom - 1.35) < .01 && restoredB.VisiblePage == 2,
                    "Restart lost the split orientation or independent preview positions");
                await WaitUntilAsync(() => Equals(Field(reopened, "_activePreviewEntry"), b) && !(bool)Field(reopened, "_switchingEntryPreview")! &&
                    !(bool)Field(reopened, "_building")!, "Restart did not finish restoring the focused PDF");
                Invoke(reopened, "CloseTabs", secondKey, TabCloseScope.This);
                await WaitUntilAsync(() => Docks(reopened).Count == 0, "Closing the final preview did not remove its empty area");
                await CloseAndObserveAsync(reopened, "reopened preview split project");
            }
            finally { if (reopened.IsVisible) reopened.Close(); }

            var store = typeof(MainWindow).Assembly.GetType("TeXeed.App.Services.ProjectReadingStore")!;
            var historyPath = (string)store.GetMethod("PathFor", BindingFlags.Static | BindingFlags.NonPublic)!.Invoke(null, [a])!;
            var history = JsonNode.Parse(File.ReadAllText(historyPath))!.AsObject();
            history["PreviewDocks"] = new JsonArray(
                null,
                new JsonObject { ["Edge"] = "Left", ["Tabs"] = new JsonArray(null, TabWorkspace.PreviewKey, secondKey, secondKey), ["Active"] = secondKey, ["Focused"] = true },
                new JsonObject { ["Edge"] = "Top", ["Tabs"] = new JsonArray(secondKey), ["Active"] = secondKey, ["Focused"] = true });
            history["ActivePreviewEntry"] = b; File.WriteAllText(historyPath, history.ToJsonString());
            var repaired = new MainWindow(a) { Width = 1100, Height = 800, Left = physical ? 80 : -3000, Top = physical ? 80 : -3000, ShowActivated = physical, WindowStartupLocation = WindowStartupLocation.Manual };
            repaired.Show();
            try
            {
                await WaitUntilAsync(() => Field(repaired, "_project") is TexProject && !(bool)Field(repaired, "_transitioning")! && Docks(repaired).Count == 1,
                    "Malformed saved groups were not reduced to one valid preview area");
                var repairedTabs = (TabWorkspace)Field(repaired, "_workspaceTabs")!;
                var all = new[] { TabSide.Left, TabSide.Right }.Concat(repairedTabs.ExtraGroups).SelectMany(repairedTabs.Tabs).ToArray();
                Check(all.Count(key => key == TabWorkspace.PreviewKey) == 1 && all.Count(key => key == secondKey) == 1 &&
                    repairedTabs.Owner(TabWorkspace.PreviewKey) == TabSide.Right && repairedTabs.FocusedSide == repairedTabs.Owner(secondKey),
                    "Malformed saved groups duplicated a preview or lost focus");
                await CloseAndObserveAsync(repaired, "repaired preview split project");
            }
            finally { if (repaired.IsVisible) repaired.Close(); }
            Console.WriteLine($"PASS: {(physical ? "physical" : "simulated")} four-edge preview drag and merge, simultaneous PDFs, independent zoom/page and restart restoration");
        }
        finally
        {
            if (pressed) mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
            if (physical) SetCursorPos(originalPointer.X, originalPointer.Y);
        }
    }
}
