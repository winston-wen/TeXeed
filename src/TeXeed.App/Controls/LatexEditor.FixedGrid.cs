using System.Globalization;
using System.Text;
using System.Windows;
using System.Windows.Documents;
using System.Windows.Media;
using System.Windows.Media.TextFormatting;
using ICSharpCode.AvalonEdit.Document;
using ICSharpCode.AvalonEdit.Folding;
using ICSharpCode.AvalonEdit.Rendering;

namespace TeXeed.App.Controls;

public sealed partial class LatexEditor
{
    // Cache shaped graphemes, not document lines: scrolling/jumping can reuse glyphs
    // while each visual line keeps its own highlighting, selection and caret mapping.
    private readonly Dictionary<GridGlyphKey, GridGlyph> _gridGlyphs = [];
    private readonly record struct GridGlyphKey(string Text, int Cells, double CellWidth,
        Typeface Typeface, double Size, string Culture, double Dpi, Color? Color,
        double Opacity, Brush? Brush, TextDecorationCollection? Decorations);
    private sealed record GridGlyph(DrawingGroup Drawing, double Height, double Baseline);

    private GridGlyph GetGridGlyph(string text, int cells, double cellWidth, TextRunProperties properties, TextView view)
    {
        var brush = properties.ForegroundBrush;
        var solid = brush as SolidColorBrush;
        var decorations = properties.TextDecorations is { Count: > 0 } ? properties.TextDecorations : null;
        var cacheable = (solid is not null || brush.IsFrozen) && (decorations is null || decorations.IsFrozen);
        var culture = properties.CultureInfo ?? CultureInfo.CurrentUICulture;
        var dpi = VisualTreeHelper.GetDpi(view).PixelsPerDip;
        var key = new GridGlyphKey(text, cells, cellWidth, properties.Typeface, properties.FontRenderingEmSize,
            culture.Name, dpi, solid?.Color, brush.Opacity, solid is null ? brush : null, decorations);
        if (cacheable && _gridGlyphs.TryGetValue(key, out var cached)) return cached;

        // Own the drawing resources; freezing a cached drawing must never freeze a
        // brush supplied by the editor or a highlighting rule.
        var foreground = brush.CloneCurrentValue();
        var shaped = new FormattedText(text, culture, FlowDirection.LeftToRight,
            properties.Typeface, properties.FontRenderingEmSize, foreground, dpi);
        if (decorations is not null) shaped.SetTextDecorations(decorations.CloneCurrentValue());
        var ink = shaped.BuildGeometry(new Point()).Bounds;
        var inkLeft = ink.IsEmpty ? 0 : Math.Min(0, ink.Left);
        var inkRight = ink.IsEmpty ? shaped.WidthIncludingTrailingWhitespace : Math.Max(shaped.WidthIncludingTrailingWhitespace, ink.Right);
        var naturalWidth = Math.Max(0.001, inkRight - inkLeft);
        var width = cells * cellWidth;
        var scale = Math.Min(1, width / naturalWidth);
        var left = (width - naturalWidth * scale) / 2 - inkLeft * scale;
        var top = ink.IsEmpty ? 0 : -Math.Min(0, ink.Top);
        var height = Math.Max(shaped.Height, ink.IsEmpty ? 0 : ink.Bottom) + top;
        var drawing = new DrawingGroup();
        using (var context = drawing.Open())
        {
            context.PushClip(new RectangleGeometry(new Rect(0, 0, width, height)));
            context.PushTransform(new TranslateTransform(left, top));
            context.PushTransform(new ScaleTransform(scale, 1));
            context.DrawText(shaped, new Point());
        }
        if (drawing.CanFreeze) drawing.Freeze();
        var glyph = new GridGlyph(drawing, height, shaped.Baseline + top);
        if (cacheable && drawing.IsFrozen)
        {
            // Bound retained glyphs across documents, font choices and zoom/DPI changes.
            if (_gridGlyphs.Count >= 4096) _gridGlyphs.Clear();
            _gridGlyphs[key] = glyph;
        }
        return glyph;
    }

    /// <summary>The width of a half-width editing cell, in device-independent pixels.</summary>
    public double GridCellWidth => FontSize / 2;

    /// <summary>Returns the zero-based grid column, expanding tabs and keeping graphemes intact.</summary>
    public int GetGridColumn(int offset)
    {
        if (Document is null) return 0;
        offset = Math.Clamp(offset, 0, Document.TextLength);
        var line = Document.GetLineByOffset(offset);
        var text = Document.GetText(line);
        var column = 0;
        for (var index = 0; index < text.Length && line.Offset + index < offset;)
        {
            var length = StringInfo.GetNextTextElementLength(text, index);
            if (line.Offset + index + length > offset) break;
            column += FixedGridUnicode.CellCount(text.AsSpan(index, length), column, Options.IndentationSize);
            index += length;
        }
        return column;
    }

    /// <summary>Maps a zero-based grid column to a whole-grapheme document boundary.</summary>
    public int GetOffsetAtGridColumn(int lineNumber, int column)
    {
        if (Document is null) return 0;
        var line = Document.GetLineByNumber(Math.Clamp(lineNumber, 1, Document.LineCount));
        var text = Document.GetText(line);
        var current = 0;
        for (var index = 0; index < text.Length;)
        {
            var length = StringInfo.GetNextTextElementLength(text, index);
            var next = current + FixedGridUnicode.CellCount(text.AsSpan(index, length), current, Options.IndentationSize);
            if (column < next) return line.Offset + index;
            current = next;
            index += length;
        }
        return line.EndOffset;
    }

