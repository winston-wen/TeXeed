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
        double Opacity, Brush? Brush, TextDecorationCollection? Decorations, bool InlineCode);
    private sealed record GridGlyph(DrawingGroup Drawing, double Height, double Baseline);

    private GridGlyph GetGridGlyph(string text, int cells, double cellWidth, TextRunProperties properties, TextView view, bool inlineCode)
    {
        var brush = properties.ForegroundBrush;
        var solid = brush as SolidColorBrush;
        var decorations = properties.TextDecorations is { Count: > 0 } ? properties.TextDecorations : null;
        var cacheable = (solid is not null || brush.IsFrozen) && (decorations is null || decorations.IsFrozen);
        var culture = properties.CultureInfo ?? CultureInfo.CurrentUICulture;
        var dpi = VisualTreeHelper.GetDpi(view).PixelsPerDip;
        var key = new GridGlyphKey(text, cells, cellWidth, properties.Typeface, properties.FontRenderingEmSize,
            culture.Name, dpi, solid?.Color, brush.Opacity, solid is null ? brush : null, decorations, inlineCode);
        if (cacheable && _gridGlyphs.TryGetValue(key, out var cached)) return cached;

        // Own the drawing resources; freezing a cached drawing must never freeze a
        // brush supplied by the editor or a highlighting rule.
        var foreground = brush.CloneCurrentValue();
        var glyph = inlineCode && decorations == null && text is [>= '!' and <= '~']
            ? TryInlineGlyph(text[0], properties.Typeface, properties.FontRenderingEmSize, dpi, cellWidth, foreground)
            : null;
        glyph ??= ShapeGridGlyph(text, cells, cellWidth, properties, culture, dpi, foreground, decorations);
        if (cacheable && glyph.Drawing.IsFrozen)
        {
            // Bound retained glyphs across documents, font choices and zoom/DPI changes.
            if (_gridGlyphs.Count >= 4096) _gridGlyphs.Clear();
            _gridGlyphs[key] = glyph;
        }
        return glyph;
    }

    // A wrapped identifier is already split into independent graphemes. For a
    // single half-width glyph we can skip paragraph layout and outline construction.
    private static GridGlyph? TryInlineGlyph(char value, Typeface face, double size, double dpi, double width, Brush foreground)
    {
        if (!face.TryGetGlyphTypeface(out var font) || font.Symbol ||
            !font.CharacterToGlyphMap.TryGetValue(value, out var index) || index == 0 ||
            Math.Abs(font.AdvanceWidths[index] * size - width) > .001 ||
            font.LeftSideBearings[index] < 0 || font.RightSideBearings[index] < 0)
            return null;
        var baseline = font.Baseline * size;
        var height = font.Height * size;
        var run = new GlyphRun(font, 0, false, size, (float)dpi, [index], new Point(0, baseline),
            [width], null, null, null, null, null, null);
        var ink = run.ComputeInkBoundingBox();
        if (ink.Top < -baseline || ink.Bottom > height - baseline) return null;
        var drawing = new DrawingGroup();
        using (var context = drawing.Open()) context.DrawGlyphRun(foreground, run);
        if (drawing.CanFreeze) drawing.Freeze();
        return new GridGlyph(drawing, height, baseline);
    }

    private static GridGlyph ShapeGridGlyph(string text, int cells, double cellWidth, TextRunProperties properties,
        CultureInfo culture, double dpi, Brush foreground, TextDecorationCollection? decorations)
    {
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
        return new GridGlyph(drawing, height, shaped.Baseline + top);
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

    private const double MarkdownLineHeight = 27, MarkdownBaseline = 20;

    internal sealed class FixedGridRun : TextEmbeddedObject
    {
        private readonly GridGlyph? _glyph;
        // Keep one reference per run. Only a cold emoji needs mutable drawing state.
        private sealed record PendingSprite(DrawingGroup Drawing, Task Load);
        private readonly object? _sprite;
        internal Task? SpriteLoad => (_sprite as PendingSprite)?.Load;
        private readonly int _length;
        private readonly TextRunProperties _properties;
        private readonly double _width, _height, _baseline;
        private readonly bool _whitespace, _inlineCode;
        private readonly LineBreakCondition _before, _after;

        public FixedGridRun(LatexEditor editor, string text, int cells, double cellWidth, TextRunProperties properties, TextView view, bool inlineCode = false)
        {
            _inlineCode = inlineCode;
            _length = inlineCode ? text.Length : cells;
            _properties = properties;
            _width = cells * cellWidth;
            _whitespace = string.IsNullOrWhiteSpace(text);
            // Give CJK boundaries the same priority as spaces. Keep a fallback
            // inside overlong identifiers without preferring breaks inside words.
            _before = _after = LineBreakCondition.BreakPossible;
            if (_inlineCode || _whitespace) _after = LineBreakCondition.BreakDesired;
            else if ("，。！？、：；）】》〉」』”’％…".Contains(text[0]))
            {
                _before = LineBreakCondition.BreakRestrained;
                _after = LineBreakCondition.BreakDesired;
            }
            else if ("（【《〈「『“‘".Contains(text[0]))
            {
                _before = LineBreakCondition.BreakDesired;
                _after = LineBreakCondition.BreakRestrained;
            }
            else if (cells == 2) _before = _after = LineBreakCondition.BreakDesired;
            if (_whitespace)
            {
                _height = view.DefaultLineHeight;
                _baseline = view.DefaultBaseline;
                return;
            }
            _glyph = editor.GetGridGlyph(text, cells, cellWidth, properties, view, inlineCode);
            _height = _glyph.Height;
            _baseline = _glyph.Baseline;
            if (!FixedGridUnicode.MayHaveEmoji(text)) return;
            var ready = EmojiSprite.PrepareAsync(text);
            if (ready.IsCompletedSuccessfully) _sprite = EmojiSprite.BitmapFor(text);
            else
            {
                // The line owns this drawing. Replacing its contents preserves
                // wrapping and caret positions even if the line is already visible.
                var drawing = new DrawingGroup();
                drawing.Children.Add(_glyph.Drawing);
                _sprite = new PendingSprite(drawing, FinishImageAsync(ready, text, drawing));
            }
        }

        private async Task FinishImageAsync(Task ready, string text, DrawingGroup drawing)
        {
            try
            {
                await ready;
                if (EmojiSprite.BitmapFor(text) is not { } image || drawing.IsFrozen) return;
                using var context = drawing.Open();
                DrawSprite(context, image);
            }
            catch (Exception ex) when (ex is not OutOfMemoryException)
            {
                System.Diagnostics.Trace.TraceWarning("Emoji sprite unavailable: {0}", ex.Message);
            }
        }

        private void DrawSprite(DrawingContext context, ImageSource image)
        {
            var size = Math.Min(_width, _height);
            context.DrawImage(image, new Rect((_width - size) / 2, (_height - size) / 2, size, size));
        }

        public override LineBreakCondition BreakBefore => _before;
        public override LineBreakCondition BreakAfter => _after;
        public override bool HasFixedSize => true;
        public override CharacterBufferReference CharacterBufferReference => new();
        public override int Length => _length;
        public override TextRunProperties Properties => _properties;
        // Keep the original glyph metrics for drawing. Only the outer Markdown
        // row takes the additional leading, including rows made entirely of code.
        internal TextEmbeddedObjectMetrics GlyphMetrics => new(_width, _height, _baseline);
        // Match the centered text run used before the span needs grid wrapping.
        private double Lift => _inlineCode ? _properties.FontRenderingEmSize / 15 : 0;
        public override TextEmbeddedObjectMetrics Format(double remainingParagraphWidth)
        {
            if (!_inlineCode) return GlyphMetrics;
            var baseline = Math.Max(MarkdownBaseline, _baseline + Lift);
            return new(_width, baseline + Math.Max(MarkdownLineHeight - MarkdownBaseline, _height - _baseline - Lift), baseline);
        }
        public override Rect ComputeBoundingBox(bool rightToLeft, bool sideways) => new(0, -_baseline - Lift, _width, _height);

        public override void Draw(DrawingContext drawingContext, Point origin, bool rightToLeft, bool sideways)
        {
            if (_glyph is null) return;
            drawingContext.PushTransform(new TranslateTransform(origin.X, origin.Y - _baseline - Lift));
            if (_sprite is ImageSource image) DrawSprite(drawingContext, image);
            else drawingContext.DrawDrawing((_sprite as PendingSprite)?.Drawing ?? _glyph.Drawing);
            drawingContext.Pop();
        }
    }
}
