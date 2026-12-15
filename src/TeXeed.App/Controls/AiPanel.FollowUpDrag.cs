using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;

namespace TeXeed.App.Controls;

public partial class AiPanel
{
    private sealed class QueueInsertionLine(UIElement surface, Brush brush) : Adorner(surface)
    {
        private readonly Pen _pen = new(brush, 2);
        public double Y { get; set; }
        protected override void OnRender(DrawingContext drawing) =>
            drawing.DrawLine(_pen, new Point(0, Y), new Point(AdornedElement.RenderSize.Width, Y));
    }

    private TextBlock? _draggedFollowUp;
    private Window? _dragFollowUpWindow;
    private Point _followUpPress;
    private QueueInsertionLine? _followUpLine;

    // A queue refresh replaces the entire row, so never reorder while another row contains an unsaved editor.
    private bool CanReorderFollowUps() => !_disposed && !_followUpsClosing &&
        !FollowUpItems.Children.OfType<DockPanel>().Any(row => row.Tag is TextBox);

    private async void FollowUpReorderKeyDown(object sender, KeyEventArgs e)
    {
        var key = e.Key == Key.System ? e.SystemKey : e.Key;
        if (Keyboard.Modifiers != ModifierKeys.Alt || key is not (Key.Up or Key.Down) ||
            sender is not TextBlock { Parent: DockPanel { Tag: string id } } || !CanReorderFollowUps()) return;
        e.Handled = true;
        try
        {
            if (await MutateFollowUpsAsync(_book, q => CanReorderFollowUps() && q.Move(id, key == Key.Up ? -1 : 1)))
                FollowUpItems.Children.OfType<DockPanel>().FirstOrDefault(row => Equals(row.Tag, id))?.Children.OfType<TextBlock>().FirstOrDefault()?.Focus();
        }
        catch (Exception ex) { ShowError(ex); }
    }

    private void FollowUpDragStarted(object sender, MouseButtonEventArgs e)
    {
        if (sender is not TextBlock label || !CanReorderFollowUps() || Window.GetWindow(label) is not { } window) return;
        CancelFollowUpDrag();
        if (!label.CaptureMouse()) return;
        _followUpPress = e.GetPosition(FollowUpItems);
        _draggedFollowUp = label;
        _dragFollowUpWindow = window;
        window.PreviewKeyDown += FollowUpDragKeyDown;
        label.MouseMove += FollowUpDragMoved;
        label.MouseLeftButtonUp += FollowUpDragEnded;
        label.LostMouseCapture += FollowUpCaptureLost;
        label.Unloaded += FollowUpCaptureLost;
        e.Handled = true;
    }

    private void FollowUpDragKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Escape) { CancelFollowUpDrag(); e.Handled = true; }
    }

    private void FollowUpCaptureLost(object sender, RoutedEventArgs e) => CancelFollowUpDrag();
    private void CancelFollowUpDrag()
    {
        if (_draggedFollowUp is not { } label) return;
        _draggedFollowUp = null;
        if (_dragFollowUpWindow is { } window) window.PreviewKeyDown -= FollowUpDragKeyDown;
        _dragFollowUpWindow = null;
        label.MouseMove -= FollowUpDragMoved;
        label.MouseLeftButtonUp -= FollowUpDragEnded;
        label.LostMouseCapture -= FollowUpCaptureLost;
        label.Unloaded -= FollowUpCaptureLost;
        label.Cursor = DragCursors.Grab;
        label.Opacity = 1;
        if (label.IsMouseCaptured) label.ReleaseMouseCapture();
        if (_followUpLine is { } line) (VisualTreeHelper.GetParent(line) as AdornerLayer)?.Remove(line);
        _followUpLine = null;
    }

    private (string Id, bool After, double Y)? FollowUpDropAt(Point point, bool scroll)
    {
        if (point.X < 0 || point.X > FollowUpItems.ActualWidth || point.Y < 0 || point.Y > FollowUpItems.ActualHeight) return null;
        if (FollowUpItems.Parent is ScrollViewer viewer && viewer.ScrollableHeight > 0)
        {
            var y = FollowUpItems.TranslatePoint(point, viewer).Y;
            if (y < 0 || y > viewer.ViewportHeight) return null;
            if (scroll && y < 10) viewer.ScrollToVerticalOffset(viewer.VerticalOffset - 10);
            else if (scroll && y > viewer.ViewportHeight - 10) viewer.ScrollToVerticalOffset(viewer.VerticalOffset + 10);
        }
        foreach (DockPanel row in FollowUpItems.Children)
        {
            var top = row.TranslatePoint(new Point(), FollowUpItems).Y;
            if (point.Y > top + row.ActualHeight) continue;
            if (row.Tag is not string id) return null;
            var after = point.Y >= top + row.ActualHeight / 2;
            return (id, after, after ? top + row.ActualHeight - 1 : top);
        }
        return null;
    }

    private void FollowUpDragMoved(object sender, MouseEventArgs e)
    {
        if (_draggedFollowUp is not { } label) return;
        if (e.LeftButton != MouseButtonState.Pressed) { CancelFollowUpDrag(); return; }
        var point = e.GetPosition(FollowUpItems);
        if (_followUpLine is null)
        {
            if (Math.Abs(point.Y - _followUpPress.Y) < SystemParameters.MinimumVerticalDragDistance ||
                AdornerLayer.GetAdornerLayer(FollowUpItems) is not { } layer) return;
            _followUpLine = new(FollowUpItems, (Brush)FindResource("ChatFocus")) { IsHitTestVisible = false };
            layer.Add(_followUpLine);
            label.Cursor = DragCursors.Grabbing;
            label.Opacity = .55;
        }
        if (FollowUpDropAt(point, scroll: true) is { } drop && !Equals((label.Parent as DockPanel)?.Tag, drop.Id))
        {
            _followUpLine.Visibility = Visibility.Visible;
            _followUpLine.Y = drop.Y;
            _followUpLine.InvalidateVisual();
        }
        else _followUpLine.Visibility = Visibility.Hidden;
        e.Handled = true;
    }

    private async void FollowUpDragEnded(object sender, MouseButtonEventArgs e)
    {
        var source = _draggedFollowUp?.Parent as DockPanel;
        var drop = _followUpLine is null ? null : FollowUpDropAt(e.GetPosition(FollowUpItems), scroll: false);
        CancelFollowUpDrag();
        e.Handled = true;
        if (source?.Tag is not string id || drop is not { } target || id == target.Id) return;
        try
        {
            await MutateFollowUpsAsync(_book, q => source.Parent == FollowUpItems && CanReorderFollowUps() &&
                q.MoveRelative(id, target.Id, target.After));
        }
        catch (Exception ex) { ShowError(ex); }
    }
}
