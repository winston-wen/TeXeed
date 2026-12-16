using System.Globalization;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;

namespace TeXeed.App.Controls;

internal sealed partial class MarkdownTableEditor
{
    // Expanded offsets include the visual newlines inserted after <br>.
    private int _rangeAnchor;
    private int _rangeEndpoint;
    private int? _localAnchor;
    private double? _verticalX;
    private int _verticalLine;

    private void SelectEndpointCell()
    {
        CancelTracking();
        if (_endCell is { } target) Activate(target);
        else ClearRange();
        _sourceEditor!.SelectAll();
        _localAnchor = 0;
    }

    internal bool SelectFromProse(bool before, int anchor, double? x = null, int? entry = null)
    {
        if (AdjacentProse?.Invoke(before) is not { } prose || !prose.Seek(anchor)) return false;
        var origin = before ? 0 : _cells.Count - 1;
        Activate(_cells[origin], 0);
        _prose = prose;
        prose.FromProse = true;
        prose.Offset = anchor - prose.Start;
        prose.Highlight(prose.Offset);
        // Entering backwards includes the last cell. Forward entry reaches
        // the beginning of the header before selecting its first character.
        var box = _sourceEditor!;
        int position = 0;
        if (x.HasValue)
        {
            _verticalX = x;
            prose.Entry = entry - prose.Start;
            UpdateLayout();
            position = Position(box, new Point(x.Value - box.TranslatePoint(default, this).X, before ? 1 : box.ActualHeight - 1));
        }
        PaintEntry(box, origin, position);
        return true;
    }

    private void PaintEntry(TextBox input, int origin, int offset)
    {
        if (_selection is { } prior)
            for (int i = prior.First + 1; i < prior.Last; i++) SetEnclosedCell(_cells[i], false);
        RestoreEndpoint();
        _rangeAnchor = _prose!.Before ? 0 : input.Text.Length;
        _rangeEndpoint = offset;
        int start = Math.Min(_rangeAnchor, offset), end = Math.Max(_rangeAnchor, offset);
        input.Select(start, end - start);
        input.CaretBrush = System.Windows.Media.Brushes.Transparent;
        _selection = new(origin, SourceIndex(input.Text, start), origin, SourceIndex(input.Text, end));
    }

