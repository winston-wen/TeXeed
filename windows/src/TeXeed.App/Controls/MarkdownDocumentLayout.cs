using System.Globalization;
using System.Runtime.InteropServices;
using System.Text;
using Markdig;
using Markdig.Extensions.Mathematics;
using Markdig.Extensions.TaskLists;
using Markdig.Syntax;
using Markdig.Syntax.Inlines;
using MdTable = Markdig.Extensions.Tables.Table;

namespace TeXeed.App.Controls;

internal enum MarkdownInlineKind { Hidden, Bold, Italic, Strike, Underline, Code, Link, Math, Image, Marker, Task }
internal enum MarkdownBlockKind : byte { Heading, Quote, ListItem, ThematicBreak, Table, Code, Math, Image }

internal readonly record struct MarkdownInlineDecoration(int Start, int Length, MarkdownInlineKind Kind,
    string? Value = null, int RevealStart = -1, int RevealLength = 0)
{
    internal int End => Start + Length;
    internal bool IsReplacement => Kind is MarkdownInlineKind.Hidden or MarkdownInlineKind.Marker or
        MarkdownInlineKind.Task or MarkdownInlineKind.Math or MarkdownInlineKind.Image;
}

internal readonly record struct MarkdownBlockDecoration(int Start, int Length, MarkdownBlockKind Kind,
    int Level = 0, string? Value = null, string? EquationTag = null, bool OpenFence = false, bool Fenced = false, int PreviousListColumn = 0, MarkdownBlockContainer? Container = null)
{
    internal int End => Start + Length;
}

internal readonly record struct MarkdownHeading(int Line, int Level, string Title);

/// <summary>Projects Markdown formatting onto the existing source offsets, without rewriting the document.</summary>
internal sealed class MarkdownDocumentLayout
{
    internal const string ListIndent = "\u200b";
    internal const string CodePadding = "\u00a0";
    internal static readonly MarkdownPipeline Pipeline = CreatePipeline();

    private static MarkdownPipeline CreatePipeline()
    {
        var builder = new MarkdownPipelineBuilder()
        .UsePreciseSourceLocation().EnableTrackTrivia().UsePipeTables()
        .UseEmphasisExtras().UseCjkFriendlyEmphasis().UseAutoLinks().DisableHtml();
        builder.BlockParsers.Insert(0, new DocumentFormulaBlockParser());
        builder.InlineParsers.Insert(0, new TaskMarkerParser());
        builder.InlineParsers.Insert(0, new DocumentFormulaInlineParser());
        return builder.Build();
    }

    // Only a leading, separate [x] or [ ] marks a task. Let the link
    // parser see labels such as [x](url), including those inside lists.
    private sealed class TaskMarkerParser : TaskListInlineParser
    {
        public override bool Match(Markdig.Parsers.InlineProcessor processor, ref Markdig.Helpers.StringSlice slice)
        {
            if (processor.Block is not ParagraphBlock { Parent: ListItemBlock item } paragraph ||
                item[0] != paragraph || processor.GetSourcePosition(slice.Start) != paragraph.Span.Start ||
                (slice.Start + 3 <= slice.End && !char.IsWhiteSpace(slice.PeekChar(3))))
                return false;
            return base.Match(processor, ref slice);
        }
    }

    private readonly List<MarkdownInlineDecoration> _inlines;
    internal ReadOnlySpan<MarkdownInlineDecoration> Inlines => CollectionsMarshal.AsSpan(_inlines);
    internal readonly struct InlineRange(List<MarkdownInlineDecoration> items, int start, int count)
    {
        internal ReadOnlySpan<MarkdownInlineDecoration> Items => CollectionsMarshal.AsSpan(items).Slice(start, count);

        // Only a continuation with markup of its own needs a separate index.
        internal InlineRange WithLeading(MarkdownInlineDecoration formula) =>
            new([formula, .. Items], 0, count + 1);
    }

    internal InlineRange Range(int start, int count) => new(_inlines, start, count);
    internal IReadOnlyList<MarkdownBlockDecoration> Blocks { get; }

    internal IReadOnlyDictionary<string, string> EquationLabels { get; }

    private MarkdownDocumentLayout(List<MarkdownInlineDecoration> inlines, List<MarkdownBlockDecoration> blocks,
        IReadOnlyDictionary<string, string> labels)
    {
        _inlines = inlines;
        Blocks = blocks;
        EquationLabels = labels;
    }

    internal static MarkdownDocumentLayout Parse(string source) => Parse(source, null);

    private static MarkdownDocumentLayout Parse(string source, IReadOnlyDictionary<string, string>? documentLabels)
    {
        var builder = new Builder(source);
        foreach (var block in Markdig.Markdown.Parse(source, Pipeline))
            builder.Add(block, topLevel: true);
        return builder.Build(documentLabels);
    }

