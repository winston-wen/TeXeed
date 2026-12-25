using System.Collections.Specialized;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Media;
using System.Windows.Threading;
using TeXeed.App.AI;

namespace TeXeed.App.Controls;

/// <summary>Pixel scrolling anchored to a turn, independent of the heights of unmeasured siblings.</summary>
public sealed class ChatVirtualizingPanel : VirtualizingPanel, IScrollInfo
{
    private sealed class Row(object item, double height)
    {
        internal readonly object Item = item;
        internal double Height = height;
        internal UIElement? Child;
        internal long LastUsed;
    }

    private readonly List<int> _arranged = [];
    private Row[] _rows = [];
    private double[] _tops = [0];
    private bool _changed = true, _atEnd, _warming;
    private int _reveal = -1, _anchor = -1;
    private DispatcherOperation? _warm;
    private double _offset, _width = -1, _arrangedOffset;
    private long _use;
    internal double PendingMovement => _offset - _arrangedOffset;
    private const int MaxCachedRows = 12;
    private const double MaxCachedHeight = 28000;

    public ScrollViewer? ScrollOwner { get; set; }
    public bool CanHorizontallyScroll { get; set; }
    public bool CanVerticallyScroll { get; set; }
    public double ExtentWidth => ViewportWidth;
    public double ExtentHeight => _tops[^1];
    public double ViewportWidth => Math.Max(0, _width);
    public double ViewportHeight { get; private set; }
    public double HorizontalOffset => 0;
    public double VerticalOffset => _offset;
    private double Limit => Math.Max(0, ExtentHeight - ViewportHeight);

    // Only a fallback for rows never laid out at this width. A long opening
    // answer must not determine the estimate for every folded row below it.
    private double Estimate(int i, ItemCollection items)
    {
        if (items[i] is not AiTurn turn) return 0;
        if (turn.Collapsed)
            return AiChatTypography.LineHeight + (turn.FoldGroup == null && i + 1 < items.Count &&
                items[i + 1] is AiTurn { Collapsed: true, FoldGroup: null } ? 0 : 30);
        var columns = Math.Max(12, (_width - 100) / 16);
        var lines = 0;
        foreach (var line in turn.Answer.AsSpan().EnumerateLines())
            lines += line.IsEmpty ? 0 : Math.Max(1, (int)Math.Ceiling(line.Length / columns));
        return 160 + lines * 36 + 28 * Math.Floor(turn.Question.Length / columns);
    }

    private void IndexRows(ItemsControl owner, bool resized)
    {
        var items = owner.Items;
        var retained = new Dictionary<object, Row>(ReferenceEqualityComparer.Instance);
        foreach (var row in _rows) retained[row.Item] = row;
        var rows = new Row[items.Count];
        for (int i = 0; i < rows.Length; i++)
        {
            if (!retained.TryGetValue(items[i], out var row)) row = new(items[i], Estimate(i, items));
            else if (resized || items[i] is AiTurn { Collapsed: true }) row.Height = Estimate(i, items);
            row.Child = null;
            rows[i] = row;
        }
        _rows = rows;
        _arranged.Clear();
        _tops = new double[rows.Length + 1];
        foreach (UIElement child in InternalChildren)
        {
            int i = owner.ItemContainerGenerator.IndexFromContainer(child);
            if (i >= 0) { rows[i].Child = child; _arranged.Add(i); }
        }
        _changed = false;
        SumHeights();
    }

    private void SumHeights()
    {
        for (int i = 0; i < _rows.Length; i++) _tops[i + 1] = _tops[i] + _rows[i].Height;
    }

    private int RowAt(double y)
    {
        int lo = 0, hi = _rows.Length - 1;
        while (lo < hi)
        {
            int mid = (lo + hi) / 2;
            if (_tops[mid + 1] <= y) lo = mid + 1;
            else hi = mid;
        }
        return lo;
    }

    protected override void OnItemsChanged(object sender, ItemsChangedEventArgs args)
    {
        if (args.Action is NotifyCollectionChangedAction.Remove or NotifyCollectionChangedAction.Replace or NotifyCollectionChangedAction.Move &&
            args.ItemUICount > 0)
        {
            var position = args.Action == NotifyCollectionChangedAction.Move ? args.OldPosition : args.Position;
            RemoveInternalChildRange(position.Index, args.ItemUICount);
        }
        _changed = true;
        _anchor = -1;
        InvalidateMeasure();
    }