    private bool HandleRangeKey(Cell current, TextBox input, Key key, ModifierKeys modifiers)
    {
        if (key is not (Key.Up or Key.Down or Key.LeftShift or Key.RightShift) || modifiers != ModifierKeys.Shift)
            _verticalX = null;
        bool shiftVertical = key is Key.Up or Key.Down && modifiers == ModifierKeys.Shift;
        var fromProse = _prose is { FromProse: true } && (shiftVertical ||
            key is Key.Left or Key.Right && modifiers is ModifierKeys.Shift or (ModifierKeys.Control | ModifierKeys.Shift));
        if (shiftVertical && (_farProse ?? (_prose is { FromProse: false } ? _prose : null)) is { } moving)
        {
            moving.AtTableEdge = false;
            MoveInProse(current, input, moving, key == Key.Up);
            return true;
        }
        if (_farProse is { } far && key is Key.Left or Key.Right)
        {
            bool left = key == Key.Left;
            if (fromProse)
            {
                if (left != far.Before && far.Offset == far.Edge) RetractToTable();
                else if (left ? far.Offset > 0 : far.Offset < far.Text.Length)
                    SpanTable(far, StepText(far.Text, far.Offset, left, modifiers.HasFlag(ModifierKeys.Control)));
                return true;
            }
            if (modifiers == ModifierKeys.None)
            {
                var destination = left == far.Before ? far : _prose!;
                ClearRange();
                destination.Collapse(destination.Offset);
                return true;
            }
        }
        if (!fromProse && _prose is { } prose && key is Key.Left or Key.Right)
        {
            bool towards = (key == Key.Left) == prose.Before;
            if (modifiers == ModifierKeys.None)
            {
                var origin = prose.FromProse ? _rangeEndpoint : _rangeAnchor;
                var target = _endCell;
                ClearRange();
                if (towards) prose.Collapse(prose.Offset);
                else if (prose.FromProse && target != null) Activate(target, origin);
                else input.CaretIndex = origin;
                return true;
            }
            if (modifiers == ModifierKeys.Shift || modifiers == (ModifierKeys.Control | ModifierKeys.Shift))
            {
                // In a list or quote the table edge and the paragraph break
                // are separate keyboard stops, even at the same source offset.
                if (prose.Nested && prose.Offset == prose.Edge && modifiers == ModifierKeys.Shift &&
                    towards == prose.AtTableEdge)
                {
                    prose.AtTableEdge = !towards;
                    return true;
                }
                if (!towards && prose.Offset == prose.Edge)
                {
                    ReleaseProse();
                    if (_endCell == null)
                    {
                        var origin = _rangeAnchor;
                        ClearRange();
                        _localAnchor = origin;
                    }
                }
                else if (key == Key.Left ? prose.Offset > 0 : prose.Offset < prose.Text.Length)
                {
                    prose.Offset = StepText(prose.Text, prose.Offset, key == Key.Left, modifiers.HasFlag(ModifierKeys.Control));
                    prose.Highlight(prose.Offset);
                }
                return true;
            }
        }
        if (_prose != null && key is Key.Home or Key.End or Key.PageUp or Key.PageDown) ClearRange();
        if (!fromProse && _prose != null && key is Key.Up or Key.Down or Key.Left or Key.Right) ReleaseProse();
        if (modifiers == (ModifierKeys.Control | ModifierKeys.Alt) && key is Key.Left or Key.Right)
        {
            // Jump outside the selection in reading order. A selection ending
            // just before the first glyph already reaches that cell's start.
            var backwards = key == Key.Left;
            if (!backwards && _selection is { End: 0 }) return true;
            var edge = _selection is { } range
                ? backwards ? range.First : range.Last
                : Index(current);
            CancelTracking();
            MoveTo(edge + (backwards ? -1 : 1), backwards);
            return true;
        }
        if (modifiers == ModifierKeys.Control && key == Key.A)
        {
            SelectEndpointCell();
            return true;
        }
        if (key is not (Key.Left or Key.Right or Key.Up or Key.Down))
        {
            if (key is not (Key.LeftShift or Key.RightShift or Key.LeftCtrl or Key.RightCtrl)) _localAnchor = null;
            return false;
        }

        bool backward = key is Key.Left or Key.Up;
        bool word = modifiers == (ModifierKeys.Control | ModifierKeys.Shift) && key is Key.Left or Key.Right;
        if (!word && modifiers != ModifierKeys.Shift)
        {
            _localAnchor = null;
            if (modifiers != ModifierKeys.None || _endCell == null) return false;
            var takeEnd = backward == (Index(_endCell) < Index(current));
            var caret = takeEnd ? _rangeEndpoint : _rangeAnchor;
            CancelTracking();
            if (takeEnd) Activate(_endCell);
            else ClearRange();
            input.CaretIndex = caret;
            input.BringIntoView();
            return true;
        }

        var a = Index(current);
        var b = _endCell == null ? a : Index(_endCell);
        var start = input.SelectionStart;
        var end = start + input.SelectionLength;
        int anchor = fromProse || b != a ? _rangeAnchor :
            _localAnchor == end ? end : _localAnchor == start ? start : backward ? end : start;
        int offset = fromProse || b != a ? _rangeEndpoint : anchor == start ? end : start;
        bool vertical = key is Key.Up or Key.Down;
        var text = b == a ? input.Text : _endSource;
        if (vertical)
        {
            // The target X belongs to the table, not to the current cell.
            // A short or off-column line must not change subsequent hits.
            if (_verticalX == null)
            {
                if (!input.IsArrangeValid || _endText is { IsArrangeValid: false }) UpdateLayout();
                if (_endText is { } other && other.Inlines.FirstInline is Run left)
                {
                    var caret = left.ContentEnd.GetCharacterRect(LogicalDirection.Backward);
                    if (!caret.IsEmpty)
                    {
                        _verticalX = other.TranslatePoint(caret.TopLeft, this).X;
                        _verticalLine = Math.Max(0, (int)(caret.Y / other.LineHeight));
                    }
                }
                else
                {
                    var caret = input.GetRectFromCharacterIndex(offset);
                    if (!caret.IsEmpty) _verticalX = input.TranslatePoint(caret.TopLeft, this).X;
                }
            }
            if (b == a)
            {
                var line = input.GetLineIndexFromCharacterIndex(offset);
                if (backward ? line > 0 : line < input.LineCount - 1)
                {
                    if (fromProse && _verticalX is double columnX)
                    {
                        var rect = input.GetRectFromCharacterIndex(offset);
                        var point = new Point(columnX - input.TranslatePoint(default, this).X,
                            rect.Y + (backward ? -.5 : 1.5) * rect.Height);
                        PaintEntry(input, a, Position(input, point));
                        return true;
                    }
                    _localAnchor = anchor;
                    return false;
                }
            }
            else if (NextEndpointLine(backward) is int lineEnd)
            {
                PaintRange(input, anchor, a, b, lineEnd);
                return true;
            }
        }
        if (!vertical && (backward ? offset > 0 : offset < text.Length))
        {
            offset = StepText(text, offset, backward, word);
        }
        else
        {
            b += backward ? -1 : 1;
            if ((uint)b >= _cells.Count)
            {
                if (fromProse)
                {
                    var outsideAnchor = _prose!;
                    if (backward == outsideAnchor.Before)
                    {
                        ClearRange();
                        outsideAnchor.Retract(outsideAnchor.Offset, vertical ? outsideAnchor.Entry ?? outsideAnchor.Edge : outsideAnchor.Edge, true);
                    }
                    else if (AdjacentProse?.Invoke(backward) is { } farSide)
                    {
                        if (vertical)
                        {
                            int edge = backward ? 0 : text.Length;
                            if (_endCell == null) PaintEntry(input, a, edge);
                            else PaintRange(input, anchor, a, Index(_endCell!), edge);
                        }
                        SpanTable(farSide, EntryOffset(farSide, vertical));
                    }
                    return true;
                }
                if (AdjacentProse?.Invoke(backward) is { } outside)
                {
                    var preferred = _verticalX;
                    outside.AtTableEdge = outside.Nested && !vertical && !word;
                    ExtendIntoProse(input, a, anchor, outside, EntryOffset(outside, vertical));
                    _verticalX = preferred;
                }
                return true;
            }
            var target = _cells[b];
            if (b != a) PrepareEndpoint(a, target, null);
            if (vertical && _verticalX is double x)
            {
                if (b == a)
                {
                    var y = backward ? input.ActualHeight - 1 : 1;
                    offset = Position(input, new Point(x - input.TranslatePoint(default, this).X, y));
                }
                else
                {
                    _verticalLine = backward ? LastEndpointLine() : 0;
                    offset = VerticalHit(x);
                }
            }
            else offset = backward ? (b == a ? input.Text.Length : _endSource.Length) : 0;
        }

        if (b == a)
        {
            if (fromProse)
            {
                PaintEntry(input, a, offset);
                input.BringIntoView();
                return true;
            }
            if (_endCell != null) ClearRange();
            _localAnchor = anchor;
            input.Select(Math.Min(anchor, offset), Math.Abs(anchor - offset));
            var rect = input.GetRectFromCharacterIndex(offset);
            if (!rect.IsEmpty) input.BringIntoView(rect);
        }
        else
        {
            PaintRange(input, anchor, a, b, offset);
            _endCell!.Container.BringIntoView();
        }
        return true;
    }

