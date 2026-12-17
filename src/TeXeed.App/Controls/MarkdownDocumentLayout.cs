using System.Text.RegularExpressions;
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

internal enum MarkdownInlineKind { Hidden, Bold, Italic, Underline, Strike, Code, Link, Math, Image, Marker, Task, CellBreak }
internal enum MarkdownBlockKind { Heading, Quote, ListItem, ThematicBreak, Table, Code, Math, Image }

internal readonly record struct MarkdownInlineDecoration(int Start, int Length, MarkdownInlineKind Kind,
    string? Value = null, int RevealStart = -1, int RevealLength = 0)
{
    internal int End => Start + Length;
    internal bool IsReplacement => Kind is MarkdownInlineKind.Hidden or MarkdownInlineKind.Marker or
        MarkdownInlineKind.Task or MarkdownInlineKind.CellBreak or MarkdownInlineKind.Math or MarkdownInlineKind.Image;
}

internal readonly record struct MarkdownBlockDecoration(int Start, int Length, MarkdownBlockKind Kind,
    int Level = 0, string? Value = null)
{
    internal int End => Start + Length;
}

internal readonly record struct MarkdownHeading(int Line, int Level, string Title);
internal sealed record MarkdownLiveCell(string Text, string Markdown, MarkdownInlineDecoration[] Inlines,
    [property: System.Text.Json.Serialization.JsonIgnore(Condition = System.Text.Json.Serialization.JsonIgnoreCondition.WhenWritingNull)]
    string? ExpandedText = null);

/// <summary>Projects Markdown formatting onto the existing source offsets, without rewriting the document.</summary>
internal sealed partial class MarkdownDocumentLayout
{
    internal static readonly MarkdownPipeline Pipeline = CreatePipeline();

