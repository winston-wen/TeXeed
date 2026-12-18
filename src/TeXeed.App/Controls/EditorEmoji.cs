using System.Globalization;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.TextFormatting;
using ICSharpCode.AvalonEdit.Rendering;

namespace TeXeed.App.Controls;

// Match the entire grapheme, including flags, skin tones, keycaps and presentation selectors.
internal static class EditorEmoji
{
    internal static bool HasMarker(ReadOnlySpan<char> text)
    {
        foreach (var c in text)
            if (FixedGridUnicode.EmojiMarker(c)) return true;
        return false;
    }

    internal static int Next(ReadOnlySpan<char> text, out int length, out ImageSource? image)
    {
        length = 0;
        image = null;
        if (!HasMarker(text)) return -1;
        for (int i = 0; i < text.Length; i += length)
        {
            length = StringInfo.GetNextTextElementLength(text[i..]);
            var cluster = text.Slice(i, length);
            if (!FixedGridUnicode.MayHaveEmoji(cluster)) continue;
            image = EmojiSprite.BitmapFor(cluster.ToString());
            if (image != null) return i;
        }
        return -1;
    }
}

// Higher-priority generators retain ownership of links, formulas, code and revision atoms.
internal sealed class EmojiGenerator : VisualLineElementGenerator
{
    private int _next, _length, _end;
    private ImageSource? _image;

    public override void StartGeneration(ITextRunConstructionContext context)
    {
        base.StartGeneration(context);
        _next = _end = -1;
    }

    public override int GetFirstInterestedOffset(int startOffset)
    {
        var end = CurrentContext.VisualLine.LastDocumentLine.EndOffset;
        if (_end == end && (_next < 0 || startOffset <= _next)) return _next;
        _end = end;
        if (startOffset >= end) return _next = -1;
        var line = CurrentContext.GetText(startOffset, end - startOffset);
        var index = EditorEmoji.Next(line.Text.AsSpan(line.Offset, line.Count), out _length, out _image);
        return _next = index < 0 ? -1 : startOffset + index;
    }

    public override VisualLineElement ConstructElement(int offset) => new Element(_length, _image!);

    private sealed class Element(int length, ImageSource image) : VisualLineElement(1, length)
    {
        public override TextRun CreateTextRun(int startVisualColumn, ITextRunConstructionContext context)
            => new SpriteRun(TextRunProperties, image);
    }

    private sealed class SpriteRun(TextRunProperties properties, ImageSource image) : TextEmbeddedObject
    {
        private double Size => properties.FontRenderingEmSize;
        public override LineBreakCondition BreakBefore => LineBreakCondition.BreakPossible;
        public override LineBreakCondition BreakAfter => LineBreakCondition.BreakPossible;
        public override bool HasFixedSize => true;
        public override CharacterBufferReference CharacterBufferReference => new();
        public override int Length => 1;
        public override TextRunProperties Properties => properties;
        public override TextEmbeddedObjectMetrics Format(double remainingParagraphWidth) => new(Size, Size, Size * .84);
        public override Rect ComputeBoundingBox(bool rightToLeft, bool sideways) => new(0, -Size * .84, Size, Size);
        public override void Draw(DrawingContext context, Point origin, bool rightToLeft, bool sideways)
            => context.DrawImage(image, new Rect(origin.X, origin.Y - Size * .84, Size, Size));
    }
}