    private void MoveInProse(Cell current, TextBox input, ProseSelection moving, bool up)
    {
        var (column, rowOffset) = moving.Vertical(this, moving, _verticalX, up, false);
        _verticalX = column;
        if (rowOffset.HasValue || up == moving.Before)
        {
            int next = rowOffset ?? (up ? 0 : moving.Text.Length);
            if (_farProse != null) SpanTable(moving, next);
            else
            {
                moving.Offset = next;
                moving.Highlight(next);
            }
            return;
        }

        if (_farProse != null) RetractToTable();
        else ReleaseProse();
        if (_endCell == null)
        {
            int original = _rangeAnchor;
            if (_prose != null)
            {
                var point = new Point(column - input.TranslatePoint(default, this).X, up ? input.ActualHeight - 1 : 1);
                PaintEntry(input, Index(current), Position(input, point));
            }
            else
            {
                ClearRange();
                input.CaretIndex = original;
            }
            input.BringIntoView();
            return;
        }
        _verticalLine = up ? LastEndpointLine() : 0;
        PaintRange(input, _rangeAnchor, Index(current), Index(_endCell), VerticalHit(column));
        _endCell.Container.BringIntoView();
    }

    private int EntryOffset(ProseSelection prose, bool vertical)
    {
        if (!vertical || _verticalX is not double x) return prose.Edge;
        return prose.Vertical(this, prose, x, prose.Before, true).Offset ?? prose.Edge;
    }

