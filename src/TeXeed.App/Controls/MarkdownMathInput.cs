using System.Text;
using Markdig.Syntax;
using Markdig.Syntax.Inlines;
using Markdig.Extensions.Mathematics;

namespace TeXeed.App.Controls;

public sealed partial class LatexEditor
{
    private bool InMarkdownMath()
    {
        var start = SelectionStart;
        if (_markdown?.MathAtSelection(start, SelectionLength) is bool known) return known;
        return MarkdownMathInput.Contains(Document.Text, start, SelectionLength);
    }

    private sealed partial class MarkdownPresentation
    {
        internal bool? MathAtSelection(int start, int length)
        {
            if (!Current) return null;
            var line = _document.GetLineByOffset(start);
            var info = LineAt(start);
            if (info?.Code == true || info?.Rich?.Decoration.Kind == MarkdownBlockKind.Code) return false;
            if (info?.Rich is { Decoration.Kind: MarkdownBlockKind.Math } block)
                return line != block.First && start + length <= block.Last.Offset + _document.GetText(block.Last).TrimEnd().Length - 2;
            if (InlineMathBody(start, out var left, out var right))
                return start >= left && start + length <= right;
            // Empty delimiters have no preview. Recheck the actual source for these.
            // Use the whole Markdown context for a continuation of a multi-line formula.
            if (start + length > line.EndOffset) return false;
            if (info != null)
                foreach (var item in info.Inlines)
                {
                    if (item.Kind == MarkdownInlineKind.Math && item.Start < info.LayoutOffset) return null;
                    if (item.Kind == MarkdownInlineKind.Code && start >= item.Start + info.OffsetDelta && start < item.End + info.OffsetDelta)
                        return false;
                }
            var text = _document.GetText(line);
            return text.AsSpan(0, start - line.Offset).IndexOfAny('$', '\\') >= 0 &&
                MarkdownMathInput.Contains(text, start - line.Offset, length);
        }
    }
}

internal static class MarkdownMathInput
{
    // Map the physical US key, including the two-character results of Shift+6 and Shift+-.
    internal static bool TryConvert(string text, out string converted)
    {
        StringBuilder? result = null;
        for (var i = 0; i < text.Length; i++)
        {
            var c = text[i];
            var mapped = c switch
            {
                '·' or '｀' => '\u0060',
                '￥' or '¥' => '$',
                '…' => '^', '—' => '_',
                '【' or '「' => '[', '】' or '」' => ']',
                '『' => '{', '』' => '}',
                '、' => '\\', '。' => '.', '《' => '<', '》' => '>',
                '“' or '”' => '"', '‘' or '’' => '\'',
                '　' => ' ',
                >= '！' and <= '／' or >= '：' and <= '＠' or >= '［' and <= '＿' or >= '｛' and <= '～'
                    => (char)(c - 0xfee0),
                _ => c
            };
            if (mapped != c) result ??= new StringBuilder(text.Length).Append(text, 0, i);
            result?.Append(mapped);
            if (c is '…' or '—' && i + 1 < text.Length && text[i + 1] == c) i++;
        }
        converted = result?.ToString() ?? text;
        return result != null;
    }

    internal static bool Contains(string source, int start, int length)
    {
        if (start <= 0 || start > source.Length - length) return false;
        if (source.AsSpan(0, start).IndexOfAny('$', '\\') < 0) return false;
        var end = start + length;
        var from = source.AsSpan(0, start).LastIndexOfAny('\r', '\n') + 1;
        var document = Markdig.Markdown.Parse(source, MarkdownDocumentLayout.Pipeline);
        foreach (var node in document.Descendants())
        {
            if (node.Span.Start >= start || node.Span.End < from) continue;
            if (node is DocumentFormulaBlock block && start <= block.Span.End)
                return start >= block.ContentStart && end <= block.ContentEnd;
            if (node is not (MathInline or CodeBlock or CodeInline or LinkInline)) continue;
            if (node.Span.End < start)
            {
                from = Math.Max(from, node.Span.End + 1);
                continue;
            }
            if (node is MathInline math)
                return start >= math.Span.Start + math.DelimiterCount && end <= math.Span.End + 1 - math.DelimiterCount;
            if (node is CodeBlock or CodeInline) return false;
        }

        // Empty and unfinished pairs have no syntax node. Stay on this line,
        // outside earlier complete formulas, escaped delimiters and code.
        var prefix = source.AsSpan(from, start - from);
        for (var i = 0; i < prefix.Length; i++)
        {
            if (prefix[i] == '\\')
            {
                if (++i < prefix.Length && prefix[i] is '(' or '[')
                {
                    var close = prefix[i] == '(' ? @"\)" : @"\]";
                    var at = prefix[(i + 1)..].IndexOf(close);
                    if (at < 0) return true;
                    i += at + 2;
                }
            }
            else if (prefix[i] == '$')
            {
                var marker = prefix[i..].StartsWith("$$") ? "$$" : "$";
                i += marker.Length - 1;
                var body = prefix[(i + 1)..];
                var next = body.IndexOf(marker);
                if (next >= 0 && body[..next].Trim().IsEmpty)
                {
                    i += next + marker.Length;
                    continue;
                }
                if (body.Trim().IsEmpty) return source.AsSpan(end).TrimStart().StartsWith("$") || body.IsEmpty;
                if (char.IsWhiteSpace(body[0]) || body.IndexOf('$') >= 0) continue;
                // A bare currency amount is common in prose.
                return !char.IsAsciiDigit(body[0]) || body.IndexOfAnyExcept("0123456789.,") >= 0;
            }
        }
        return false;
    }
}
