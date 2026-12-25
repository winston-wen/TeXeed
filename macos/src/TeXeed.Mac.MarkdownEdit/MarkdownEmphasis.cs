using System.Globalization;
using System.Text.RegularExpressions;

namespace TeXeed.App.Controls;

internal enum EmphasisKey { B = 3, I, U }

// Source offsets stay relative to one physical line or one unescaped cell.
internal readonly partial record struct MarkdownEmphasis(string Text, int Start, int End)
{
    [GeneratedRegex(@"^[ \t]*(?:>[ \t]*)*(?:(?:[-+*]|\d{1,9}[.)])[ \t]+(?:\[[ xX]\][ \t]+)?)?(?:#{1,6}[ \t]+)?")]
    private static partial Regex EmphasisPrefix();

    internal static MarkdownEmphasis Line(string text, int start, int end, EmphasisKey key, bool segment)
    {
        var prefix = EmphasisPrefix().Match(text).Length;
        if (end < prefix) return new(text, start, end);
        var edit = Toggle(text[prefix..], Math.Max(0, start - prefix), end - prefix, key, segment);
        return new(text[..prefix] + edit.Text, prefix + edit.Start, prefix + edit.End);
    }

    internal static MarkdownEmphasis Toggle(string text, int start, int end, EmphasisKey key, bool segment = false)
    {
        var original = new MarkdownEmphasis(text, start, end);
        bool caret = start == end;
        if (caret && segment) return original;
        var (marker, closing, kind) = key switch
        {
            EmphasisKey.B => ("**", "**", MarkdownInlineKind.Bold),
            EmphasisKey.I => ("*", "*", MarkdownInlineKind.Italic),
            EmphasisKey.U => ("<u>", "</u>", MarkdownInlineKind.Underline),
            _ => throw new ArgumentOutOfRangeException(nameof(key))
        };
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

        if (caret && start >= count && end + closing.Length <= text.Length &&
            text.AsSpan(start - count, count).SequenceEqual(marker) && text.AsSpan(end).StartsWith(closing) &&
            (key == EmphasisKey.U || (start == count || text[start - count - 1] != '*') &&
                (end + count == text.Length || text[end + count] != '*')))
            return new(text.Remove(start - count, count + closing.Length), start - count, start - count);

        // Match the parsed delimiter count. In particular **word** is not
        // already italic, and removing bold from ***word*** keeps italics.
        foreach (var item in inline)
        {
            if (item.Kind != kind) continue;
            var left = item.Start - 2;
            var right = item.End - 2;
            var open = left - count;
            var close = right + closing.Length;
            if (open < 0 || close > text.Length) continue;
            if (key == EmphasisKey.U)
            {
                if (!text.AsSpan(open).StartsWith(marker) || !text.AsSpan(right).StartsWith(closing)) continue;
            }
            else if (text[open] is not ('*' or '_') ||
                !text.AsSpan(open, count).SequenceEqual(text.AsSpan(right, count))) continue;
            if (start < open || end > close) continue;
            if (caret && (start < left || start > right)) continue;
            var from = Math.Clamp(start, left, right) - count;
            var to = Math.Clamp(end, left, right) - count;
            return new(text.Remove(right, closing.Length).Remove(open, count), from, to);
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
        if (key == EmphasisKey.U && !caret)
        {
            // If the selection crosses an existing pair, keep its unselected
            // text underlined and never leave a dangling or nested delimiter.
            int left = first, right = last, removed = 0, from = first, to = last;
            foreach (var item in inline)
            {
                if (item.Kind != MarkdownInlineKind.Underline) continue;
                var open = item.Start - 2 - count;
                var close = item.End - 2;
                if (open >= last || close + closing.Length <= first) continue;
                left = Math.Min(left, open);
                right = Math.Max(right, close + closing.Length);
                if (first > open) from -= count;
                if (last > open) to -= count;
                if (last > close) to -= closing.Length;
                text = text.Remove(close - removed, closing.Length).Remove(open - removed, count);
                removed += count + closing.Length;
            }
            if (removed != 0)
                return new(text.Insert(right - removed, closing).Insert(left, marker), from + count, to + count);
        }
        string value = text.Insert(last, closing).Insert(first, marker);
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
