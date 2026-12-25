using System.Globalization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;

namespace TeXeed.App.Controls;

internal sealed partial class MarkdownTableEditor
{
    private bool _selecting;
    private int? _returnOffset;
    private int? _anchor;
    private Point _lastPointer;
    private Cell? _endCell;
    private TextBlock? _endText;
    private UIElement? _endPreview;
    private string _endSource = "";
    private Brush? _rangeTint;
    private TableTextRange? _selection;

    private int Index(Cell cell) => cell.Row * _layout.Columns.Count + cell.Column;

    private static int Position(TextBox input, Point point)
    {
        var index = input.GetCharacterIndexFromPoint(point, true);
        if (index < 0 || input.Text.Length == 0) return 0;
        if (index >= input.Text.Length) return input.Text.Length;
        var starts = StringInfo.ParseCombiningCharacters(input.Text);
        var found = Array.BinarySearch(starts, index);
        var cluster = found >= 0 ? found : ~found - 1;
        var start = starts[cluster];
        var end = cluster + 1 < starts.Length ? starts[cluster + 1] : input.Text.Length;
        var rect = input.GetRectFromCharacterIndex(start);
        var right = input.GetRectFromCharacterIndex(start, true);
        return !rect.IsEmpty && !right.IsEmpty && point.X > (rect.X + right.X) / 2 ? end : start;
    }

    private Cell CellAt(Point point)
    {
        int r = 0, c = 0;
        while (r + 1 < RowDefinitions.Count && RowDefinitions[r + 1].Offset <= point.Y) r++;
        while (c + 1 < ColumnDefinitions.Count && ColumnDefinitions[c + 1].Offset <= point.X) c++;
        return _cells[r * ColumnDefinitions.Count + c];
    }

    private bool ExtendToPointer(Cell origin, MouseButtonEventArgs e)
    {
        _verticalX = null;
        var point = e.GetPosition(this);
        if (_selection == null && CellAt(point) == origin) return false;
        if (!CaptureMouse()) return false;
        var input = _sourceEditor!;
        _anchor = _selection != null ? _rangeAnchor :
            _localAnchor == input.SelectionStart + input.SelectionLength ? _localAnchor : input.SelectionStart;
        _press = (origin, point);
        _lastPointer = new Point(double.NaN, double.NaN);
        DragText(e);
        e.Handled = true;
        return true;
    }

    internal bool DragFromProse(int anchor, MouseEventArgs e)
    {
        if (!SelectFromProse(true, anchor) && !SelectFromProse(false, anchor)) return false;
        if (!CaptureMouse()) { ClearRange(); return false; }
        _anchor = _rangeAnchor;
        _press = (_activeCell!, e.GetPosition(this));
        _lastPointer = new Point(double.NaN, double.NaN);
        UpdateLayout();
        DragText(e);
        return true;
    }

    private void DragText(MouseEventArgs e)
    {
        if (_selecting || _press is not { } press || _drag != null) return;
        // CaptureMouse and UpdateLayout can deliver a nested move before
        // the original preview hit has been assigned to the selection.
        _selecting = true;
        try { UpdateSelection(e, press); }
        finally { _selecting = false; }
    }

