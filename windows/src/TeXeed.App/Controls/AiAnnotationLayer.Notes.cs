using System.ComponentModel;
using System.Globalization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Media;
using System.Windows.Threading;
using TeXeed.App.AI;

namespace TeXeed.App.Controls;

internal sealed class AnnotationDisplay
{
    internal bool Collapsed { get; private set; }
    private readonly HashSet<string> _exceptions = [];
    internal readonly HashSet<string> Expanded = [];
    internal bool Hidden(AiEntry entry) => Collapsed != _exceptions.Contains(entry.Id);
    internal void Toggle(AiEntry entry) { if (!_exceptions.Add(entry.Id)) _exceptions.Remove(entry.Id); }
    internal void ToggleAll() { Collapsed = !Collapsed; _exceptions.Clear(); }
}

public sealed partial class MarkdownView
{
    internal Block? NoteOwner(AiEntry entry)
    {
        if (entry.AnswerAnchor is not { } anchor || AnnotationPointer(entry.Id, anchor) is not { } pointer) return null;
        foreach (var table in _tableViews)
            if (pointer.IsInSameDocument(table.View.Document.ContentStart)) return table.Block;
        for (var node = pointer.Parent; node is TextElement element; node = element.Parent)
            if (element is Block block) return block;
        return pointer.GetAdjacentElement(LogicalDirection.Forward) as Block ?? pointer.Paragraph;
    }
    internal void BeforeNoteLayout() => NotifyAsyncLayoutChanging();
}

internal sealed partial class AiAnnotationLayer
{
    private readonly AnnotationDisplay? _display;
    private sealed record Note(Rect Bounds, FormattedText Body, bool Long, string Source, bool Expanded, bool Light);
    private Dictionary<AiEntry, Note>? _notes;
    private Dictionary<Block, Thickness>? _originalPadding;
    private HashSet<AiEntry>? _observed;
    private Thickness? _viewPadding;
    private bool _noteLight;
    private int _noteVersion = -1;
    private Size _noteSize;
    private bool _noteLayoutPending, _noteQueued;

    private void QueueNotes()
    {
        if (_noteQueued || _disposed) return;
        _noteQueued = true;
        Dispatcher.BeginInvoke(DispatcherPriority.Loaded, new Action(() =>
        {
            _noteQueued = false;
            if (!_disposed) Refresh();
        }));
    }
    private void NoteChanged(object? sender, PropertyChangedEventArgs args)
    {
        if (args.PropertyName == nameof(AiEntry.Question) && sender != _editing) QueueNotes();
    }

    private void ResetNotes()
    {
        if (_observed != null)
            foreach (var entry in _observed) entry.PropertyChanged -= NoteChanged;
        _observed = null;
        if (_viewPadding is { } padding && _host is MarkdownView view) view.Padding = padding;
        _viewPadding = null;
        if (_originalPadding != null)
            foreach (var (block, original) in _originalPadding) block.Padding = original;
        _originalPadding = null;
        _notes = null;
        _noteLayoutPending = false;
        _noteVersion = -1;
    }

    internal static string PreviewText(string value, out bool more)
    {
        var elements = StringInfo.GetTextElementEnumerator(value);
        for (var i = 0; i < 150; i++)
            if (!elements.MoveNext()) { more = false; return value; }
        more = elements.MoveNext();
        return more ? value[..elements.ElementIndex] + "…" : value;
    }

    private bool Light => TryFindResource("EditorBackground") is SolidColorBrush { Color.R: > 150 };
    private static SolidColorBrush Paint(uint rgb) => new(Color.FromRgb((byte)(rgb >> 16), (byte)(rgb >> 8), (byte)rgb));
    private FormattedText Label(string value, double size, Brush ink) => new(value, CultureInfo.CurrentCulture,
        FlowDirection.LeftToRight, new Typeface(ChatReadingTypography.Family, FontStyles.Normal, FontWeights.Normal, FontStretches.Normal),
        size, ink, VisualTreeHelper.GetDpi(this).PixelsPerDip);

