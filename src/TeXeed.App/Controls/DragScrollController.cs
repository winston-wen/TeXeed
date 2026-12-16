using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using ICSharpCode.AvalonEdit.Rendering;

namespace TeXeed.App.Controls;

internal sealed class DragScrollController(ScrollViewer viewer, Action beforeScroll, LatexEditor? markdown = null)
{
    private ScrollViewer? _horizontal;
    private ScrollViewer? _vertical;
    private Point _pointer;
    private Axis _x, _y;
    private bool _captured, _dragging;
    private int _panClicks;

    // WPF counts the press that completed a pan in the next click sequence.
    // Its internal setter lets AvalonEdit keep handling word and line selection itself.
    private static readonly Action<MouseButtonEventArgs, int>? SetClickCount =
        typeof(MouseButtonEventArgs).GetProperty(nameof(MouseButtonEventArgs.ClickCount))?.GetSetMethod(true)
            ?.CreateDelegate<Action<MouseButtonEventArgs, int>>();

    internal static void Attach(ScrollViewer viewer, Action beforeScroll, LatexEditor? markdown = null)
    {
        var controller = new DragScrollController(viewer, beforeScroll, markdown);
        if (markdown == null) viewer.PreviewMouseDown += controller.MouseDown;
        else viewer.AddHandler(Mouse.PreviewMouseDownEvent, new MouseButtonEventHandler(controller.MouseDown), true);
    }

    private void MouseDown(object sender, MouseButtonEventArgs e)
    {
        if (e.ChangedButton is not (MouseButton.Left or MouseButton.Right)) return;
        if (e.ChangedButton != MouseButton.Left || e.ClickCount <= _panClicks) _panClicks = 0;
        if (!BothPressed(e))
        {
            if (_panClicks > 0 && e.OriginalSource is TextView && markdown?.IsMarkdownDocument == true)
                SetClickCount?.Invoke(e, e.ClickCount - _panClicks);
            return;
        }
        if (markdown != null && !markdown.IsMarkdownDocument) return;
        var position = e.GetPosition(viewer);
        var horizontal = FindHorizontalScroller(viewer, position);
        var vertical = viewer;
        if (markdown != null)
            for (var node = VisualTreeHelper.HitTest(viewer, position)?.VisualHit;
                 node != null && node != viewer; node = VisualTreeHelper.GetParent(node))
                if (node is ScrollViewer { ScrollableHeight: > 0, VerticalScrollBarVisibility: not ScrollBarVisibility.Disabled } nested)
                { vertical = nested; break; }
        if (horizontal is null && vertical.ScrollableHeight <= 0) return;

        if (!_captured)
        {
            if (!viewer.CaptureMouse()) return;
            _captured = true;
            viewer.PreviewMouseMove += MouseMove;
            viewer.PreviewMouseUp += MouseUp;
            viewer.LostMouseCapture += LostCapture;
            viewer.Unloaded += Unloaded;
            viewer.QueryCursor += QueryCursor;
        }

        markdown?.RestoreMarkdownPanPosition(e.ChangedButton);
        _pointer = position;
        _horizontal = horizontal;
        _vertical = vertical;
        _x = new Axis(horizontal?.HorizontalOffset ?? 0);
        _y = new Axis(vertical.VerticalOffset);
        _dragging = true;
        if (markdown != null && e.ChangedButton == MouseButton.Left) _panClicks = e.ClickCount;
        e.Handled = true;
        Mouse.UpdateCursor();
    }

    internal static ScrollViewer? FindHorizontalScroller(ScrollViewer viewer, Point position)
    {
        for (DependencyObject? node = VisualTreeHelper.HitTest(viewer, position)?.VisualHit;
             node is not null; node = VisualTreeHelper.GetParent(node))
        {
            if (node is ScrollViewer { ScrollableWidth: > 0, HorizontalScrollBarVisibility: not ScrollBarVisibility.Disabled } scroll)
                return scroll;
            if (ReferenceEquals(node, viewer)) break;
        }
        return viewer.ScrollableWidth > 0 ? viewer : null;
    }

    private void MouseMove(object sender, MouseEventArgs e)
    {
        if (!_dragging || !BothPressed(e)) return;
        var position = e.GetPosition(viewer);
        var delta = _pointer - position;
        _pointer = position;
        var horizontal = _horizontal;
        var vertical = _vertical ?? viewer;
        var y = _y.Move(vertical.VerticalOffset, vertical.ScrollableHeight, delta.Y);
        var x = horizontal is not null && (ReferenceEquals(horizontal, viewer) || viewer.IsAncestorOf(horizontal))
            ? _x.Move(horizontal.HorizontalOffset, horizontal.ScrollableWidth, delta.X) : null;
        if (x is not null || y is not null) beforeScroll();
        if (y is { } top)
        {
            if (markdown != null && ReferenceEquals(vertical, viewer))
                markdown.ScrollMarkdownViewport(viewer, top);
            else vertical.ScrollToVerticalOffset(top);
        }
        if (x is { } left) horizontal!.ScrollToHorizontalOffset(left);
        e.Handled = true;
    }

    private void MouseUp(object sender, MouseButtonEventArgs e)
    {
        if (e.ChangedButton is not (MouseButton.Left or MouseButton.Right)) return;
        // Keep the trailing release in this viewport so it cannot open a menu or click a link.
        e.Handled = true;
        _dragging = false;
        if (e.LeftButton == MouseButtonState.Released && e.RightButton == MouseButtonState.Released) Stop();
        else Mouse.UpdateCursor();
    }

    private void QueryCursor(object sender, QueryCursorEventArgs e)
    {
        if (!_dragging) return;
        e.Cursor = DragCursors.Grabbing;
        e.Handled = true;
    }

    private void LostCapture(object sender, MouseEventArgs e) { if (!viewer.IsMouseCaptured) Stop(); }
    private void Unloaded(object sender, RoutedEventArgs e) => Stop();

    private void Stop()
    {
        _captured = _dragging = false;
        _horizontal = _vertical = null;
        viewer.PreviewMouseMove -= MouseMove;
        viewer.PreviewMouseUp -= MouseUp;
        viewer.LostMouseCapture -= LostCapture;
        viewer.Unloaded -= Unloaded;
        viewer.QueryCursor -= QueryCursor;
        if (viewer.IsMouseCaptured) viewer.ReleaseMouseCapture();
        Mouse.UpdateCursor();
    }

    private static bool BothPressed(MouseEventArgs e) =>
        e.LeftButton == MouseButtonState.Pressed && e.RightButton == MouseButtonState.Pressed;

    private struct Axis(double offset)
    {
        private double _observed = offset, _requested = offset;

        internal double? Move(double observed, double limit, double delta)
        {
            // Several mouse moves may arrive before WPF lays out the queued scroll.
            if (observed != _observed) _requested = _observed = observed;
            var next = Math.Clamp(_requested + delta, 0, limit);
            if (next == _requested) return null;
            return _requested = next;
        }
    }
}