    private void InitializeFixedGrid()
    {
        var generators = TextArea.TextView.ElementGenerators;
        if (generators.OfType<FixedGridGenerator>().Any()) return;
        var index = 0;
        // Folding owns hidden ranges; all ordinary text (including tabs) uses our grid.
        while (index < generators.Count && generators[index] is FoldingElementGenerator) index++;
        generators.Insert(index, new FixedGridGenerator(this));
    }

    private sealed class FixedGridGenerator(LatexEditor editor) : VisualLineElementGenerator
    {
        private DocumentLine? _line;
        private string _text = "";
        private int[] _starts = [], _widths = [];

        public override void StartGeneration(ITextRunConstructionContext context)
        {
            base.StartGeneration(context);
            _line = null;
        }

        public override int GetFirstInterestedOffset(int startOffset)
            => startOffset < CurrentContext.VisualLine.LastDocumentLine.EndOffset ? startOffset : -1;

        public override VisualLineElement ConstructElement(int offset)
        {
            var line = CurrentContext.Document.GetLineByOffset(offset);
            if (!ReferenceEquals(_line, line))
            {
                _line = line;
                _text = CurrentContext.Document.GetText(line);
                _starts = StringInfo.ParseCombiningCharacters(_text);
                _widths = new int[_starts.Length];
                var column = 0;
                for (var i = 0; i < _starts.Length; i++)
                {
                    var end = i + 1 < _starts.Length ? _starts[i + 1] : _text.Length;
                    _widths[i] = FixedGridUnicode.CellCount(_text.AsSpan(_starts[i], end - _starts[i]), column, editor.Options.IndentationSize);
                    column += _widths[i];
                }
            }
            var start = offset - line.Offset;
            var item = Array.BinarySearch(_starts, start);
            if (item < 0) item = Math.Max(0, ~item - 1);
            var endOffset = item + 1 < _starts.Length ? _starts[item + 1] : _text.Length;
            return new FixedGridElement(editor, CurrentContext.VisualLine, _text[start..endOffset], _widths[item], editor.GridCellWidth);
        }
    }

    private sealed class FixedGridElement(LatexEditor editor, VisualLine line, string text, int cells, double cellWidth)
        : VisualLineElement(cells, text.Length)
    {
        public override TextRun CreateTextRun(int startVisualColumn, ITextRunConstructionContext context)
            => new FixedGridRun(editor, text, VisualLength, cellWidth, TextRunProperties, context.TextView);

        public override bool IsWhitespace(int visualColumn) => string.IsNullOrWhiteSpace(text);

        public override int GetNextCaretPosition(int visualColumn, LogicalDirection direction, CaretPositioningMode mode)
        {
            // Backspace normally asks for EveryCodepoint; a grid cell still represents
            // a whole grapheme, so never leave a dangling accent, surrogate or ZWJ.
            if (mode is CaretPositioningMode.Normal or CaretPositioningMode.EveryCodepoint)
                return base.GetNextCaretPosition(visualColumn, direction, mode);
            // Object boundaries must not turn Ctrl+Left/Right into single-character movement.
            var start = line.StartOffset + RelativeTextOffset;
            var end = start + DocumentLength;
            var offset = visualColumn < VisualColumn ? start - 1
                : visualColumn >= VisualColumn + VisualLength ? end : start;
            var next = TextUtilities.GetNextCaretPosition(line.Document, offset, direction, mode);
            if (next < start || next > end) return -1;
            if (next == start) return VisualColumn;
            return VisualColumn + VisualLength;
        }
    }

    private sealed class FixedGridRun : TextEmbeddedObject
    {
        private readonly GridGlyph? _glyph;
        private readonly ImageSource? _emoji;
        private readonly int _length;
        private readonly TextRunProperties _properties;
        private readonly double _width, _height, _baseline;
        private readonly bool _whitespace;

        public FixedGridRun(LatexEditor editor, string text, int cells, double cellWidth, TextRunProperties properties, TextView view)
        {
            _length = cells;
            _properties = properties;
            _width = cells * cellWidth;
            _whitespace = string.IsNullOrWhiteSpace(text);
            if (_whitespace)
            {
                _height = view.DefaultLineHeight;
                _baseline = view.DefaultBaseline;
                return;
            }
            _glyph = editor.GetGridGlyph(text, cells, cellWidth, properties, view);
            _height = _glyph.Height;
            _baseline = _glyph.Baseline;
            foreach (var c in text)
                if (char.IsSurrogate(c) || c == '\uFE0F' || c == '\u20E3' || c is >= '\u2000' and <= '\u32FF')
                { _emoji = EmojiSprite.BitmapFor(text); break; }
        }

        public override LineBreakCondition BreakBefore => LineBreakCondition.BreakPossible;
        public override LineBreakCondition BreakAfter => _whitespace ? LineBreakCondition.BreakDesired : LineBreakCondition.BreakPossible;
        public override bool HasFixedSize => true;
        public override CharacterBufferReference CharacterBufferReference => new();
        public override int Length => _length;
        public override TextRunProperties Properties => _properties;
        public override TextEmbeddedObjectMetrics Format(double remainingParagraphWidth) => new(_width, _height, _baseline);
        public override Rect ComputeBoundingBox(bool rightToLeft, bool sideways) => new(0, -_baseline, _width, _height);

        public override void Draw(DrawingContext drawingContext, Point origin, bool rightToLeft, bool sideways)
        {
            if (_glyph is null) return;
            drawingContext.PushTransform(new TranslateTransform(origin.X, origin.Y - _baseline));
            if (_emoji is null) drawingContext.DrawDrawing(_glyph.Drawing);
            else { var size = Math.Min(_width, _height); drawingContext.DrawImage(_emoji, new Rect((_width - size) / 2, (_height - size) / 2, size, size)); }
            drawingContext.Pop();
        }
    }
}