    private void ArrangeNotes(MarkdownView view, IReadOnlyList<AiEntry> entries)
    {
        _noteLight = Light;
        _noteVersion = view.LayoutVersion;
        _noteSize = view.RenderSize;
        _noteLayoutPending = false;
        if (view.DataContext is not AiSegment segment || view.ActualWidth < 90) return;
        var local = entries.Where(e => e.AnswerAnchor?.SegmentId == segment.Id && e.State is not ("提交中" or "已完成") &&
            _anchor(e) != null).ToList();
        if (_observed != null)
            foreach (var entry in _observed) entry.PropertyChanged -= NoteChanged;
        _observed = null;
        if (local.Count != 0)
        {
            _observed = [.. local];
            foreach (var entry in local) entry.PropertyChanged += NoteChanged;
        }
        local.RemoveAll(e => _display!.Hidden(e) || string.IsNullOrWhiteSpace(e.Question));
        var wide = view.ActualWidth >= 760 && local.Count > 0;
        var width = wide ? 236 : Math.Floor(view.ActualWidth - 44);
        var initial = _viewPadding ?? view.Padding;
        var padding = initial;
        if (wide) padding.Right += width + 16;
        if (view.Padding != padding)
        {
            view.BeforeNoteLayout();
            _viewPadding = initial;
            view.Padding = padding;
            _noteLayoutPending = true;
            QueueNotes();
            return;
        }
        if (local.Count == 0 && _notes == null && _originalPadding is not { Count: > 0 }) return;
        var next = new Dictionary<AiEntry, Note>();
        var required = new Dictionary<Block, double>();
        var bottom = 0d;
        foreach (var group in local.GroupBy(view.NoteOwner).Where(g => g.Key != null).OrderBy(g => g.Key!.ContentStart.GetCharacterRect(LogicalDirection.Forward).Top))
        {
            var block = group.Key!;
            var end = block.ContentEnd.GetCharacterRect(LogicalDirection.Backward).Bottom;
            if (block is BlockUIContainer { Child: FrameworkElement child } && child.IsLoaded)
                end = child.TranslatePoint(new Point(0, child.ActualHeight), view).Y;
            if (!double.IsFinite(end)) continue;
            var y = Math.Max(bottom, wide ? 0 : end + 7);
            foreach (var entry in group.OrderBy(e => _anchor(e)?.Y))
            {
                if (wide && _anchor(entry) is { } point) y = Math.Max(y, point.Y);
                var expanded = _display!.Expanded.Contains(entry.Id);
                var note = _notes?.GetValueOrDefault(entry);
                if (note == null || note.Source != entry.Question || note.Bounds.Width != width ||
                    note.Expanded != expanded || note.Light != Light)
                {
                    var value = entry.Question.Trim();
                    var preview = PreviewText(value, out var more);
                    var body = Label(expanded ? value : preview, 15, Paint(Light ? 0x493A1Bu : 0xF7E9C6u));
                    body.MaxTextWidth = width - 24;
                    body.LineHeight = 22;
                    note = new Note(new Rect(0, 0, width, Math.Ceiling(body.Height) + 38), body, more, entry.Question, expanded, Light);
                }
                var rect = new Rect(wide ? view.ActualWidth - width - 34 : 4, y, width, note.Bounds.Height);
                next[entry] = note with { Bounds = rect };
                y = rect.Bottom + 7;
            }
            bottom = y;
            if (!wide && y > end) required[block] = Math.Ceiling(y - end);
        }
        // Side notes share vertical space with following paragraphs. Only reserve overflow at the end.
        if (wide && view.Document.ContentEnd.GetInsertionPosition(LogicalDirection.Backward) is { Paragraph: { } last } pointer)
        {
            var textEnd = pointer.GetCharacterRect(LogicalDirection.Backward).Bottom;
            if (bottom > textEnd) required[last] = Math.Ceiling(bottom - textEnd);
        }
        _notes = next.Count == 0 ? null : next;
        InvalidateVisual();
        _originalPadding ??= [];
        foreach (var block in _originalPadding.Keys.Union(required.Keys).ToArray())
        {
            var original = _originalPadding.GetValueOrDefault(block, block.Padding);
            var space = required.GetValueOrDefault(block);
            var target = original;
            if (space > 0)
            {
                _originalPadding[block] = original;
                target.Bottom = (double.IsNaN(original.Bottom) ? 0 : original.Bottom) + space;
            }
            else _originalPadding.Remove(block);
            if (target.Equals(block.Padding)) continue;
            if (!_noteLayoutPending) view.BeforeNoteLayout();
            block.Padding = target;
            _noteLayoutPending = true;
        }
        if (_noteLayoutPending) QueueNotes();
    }

    private void DrawNote(DrawingContext dc, AiEntry entry, Note note)
    {
        var r = note.Bounds;
        var accent = Paint(Light ? 0x81590Cu : 0xF2CD78u);
        dc.DrawRoundedRectangle(Paint(Light ? 0xFFF2CBu : 0x4C402Bu), null, r, 5, 5);
        dc.DrawRoundedRectangle(accent, null, new Rect(r.Left, r.Top + 3, 3, r.Height - 6), 1.5, 1.5);
        dc.DrawText(Label($"批注 {entry.Number}", 12, accent), new Point(r.Left + 12, r.Top + 6));
        dc.DrawText(note.Body, new Point(r.Left + 12, r.Top + 26));
        if (note.Long) dc.DrawText(Label(_display!.Expanded.Contains(entry.Id) ? "缩短" : "展开", 12, accent), new Point(r.Right - 86, r.Top + 6));
        dc.DrawText(Label("收起", 12, accent), new Point(r.Right - 37, r.Top + 6));
    }

    internal bool HandleNote(AiEntry entry, Point point)
    {
        if (_display == null || string.IsNullOrWhiteSpace(entry.Question)) return false;
        if (_display.Hidden(entry)) _display.Toggle(entry);
        else if (_notes?.TryGetValue(entry, out var note) == true && point.Y < note.Bounds.Top + 26)
        {
            var right = note.Bounds.Right - point.X;
            if (right <= 46) _display.Toggle(entry);
            else if (note.Long && right <= 94)
            {
                if (!_display.Expanded.Add(entry.Id)) _display.Expanded.Remove(entry.Id);
            }
            else return false;
        }
        else return false;
        Refresh();
        return true;
    }
}
