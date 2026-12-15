using System.Globalization;
using System.Windows.Input;

namespace TeXeed.App.Controls;

// Source offsets stay relative to one physical line or one unescaped cell.
internal readonly record struct MarkdownEmphasis(string Text, int Start, int End)
{
    internal static MarkdownEmphasis Toggle(string text, int start, int end, Key key, bool segment = false)
    {
        var original = new MarkdownEmphasis(text, start, end);
        bool caret = start == end;
        if (caret && segment) return original;
        var marker = key == Key.B ? "**" : "*";
        var kind = key == Key.B ? MarkdownInlineKind.Bold : MarkdownInlineKind.Italic;
        var count = marker.Length;
        // Keep a leading list marker or thematic break out of the inline parser.
        ReadOnlySpan<MarkdownInlineDecoration> inline = text.AsSpan().IndexOfAny("*_[`$\\:@<.") < 0
            ? [] : MarkdownDocumentLayout.Parse("x " + text).Inlines;
        foreach (var item in inline)
        {
            var left = item.Start - 2;
            var right = item.End - 2;
            if (left < 0) continue;
            if (item.Kind is MarkdownInlineKind.Math or MarkdownInlineKind.Code or MarkdownInlineKind.Image ||
                item.Kind == MarkdownInlineKind.Hidden ||
                item.Kind == MarkdownInlineKind.Link && (item.RevealStart < 2 || text[item.RevealStart - 2] == '<'))
            {
                if (item.Kind is MarkdownInlineKind.Code or MarkdownInlineKind.Link && item.RevealStart >= 2)
                {
                    left = item.RevealStart - 2;
                    right = left + item.RevealLength;
                }
                if (start > left && start < right || end > left && end < right) return original;
                if (caret && item.Kind == MarkdownInlineKind.Link && (start == left || start == right)) return original;
            }
        }

        if (caret && start >= count && end + count <= text.Length &&
            text.AsSpan(start - count, 2 * count).SequenceEqual(marker + marker) &&
            (start == count || text[start - count - 1] != '*') && (end + count == text.Length || text[end + count] != '*'))
            return new(text.Remove(start - count, 2 * count), start - count, start - count);

        // Match the parsed delimiter count. In particular **word** is not
        // already italic, and removing bold from ***word*** keeps italics.
        foreach (var item in inline)
        {
            if (item.Kind != kind) continue;
            var left = item.Start - 2;
            var right = item.End - 2;
            var open = left - count;
            var close = right + count;
            if (open < 0 || close > text.Length || text[open] is not ('*' or '_') ||
                !text.AsSpan(open, count).SequenceEqual(text.AsSpan(right, count))) continue;
            if (start < open || end > close) continue;
            if (caret && (start < left || start > right)) continue;
            var from = Math.Clamp(start, left, right) - count;
            var to = Math.Clamp(end, left, right) - count;
            return new(text.Remove(right, count).Remove(open, count), from, to);
        }

        int first = start, last = end;
        if (caret)
        {
            (first, last) = Word(text, start);
        }
        else
        {
            while (first < last && char.IsWhiteSpace(text[first])) first++;
            while (last > first && char.IsWhiteSpace(text[last - 1])) last--;
            if (first == last) return original;
        }
        string value = text.Insert(last, marker).Insert(first, marker);
        return caret ? new(value, start + count, start + count)
            : new(value, first + count, last + count);
    }

    // A CJK run next to a Latin identifier is a separate word. Never split
    // a combining sequence or a surrogate pair while walking the word.
    private static (int Start, int End) Word(string text, int offset)
    {
        var boundaries = StringInfo.ParseCombiningCharacters(text);
        var index = Array.BinarySearch(boundaries, offset);
        if (index < 0) index = ~index;
        int Group(int i)
        {
            if ((uint)i >= boundaries.Length) return 0;
            var at = boundaries[i];
            if (text[at] == '_') return 1;
            if (!char.IsLetterOrDigit(text, at)) return 0;
            var code = char.ConvertToUtf32(text, at);
            return code is >= 0x2e80 and <= 0x9fff or >= 0xf900 and <= 0xfaff or >= 0x20000 and <= 0x323af ? 2 : 1;
        }
        var group = Group(index);
        if (group == 0) group = Group(index - 1);
        if (group == 0) return (offset, offset);
        int first = index, last = index;
        while (Group(first - 1) == group) first--;
        while (Group(last) == group) last++;
        return (boundaries[first], last == boundaries.Length ? text.Length : boundaries[last]);
    }
}