    internal sealed record ProseSelection(string InitialText, bool Before, Func<MouseEventArgs, int?> Hit, Action<int> Highlight, Action Clear,
        Action<int> Collapse, Action<int, TableChange, string> Replace, int InitialStart, Action<int, int, bool> Retract, Action<int, int, string> ReplaceAcross,
        Func<MarkdownTableEditor, ProseSelection, double?, bool, bool, (double X, int? Offset)> Vertical,
        Func<int, int, string> Read, Func<int, bool> Seek)
    {
        internal int Start { get; set; } = InitialStart;
        internal string Text { get; set; } = InitialText;
        internal int Row { get; set; }
        internal int? Entry { get; set; }
        internal bool Nested { get; init; }
        internal bool AtTableEdge { get; set; }
        internal bool FromProse { get; set; }
        internal int Position => Start + Offset;
        internal int Edge => InitialStart + (Before ? InitialText.Length : 0) - Start;
        internal int Offset { get; set; } = Before ? InitialText.Length : 0;
        internal string SelectedText => Read(Start + Math.Min(Edge, Offset), Math.Abs(Edge - Offset)).ReplaceLineEndings("\r\n");
    }

    internal Func<bool, ProseSelection?>? AdjacentProse { get; init; }
    private ProseSelection? _prose;
    private ProseSelection? _farProse;

    // Keep the table range at the last boundary while the moving end
    // traverses the opposite paragraph. Reversing can then resume in-cell.
    private void SpanTable(ProseSelection end, int offset)
    {
        var origin = _prose!;
        _farProse = end;
        end.Offset = offset;
        origin.Retract(origin.Offset, end.Position - origin.Start, false);
    }

    private void RetractToTable()
    {
        _farProse = null;
        _prose!.Highlight(_prose.Offset);
    }

    private void ReleaseProse()
    {
        var outside = _prose;
        _farProse = null;
        _prose = null;
        outside?.Clear();
    }

    private static int StepText(string text, int offset, bool backward, bool word)
    {
        if (word && WordBoundary(text, offset, backward) is int boundary) return boundary;
        if (!backward) return offset + StringInfo.GetNextTextElementLength(text.AsSpan(offset));
        var starts = StringInfo.ParseCombiningCharacters(text);
        int i = Array.BinarySearch(starts, offset);
        return starts[(i < 0 ? ~i : i) - 1];
    }

    // The moving end can be a rendered cell with no TextBox. Use the same
    // Unicode word boundaries on both sides, including CJK dictionary breaks.
    private static unsafe int? WordBoundary(string text, int offset, bool backward)
    {
        if (!_hasWordBreaks) return null;
        try
        {
            fixed (char* characters = text)
            {
                int status = 0;
                var iterator = ubrk_open(1 /* UBRK_WORD */, null, characters, text.Length, ref status);
                if (iterator == 0) return null;
                try
                {
                    if (status > 0) return null;
                    // Spaces following a word travel with the word. Do not
                    // consume a hard line break as trailing whitespace.
                    static bool Space(char c) => c is not ('\r' or '\n') && char.IsWhiteSpace(c);
                    if (backward)
                    {
                        while (offset > 0 && Space(text[offset - 1])) offset--;
                        return offset == 0 ? 0 : Math.Max(0, ubrk_preceding(iterator, offset));
                    }
                    var next = ubrk_following(iterator, offset);
                    if (next < 0) return text.Length;
                    while (next < text.Length && Space(text[next])) next++;
                    return next;
                }
                finally { ubrk_close(iterator); }
            }
        }
        catch (Exception ex) when (ex is DllNotFoundException or EntryPointNotFoundException)
        {
            _hasWordBreaks = false;
            return null;
        }
    }

    private static bool _hasWordBreaks = true;
    [DllImport("icu.dll", ExactSpelling = true)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern unsafe nint ubrk_open(int type, byte* locale, char* text, int length, ref int status);
    [DllImport("icu.dll", ExactSpelling = true)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern int ubrk_following(nint iterator, int offset);
    [DllImport("icu.dll", ExactSpelling = true)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern int ubrk_preceding(nint iterator, int offset);
    [DllImport("icu.dll", ExactSpelling = true)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern void ubrk_close(nint iterator);

    private int LastEndpointLine() =>
        Math.Max(0, (int)Math.Round(_endText!.ActualHeight / _endText.LineHeight) - 1);

    private int VerticalHit(double x)
    {
        var text = _endText!;
        double local = x - text.TranslatePoint(default, this).X;
        if (LastEndpointLine() == 0)
        {
            if (local <= 0) return 0;
            if (local >= text.ActualWidth) return _endSource.Length;
        }
        return HitEndpoint(new Point(local, (_verticalLine + .5) * text.LineHeight));
    }

    private int? NextEndpointLine(bool backward)
    {
        if (_verticalX is not double x) return null;
        if (!_endText!.IsArrangeValid) UpdateLayout();
        int next = _verticalLine + (backward ? -1 : 1);
        if (next < 0 || next > LastEndpointLine()) return null;
        _verticalLine = next;
        return VerticalHit(x);
    }
}
