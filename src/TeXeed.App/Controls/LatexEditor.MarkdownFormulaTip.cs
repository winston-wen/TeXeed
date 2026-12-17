using System.Globalization;
using System.Windows;
using System.Windows.Documents;
using System.Windows.Media;
using ICSharpCode.AvalonEdit.Rendering;
using TeXeed.App.Services;

namespace TeXeed.App.Controls;

public sealed partial class LatexEditor
{
    private sealed partial class MarkdownPresentation
    {
        private sealed class FormulaEdit(string source)
        {
            internal string Source { get; } = source;
            internal int Start, End, Caret;
            internal MarkdownFormulaTip? Tip;
        }

        private FormulaEdit? _formulaEdit;

        internal void CloseFormulaTip()
        {
            _formulaEdit?.Tip?.Hide();
            _formulaEdit = null;
        }

        private void RefreshFormulaTip(LineDecoration? line, int caret)
        {
            if (line is { Rich: null, Code: false } && _attached && Current && !_editor.IsReadOnly &&
                _editor.TextArea.IsKeyboardFocused && !_editor.HasMultipleCarets && _view.IsVisible)
            {
                foreach (var item in line.Inlines)
                {
                    if (item.Kind != MarkdownInlineKind.Math || string.IsNullOrWhiteSpace(item.Value)) continue;
                    var start = item.Start + line.OffsetDelta;
                    var end = start + item.Length;
                    if (caret <= start || caret > end || _editor.SelectionStart < start ||
                        _editor.SelectionStart + _editor.SelectionLength > end) continue;
                    if (_formulaEdit is { } current && current.Source == item.Value)
                    {
                        (current.Start, current.End, current.Caret) = (start, end, caret);
                        current.Tip?.Move(start, end, caret);
                        return;
                    }
                    CloseFormulaTip();
                    var edit = _formulaEdit = new FormulaEdit(item.Value) { Start = start, End = end, Caret = caret };
                    // The revealed line can still own the previously rendered
                    // object, including the entire TeX asset for a split formula.
                    if (line.InlinePreviews?.GetValueOrDefault(start - line.Line.Offset)?.TryGetTarget(out var box) == true &&
                        box.Child is ChatFormula { Asset: { } asset } rendered && rendered.Source == item.Value)
                        ShowFormulaTip(edit, asset);
                    else
                        _ = RenderFormulaTipAsync(edit);
                    return;
                }
            }
            CloseFormulaTip();
        }

        private async Task RenderFormulaTipAsync(FormulaEdit edit)
        {
            // Only a pause in typing should submit a new formula to TeX.
            await Task.Delay(240);
            if (_formulaEdit != edit) return;
            ChatSvg? asset;
            try { asset = await ChatSvg.ForDocument(ChatTexRenderer.RenderAsync(edit.Source, false)); }
            catch (Exception ex) when (ex is not OutOfMemoryException) { asset = null; }
            if (_formulaEdit == edit && Current && _attached && _view.IsVisible && _editor.TextArea.IsKeyboardFocused)
                ShowFormulaTip(edit, asset);
        }

        private void ShowFormulaTip(FormulaEdit edit, ChatSvg? asset)
        {
            if (AdornerLayer.GetAdornerLayer(_view) is not { } layer) return;
            var tip = edit.Tip = new MarkdownFormulaTip(_view, layer, edit.Source);
            tip.Move(edit.Start, edit.End, edit.Caret);
            tip.Show(asset);
        }
    }
}

// This surface is outside the document's measure, selection and hit-test paths.
internal sealed class MarkdownFormulaTip : Adorner
{
    private const double PreviewScale = 20 / (10 * 72d / 72.27);
    private const double RowGap = 5;
    private const double ProseRow = 27;
    private readonly TextView _view;
    private readonly AdornerLayer _layer;
    private ChatSvg? _asset;
    private DrawingGroup? _drawing;
    private double _available;
    private Size _content;
    private int _start, _end, _caret;
    internal string Source { get; }
    internal Rect PreviewBounds { get; private set; } = Rect.Empty;
    internal bool HasFormula => _asset != null;

    internal MarkdownFormulaTip(TextView view, AdornerLayer layer, string source) : base(view)
    {
        _view = view;
        _layer = layer;
        Source = source;
        IsHitTestVisible = false;
        ClipToBounds = true;
    }

    internal void Move(int start, int end, int caret)
    {
        _start = start;
        _end = end;
        _caret = caret;
        InvalidateVisual();
    }