    private void MeasureRow(int index, Size constraint)
    {
        var row = _rows[index];
        if (row.Child == null)
        {
            var generator = ItemContainerGenerator;
            var pos = generator.GeneratorPositionFromIndex(index);
            using var batch = generator.StartAt(pos, GeneratorDirection.Forward, true);
            var child = (UIElement)generator.GenerateNext(out var created);
            if (created)
            {
                InsertInternalChild(pos.Offset == 0 ? pos.Index : pos.Index + 1, child);
                generator.PrepareItemContainer(child);
            }
            row.Child = child;
            _arranged.Add(index);
            row.LastUsed = ++_use;
        }
        row.Child.Measure(constraint);
        row.Height = row.Child.DesiredSize.Height;
    }

    protected override Size MeasureOverride(Size available)
    {
        var owner = ItemsControl.GetItemsOwner(this);
        if (owner == null) return default;
        var width = double.IsFinite(available.Width) ? available.Width : ActualWidth;
        var height = double.IsFinite(available.Height) ? available.Height : ActualHeight;
        bool resized = width != _width;
        _width = width;
        ViewportHeight = height;
        if (resized && !_changed && _rows.Length > 0)
        {
            // Preserve the top row across a width change. The previous
            // absolute offset belongs to the old wrapping and prefix sums.
            int current = _anchor >= 0 ? _anchor : RowAt(_offset);
            double distance = _offset - _tops[current];
            IndexRows(owner, true);
            _anchor = current;
            _offset = _tops[current] + distance;
        }
        else if (_changed) IndexRows(owner, resized);
        if (_rows.Length == 0 || width <= 0 || height <= 0)
        {
            _offset = 0;
            _anchor = -1;
            ScrollOwner?.InvalidateScrollInfo();
            return new(width, height);
        }

        var size = new Size(width, double.PositiveInfinity);
        int anchor = _reveal >= 0 ? Math.Min(_reveal, _rows.Length - 1) :
            _anchor >= 0 ? _anchor : RowAt(_offset);
        var local = _reveal >= 0 ? 0 : _offset - _tops[anchor];
        _reveal = _anchor = -1;
        // Keep the old top row at its requested screen Y while refining any
        // preceding heights. No later absolute-offset correction is queued.
        foreach (int i in _arranged)
        {
            // WPF can remeasure a child before invalidating its parent. Even a
            // valid child may now have a different desired height.
            MeasureRow(i, size);
        }
        MeasureRow(anchor, size);
        // The two permanent items are the empty prompt and the live reply.
        MeasureRow(0, size);
        MeasureRow(_rows.Length - 1, size);
        SumHeights();
        int first, last;
        while (true)
        {
            _offset = _atEnd ? Limit : Math.Clamp(_tops[anchor] + local, 0, Limit);
            first = RowAt(_offset);
            last = RowAt(_offset + Math.Max(0, height - .01));
            bool missing = false;
            for (int i = first; i <= last; i++)
            {
                if (_rows[i].Child != null) continue;
                MeasureRow(i, size);
                missing = true;
            }
            if (!missing) break;
            SumHeights();
        }
        _atEnd = false;
        CacheNeighbors(first, last, size, owner);
        ScrollOwner?.InvalidateScrollInfo();
        return new(width, height);
    }

