using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Documents;
using System.Windows.Media;

namespace TeXeed.App.Controls;

// Keep the native TextBox, its IME, undo stack and Unicode selection. Replace only
// the pixels inside emoji character bounds on the scrolling text surface.
internal sealed class TextBoxEmoji : Adorner
{
    private static readonly DependencyProperty LayerProperty =
        DependencyProperty.RegisterAttached("Layer", typeof(TextBoxEmoji), typeof(TextBoxEmoji));
    private readonly List<(Rect Bounds, ImageSource Image, int Offset, int Length)> _sprites = [];
    internal int VisibleCount => _sprites.Count;
    private bool _pending;
    private bool _layoutDirty = true;
    private string? _lastText;
    private readonly TextBox _box;
    private readonly AdornerLayer _layer;
    private readonly FrameworkElement _surface;

    internal static void Register() =>
        EventManager.RegisterClassHandler(typeof(TextBox), TextBoxBase.TextChangedEvent, new TextChangedEventHandler(Changed), true);

    private static void Changed(object sender, TextChangedEventArgs e)
    {
        if (sender is not TextBox box || e.OriginalSource != box) return;
        if (box.GetValue(LayerProperty) is TextBoxEmoji active)
        {
            if (EditorEmoji.HasMarker(box.Text)) active.Schedule();
            else active.Detach();
            return;
        }
        if (!EditorEmoji.HasMarker(box.Text)) return;
        if (box.IsLoaded) Attach(box, e);
        else
        {
            box.Loaded -= Attach;
            box.Loaded += Attach;
        }
    }

    private static void Attach(object sender, RoutedEventArgs e)
    {
        var box = (TextBox)sender;
        box.Loaded -= Attach;
        if (box.GetValue(LayerProperty) != null || !EditorEmoji.HasMarker(box.Text)) return;
        box.ApplyTemplate();
        if (box.Template?.FindName("PART_ContentHost", box) is not ScrollViewer { Content: FrameworkElement view } ||
            AdornerLayer.GetAdornerLayer(view) is not { } layer || view.OpacityMask != null) return;
        var adorner = new TextBoxEmoji(box, view, layer);
        box.SetValue(LayerProperty, adorner);
        layer.Add(adorner);
        adorner.Schedule();
    }

    private TextBoxEmoji(TextBox box, FrameworkElement surface, AdornerLayer layer) : base(surface)
    {
        _box = box;
        _layer = layer;
        _surface = surface;
        IsHitTestVisible = false;
        box.Unloaded += UnloadedBox;
        surface.SizeChanged += Resized;
        box.SelectionChanged += SelectionChanged;
        box.AddHandler(ScrollViewer.ScrollChangedEvent, new ScrollChangedEventHandler(Scrolled));
    }

    private void Scrolled(object sender, ScrollChangedEventArgs e)
    {
        if (e.HorizontalChange != 0 || e.VerticalChange != 0) Relayout();
    }

    private void Relayout()
    {
        _layoutDirty = true;
        Schedule();
    }
    private void Resized(object sender, SizeChangedEventArgs e) => Relayout();
    private bool _hadSelection;
    private void SelectionChanged(object sender, RoutedEventArgs e)
    {
        var selected = _box.IsSelectionActive && _box.SelectionLength > 0;
        if (selected || _hadSelection) InvalidateVisual();
        _hadSelection = selected;
    }

    private void Schedule()
    {
        if (_pending) return;
        _pending = true;
        Dispatcher.InvokeAsync(UpdateSprites, System.Windows.Threading.DispatcherPriority.Loaded);
    }

    private void UnloadedBox(object sender, RoutedEventArgs e)
    {
        Detach();
        _box.Loaded += Attach;
    }

    private void Detach()
    {
        _box.Unloaded -= UnloadedBox;
        _surface.SizeChanged -= Resized;
        _box.SelectionChanged -= SelectionChanged;
        _box.RemoveHandler(ScrollViewer.ScrollChangedEvent, new ScrollChangedEventHandler(Scrolled));
        _box.ClearValue(LayerProperty);
        _surface.ClearValue(OpacityMaskProperty);
        _layer.Remove(this);
    }