    private void UpdateSelection(MouseEventArgs e, (Cell Cell, Point Point) press)
    {
        if (e.LeftButton != MouseButtonState.Pressed || e.RightButton == MouseButtonState.Pressed)
        {
            CancelTracking();
            return;
        }
        var point = e.GetPosition(this);
        if (_anchor == null && (point - press.Point).Length < SystemParameters.MinimumHorizontalDragDistance) return;
        // WPF can send another move at the same position when delimiters
        // appear. Keep the original hit until the pointer actually moves.
        if (_anchor != null && point == _lastPointer) { e.Handled = true; return; }
        _lastPointer = point;
        var target = CellAt(point);
        if (_prose is { FromProse: true } originProse)
        {
            e.Handled = true;
            var box = _sourceEditor!;
            if ((originProse.Before ? point.Y >= ActualHeight : point.Y < 0) &&
                (_farProse ?? AdjacentProse?.Invoke(!originProse.Before)) is { } far &&
                far.Hit(e) is int farOffset)
            {
                _returnOffset = null;
                if (_farProse == null)
                {
                    int a = Index(press.Cell), b = originProse.Before ? _cells.Count - 1 : 0;
                    if (a == b) PaintEntry(box, a, originProse.Before ? box.Text.Length : 0);
                    else
                    {
                        PrepareEndpoint(a, _cells[b], null);
                        PaintRange(box, _rangeAnchor, a, b, originProse.Before ? _endSource.Length : 0);
                    }
                }
                SpanTable(far, farOffset);
                return;
            }
            if (_farProse != null) RetractToTable();
            if ((originProse.Before ? point.Y < 0 : point.Y >= ActualHeight) &&
                originProse.Hit(e) is int local)
            {
                // Keep capture until release so dragging back into the table
                // still uses the original prose anchor.
                _returnOffset = local;
                PaintEntry(box, Index(press.Cell), _rangeAnchor);
                originProse.Retract(originProse.Offset, local, false);
                return;
            }
            if (_returnOffset != null)
            {
                _returnOffset = null;
                originProse.Highlight(originProse.Offset);
            }
            if (target == press.Cell)
            {
                PaintEntry(box, Index(target), Position(box, e.GetPosition(box)));
                return;
            }
            PaintPointerEndpoint(press.Cell, target, point, e);
            return;
        }
        var before = point.Y < 0;
        if (_prose != null && before != _prose.Before) ReleaseProse();
        var prose = before || point.Y >= ActualHeight
            ? _prose ?? AdjacentProse?.Invoke(before) : null;
        var hit = prose?.Hit(e);
        if (hit == null) ReleaseProse();
        if (_anchor == null)
        {
            if (hit == null && _activeCell == press.Cell && target == press.Cell) return;
            var origin = PreviewOffset(press.Cell, press.Point);
            if (!CaptureMouse()) return;
            if (_activeCell != press.Cell) Activate(press.Cell);
            UpdateLayout();
            _anchor = origin ?? Position(_sourceEditor!, TranslatePoint(press.Point, _sourceEditor!));
        }
        e.Handled = true;
        var input = _sourceEditor!;
        if (hit is int position)
        {
            ExtendIntoProse(input, Index(press.Cell), _anchor.Value, prose!, position);
            return;
        }
        if (target == press.Cell)
        {
            ClearRange();
            _localAnchor = _anchor;
            var end = Position(input, e.GetPosition(input));
            input.Select(Math.Min(_anchor.Value, end), Math.Abs(end - _anchor.Value));
            return;
        }
        PaintPointerEndpoint(press.Cell, target, point, e);
    }

    private void PaintPointerEndpoint(Cell origin, Cell target, Point point, MouseEventArgs e)
    {
        var input = _sourceEditor!;
        var a = Index(origin);
        var offset = PrepareEndpoint(a, target, point);
        var other = _endText!;
        if (offset == null)
        {
            if (!other.IsArrangeValid) UpdateLayout();
            offset = HitEndpoint(e.GetPosition(other));
        }
        PaintRange(input, _anchor!.Value, a, Index(target), offset.Value);
    }

    private void ExtendIntoProse(TextBox input, int origin, int anchor, ProseSelection prose, int position)
    {
        if (_prose != prose)
        {
            var last = prose.Before ? 0 : _cells.Count - 1;
            if (last == origin)
            {
                ClearRange();
                _rangeAnchor = anchor;
                var start = prose.Before ? 0 : anchor;
                var end = prose.Before ? anchor : input.Text.Length;
                input.Select(start, end - start);
                input.CaretBrush = Brushes.Transparent;
                _selection = new(origin, SourceIndex(input.Text, start), origin, SourceIndex(input.Text, end));
            }
            else
            {
                PrepareEndpoint(origin, _cells[last], null);
                PaintRange(input, anchor, origin, last, prose.Before ? 0 : _endSource.Length);
            }
            _prose = prose;
        }
        prose.Offset = position;
        prose.Highlight(position);
    }

    private int HitEndpoint(Point point)
    {
        var other = _endText!;
        var hit = other.GetPositionFromPoint(point, true);
        return hit == null ? 0 : Math.Min(_endSource.Length, new TextRange(other.ContentStart, hit).Text.Length);
    }

    private int? PrepareEndpoint(int a, Cell target, Point? point)
    {
        int? previewOffset = null;
        var b = Index(target);
        if (_endCell != target)
        {
            var previous = _endCell == null ? a : Index(_endCell);
            RestoreEndpoint();
            // Only repaint cells crossed by the moving end, including reversals.
            for (int i = Math.Min(previous, b); i <= Math.Max(previous, b); i++)
            {
                if (i == a) continue;
                bool wasInside = Math.Min(previous, a) < i && i < Math.Max(previous, a);
                bool inside = Math.Min(b, a) < i && i < Math.Max(b, a);
                if (inside != wasInside) SetEnclosedCell(_cells[i], inside);
            }
            if (point.HasValue) previewOffset = PreviewOffset(target, point.Value);
            _endCell = target;
            _endPreview = target.Container.Child;
            var cell = _layout.Rows[target.Row].Cells[target.Column];
            _endSource = MarkdownTableBreaks.Expand(cell.Text);
            _endText = CreateCellText(target, target.Header ? FontWeights.SemiBold : FontWeights.Normal);
            _endText.Text = _endSource;
            target.Container.Child = _endText;
            UpdateLayout();
        }
        return previewOffset;
    }