    internal void Show(ChatSvg? asset)
    {
        _asset = asset;
        _layer.Add(this);
        ThemeManager.Changed += ChangeTheme;
    }

    internal void Hide()
    {
        ThemeManager.Changed -= ChangeTheme;
        _layer.Remove(this);
    }

    private void ChangeTheme(object? sender, EventArgs args)
    {
        _drawing = null;
        InvalidateVisual();
    }

    // Reuse the document's frozen TeX outlines. A long preview needs one
    // drawing, independent of the number of legal break positions.
    private void BuildDrawing(double available)
    {
        _available = available;
        _drawing = new DrawingGroup();
        var ink = (Brush)_view.FindResource(ThemeManager.Current.IsDark ? "Ink" : "EditorBackground");
        using (var dc = _drawing.Open())
        {
            if (_asset is not { } svg)
            {
                var label = new FormattedText("公式暂时无法排版", CultureInfo.CurrentUICulture,
                    FlowDirection.LeftToRight, new Typeface(TextElement.GetFontFamily(_view), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal),
                    13, ink, VisualTreeHelper.GetDpi(this).PixelsPerDip);
                dc.DrawText(label, default);
                _content = new Size(label.Width, label.Height);
            }
            else
            {
                const double scale = PreviewScale;
                var height = Math.Max(1, svg.Bounds.Height * scale);
                double x = 0, y = 0, width = 0;
                void Piece(Geometry paths, double left, double advance)
                {
                    if (x > 0 && x + advance > available)
                    {
                        x = 0;
                        y += height + RowGap;
                    }
                    dc.PushTransform(new MatrixTransform(scale, 0, 0, scale, x - left * scale, y - svg.Bounds.Y * scale));
                    dc.DrawGeometry(ink, null, paths);
                    dc.Pop();
                    x += advance;
                    width = Math.Max(width, x);
                }
                if (svg.Bounds.Width * scale > available && svg.InlineSlices.Count > 1)
                    foreach (var slice in svg.InlineSlices) Piece(slice.Geometry, slice.Left, slice.Width * scale);
                else Piece(svg.Geometry, svg.Bounds.X, svg.Bounds.Width * scale);
                _content = new Size(Math.Max(1, width), y + height);
            }
        }
        _drawing.Freeze();
    }

    // Reserve the full height of every occupied row, including continuations
    // and inline objects. Only inspect lines already laid out for this frame.
    private double FreeSpaceStart(double y, double height)
    {
        var edge = 4d;
        var visible = _view.VisualLines;
        for (var i = 0; i < visible.Count; i++)
        {
            var line = visible[i];
            var row = line.VisualTop - _view.VerticalOffset;
            if (row >= y + height) break;
            if (row + line.Height <= y) continue;
            var rows = line.TextLines;
            for (var j = 0; j < rows.Count && row < y + height; j++)
            {
                var text = rows[j];
                row += text.Height;
                if (row > y && text.Width > 0)
                    edge = Math.Max(edge, text.Start + text.Width - _view.HorizontalOffset + 12);
            }
        }
        return edge;
    }

    // Reflow a long preview beside the next paragraph only if all slices
    // fit at full scale. Do not create a second drawing to try this layout.
    private double PreviewWidth(Size size, double y, double searchDistance)
    {
        var full = size.Width - 28;
        if (_asset is not { InlineSlices.Count: > 1 } svg || svg.Bounds.Width * PreviewScale <= full)
            return full;
        var row = Math.Max(1, svg.Bounds.Height * PreviewScale);
        var minRows = Math.Ceiling(svg.Bounds.Width * PreviewScale / full);
        var minHeight = minRows * (row + RowGap) - RowGap + 12;
        for (var gap = 0d; gap <= searchDistance; gap += ProseRow)
        {
            var side = FreeSpaceStart(y + gap, minHeight);
            if (side <= 4) return full;
            var width = Math.Floor(size.Width - side - 24);
            if (width < Math.Max(200, full * .4)) continue;
            var height = row;
            var x = 0d;
            for (var i = 0; i < svg.InlineSlices.Count; i++)
            {
                var advance = svg.InlineSlices[i].Width * PreviewScale;
                if (advance > width) return full;
                if (x + advance > width)
                {
                    x = 0;
                    height += row + RowGap;
                }
                x += advance;
            }
            if (height <= size.Height / 2 - 24 && y + gap + height + 16 <= size.Height &&
                FreeSpaceStart(y + gap, height + 12) <= side) return width;
        }
        return full;
    }

