using ICSharpCode.AvalonEdit.Document;
using Markdig.Syntax;
using Markdig.Syntax.Inlines;
using Markdig.Extensions.Mathematics;

namespace TeXeed.App.Controls;

public sealed partial class LatexEditor
{
    private MarkdownMathKeyboard _mathKeyboard = null!;

    private bool InMarkdownMath()
    {
        var start = SelectionStart;
        if (_markdown?.MathAtSelection(start, SelectionLength) is bool known) return known;
        // Source mode (and the interval before a background layout arrives)
        // has no current line decorations. Index only cross-line syntax.
        var line = Document.GetLineByOffset(start);
        if (_mathLines == null || !_mathLines.Matches(Document))
            _mathLines = new MathLines(Document);
        return _mathLines.Contains(Document, line, start, SelectionLength);
    }

    private MathLines? _mathLines;

    private sealed class MathLines
    {
        private ITextSourceVersion _version;
        private readonly List<(DocumentLine First, DocumentLine Last, int Left, int Right, bool Code)> _ranges = [];

        internal MathLines(TextDocument document)
        {
            _version = document.Version;
            var source = document.Text;
            foreach (var node in Markdig.Markdown.Parse(source, MarkdownDocumentLayout.Pipeline).Descendants())
            {
                if (node is not (DocumentFormulaBlock or MathInline or CodeBlock or CodeInline) ||
                    node.Span.Start < 0 || node.Span.End < node.Span.Start || node.Span.End >= source.Length) continue;
                var first = document.GetLineByOffset(node.Span.Start);
                var last = document.GetLineByOffset(node.Span.End);
                if (node is CodeBlock or CodeInline)
                {
                    if (first != last || node is CodeBlock) _ranges.Add((first, last, 0, 0, true));
                }
                else if (node is DocumentFormulaBlock block)
                    _ranges.Add((first, last, block.ContentStart - first.Offset, last.EndOffset - block.ContentEnd, false));
                else if (first != last && node is MathInline math)
                    _ranges.Add((first, last, math.Span.Start + math.DelimiterCount - first.Offset,
                        last.EndOffset - math.Span.End - 1 + math.DelimiterCount, false));
            }
        }

        internal bool Matches(TextDocument document)
        {
            var next = document.Version;
            if (next == _version) return true;
            if (!_version.BelongsToSameDocumentAs(next)) return false;
            foreach (var change in _version.GetChangesTo(next))
            {
                if (Structural(change.InsertedText) || Structural(change.RemovedText)) return false;
                var line = document.GetLineByOffset(Math.Min(document.TextLength, change.Offset));
                if (_ranges.Any(r => r.First == line || r.Last == line)) return false;
            }
            _version = next;
            return true;

            static bool Structural(ITextSource s) => s.Text.AsSpan().IndexOfAny("\r\n$\\~` \t>") >= 0;
        }

        internal bool Contains(TextDocument document, DocumentLine line, int start, int length)
        {
            foreach (var range in _ranges)
            {
                if (line.Offset < range.First.Offset) break;
                if (line.Offset > range.Last.Offset) continue;
                return !range.Code && start >= range.First.Offset + range.Left &&
                    start + length <= range.Last.EndOffset - range.Right;
            }
            return MarkdownMathInput.InLine(document, line, start, length);
        }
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
            return MarkdownMathInput.InLine(_document, line, start, length);
        }
    }
}

internal static class MarkdownMathInput
{
    private static readonly char[] Markers = ['$', '\\'];

    internal static bool InLine(TextDocument document, DocumentLine line, int start, int length)
    {
        if (start + length > line.EndOffset || start <= line.Offset ||
            document.IndexOfAny(Markers, line.Offset, start - line.Offset) < 0) return false;
        return Contains(document.GetText(line), start - line.Offset, length);
    }

    internal static bool Contains(string source, int start, int length)
    {
        if (start <= 0 || start > source.Length - length) return false;
        if (source.AsSpan(0, start).IndexOfAny('$', '\\') < 0) return false;
        var end = start + length;
        var from = source.AsSpan(0, start).LastIndexOfAny('\r', '\n') + 1;
        // Ordinary typing in a single unfinished formula needs no Markdown tree.
        if (source.AsSpan().IndexOfAny((char)96, '~', '[') < 0)
            return InPair(source.AsSpan(), start, end);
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

        return InPair(source.AsSpan(from), start - from, end - from);
    }

    // Also handle pairs with no syntax node yet. A closing delimiter takes
    // effect as soon as it is complete, even if the TeX body is unfinished.
    private static bool InPair(ReadOnlySpan<char> line, int start, int end)
    {
        for (var i = 0; i < start; i++)
        {
            var tail = line[i..];
            var close = tail.StartsWith("$$") ? "$$" : tail[0] == '$' ? "$" :
                tail.StartsWith(@"\(") ? @"\)" : tail.StartsWith(@"\[") ? @"\]" : null;
            if (close == null)
            {
                if (tail[0] == '\\') i++;
                continue;
            }
            var body = i + close.Length;
            // A caret between two dollars can be the body of an empty inline pair.
            if (body > start) return close == "$$" && start == end && line[body..].IndexOf("$$") < 0;
            var j = body;
            while (j < line.Length && !line[j..].StartsWith(close))
                j += line[j] == '\\' && j + 1 < line.Length ? 2 : 1;
            if (j == line.Length || start <= j)
                return end <= j && (close != "$" || j < line.Length || body == j || !char.IsWhiteSpace(line[body]));
            i = j + close.Length - 1;
        }
        return false;
    }
}