    private void PaintRange(TextBox input, int anchor, int a, int b, int endpoint)
    {
        var other = _endText!;
        var forward = a < b;
        var sourceAnchor = SourceIndex(input.Text, anchor);
        var sourceEnd = SourceIndex(_endSource, endpoint);
        TableTextRange range = forward ? new(a, sourceAnchor, b, sourceEnd) : new(b, sourceEnd, a, sourceAnchor);
        input.Select(forward ? anchor : 0, forward ? input.Text.Length - anchor : anchor);
        if (_selection == range && _rangeEndpoint == endpoint) return;
        if (_selection == null) input.CaretBrush = Brushes.Transparent;
        // A single separator has no glyph. Mark the moving cell even when
        // neither endpoint contributes a visible character.
        if (_selection == null || _selection.Value.First != range.First || _selection.Value.Last != range.Last)
            _endCell!.Container.SetResourceReference(Border.BorderBrushProperty, "Accent");
        _rangeAnchor = anchor;
        _rangeEndpoint = endpoint;
        if (_selection is { } prior && prior.First == range.First && prior.Last == range.Last &&
            other.Inlines.FirstInline is Run before && other.Inlines.LastInline is Run after)
        {
            before.Text = _endSource[..endpoint];
            after.Text = _endSource[endpoint..];
            _selection = range;
            return;
        }
        other.Inlines.Clear();
        var left = new Run(_endSource[..endpoint]);
        var right = new Run(_endSource[endpoint..]);
        PaintSelection(forward ? left : right);
        other.Inlines.Add(left);
        other.Inlines.Add(right);
        _selection = range;
    }

    // Map the visible range back to the original Markdown, including escaped
    // pipes and the synthetic line breaks displayed after <br> tags.
    internal (int StartOffset, int EndOffset, int Length)[] AnnotationSegments(bool whole = false)
    {
        if (AnnotationOffset == null) return [];
        if (whole)
        {
            var first = AnnotationOffset(Source, 0);
            var last = AnnotationOffset(Source, Source.Length);
            return [(first, last, last - first)];
        }
        var range = _selection;
        if (range == null && _activeCell is { } cell && _sourceEditor is { SelectionLength: > 0 } input)
            range = new(Index(cell), SourceIndex(input.Text, input.SelectionStart),
                Index(cell), SourceIndex(input.Text, input.SelectionStart + input.SelectionLength));
        if (range is not { } selection) return [];

        int Physical(int index, int offset)
        {
            var field = _layout.Rows[index / _layout.Columns.Count].Cells[index % _layout.Columns.Count];
            if ((uint)offset > field.Text.Length) return -1;
            var raw = 0;
            for (var n = 0; n < offset; n++, raw++)
                if (field.Text[n] == '|' && field.Markdown[raw] == '\\') raw++;
            return AnnotationOffset(Source, field.Start + raw);
        }
        var start = Physical(selection.First, selection.Start);
        var end = Physical(selection.Last, selection.End);
        if (start < 0 || end < 0) return [(-1, -1, 0)];
        foreach (var prose in new[] { _prose, _farProse })
            if (prose is { AtTableEdge: false })
            {
                if (prose.Before) start = prose.Position;
                else end = prose.Position;
            }
        return end > start ? [(start, end, end - start)] : [];
    }

    private static int SourceIndex(string text, int index)
    {
        var prefix = text.AsSpan(0, index);
        return index - prefix.Count('\r') - prefix.Count('\n');
    }

    // Revealing the Markdown moves the glyphs. Hit-test the visible text
    // before replacing the preview and account for hidden delimiters.
    private int? PreviewOffset(Cell cell, Point point)
    {
        if (cell.Container.Child is not MarkdownView rich ||
            rich.GetPositionFromPoint(TranslatePoint(point, rich), true) is not { } hit) return null;
        var source = _layout.Rows[cell.Row].Cells[cell.Column].Text;
        var visible = new TextRange(rich.Document.ContentStart, rich.Document.ContentEnd).Text.TrimEnd('\r', '\n');
        var offset = new TextRange(rich.Document.ContentStart, hit).Text.Length;
        var start = source.IndexOf(visible, StringComparison.Ordinal);
        return start >= 0 && visible.Length > 0 && offset <= visible.Length &&
            source.IndexOf(visible, start + 1, StringComparison.Ordinal) < 0 ? start + offset : null;
    }