    // A prefix must rule out block openers on its own, even when only the
    // unchanged part of a line is available. Never accept a partial number.
    internal static bool StartsProse(ReadOnlySpan<char> text)
    {
        if (text.IsEmpty) return false;
        var first = text[0];
        if (char.IsLetter(first) || first == '(' || first > 127 &&
            char.GetUnicodeCategory(first) is UnicodeCategory.OpenPunctuation or UnicodeCategory.InitialQuotePunctuation)
            return true;
        if (char.IsAsciiDigit(first))
        {
            var i = 1;
            while (i < text.Length && char.IsAsciiDigit(text[i])) i++;
            return i < text.Length && text[i] is not ('.' or ')');
        }
        if (first is not ('*' or '_' or '\u0060')) return false;
        var count = 1;
        while (count < text.Length && text[count] == first) count++;
        return count <= (first == '\u0060' ? 2 : 3) && count < text.Length && char.IsLetterOrDigit(text[count]);
    }

    // Only display blocks define equation labels. An isolated paragraph can
    // read the last full layout's labels but cannot change them.
    internal static MarkdownDocumentLayout? ParseParagraph(string text, int offset,
        IReadOnlyDictionary<string, string>? documentLabels = null)
    {
        if (documentLabels == null && (text.Contains(@"\ref") || text.Contains(@"\eqref"))) return null;
        var layout = Parse(text, documentLabels);
        if (layout.Blocks.Count != 0) return null;
        var bracket = text.IndexOf('[');
        for (var i = 0; i < layout._inlines.Count; i++)
        {
            var item = layout._inlines[i];
            // Only explicit inline destinations are self-contained. Bare
            // brackets may be resolved by a definition elsewhere in the file.
            if (bracket >= 0 && item.Kind is MarkdownInlineKind.Code or MarkdownInlineKind.Math &&
                bracket >= item.Start && bracket < item.End)
                bracket = text.IndexOf('[', item.End);
            if (bracket >= 0 && item.Kind == MarkdownInlineKind.Link && item.RevealStart == bracket &&
                text.AsSpan(item.End).StartsWith("]("))
                bracket = text.IndexOf('[', item.RevealStart + item.RevealLength);
            layout._inlines[i] = item with
            {
                Start = item.Start + offset,
                RevealStart = item.RevealStart < 0 ? -1 : item.RevealStart + offset
            };
        }
        return bracket < 0 ? layout : null;
    }