    protected override void OnRender(DrawingContext dc)
    {
        PreviewBounds = Rect.Empty;
        var size = _view.RenderSize;
        var doc = _view.Document;
        if (size.Width < 40 || size.Height < 54 || doc == null || !_view.VisualLinesValid ||
            _end > doc.TextLength || _view.GetVisualLine(doc.GetLineByOffset(_caret).LineNumber) is not { } line) return;
        var first = line.FirstDocumentLine.Offset;
        // Use the actual source rows. A long formula can extend beyond the
        // viewport; positioning its tip must not materialize offscreen lines.
        var opening = _start >= first ? line : _view.GetVisualLine(doc.GetLineByOffset(_start).LineNumber);
        var closing = _end <= line.LastDocumentLine.EndOffset ? line : _view.GetVisualLine(doc.GetLineByOffset(_end).LineNumber);
        Point At(VisualLine row, int offset, VisualYPosition y) =>
            row.GetVisualPosition(row.GetVisualColumn(offset - row.FirstDocumentLine.Offset), y) - _view.ScrollOffset;
        var top = At(line, _caret, VisualYPosition.TextTop);
        var bottom = At(line, _caret, VisualYPosition.TextBottom);
        if (bottom.Y <= 0 || top.Y >= size.Height) return;
        var left = opening == null ? new Point() : At(opening, _start, VisualYPosition.LineTop);
        var right = closing == null ? new Point(0, size.Height) : At(closing, _end, VisualYPosition.LineBottom);
        // A font or scrollbar change can push the prose after the closing
        // delimiter onto its own row. Keep the next paragraph in range.
        var continuation = closing == null ? 0 : closing.VisualTop + closing.Height - _view.VerticalOffset - right.Y;
        var searchDistance = 2 * ProseRow + Math.Clamp(Math.Round(continuation), 0, 2 * ProseRow);
        var available = PreviewWidth(size, right.Y + 3, searchDistance);
        if (_drawing == null || _available != available) BuildDrawing(available);
        var zoom = Math.Min(1, Math.Min(available / _content.Width, (size.Height / 2 - 24) / _content.Height));
        // Multiplying back after scale-to-fit can exceed the limit by one ULP.
        var w = Math.Min(_content.Width * zoom, available) + 20;
        var h = _content.Height * zoom + 12;
        var center = opening == line && closing == line &&
            line.GetTextLine(line.GetVisualColumn(_start - first), false) ==
            line.GetTextLine(line.GetVisualColumn(_end - first), false)
            ? (left.X + right.X) / 2 : top.X;
        var x = Math.Clamp(center - w / 2, 4, Math.Max(4, size.Width - w - 4));
        // Keep all wrapped source rows clear before falling back to the
        // actual caret row when the source itself fills the viewport.
        var y = right.Y + 3;
        if (y + h > size.Height - 4) y = left.Y - 3 - h;
        if (y < 4) y = bottom.Y + 3 + h <= size.Height - 4 ? bottom.Y + 3 : top.Y - 3 - h;
        bool TryPlace(double candidate)
        {
            if (candidate < 4 || candidate + h > size.Height - 4) return false;
            var side = FreeSpaceStart(candidate, h);
            if (side + w > size.Width - 4) return false;
            (x, y) = (Math.Max(side, x), candidate);
            return true;
        }
        // Prefer the end of a short line. Near the bottom keep the tip
        // above the source.
        if (!(opening == closing && line.TextLines.Count == 1 && y > top.Y && TryPlace((top.Y + bottom.Y - h) / 2)) &&
            !TryPlace(y) && !TryPlace(left.Y - 3 - h))
        {
            for (var gap = ProseRow; gap <= searchDistance; gap += ProseRow)
                if (TryPlace(right.Y + 3 + gap) || TryPlace(left.Y - 3 - h - gap)) break;
        }
        if (y < 0) return;
        PreviewBounds = new Rect(x, y, w, h);
        dc.DrawRoundedRectangle((Brush)_view.FindResource(ThemeManager.Current.IsDark ? "SidebarBackground" : "Ink"),
            new Pen((Brush)_view.FindResource("Guide"), 1), PreviewBounds, 5, 5);
        dc.PushTransform(new MatrixTransform(zoom, 0, 0, zoom, x + 10, y + 6));
        dc.DrawDrawing(_drawing);
        dc.Pop();
    }
}