    private static void PaintSelection(Run run)
    {
        run.SetResourceReference(TextElement.ForegroundProperty, "TextSelectionForeground");
        run.SetResourceReference(TextElement.BackgroundProperty, "TextSelectionBackground");
    }

    private void SetEnclosedCell(Cell cell, bool selected)
    {
        if (cell.Container.Child is TextBlock text && _layout.Rows[cell.Row].Cells[cell.Column] is not MarkdownTableCell.WithCode &&
            text.Inlines.Count == 1 && text.Inlines.FirstInline is Run run)
        {
            if (selected) PaintSelection(run);
            else
            {
                run.ClearValue(TextElement.ForegroundProperty);
                run.ClearValue(TextElement.BackgroundProperty);
            }
        }
        else if (selected)
        {
            // Keep formulas and links mounted and preserve their foreground.
            if (_rangeTint == null)
            {
                _rangeTint = ((Brush)FindResource("TextSelectionBackground")).Clone();
                _rangeTint.Opacity = .35;
            }
            cell.Container.Background = _rangeTint;
        }
        else SetCellAppearance(cell, false);
    }

    private void CancelTracking()
    {
        _returnOffset = null;
        _press = null;
        if (_anchor == null) return;
        _anchor = null;
        if (IsMouseCaptured) ReleaseMouseCapture();
    }

    private void ClearRange()
    {
        ReleaseProse();
        if (_selection is { } range)
        {
            _sourceEditor!.SetResourceReference(TextBox.CaretBrushProperty, "EditorForeground");
            for (int i = range.First + 1; i < range.Last; i++)
                SetEnclosedCell(_cells[i], false);
        }
        _verticalX = null;
        _localAnchor = null;
        _selection = null;
        _rangeTint = null;
        RestoreEndpoint();
    }

    private void RestoreEndpoint()
    {
        if (_endCell is not { } cell) return;
        _endCell = null;
        cell.Container.SetResourceReference(Border.BorderBrushProperty, "Guide");
        cell.Container.Child = _endPreview;
        _endPreview = null;
        _endText = null;
        _endSource = "";
    }

    private void ReplaceRange(string value)
    {
        if (_selection is not { } range) return;
        var prose = _prose is { AtTableEdge: true } ? null : _prose;
        if (prose != null && _farProse is { } far)
        {
            CancelTracking();
            ClearRange();
            HideTools();
            prose.ReplaceAcross(Math.Min(prose.Position, far.Position), Math.Max(prose.Position, far.Position), value);
            return;
        }
        var result = _layout.ReplaceSelection(range, prose?.Before == true ? "" : value);
        if (prose == null || result == null) ApplyRangeChange(result);
        else
        {
            CancelTracking();
            ClearRange();
            HideTools();
            prose.Replace(prose.Offset, result.Value, prose.Before ? value : "");
        }
    }

    private void ApplyRangeChange(TableChange? result)
    {
        CancelTracking();
        if (result is not { } change)
        {
            System.Media.SystemSounds.Beep.Play();
            return;
        }
        ClearRange();
        if (change.Markdown == Source) FocusCell(change.Row, change.Column, change.Caret);
        else
        {
            HideTools();
            _restructure(Source, change);
        }
    }

    private void RangeCommand(object sender, ExecutedRoutedEventArgs e)
    {
        if (_selection is not { } range) return;
        if (e.Command == ApplicationCommands.Copy || e.Command == ApplicationCommands.Cut)
        {
            e.Handled = true;
            var (text, html) = _layout.SelectedContent(range);
            if (_prose is { AtTableEdge: false } outside)
            {
                html = null;
                text = outside.Before ? outside.SelectedText + "\r\n" + text : text + "\r\n" + outside.SelectedText;
                if (_farProse is { } far)
                    text = far.Before ? far.SelectedText + "\r\n" + text : text + "\r\n" + far.SelectedText;
            }
            if (CopyText(text, html) && e.Command == ApplicationCommands.Cut) ReplaceRange("");
        }
        else if (e.Command == ApplicationCommands.SelectAll)
        {
            e.Handled = true;
            SelectEndpointCell();
        }
        else if (e.Command == ApplicationCommands.Delete)
        {
            e.Handled = true;
            ReplaceRange("");
        }
    }
}