    internal static IReadOnlyList<MarkdownHeading> ReadHeadings(string source)
    {
        var document = Markdig.Markdown.Parse(source, Pipeline);
        var headings = new List<MarkdownHeading>();
        var lineStarts = document.LineStartIndexes!;
        foreach (var heading in document.Descendants<HeadingBlock>())
        {
            if (heading.Inline is not { } inline) continue;
            var content = new StringBuilder();
            AppendHeadingText(content, inline, source);
            var title = string.Join(' ', content.ToString().Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));
            if (title.Length == 0) continue;
            // Setext headings report the underline's line. Their source span
            // still starts at the title, including with CRLF and mixed newlines.
            var line = lineStarts.BinarySearch(heading.Span.Start);
            headings.Add(new(line < 0 ? ~line : line + 1, heading.Level, title));
        }
        return headings;
    }

    private static void AppendHeadingText(StringBuilder text, ContainerInline inlines, string source)
    {
        var tags = MarkdownUnderline.Find(inlines);
        int index = 0;
        foreach (var inline in inlines)
            switch (inline)
            {
                case LiteralInline literal:
                    var content = literal.Content.AsSpan();
                    int cursor = 0;
                    while (tags != null && index < tags.Count && tags[index].Literal == literal)
                    {
                        var tag = tags[index++];
                        text.Append(content[cursor..tag.Offset]);
                        cursor = tag.Offset + tag.Length;
                    }
                    text.Append(content[cursor..]);
                    break;
                case HtmlEntityInline entity: text.Append(entity.Transcoded.AsSpan()); break;
                case CodeInline code: text.Append(code.Content); break;
                case MathInline math: text.Append(math.Content.AsSpan()); break;
                case AutolinkInline link: text.Append(link.Url); break;
                case LineBreakInline: text.Append(' '); break;
                case ContainerInline container: AppendHeadingText(text, container, source); break;
                default:
                    var span = inline.Span;
                    if (span.Start >= 0 && span.End >= span.Start && span.End < source.Length)
                        text.Append(source.AsSpan(span.Start, span.Length));
                    break;
            }
    }

    internal static int QuotePrefixLength(ReadOnlySpan<char> source, int depth, bool inList = false)
    {
        var end = 0;
        if (inList)
        {
            // Markdig has identified a quote inside an item. Consume only
            // through that quote, leaving a possible child list intact.
            var limit = MarkdownBlockContainer.PrefixLength(source);
            for (int i = 0; i < limit && depth > 0; i++)
            {
                if (source[i] != '>') continue;
                depth--;
                end = i + 1;
                if (end < limit && source[end] is ' ' or '\t') end++;
            }
            if (end == 0)
                while (end < limit && source[end] is ' ' or '\t') end++;
            return end;
        }
        for (var level = 0; level < depth; level++)
        {
            var i = end;
            while (i < source.Length && i - end < 3 && source[i] == ' ') i++;
            if (i >= source.Length || source[i] != '>') break;
            end = i + 1;
            if (end < source.Length && source[end] is ' ' or '\t') end++;
        }
        return end;
    }

    private sealed class Builder(string source)
    {
        private readonly bool _hasUnderline = source.Contains("<u>", StringComparison.Ordinal);
        private readonly List<MarkdownInlineDecoration> _inlines = [];
        private readonly List<MarkdownBlockDecoration> _blocks = [];

        internal MarkdownDocumentLayout Build(IReadOnlyDictionary<string, string>? documentLabels)
        {
            var labels = MarkdownMathNotation.Prepare(_blocks, _inlines, documentLabels);
            _inlines.Sort(static (left, right) => left.Start.CompareTo(right.Start));
            _blocks.Sort(static (left, right) => left.Start.CompareTo(right.Start));
            return new(_inlines, _blocks, labels);
        }

        internal void Add(Block block, bool topLevel = false)
        {
            if (!TryBounds(block.Span, out var start, out var end)) return;
            switch (block)
            {
                case MdTable listTable when ListDepth(listTable) > 0:
                    start = ListTableStart(listTable, start);
                    TryListBlock(listTable, start, TableEnd(listTable, start, start), MarkdownBlockKind.Table);
                    return;
                case MdTable table:
                    if (topLevel && TryLineRange(start, TableEnd(table, start, end), out var tableStart, out var tableEnd))
                        AddBlock(tableStart, tableEnd, MarkdownBlockKind.Table);
                    else if (table.Parent is QuoteBlock)
                        TryQuotedTable(table, start, TableEnd(table, start, start));
                    // Table cells keep their source markers when the table cannot be rendered as a unit.
                    return;
                case DocumentFormulaBlock math:
                    if (math.ContainerBody is { } body && math.ContentEnd > math.ContentStart && ListDepth(math) > 0)
                        TryListBlock(math, start, LineEnd(end), MarkdownBlockKind.Math, body.ToString().Trim());
                    else if (math.ContainerBody is { } quotedBody && math.ContentEnd > math.ContentStart)
                        AddBlock(LineStart(start), LineEnd(end), MarkdownBlockKind.Math, math.QuoteDepth, quotedBody.ToString().Trim());
                    else if (topLevel && math.ContentEnd > math.ContentStart &&
                        TryLineRange(start, end, out var mathStart, out var mathEnd))
                        AddBlock(mathStart, mathEnd, MarkdownBlockKind.Math,
                            value: source[math.ContentStart..math.ContentEnd].Trim());
                    return;
                case ParagraphBlock item when item.Parent is ListItemBlock or QuoteBlock && ListDepth(item) > 0 &&
                    TryListParagraph(item, start, end):
                    return;
                case ParagraphBlock { Parent: QuoteBlock } quoted when source.AsSpan(start, end - start).Contains('|') &&
                    TryQuotedTable(quoted, start, LineEnd(end)):
                case ParagraphBlock paragraph when (topLevel || paragraph.Parent is QuoteBlock) && TryRichParagraph(paragraph, start, end):
                    return;
                case HeadingBlock heading:
                    AddHeading(heading, start, end);
                    break;
                case ThematicBreakBlock:
                    AddBlock(start, end, MarkdownBlockKind.ThematicBreak);
                    AddInline(start, LineEnd(start), MarkdownInlineKind.Marker, "────────");
                    return;
                case ListBlock list:
                    AddList(list);
                    return;
                case QuoteBlock quote:
                    AddBlock(start, end, MarkdownBlockKind.Quote, ListDepth(quote));
                    break;
                case ParagraphBlock when topLevel && source[start] is '-' or '*' or '+' or >= '0' and <= '9':
                    if (LineStart(start) == start && TryEmptyMarker(start, end, 1, out var next))
                        AddContinuationRows(next, end, 1, 0);
                    break;
                case FencedCodeBlock fence:
                    // An unclosed top-level fence owns the rest of the file, including
                    // trailing blank lines. A lone opener is still being typed.
                    var open = fence.ClosingFencedCharCount == 0;
                    if (topLevel && (!open || LineEnd(start) < source.Length) &&
                        TryLineRange(start, open ? source.Length : end, out var a, out var b))
                        _blocks.Add(new(a, b - a, MarkdownBlockKind.Code, fence.OpeningFencedCharCount, fence.Info, OpenFence: open, Fenced: true));
                    else AddCode(fence, start, end);
                    return;
                case CodeBlock:
                    AddBlock(start, end, MarkdownBlockKind.Code);
                    return;
                case LinkReferenceDefinition definition:
                    AddDefinition(definition);
                    return;
                case LinkReferenceDefinitionGroup:
                    return;
            }

            if (block is ContainerBlock container)
                foreach (var child in container) Add(child);
            if (block is LeafBlock { Inline: { } inlines })
                AddChildren(inlines);
        }

        private static int ListDepth(Block block)
        {
            int depth = 0;
            for (var parent = block.Parent; parent != null; parent = parent.Parent)
                if (parent is ListItemBlock) depth++;
            return depth;
        }

        private bool TryListParagraph(ParagraphBlock paragraph, int start, int end)
        {
            var last = LineEnd(end);
            if (FirstContent(paragraph) is LinkInline { IsImage: true, Url.Length: > 0 } image &&
                HasImageTarget(image) && TryInlineBounds(image.Span, out int left, out int right) &&
                left >= start && SkipSpace(start, left) == left && SkipSpace(right, last) == last)
                return TryListBlock(paragraph, left, last, MarkdownBlockKind.Image, image.Url);
            return source.AsSpan(start, end - start).Contains('|') &&
                TryListBlock(paragraph, start, last, MarkdownBlockKind.Table);
        }

        private bool TryListBlock(Block block, int start, int end, MarkdownBlockKind kind, string? value = null)
        {
            var first = LineStart(start);
            var raw = source.AsSpan(first, end - first);
            var opening = MarkdownBlockContainer.PrefixLength(raw);
            if (opening == 0 || opening >= raw.Length) return false;
            var depth = ListDepth(block);
            var container = new MarkdownBlockContainer(raw, opening, depth, ListedQuotes(block));
            if (kind == MarkdownBlockKind.Table)
            {
                if (MarkdownTableLayout.Parse(container.Source) is not { } layout ||
                    block is ParagraphBlock && layout.Rows.Count != 1) return false;
                value = container.Source;
            }
            _blocks.Add(new(first, end - first, kind, depth, value, Container: container));
            return true;
        }

        private bool TryRichParagraph(ParagraphBlock paragraph, int start, int end)
        {
            int depth = 0;
            if (paragraph.Parent is QuoteBlock)
            {
                if (FirstContent(paragraph) is not LinkInline { IsImage: true }) return false;
                depth = DocumentQuoteDepth(paragraph);
                if (depth == 0) return false;
            }
            if (!TryLineRange(start, end, out var lineStart, out var lineEnd, depth)) return false;
            // With trivia tracking, Markdig can classify a header and divider
            // followed by a newline as prose. Verify the two lines in isolation.
            var text = source.AsSpan(lineStart, lineEnd - lineStart);
            var split = text.IndexOfAny('\r', '\n');
            if (depth == 0 && split > 0 && text[..split].Contains('|'))
            {
                var divider = text[(split + 1)..];
                if (text[split] == '\r' && divider.StartsWith("\n")) divider = divider[1..];
                if (divider.Contains('|') && divider.Contains('-') && !divider.ContainsAnyExcept(" |:-\t") &&
                    MarkdownTableLayout.Parse(text.ToString()) is { Rows.Count: 1 })
                {
                    AddBlock(lineStart, lineEnd, MarkdownBlockKind.Table);
                    return true;
                }
            }
            var inline = FirstContent(paragraph);
            if (inline is null || !TryInlineBounds(inline.Span, out var contentStart, out var contentEnd) ||
                SkipSpace(lineStart, contentStart) != contentStart || SkipSpace(contentEnd, lineEnd) != lineEnd)
                return false;
            switch (inline)
            {
                case LinkInline { IsImage: true } image when !string.IsNullOrEmpty(image.Url) && HasImageTarget(image):
                    AddBlock(lineStart, lineEnd, MarkdownBlockKind.Image, depth, image.Url);
                    return true;
                default:
                    return false;
            }
        }

        private static Inline? FirstContent(LeafBlock block)
        {
            var first = block.Inline?.FirstChild;
            while (first is LiteralInline literal && literal.Content.AsSpan().Trim().IsEmpty)
                first = first.NextSibling;
            return first;
        }

        private void AddHeading(HeadingBlock heading, int start, int end)
        {
            AddBlock(start, end, MarkdownBlockKind.Heading, heading.Level);
            if (heading.IsSetext)
            {
                var underline = LineStart(end - 1);
                if (underline > start && SkipSpace(underline, end) is var marker &&
                    marker < end && source[marker] is '=' or '-')
                    AddInline(underline, end, MarkdownInlineKind.Hidden);
                return;
            }

            var lineEnd = LineEnd(start);
            var contentStart = SkipSpace(start + heading.Level, lineEnd);
            AddInline(start, contentStart, MarkdownInlineKind.Hidden, revealStart: LineStart(start), revealEnd: lineEnd);
            // Markdig reports the end of the heading text before optional closing hashes.
            if (end < lineEnd && IsSpace(source[end]))
            {
                var closer = SkipSpace(end, lineEnd);
                var after = closer;
                while (after < lineEnd && source[after] == '#') after++;
                if (after > closer && SkipSpace(after, lineEnd) == lineEnd)
                    AddInline(Math.Max(contentStart, end), lineEnd, MarkdownInlineKind.Hidden,
                        revealStart: Math.Max(contentStart, end), revealEnd: lineEnd);
            }
        }

        private static int ListedQuotes(Block block)
        {
            int count = 0;
            for (var parent = block.Parent; parent != null; parent = parent.Parent)
                if (parent is QuoteBlock && ListDepth(parent) > 0) count++;
            return count;
        }

        // An empty marker followed by indented text can be returned as one
        // ordinary paragraph. Keep a lone marker or a thematic break untouched.
        private bool TryEmptyMarker(int row, int end, int depth, out int next)
        {
            next = row;
            var start = SkipSpace(row, end);
            if (start == end || source[start] is not ('-' or '+' or '*' or >= '0' and <= '9')) return false;
            var markerEnd = start;
            var ordered = char.IsAsciiDigit(source[start]);
            if (ordered)
            {
                while (markerEnd < end && char.IsAsciiDigit(source[markerEnd])) markerEnd++;
                if (markerEnd - start > 9 || markerEnd >= end || source[markerEnd] is not ('.' or ')')) return false;
            }
            var right = markerEnd + 2;
            if (right >= end || source[right - 1] != ' ' || !IsLineBreak(source[right])) return false;
            next = AfterDelimiter(right, end);
            if (SkipSpace(next, end) - next < right - row) return false;
            var marker = ordered ? source[start..markerEnd] + "." : "•";
            AddBlock(start, end, MarkdownBlockKind.ListItem, depth, marker);
            AddInline(row, right, MarkdownInlineKind.Marker, marker, row, markerEnd + 1);
            return true;
        }

        private int AfterDelimiter(int right, int limit) =>
            right + 1 < limit && source[right] == '\r' && source[right + 1] == '\n' ? right + 2 : right + 1;

        private void AddContinuationRows(int row, int limit, int depth, int quoteDepth)
        {
            while (row < limit)
            {
                var right = LineEnd(row);
                var left = row + QuotePrefixLength(source.AsSpan(row, right - row), quoteDepth);
                var content = SkipSpace(left, right);
                if (left < content && content < right)
                {
                    if (quoteDepth == 0 && TryEmptyMarker(row, limit, depth + 1, out var next))
                    {
                        depth++;
                        row = next;
                        continue;
                    }
                    _blocks.Add(new(left, content - left, MarkdownBlockKind.ListItem, depth, PreviousListColumn: -1));
                    AddInline(left, content, MarkdownInlineKind.Marker, ListIndent);
                }
                row = AfterDelimiter(right, limit);
            }
        }

        private void AddList(ListBlock list)
        {
            long order = long.TryParse(list.OrderedStart, NumberStyles.None, CultureInfo.InvariantCulture, out var first) ? first : 1;
            var previousColumn = 0;
            foreach (var child in list)
            {
                if (child is not ListItemBlock item || !TryBounds(item.Span, out var start, out var end)) continue;
                var paragraph = item.FirstOrDefault() as ParagraphBlock;
                var task = paragraph is null ? null : FirstContent(paragraph) as TaskList;
                var taskRendered = false;
                var depth = 0;
                var quoteDepth = 0;
                var markerEnd = start;
                if (list.IsOrdered)
                    while (markerEnd < end && char.IsAsciiDigit(source[markerEnd])) markerEnd++;
                if (markerEnd < end && source[markerEnd] == (list.IsOrdered ? list.OrderedDelimiter : list.BulletType))
                {
                    var marker = list.IsOrdered ? order.ToString(CultureInfo.InvariantCulture) + "." : "•";
                    var prefix = LineStart(start);
                    quoteDepth = source.AsSpan(prefix, start - prefix).Count('>');
                    prefix += QuotePrefixLength(source.AsSpan(prefix, start - prefix), quoteDepth);
                    if (source.AsSpan(prefix, start - prefix).Trim().IsEmpty)
                    {
                        for (Block? parent = item; parent != null; parent = parent.Parent)
                            if (parent is ListItemBlock) depth++;
                    }
                    _blocks.Add(new(start, end - start, MarkdownBlockKind.ListItem, depth, marker,
                        PreviousListColumn: previousColumn));
                    var padding = SkipSpace(markerEnd + 1, LineEnd(markerEnd)) - markerEnd - 1;
                    previousColumn = markerEnd + 1 - prefix + (padding is >= 1 and <= 4 ? padding : 1);
                    void AddMarker(int after, MarkdownInlineKind kind, string label)
                    {
                        if (depth == 0) AddInline(start, after, kind, label, start, after);
                        else AddInline(prefix, SkipSpace(after, LineEnd(after)), kind, label, prefix, after);
                    }
                    if (task is not null && TryInlineBounds(task.Span, out var taskStart, out var taskEnd) &&
                        taskStart > markerEnd && SkipSpace(markerEnd + 1, taskStart) == taskStart)
                    {
                        taskRendered = true;
                        AddMarker(taskEnd, MarkdownInlineKind.Task, task.Checked ? "☑" : "☐");
                    }
                    else
                        AddMarker(markerEnd + 1, MarkdownInlineKind.Marker, marker);
                }
                order++;
                var childRow = -1;
                foreach (var nested in item)
                {
                    // A single empty "-" child can be parsed as a Setext underline.
                    // A continuation indented past that marker belongs to the child.
                    if (depth > 0 && quoteDepth == 0 && nested is HeadingBlock { IsSetext: true } heading &&
                        TryEmptyMarker(LineStart(heading.Span.End), end, depth + 1, out var next))
                    {
                        if (heading.Inline != null) AddChildren(heading.Inline);
                        childRow = next;
                        continue;
                    }
                    // Each physical continuation shares the visual text column of the
                    // item, even when the source uses two spaces for a checkbox.
                    if (depth > 0 && nested is ParagraphBlock && TryBounds(nested.Span, out var body, out var limit))
                    {
                        var row = LineStart(body);
                        if (row <= start)
                        {
                            var right = source.AsSpan(body, limit - body).IndexOfAny('\r', '\n');
                            row = right < 0 ? limit : AfterDelimiter(body + right, limit);
                        }
                        AddContinuationRows(row, limit, row == childRow ? depth + 1 : depth, quoteDepth);
                    }
                    if (taskRendered && ReferenceEquals(nested, paragraph)) AddChildren(paragraph!.Inline!, task);
                    else Add(nested);
                }
            }
        }

        private void AddCode(FencedCodeBlock fence, int start, int end)
        {
            int first = LineStart(start);
            int last = LineEnd(end);
            var open = fence.ClosingFencedCharCount == 0;
            var container = open ? null : new MarkdownBlockContainer(source.AsSpan(first, last - first), start - first,
                ListDepth(fence), ListedQuotes(fence));
            _blocks.Add(new(first, last - first, MarkdownBlockKind.Code, fence.OpeningFencedCharCount, fence.Info,
                OpenFence: open, Fenced: true, Container: container));
        }

        private void AddChildren(ContainerInline inlines, Inline? skipped = null)
        {
            if (_hasUnderline && MarkdownUnderline.Find(inlines) is { } tags)
            {
                for (int i = 0; i < tags.Count; i += 2)
                {
                    var left = tags[i].Position;
                    var right = tags[i + 1].Position;
                    if (left < 0 || right + 4 > source.Length || left + 3 > right ||
                        !source.AsSpan(left).StartsWith("<u>") || !source.AsSpan(right).StartsWith("</u>")) continue;
                    AddInline(left, left + 3, MarkdownInlineKind.Hidden, revealStart: left, revealEnd: right + 4);
                    AddInline(left + 3, right, MarkdownInlineKind.Underline);
                    AddInline(right, right + 4, MarkdownInlineKind.Hidden, revealStart: left, revealEnd: right + 4);
                }
            }
            foreach (var inline in inlines)
                if (!ReferenceEquals(inline, skipped)) Add(inline);
        }

        private void Add(Inline inline)
        {
            switch (inline)
            {
                case EmphasisInline emphasis:
                    AddEmphasis(emphasis);
                    AddChildren(emphasis);
                    break;
                case CodeInline code when TryBounds(code.Span, out var start, out var end) && end == code.Span.End + 1:
                    AddDelimited(start, end, code.DelimiterCount, MarkdownInlineKind.Code, code: code);
                    break;
                case MathInline math when TryBounds(math.Span, out var start, out var end) && end == math.Span.End + 1:
                    if (math.Content.AsSpan().Trim().IsEmpty) break;
                    // Keep the complete source interval, including physical newlines
                    // and quote prefixes. Only the TeX value omits container markers.
                    _inlines.Add(new(start, end - start, MarkdownInlineKind.Math, math.Content.ToString(), start, end - start));
                    break;
                case LinkInline link:
                    AddLink(link);
                    break;
                case AutolinkInline autolink when TryInlineBounds(autolink.Span, out var start, out var end):
                    var target = autolink.IsEmail ? "mailto:" + autolink.Url : autolink.Url;
                    if (source[start] == '<' && source[end - 1] == '>')
                        AddDelimited(start, end, 1, MarkdownInlineKind.Link, target);
                    else
                        AddInline(start, end, MarkdownInlineKind.Link, target);
                    break;
                case TaskList task when TryInlineBounds(task.Span, out var start, out var end):
                    AddInline(start, end, MarkdownInlineKind.Task, task.Checked ? "☑" : "☐", start, end);
                    break;
                case ContainerInline container:
                    AddChildren(container);
                    break;
            }
        }

        private void AddEmphasis(EmphasisInline emphasis)
        {
            var kind = (emphasis.DelimiterChar, emphasis.DelimiterCount) switch
            {
                ('*' or '_', 1) => MarkdownInlineKind.Italic,
                ('*' or '_', 2) => MarkdownInlineKind.Bold,
                ('~', 2) => MarkdownInlineKind.Strike,
                _ => (MarkdownInlineKind?)null
            };
            if (kind is not null && TryInlineBounds(emphasis.Span, out var start, out var end))
                AddDelimited(start, end, emphasis.DelimiterCount, kind.Value);
        }

        private void AddDefinition(LinkReferenceDefinition definition)
        {
            if (TryInlineBounds(definition.LabelSpan, out var label, out var labelEnd))
                AddInline(label, labelEnd, MarkdownInlineKind.Bold);
            if (string.IsNullOrEmpty(definition.Url) || !TryInlineBounds(definition.UrlSpan, out var url, out var end)) return;
            if (source[url] == '<' && source[end - 1] == '>') { url++; end--; }
            AddInline(url, end, MarkdownInlineKind.Link, definition.Url, url, end);
        }

        private static bool HasImageTarget(LinkInline image) =>
            image.Reference is null || image.LabelSpan.Length > 0;

        private void AddLink(LinkInline link)
        {
            if (!TryInlineBounds(link.Span, out var start, out var end)) return;
            // Ctrl+K creates a valid label before the user fills in the address.
            if (string.IsNullOrEmpty(link.Url) &&
                (link.IsImage || link.IsAutoLink || !source.AsSpan(start, end - start).EndsWith("]()"))) return;
            if (link.IsImage)
            {
                if (HasImageTarget(link))
                    AddInline(start, end, MarkdownInlineKind.Image, link.Url, start, end);
                return;
            }
            if (link.IsAutoLink)
            {
                AddInline(start, end, MarkdownInlineKind.Link, link.Url);
                return;
            }
            if (source[start] != '[' || source[end - 1] != (link.Reference is null ? ')' : ']') ||
                link.LastChild is not { } last || !TryInlineBounds(last.Span, out _, out var textEnd) ||
                textEnd <= start + 1 || textEnd >= end || source[textEnd] != ']') return;
            // Typora leaves a bare [label] in the prose. Only hide an explicit
            // second bracket pair ([text][id] or [id][]).
            if (link.Reference != null && (textEnd + 2 >= end || source[textEnd + 1] != '[')) return;
            AddInline(start, start + 1, MarkdownInlineKind.Hidden, revealStart: start, revealEnd: end);
            AddInline(start + 1, textEnd, MarkdownInlineKind.Link, link.Url, start, end);
            AddInline(textEnd, end, MarkdownInlineKind.Hidden, revealStart: start, revealEnd: end);
            AddChildren(link);
        }

        private void AddDelimited(int start, int end, int delimiter, MarkdownInlineKind kind, string? value = null,
            CodeInline? code = null)
        {
            if (delimiter <= 0 || end - start <= delimiter * 2) return;
            // Use the two existing marker positions for preview spacing, keeping
            // both the source and the caret stops unchanged.
            var padding = kind == MarkdownInlineKind.Code ? CodePadding : null;
            AddInline(start, start + delimiter, MarkdownInlineKind.Hidden, padding, start, end);
            if (kind is MarkdownInlineKind.Code or MarkdownInlineKind.Link)
                AddInline(start + delimiter, end - delimiter, kind, value, start, end, code);
            else AddInline(start + delimiter, end - delimiter, kind, value);
            AddInline(end - delimiter, end, MarkdownInlineKind.Hidden, padding, start, end);
        }

        private void AddInline(int start, int end, MarkdownInlineKind kind, string? value = null,
            int revealStart = -1, int revealEnd = -1, CodeInline? code = null)
        {
            if (start < 0 || start >= end || end > source.Length) return;
            var item = new MarkdownInlineDecoration(start, end - start, kind, value, revealStart, revealEnd - revealStart);
            // Split styles by row. Only formula replacements fold physical lines.
            while (start < end)
            {
                var length = source.AsSpan(start, end - start).IndexOfAny('\r', '\n');
                if (length < 0)
                {
                    _inlines.Add(item with { Start = start, Length = end - start });
                    break;
                }
                if (item.IsReplacement) break;
                if (length > 0) _inlines.Add(item with { Start = start, Length = length });
                start = AfterDelimiter(start + length, end);
                if (code != null && start < end)
                {
                    // The quote and list generators own the continuation prefix.
                    // Ordinary indentation inside a code span remains editable code.
                    var root = code.Parent;
                    while (root?.Parent != null) root = root.Parent;
                    start = CodeContinuation(root?.ParentBlock?.Parent, start, end);
                }
            }
        }

        private int CodeContinuation(Block? block, int start, int end)
        {
            if (block == null) return start;
            // Consume nested markers in source order, from the outside in.
            start = CodeContinuation(block.Parent, start, end);
            return block switch
            {
                QuoteBlock => start + QuotePrefixLength(source.AsSpan(start, end - start), 1),
                ListItemBlock => SkipSpace(start, end),
                _ => start
            };
        }

        private void AddBlock(int start, int end, MarkdownBlockKind kind, int level = 0, string? value = null) =>
            _blocks.Add(new(start, end - start, kind, level, value));

        private bool TryBounds(SourceSpan span, out int start, out int end)
        {
            start = span.Start;
            end = Math.Min(span.End + 1, source.Length);
            while (end > start && IsLineBreak(source[end - 1])) end--;
            return start >= 0 && start < end;
        }

        private bool TryInlineBounds(SourceSpan span, out int start, out int end) =>
            TryBounds(span, out start, out end) && end == span.End + 1 &&
            source.AsSpan(start, end - start).IndexOfAny('\r', '\n') < 0;

        private bool TryLineRange(int start, int end, out int lineStart, out int lineEnd, int quoteDepth = 0)
        {
            lineStart = LineStart(start);
            lineEnd = LineEnd(end);
            if (quoteDepth > 0)
            {
                var leading = source.AsSpan(lineStart, start - lineStart);
                var prefix = QuotePrefixLength(leading, quoteDepth);
                if (leading[..prefix].Count('>') != quoteDepth) return false;
                lineStart += prefix;
            }
            return SkipSpace(lineStart, start) == start && SkipSpace(end, lineEnd) == lineEnd;
        }

        private static int DocumentQuoteDepth(Block block)
        {
            int depth = 0;
            ContainerBlock? parent = block.Parent;
            while (parent is QuoteBlock) { depth++; parent = parent.Parent; }
            return parent is MarkdownDocument ? depth : 0;
        }

        private bool TryQuotedTable(Block block, int start, int end)
        {
            int depth = DocumentQuoteDepth(block);
            if (depth == 0) return false;
            int first = LineStart(start);
            var body = new StringBuilder();
            for (int offset = first; offset < end;)
            {
                var lineEnd = LineEnd(offset);
                var physical = source.AsSpan(offset, lineEnd - offset);
                var prefix = QuotePrefixLength(physical, depth);
                // A lazy continuation has no reversible mapping to quote markers.
                if (physical[..prefix].Count('>') != depth) return false;
                int content = offset + prefix;
                offset = lineEnd;
                if (offset < end && source[offset] == '\r') offset++;
                if (offset < end && source[offset] == '\n') offset++;
                body.Append(source, content, offset - content);
            }
            var stripped = body.ToString();
            if (MarkdownTableLayout.Parse(stripped) is not { } layout ||
                block is ParagraphBlock && layout.Rows.Count != 1) return false;
            AddBlock(first, end, MarkdownBlockKind.Table, depth, stripped);
            return true;
        }

        private int ListTableStart(MdTable listTable, int start)
        {
            var first = LineStart(start);
            // An empty list table header can leave Markdig pointing at
            // the divider. Recover only an immediately preceding empty row.
            if (listTable.Count > 0 && listTable[0].Span.End < 0 && first > 0)
            {
                var previousEnd = first - 1;
                if (previousEnd > 0 && source[previousEnd] == '\n' && source[previousEnd - 1] == '\r') previousEnd--;
                var previous = LineStart(previousEnd);
                var row = source.AsSpan(previous, previousEnd - previous);
                var header = row[MarkdownBlockContainer.PrefixLength(row)..];
                if (header.Contains('|') && !header.ContainsAnyExcept(" |\t") &&
                    source.AsSpan(first, LineEnd(start) - first).Contains('-')) start = previous;
            }
            return start;
        }

        private int TableEnd(MdTable table, int start, int end)
        {
            // A row made entirely of empty cells can have an empty Markdig span.
            // Include its physical line, and the separator line absent from Rows.
            var last = end;
            var offset = start;
            for (var row = 0; row <= table.Count; row++)
            {
                last = LineEnd(offset);
                if (last == source.Length) break;
                offset = last + 1;
                if (source[last] == '\r' && offset < source.Length && source[offset] == '\n') offset++;
            }
            return Math.Max(end, last);
        }

        private int LineStart(int offset)
        {
            while (offset > 0 && !IsLineBreak(source[offset - 1])) offset--;
            return offset;
        }

        private int LineEnd(int offset)
        {
            while (offset < source.Length && !IsLineBreak(source[offset])) offset++;
            return offset;
        }

        private int SkipSpace(int offset, int end)
        {
            while (offset < end && IsSpace(source[offset])) offset++;
            return offset;
        }

        private static bool IsSpace(char character) => character is ' ' or '\t';
        private static bool IsLineBreak(char character) => character is '\r' or '\n';
    }
}