    private static MarkdownPipeline CreatePipeline()
    {
        var builder = new MarkdownPipelineBuilder()
            .UsePreciseSourceLocation().EnableTrackTrivia().UsePipeTables()
            .UseEmphasisExtras().UseCjkFriendlyEmphasis().UseMathematics().UseAutoLinks().DisableHtml();
        builder.InlineParsers.Insert(0, new TaskMarkerParser());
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
    internal IReadOnlyList<MarkdownBlockDecoration> Blocks { get; }

    private MarkdownDocumentLayout(List<MarkdownInlineDecoration> inlines, List<MarkdownBlockDecoration> blocks)
    {
        _inlines = inlines;
        Blocks = blocks;
    }

    internal static MarkdownDocumentLayout Parse(string source, Action<int, string>? recordImageAlternativeText = null,
        bool renderLiteralEscapes = false)
    {
        var builder = new Builder(source, recordImageAlternativeText, renderLiteralEscapes);
        foreach (var block in Markdig.Markdown.Parse(source, Pipeline))
            builder.Add(block, topLevel: true);
        return builder.Build();
    }

    [GeneratedRegex(@"<br[ \t]*/?>", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex CellBreakTag();

    internal static MarkdownLiveCell BuildLiveCell(MarkdownTableCell cell)
    {
        if (cell.Markdown.IndexOfAny(['*', '_', '`', '[', '<', '$', '~', '&', '\\']) < 0)
            return new(cell.Text, cell.Markdown, []);
        var layout = Parse(cell.Markdown, renderLiteralEscapes: true);
        var inlines = layout.Inlines.ToArray();
        var block = layout.Blocks.FirstOrDefault(item => item.Kind is MarkdownBlockKind.Image or MarkdownBlockKind.Math);
        if (block.Length > 0)
        {
            var kind = block.Kind == MarkdownBlockKind.Image ? MarkdownInlineKind.Image : MarkdownInlineKind.Math;
            inlines = inlines.Append(new(block.Start, block.Length, kind, block.Value)).OrderBy(item => item.Start).ToArray();
        }
        var text = cell.Markdown;
        if (!text.Contains("<br", StringComparison.OrdinalIgnoreCase)) return new(cell.Text, text, inlines);

        // Parse inline so a leading block marker cannot hide a literal break.
        // Decorations use source offsets, the editable text omits pipe escapes.
        var parsed = Markdig.Markdown.Parse("x " + text, Pipeline);
        StringBuilder? expanded = null;
        var start = 0;
        var spans = new List<MarkdownInlineDecoration>(inlines);
        foreach (var literal in parsed.Descendants<LiteralInline>())
        {
            var span = literal.Span;
            var left = Math.Max(0, span.Start - 2 + (literal.IsFirstCharacterEscaped ? 2 : 0));
            var end = Math.Min(text.Length, span.End - 1);
            if (end <= left) continue;
            foreach (var match in CellBreakTag().EnumerateMatches(text.AsSpan(left, end - left)))
            {
                spans.Add(new(left + match.Index, match.Length, MarkdownInlineKind.CellBreak));
                var after = left + match.Index + match.Length;
                expanded ??= new StringBuilder(text.Length + 8);
                expanded.Append(text, start, after - start).Append('\n');
                start = after;
            }
        }
        if (expanded == null) return new(cell.Text, text, inlines);
        expanded.Append(text, start, text.Length - start);
        return new(cell.Text, text, spans.ToArray(), MarkdownTableLayout.UnescapePipes(expanded.ToString()));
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
            AppendInlineText(content, inline, source);
            var title = string.Join(' ', content.ToString().Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));
            if (title.Length == 0) continue;
            // Setext headings report the underline's line. Their source span
            // still starts at the title, including with CRLF and mixed newlines.
            var line = lineStarts.BinarySearch(heading.Span.Start);
            headings.Add(new(line < 0 ? ~line : line + 1, heading.Level, title));
        }
        return headings;
    }

    private static void AppendInlineText(StringBuilder text, ContainerInline inlines, string source)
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
                case ContainerInline container: AppendInlineText(text, container, source); break;
                default:
                    var span = inline.Span;
                    if (span.Start >= 0 && span.End >= span.Start && span.End < source.Length)
                        text.Append(source.AsSpan(span.Start, span.Length));
                    break;
            }
    }

    private sealed class Builder(string source, Action<int, string>? recordImageAlternativeText, bool renderLiteralEscapes)
    {
        private readonly bool _hasUnderline = source.Contains("<u>", StringComparison.Ordinal);
        private readonly List<MarkdownInlineDecoration> _inlines = [];
        private readonly List<MarkdownBlockDecoration> _blocks = [];

        internal MarkdownDocumentLayout Build()
        {
            _inlines.Sort(static (left, right) => left.Start.CompareTo(right.Start));
            _blocks.Sort(static (left, right) => left.Start.CompareTo(right.Start));
            return new(_inlines, _blocks);
        }

        internal void Add(Block block, bool topLevel = false)
        {
            if (!TryBounds(block.Span, out var start, out var end)) return;
            switch (block)
            {
                case MdTable table:
                    if (topLevel && TryLineRange(start, TableEnd(table, start, end), out var tableStart, out var tableEnd))
                        AddBlock(tableStart, tableEnd, MarkdownBlockKind.Table);
                    // Table cells keep their source markers when the table cannot be rendered as a unit.
                    return;
                case MathBlock math:
                    if (topLevel && math.ClosingFencedCharCount > 0 &&
                        TryLineRange(start, end, out var mathStart, out var mathEnd))
                        AddBlock(mathStart, mathEnd, MarkdownBlockKind.Math, value: math.Lines.ToString());
                    return;
                case ParagraphBlock paragraph when topLevel && TryRichParagraph(paragraph, start, end):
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
                    AddQuote(quote, start, end);
                    break;
                case FencedCodeBlock fence:
                    AddCode(fence, start, end);
                    return;
                case CodeBlock:
                    AddBlock(start, end, MarkdownBlockKind.Code);
                    return;
                case LinkReferenceDefinitionGroup:
                case LinkReferenceDefinition:
                    return;
            }

            if (block is ContainerBlock container)
                foreach (var child in container) Add(child);
            if (block is LeafBlock { Inline: { } inlines })
                AddChildren(inlines);
        }

        private bool TryRichParagraph(ParagraphBlock paragraph, int start, int end)
        {
            if (!TryLineRange(start, end, out var lineStart, out var lineEnd)) return false;
            var inline = FirstContent(paragraph);
            if (inline is null || !TryInlineBounds(inline.Span, out var contentStart, out var contentEnd) ||
                SkipSpace(lineStart, contentStart) != contentStart || SkipSpace(contentEnd, lineEnd) != lineEnd)
                return false;
            switch (inline)
            {
                case LinkInline { IsImage: true, Reference: null } image when !string.IsNullOrEmpty(image.Url):
                    AddBlock(lineStart, lineEnd, MarkdownBlockKind.Image, value: image.Url);
                    RecordImageAlternativeText(lineStart, image);
                    return true;
                case MathInline { DelimiterCount: 2 } math:
                    AddBlock(lineStart, lineEnd, MarkdownBlockKind.Math, value: math.Content.ToString());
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

        private void AddQuote(QuoteBlock quote, int start, int end)
        {
            AddBlock(start, end, MarkdownBlockKind.Quote);
            foreach (var line in quote.QuoteLines)
            {
                if (!line.QuoteChar) continue;
                var marker = line.TriviaBefore.End + 1;
                if (marker >= start && marker < end && source[marker] == '>')
                    AddInline(marker, marker + 1, MarkdownInlineKind.Marker, "▏");
            }
        }

        private void AddList(ListBlock list)
        {
            long order = long.TryParse(list.OrderedStart, NumberStyles.None, CultureInfo.InvariantCulture, out var first) ? first : 1;
            foreach (var child in list)
            {
                if (child is not ListItemBlock item || !TryBounds(item.Span, out var start, out var end)) continue;
                var paragraph = item.FirstOrDefault() as ParagraphBlock;
                var task = paragraph is null ? null : FirstContent(paragraph) as TaskList;
                var taskRendered = false;
                var markerEnd = start;
                if (list.IsOrdered)
                    while (markerEnd < end && char.IsAsciiDigit(source[markerEnd])) markerEnd++;
                if (markerEnd < end && source[markerEnd] == (list.IsOrdered ? list.OrderedDelimiter : list.BulletType))
                {
                    var marker = list.IsOrdered ? order.ToString(CultureInfo.InvariantCulture) + "." : "•";
                    AddBlock(start, end, MarkdownBlockKind.ListItem, value: marker);
                    if (task is not null && TryInlineBounds(task.Span, out var taskStart, out var taskEnd) &&
                        taskStart > markerEnd && SkipSpace(markerEnd + 1, taskStart) == taskStart)
                    {
                        taskRendered = true;
                        AddInline(start, taskEnd, MarkdownInlineKind.Task, task.Checked ? "☑" : "☐", start, taskEnd);
                    }
                    else
                        AddInline(start, markerEnd + 1, MarkdownInlineKind.Marker, marker);
                }
                order++;
                foreach (var nested in item)
                {
                    if (taskRendered && ReferenceEquals(nested, paragraph)) AddChildren(paragraph!.Inline!, task);
                    else Add(nested);
                }
            }
        }

        private void AddCode(FencedCodeBlock fence, int start, int end)
        {
            // Only paired fences reserve a gutter and a horizontal scroll area.
            AddBlock(start, end, MarkdownBlockKind.Code,
                level: fence.ClosingFencedCharCount > 0 ? fence.OpeningFencedCharCount : 0, value: fence.Info);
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
                case CodeInline code when TryInlineBounds(code.Span, out var start, out var end):
                    AddDelimited(start, end, code.DelimiterCount, MarkdownInlineKind.Code);
                    break;
                case MathInline math when TryInlineBounds(math.Span, out var start, out var end):
                    AddInline(start, end, MarkdownInlineKind.Math, math.Content.ToString(), start, end);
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
                case LiteralInline { IsFirstCharacterEscaped: true } literal
                    when renderLiteralEscapes && TryInlineBounds(literal.Span, out var escape, out _) && source[escape] == '\\':
                    AddInline(escape, escape + 1, MarkdownInlineKind.Hidden);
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

        private void AddLink(LinkInline link)
        {
            if (!TryInlineBounds(link.Span, out var start, out var end)) return;
            // Keep the label editable while its address is still empty.
            if (string.IsNullOrEmpty(link.Url) &&
                (link.IsImage || link.IsAutoLink || !source.AsSpan(start, end - start).EndsWith("]()"))) return;
            if (link.IsImage && link.Reference is not null) return;
            if (link.IsImage)
            {
                AddInline(start, end, MarkdownInlineKind.Image, link.Url, start, end);
                RecordImageAlternativeText(start, link);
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
            // Bare shortcuts retain their visible brackets. Only an explicit reference has a reusable suffix.
            if (link.Reference != null && (textEnd + 2 >= end || source[textEnd + 1] != '[')) return;
            AddInline(start, start + 1, MarkdownInlineKind.Hidden, revealStart: start, revealEnd: end);
            AddInline(start + 1, textEnd, MarkdownInlineKind.Link, link.Url, start, end);
            AddInline(textEnd, end, MarkdownInlineKind.Hidden, revealStart: start, revealEnd: end);
            AddChildren(link);
        }

        private void RecordImageAlternativeText(int start, LinkInline image)
        {
            if (recordImageAlternativeText is null) return;
            var text = new StringBuilder();
            AppendInlineText(text, image, source);
            recordImageAlternativeText(start, text.ToString());
        }

        private void AddDelimited(int start, int end, int delimiter, MarkdownInlineKind kind, string? value = null)
        {
            if (delimiter <= 0 || end - start <= delimiter * 2) return;
            AddInline(start, start + delimiter, MarkdownInlineKind.Hidden, revealStart: start, revealEnd: end);
            if (kind is MarkdownInlineKind.Code or MarkdownInlineKind.Link)
                AddInline(start + delimiter, end - delimiter, kind, value, start, end);
            else AddInline(start + delimiter, end - delimiter, kind, value);
            AddInline(end - delimiter, end, MarkdownInlineKind.Hidden, revealStart: start, revealEnd: end);
        }

        private void AddInline(int start, int end, MarkdownInlineKind kind, string? value = null,
            int revealStart = -1, int revealEnd = -1)
        {
            if (start < 0 || start >= end || end > source.Length) return;
            var item = new MarkdownInlineDecoration(start, end - start, kind, value, revealStart, revealEnd - revealStart);
            // AvalonEdit styles can span physical lines. A replacement needs to
            // fit on one physical line to become a single visual element.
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
                start += length + 1;
            }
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

        private bool TryLineRange(int start, int end, out int lineStart, out int lineEnd)
        {
            lineStart = LineStart(start);
            lineEnd = LineEnd(end);
            return SkipSpace(lineStart, start) == start && SkipSpace(end, lineEnd) == lineEnd;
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