    // TextBox formats a line again for each character bounds query. When typing
    // after the last emoji, only that cluster can have moved to a new wrap row.
    private bool CanReusePositions(string previous, string text)
    {
        if (_sprites.Count == 0 || _box.TextAlignment != TextAlignment.Left ||
            _box.FlowDirection != FlowDirection.LeftToRight) return false;
        var last = _sprites[^1];
        int end = last.Offset + last.Length;
        if (end > text.Length || !text.AsSpan(0, end).SequenceEqual(previous.AsSpan(0, end))) return false;
        foreach (char c in text.AsSpan(end))
            if (c is not (>= ' ' and <= '~' or >= '一' and <= '鿿')) return false;
        if (_box.TextWrapping == TextWrapping.NoWrap) return true;
        // A break opportunity already present after the cluster isolates its
        // line from subsequent plain typing. Resize and scroll still remeasure.
        if (previous.Length > end && text.StartsWith(previous, StringComparison.Ordinal) &&
            previous[^1] is ' ' or >= '一' and <= '鿿') return true;
        var edge = _box.GetRectFromCharacterIndex(end - 1, true);
        if (edge.IsEmpty) return false;
        var current = _box.TranslatePoint(edge.BottomRight, _surface);
        return (current - last.Bounds.BottomRight).Length < .01;
    }

    private void UpdateSprites()
    {
        _pending = false;
        if (_box.GetValue(LayerProperty) != this || !_box.IsLoaded || !_box.IsAncestorOf(_surface) ||
            _surface.ActualWidth <= 0 || _surface.ActualHeight <= 0) return;
        var text = _box.Text;
        if (!_layoutDirty && text == _lastText) return;
        var previous = _lastText;
        _lastText = text;
        if (!_layoutDirty && previous != null && CanReusePositions(previous, text)) return;
        _layoutDirty = false;
        _sprites.Clear();
        var transform = _box.TransformToDescendant(_surface);
        var bounds = new Rect(_surface.RenderSize);
        var mask = new GeometryGroup { FillRule = FillRule.EvenOdd };
        mask.Children.Add(new RectangleGeometry(bounds));
        int first = _box.GetFirstVisibleLineIndex();
        int last = _box.GetLastVisibleLineIndex();
        int from = first < 0 ? 0 : Math.Max(0, _box.GetCharacterIndexFromLineIndex(first));
        int to = last < 0 ? text.Length : Math.Min(text.Length, _box.GetCharacterIndexFromLineIndex(last) + _box.GetLineLength(last));
        for (int i = from; i < to;)
        {
            int next = EditorEmoji.Next(text.AsSpan(i, to - i), out int length, out var image);
            if (next < 0) break;
            i += next;
            var start = _box.GetRectFromCharacterIndex(i);
            i += length;
            var end = _box.GetRectFromCharacterIndex(i - 1, true);
            if (start.IsEmpty || end.IsEmpty || start.Top != end.Top) continue;
            var rect = transform.TransformBounds(new Rect(start.TopLeft, end.BottomRight));
            if (!rect.IntersectsWith(bounds) || rect.Width < 1) continue;
            mask.Children.Add(new RectangleGeometry(rect));
            _sprites.Add((rect, image!, i - length, length));
        }
        if (_sprites.Count == 0)
        {
            _surface.ClearValue(OpacityMaskProperty);
            InvalidateVisual();
            return;
        }
        mask.Freeze();
        // An opacity mask keeps the native mouse hit area, unlike clipping holes.
        var brush = new DrawingBrush(new GeometryDrawing(Brushes.Black, null, mask))
        {
            ViewboxUnits = BrushMappingMode.Absolute, Viewbox = bounds
        };
        brush.Freeze();
        _surface.OpacityMask = brush;
        InvalidateVisual();
    }

    protected override void OnRender(DrawingContext context)
    {
        foreach (var (rect, image, offset, length) in _sprites)
        {
            if (_box.IsSelectionActive && _box.SelectionStart < offset + length && _box.SelectionStart + _box.SelectionLength > offset)
            {
                context.PushOpacity(_box.SelectionOpacity);
                context.DrawRectangle(_box.SelectionBrush, null, rect);
                context.Pop();
            }
            var size = Math.Min(_box.FontSize, Math.Min(rect.Width, rect.Height));
            context.DrawImage(image, new Rect(rect.X + (rect.Width - size) / 2, rect.Y + (rect.Height - size) / 2, size, size));
        }
    }
}