    private void CacheNeighbors(int first, int last, Size size, ItemsControl owner)
    {
        // Retain a bounded neighborhood. Fill one missing neighbor per idle
        // dispatch so the initial layout only constructs visible answers.
        int left = first, right = last;
        bool fits = _rows.Length - 2 <= MaxCachedRows && ExtentHeight <= MaxCachedHeight;
        var length = GetCacheLength(this);
        int beforeMinimum = (int)Math.Ceiling(length.CacheBeforeViewport);
        int afterMinimum = (int)Math.Ceiling(length.CacheAfterViewport);

        // When the entire transcript fits the reuse budget, premeasure the
        // rest at idle. Large notebooks only prefetch the immediate neighbors.
        int min = fits ? 1 : Math.Max(1, first - beforeMinimum);
        int max = fits ? _rows.Length - 2 : Math.Min(_rows.Length - 2, last + afterMinimum);
        while (left > min || right < max)
        {
            bool before = left > min && (right >= max || first - left <= right - last);
            int i = before ? --left : ++right;
            if (_rows[i].Child != null) continue;
            if (_warming)
            {
                double previous = _rows[i].Height;
                MeasureRow(i, size);
                if (before) _offset += _rows[i].Height - previous;
                SumHeights();
                _warming = false;
            }
            else if (_warm is not { Status: DispatcherOperationStatus.Pending })
            {
                _warm = Dispatcher.InvokeAsync(() =>
                {
                    if (!IsVisible) return;
                    _warming = true;
                    InvalidateMeasure();
                }, DispatcherPriority.ContextIdle);
            }
        }
        _warming = false;
        // Reuse recently visited containers on reversals and repeated jumps.
        // The visible range and its immediate neighbors always take priority.
        double budget = MaxCachedHeight - (_tops[right + 1] - _tops[left]);
        int slots = MaxCachedRows - (right - left + 1);
        long keepSince = ++_use;
        for (int i = left; i <= right; i++)
            if (_rows[i].Child != null) _rows[i].LastUsed = ++_use;
        if (!fits && slots > 0 && budget > 0)
        {
            foreach (var i in _arranged.OrderByDescending(i => _rows[i].LastUsed))
            {
                if (i == 0 || i == _rows.Length - 1 || i >= left && i <= right) continue;
                if (--slots < 0 || (budget -= _rows[i].Height) < 0) break;
                keepSince = _rows[i].LastUsed;
            }
        }
        for (int j = InternalChildren.Count - 1; j >= 0; j--)
        {
            var child = InternalChildren[j];
            int i = owner.ItemContainerGenerator.IndexFromContainer(child);
            if (i <= 0 || i == _rows.Length - 1 || _rows[i].LastUsed >= keepSince || child.IsKeyboardFocusWithin) continue;
            var cleanup = new CleanUpVirtualizedItemEventArgs(_rows[i].Item, child)
                { RoutedEvent = VirtualizingStackPanel.CleanUpVirtualizedItemEvent };
            owner.RaiseEvent(cleanup);
            if (cleanup.Cancel) continue;
            ItemContainerGenerator.Remove(new GeneratorPosition(j, 0), 1);
            RemoveInternalChildRange(j, 1);
            _rows[i].Child = null;
            _arranged.Remove(i);
        }
    }

    protected override Size ArrangeOverride(Size size)
    {
        _arrangedOffset = _offset;
        foreach (int i in _arranged)
            _rows[i].Child?.Arrange(new Rect(0, _tops[i] - _offset, size.Width, _rows[i].Height));
        return size;
    }

    internal void Reveal(int index)
    {
        if (ScrollOwner is ChatScrollViewer scroll) scroll.RevealItem(() => BringIndexIntoView(index));
    }

    protected override void BringIndexIntoView(int index)
    {
        _reveal = index;
        _atEnd = false;
        InvalidateMeasure();
    }

    internal void MoveBy(double delta)
    {
        if (_rows.Length == 0) return;
        var previous = _offset;
        _reveal = -1;
        _atEnd = false;
        _offset = Math.Clamp(previous + delta, 0, Limit);
        // Pure translation never needs a new measurement or a generator walk.
        if (IsMeasureValid && RowAt(previous) == RowAt(_offset) &&
            RowAt(previous + ViewportHeight) == RowAt(_offset + ViewportHeight))
        {
            InvalidateArrange();
            ScrollOwner?.InvalidateScrollInfo();
            return;
        }
        if (_anchor < 0) _anchor = RowAt(previous);
        InvalidateMeasure();
    }

    public void SetVerticalOffset(double value)
    {
        _atEnd = double.IsPositiveInfinity(value);
        _reveal = _anchor = -1;
        _offset = Math.Clamp(value, 0, Limit);
        InvalidateMeasure();
    }
    public void LineUp() => MoveBy(-16);
    public void LineDown() => MoveBy(16);
    public void PageUp() => MoveBy(-ViewportHeight);
    public void PageDown() => MoveBy(ViewportHeight);
    public void MouseWheelUp() => MoveBy(-48);
    public void MouseWheelDown() => MoveBy(48);
    public void LineLeft() { }
    public void LineRight() { }
    public void PageLeft() { }
    public void PageRight() { }
    public void MouseWheelLeft() { }
    public void MouseWheelRight() { }
    public void SetHorizontalOffset(double value) { }
    public Rect MakeVisible(Visual visual, Rect rectangle) => Rect.Empty;
}
