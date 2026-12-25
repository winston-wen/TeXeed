using Markdig;
using System.Text.Json.Serialization;
using Markdig.Extensions.CustomContainers;
using Markdig.Extensions.Tables;
using Markdig.Syntax;
using Markdig.Syntax.Inlines;
using TeXeed.App.AI;
using TeXeed.App.Controls;

namespace TeXeed.Mac.Bridge;

internal static partial class Program
{
    private sealed record MacHiddenRange(int Start, int Length);
    private sealed record MacAnswerPresentation(MacReadingFormula[] Formulas, MacReadingTable[] Tables, MacReadingHeading[] Headings,
        MacReadingLink[]? Links = null, MacReadingStyle[]? Styles = null,
        [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] MacListJoin[]? ListJoins = null,
        [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] MacReadingQuote[]? Quotes = null,
        [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] MacHiddenRange[]? QuoteHidden = null,
        [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] MacReadingListItem[]? ListItems = null,
        [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] MacHiddenRange[]? ListHidden = null,
        [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] MacHiddenRange[]? TextHidden = null,
        [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] MacReadingColumns[]? Columns = null,
        [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] MacHiddenRange[]? PracticeParagraphs = null);
    private sealed record MacReadingColumns(int Start, int Length, MacHiddenRange[] Cells);
    private sealed record MacReadingListItem(int Start, int End, int Group, int Level, int Leading, long? Number);
    private sealed record MacReadingQuote(int Start, int End, int Level,
        [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] int ListLeading = 0);
    private sealed record MacListJoin(int Start, bool Sibling);
    private sealed record MacReadingStyle(int Start, int Length, int Traits);
    [Flags]
    private enum MacReadingTrait { Hidden = 1, Emphasis = 2, Italic = 4, Strike = 8, Code = 16, CodeBlock = 32, ThematicBreak = 64 }
    private sealed record MacReadingLink(int Start, int Length, int LabelStart, int LabelLength, string? Destination,
        MacFormulaTarget? Target = null, string? ImageAlternative = null);
    private sealed record MacReadingHeading(string Key, int Level, int Start, int End, int TitleStart, int TitleLength,
        [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] bool WideInline = false);
    private sealed record MacReadingFormula(int Start, int Length, string Source, string CopyTex, bool Display,
        string? Number, string? Reference, bool Parenthesize, string? Label, MacFormulaTarget? Target = null,
        [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] AiHistoricalEquation? HistoricalPreview = null);
    private sealed record MacFormulaTarget(string TurnId, string SegmentId, int Offset, int Length);
    private sealed record MacReadingTable(int Start, int Length, MacReadingCell[][] Rows);
    private sealed record MacReadingCell(int Start, int Length, string Text, string? Alignment);

    private static MacAnswerSegment[] RenderAnswerSegments(AiConversation conversation, AiTurn turn,
        MacAnswerSegment[]? displayed = null)
    {
        var source = ReadingSegments(displayed ?? AnswerSegments(turn));
        if (AiFormGrading.IsApplied(turn))
            source = source.Select(segment => AiFormGrading.HasCandidate(segment.Text)
                ? segment with { Hidden = AiFormGrading.HiddenRanges(segment.Text).Select(range => new MacHiddenRange(range.Start, range.Length)).ToArray() }
                : segment).ToArray();
        var candidates = new Dictionary<string, MacAnswerSegment[]>(StringComparer.Ordinal) { [turn.Id] = source };
        var equations = new Dictionary<(string Turn, string? Segment, string Key), (MacFormulaTarget Target, string Number)?>();
        return source.Select(segment =>
        {
            if (segment.Presentation is not { } presentation) return segment;
            var formulas = presentation.Formulas.Any(formula => formula.Reference is not null)
                ? presentation.Formulas.Select(formula => formula.Reference is { } reference &&
                    ResolveReference(segment.Id, reference) is { } resolved
                    ? formula with { Number = resolved.Number, Target = resolved.Target } : formula).ToArray()
                : presentation.Formulas;
            var links = presentation.Links?.Select(link => link.ImageAlternative is null && link.Destination is { } destination &&
                destination.StartsWith('#') && ResolveReference(segment.Id, Uri.UnescapeDataString(destination[1..])) is { } resolved
                ? link with { Target = resolved.Target } : link).ToArray();
            return segment with { Presentation = presentation with { Formulas = formulas, Links = links } };
        }).ToArray();

        (MacFormulaTarget Target, string Number)? ResolveReference(string ownerSegment, string reference)
        {
            var qualified = AiEquationIndex.TrySplit(reference, out _, out var local);
            var cited = turn;
            var number = 0;
            if (qualified)
            {
                cited = AiEquationIndex.TargetTurn(conversation.Turns, turn, reference, out number);
                if (cited is null) return null;
            }
            var scopedSegment = qualified ? null : ownerSegment;
            var key = AiEquationIndex.EffectiveKey(turn, reference, local, ownerSegment);
            if (!equations.TryGetValue((cited.Id, scopedSegment, key), out var match))
            {
                if (!candidates.TryGetValue(cited.Id, out var citation))
                    candidates[cited.Id] = citation = ReadingSegments(AnswerSegments(cited), includeHeadings: false);
                match = FindEquation(cited.Id, citation, scopedSegment, key);
                equations.Add((cited.Id, scopedSegment, key), match);
            }
            if (match is not { } resolved) return null;
            return (resolved.Target, cited.Id == turn.Id ? resolved.Number : $"{number}:{resolved.Number}");
        }
    }

    private static (MacFormulaTarget Target, string Number)? FindEquation(string turnId, MacAnswerSegment[] segments,
        string? scopedSegment, string key)
    {
        (MacFormulaTarget Target, string Number)? found = null;
        foreach (var segment in segments)
        {
            if (scopedSegment is not null && scopedSegment != segment.Id || segment.Presentation is not { } presentation) continue;
            foreach (var formula in presentation.Formulas)
            {
                if (!formula.Display || formula.Number is not { } number ||
                    key != number && key != "eq-" + number && key != formula.Label) continue;
                if (found is not null) return null; // Duplicate equation names must not jump to the first occurrence.
                found = (new(turnId, segment.Id, formula.Start, formula.Length), number);
            }
        }
        return found;
    }

    private static MacAnswerSegment[] ReadingSegments(MacAnswerSegment[] segments, bool includeHeadings = true) => segments.Select(segment =>
    {
        var source = segment.Text;
        var linksPossible = includeHeadings && CouldContainLink(source);
        var lexicalPossible = includeHeadings && (source.AsSpan().ContainsAny('\\', '&', '[') ||
            source.Contains(" \n", StringComparison.Ordinal) || source.Contains(" \r", StringComparison.Ordinal) ||
            source.Contains("\t\n", StringComparison.Ordinal) || source.Contains("\t\r", StringComparison.Ordinal));
        var inlineDocument = linksPossible || lexicalPossible ? Markdown.Parse(source, ChatMarkdown.ReadingPipeline) : null;
        var formulas = ReadingMath(source, inlineDocument);
        var tables = ReadingTables(source, formulas);
        var (headings, listJoins, quotes, quoteHidden, listItems, listHidden, rules, containerFences, columns, practiceParagraphs) = includeHeadings
            ? ReadingBlockStructure(segment) : ([], null, null, null, null, null, null, null, null, null);
        var links = linksPossible && inlineDocument is not null ? ReadingLinks(source, inlineDocument) : null;
        var lexical = includeHeadings ? ReadingTextHidden(source, lexicalPossible ? inlineDocument : null, formulas) : null;
        if (containerFences is not null)
            lexical = lexical is null ? containerFences : lexical.Concat(containerFences).OrderBy(range => range.Start).ToArray();
        var styles = includeHeadings ? ReadingStyles(source, formulas, segment.IsRevision) : null;
        if (rules is { Length: > 0 })
            styles = styles is null ? rules : styles.Concat(rules).OrderBy(style => style.Start).ToArray();
        if (formulas.Length == 0 && tables.Length == 0 && headings.Length == 0 && links is null && styles is null &&
            listJoins is null && quotes is null && lexical is null && practiceParagraphs is null) return segment;
        return segment with
        {
            Presentation = new(formulas.Select(token => new MacReadingFormula(token.OriginalOffset, token.OriginalLength,
                token.Source, token.CopyTex, token.Display, token.Number, token.Reference, token.Parenthesize, token.Label)).ToArray(),
                tables, headings, links, styles, listJoins, quotes, quoteHidden, listItems, listHidden, lexical, columns, practiceParagraphs)
        };
    }).ToArray();

    private static MacHiddenRange[]? ReadingTextHidden(string source, MarkdownDocument? document, ChatMath.Token[] formulas)
    {
        List<MacHiddenRange>? hidden = null;
        if (document is not null) foreach (var element in document.Descendants())
        {
            var start = element.Span.Start;
            var end = element.Span.End + 1;
            if (start < 0 || start >= end || end > source.Length) continue;
            switch (element)
            {
                case LiteralInline { IsFirstCharacterEscaped: true } when source[start] == '\\':
                    Add(start, start + 1); // The escaped glyph keeps its own source position.
                    break;
                case LineBreakInline:
                    // Markdig's break span starts on the backslash or the newline;
                    // trailing spaces are deliberately not part of the preceding Run.
                    var endOfText = start;
                    while (endOfText > 0 && source[endOfText - 1] is ' ' or '\t') endOfText--;
                    Add(endOfText, start + (source[start] == '\\' ? 1 : 0));
                    break;
                case HtmlEntityInline or LinkDelimiterInline:
                    // WPF has no renderer for these inline nodes. Unknown
                    // entities and literal brackets already come in as Runs.
                    Add(start, end);
                    break;
                case LinkReferenceDefinition:
                    // The reference is resolved by Markdig, but is not a document row.
                    while (start > 0 && source[start - 1] is ' ' or '\t') start--;
                    while (end < source.Length && source[end] is ' ' or '\t') end++;
                    if (end < source.Length && source[end] == '\r') end++;
                    if (end < source.Length && source[end] == '\n') end++;
                    Add(start, end);
                    break;
            }
        }
        foreach (var formula in formulas)
        {
            if (!formula.Display) continue;
            // WPF protects display TeX by adding block boundaries before parsing.
            // Horizontal whitespace immediately beside it is paragraph syntax.
            var start = formula.OriginalOffset;
            var end = start + formula.OriginalLength;
            var before = start;
            var after = end;
            while (before > 0 && source[before - 1] is ' ' or '\t') before--;
            while (after < source.Length && source[after] is ' ' or '\t') after++;
            Add(before, start);
            Add(end, after);
        }
        return hidden?.OrderBy(range => range.Start).ToArray();
        void Add(int start, int end)
        {
            if (start < end) (hidden ??= []).Add(new(start, end - start));
        }
    }

    private static MacReadingStyle[]? ReadingStyles(string source, ChatMath.Token[] formulas, bool revision)
    {
        if (source.AsSpan().IndexOfAny("*_`~^") < 0 &&
            !source.Contains("++", StringComparison.Ordinal) && !source.Contains("==", StringComparison.Ordinal) &&
            !source.Contains("\n    ", StringComparison.Ordinal) && !source.StartsWith("    ", StringComparison.Ordinal)) return null;
        // Keep all projected offsets in the original text. TeX punctuation must not
        // contribute Markdown delimiters, including between two parts of an emphasis span.
        char[]? masked = null;
        foreach (var formula in formulas)
        {
            var text = source.AsSpan(formula.OriginalOffset, formula.OriginalLength);
            if (text.IndexOfAny("*_`~") < 0) continue;
            masked ??= source.ToCharArray();
            for (var i = formula.OriginalOffset; i < formula.OriginalOffset + formula.OriginalLength; i++)
                if (masked[i] is not ('\r' or '\n')) masked[i] = 'x';
        }
        var events = new List<(int Offset, MacReadingTrait Trait, int Delta)>();
        var document = ChatMarkdown.Parse(masked is null ? source : new string(masked), ChatMarkdown.ReadingPipeline, out _, revision);
        foreach (var node in document.Descendants())
        {
            var start = node.Span.Start;
            var end = node.Span.End + 1;
            switch (node)
            {
                case EmphasisInline emphasis:
                    Delimit(start, end, emphasis.DelimiterCount, emphasis.DelimiterChar == '~'
                        ? MacReadingTrait.Strike : emphasis.DelimiterCount >= 2 ? MacReadingTrait.Emphasis : MacReadingTrait.Italic);
                    break;
                case CodeInline code:
                    Delimit(start, end, code.DelimiterCount, MacReadingTrait.Code);
                    break;
                case FencedCodeBlock fence:
                    if (start < 0 || end <= start || end > source.Length) break;
                    var body = start;
                    while (body < end && source[body] is not ('\r' or '\n')) body++;
                    if (body < end && source[body] == '\r') body++;
                    if (body < end && source[body] == '\n') body++;
                    var closing = end;
                    if (fence.ClosingFencedCharCount > 0)
                        while (closing > body && source[closing - 1] is not ('\r' or '\n')) closing--;
                    Add(start, body, MacReadingTrait.Hidden);
                    Add(body, closing, MacReadingTrait.CodeBlock);
                    Add(closing, end, MacReadingTrait.Hidden);
                    break;
                case CodeBlock:
                    Add(start, end, MacReadingTrait.CodeBlock);
                    break;
            }
        }
        if (events.Count == 0) return null;
        events.Sort((a, b) => a.Offset.CompareTo(b.Offset));
        var traits = new int[6];
        var output = new List<MacReadingStyle>();
        var previous = events[0].Offset;
        var current = 0;
        foreach (var group in events.GroupBy(item => item.Offset))
        {
            if (current != 0 && group.Key > previous) output.Add(new(previous, group.Key - previous, current));
            foreach (var item in group)
            {
                var bit = System.Numerics.BitOperations.TrailingZeroCount((uint)item.Trait);
                traits[bit] += item.Delta;
                if (traits[bit] > 0) current |= (int)item.Trait;
                else current &= ~(int)item.Trait;
            }
            previous = group.Key;
        }
        return [.. output];

        void Delimit(int first, int last, int length, MacReadingTrait trait)
        {
            if (last - first <= length * 2 || length <= 0) return;
            Add(first, first + length, MacReadingTrait.Hidden);
            Add(first + length, last - length, trait);
            Add(last - length, last, MacReadingTrait.Hidden);
        }
        void Add(int first, int last, MacReadingTrait trait)
        {
            if (first < 0 || last > source.Length || first >= last) return;
            events.Add((first, trait, 1));
            events.Add((last, trait, -1));
        }
    }

    private static bool CouldContainLink(string source) =>
        source.AsSpan().ContainsAny('[', '<', '@') || source.Contains("://", StringComparison.Ordinal);

    private static MacReadingLink[]? ReadingLinks(string source, MarkdownDocument document)
    {
        var result = new List<MacReadingLink>();
        foreach (var node in document.Descendants())
        {
            if (node is LinkInline { IsImage: true } image)
            {
                var start = image.Span.Start;
                var end = image.Span.End + 1;
                if (start < 0 || end <= start || end > source.Length) continue;
                result.Add(new(start, end - start, start, 0, image.Url, ImageAlternative: ImageText(image)));
            }
            else if (node is LinkInline { FirstChild: { } first, LastChild: { } last } link)
                Add(link.Span.Start, link.Span.End + 1, first.Span.Start, last.Span.End + 1, link.Url);
            else if (node is AutolinkInline automatic)
            {
                var start = automatic.Span.Start;
                var end = automatic.Span.End + 1;
                var angle = start >= 0 && end > start + 2 && end <= source.Length &&
                    source[start] == '<' && source[end - 1] == '>';
                Add(start, end, start + (angle ? 1 : 0), end - (angle ? 1 : 0),
                    automatic.IsEmail ? "mailto:" + automatic.Url : automatic.Url);
            }
        }
        return result.Count > 0 ? result.OrderBy(link => link.Start).ToArray() : null;

        void Add(int start, int end, int labelStart, int labelEnd, string? destination)
        {
            if (start < 0 || labelStart < start || labelEnd <= labelStart || labelEnd > end || end > source.Length) return;
            if (destination?.StartsWith('#') != true)
                destination = Uri.TryCreate(destination, UriKind.Absolute, out var uri) && uri.Scheme is "http" or "https" or "mailto"
                    ? uri.AbsoluteUri : null;
            result.Add(new(start, end - start, labelStart, labelEnd - labelStart, destination));
        }
    }

    private static string ImageText(Markdig.Syntax.Inlines.Inline inline) => inline switch
    {
        LiteralInline literal => literal.Content.ToString(),
        CodeInline code => code.Content,
        AutolinkInline link => link.Url,
        ContainerInline container => string.Concat(container.Select(ImageText)),
        _ => ""
    };

    private static Uri? ReadingImageUri(string root, string? destination)
    {
        if (string.IsNullOrWhiteSpace(destination)) return null;
        if (Uri.TryCreate(destination, UriKind.Absolute, out var absolute))
            return absolute.Scheme is "file" or "http" or "https" ? absolute : null;
        try { return new Uri(Path.GetFullPath(Path.Combine(root, Uri.UnescapeDataString(destination)))); }
        catch (Exception error) when (error is ArgumentException or NotSupportedException or UriFormatException) { return null; }
    }

    private static MacReadingHeading[] ReadingHeadings(MacAnswerSegment segment) =>
        ReadingBlockStructure(segment, includeListJoins: false).Headings;

    private static (MacReadingHeading[] Headings, MacListJoin[]? ListJoins, MacReadingQuote[]? Quotes, MacHiddenRange[]? QuoteHidden,
        MacReadingListItem[]? ListItems, MacHiddenRange[]? ListHidden, MacReadingStyle[]? RuleStyles,
        MacHiddenRange[]? ContainerFences, MacReadingColumns[]? Columns, MacHiddenRange[]? PracticeParagraphs) ReadingBlockStructure(
        MacAnswerSegment segment, bool includeListJoins = true)
    {
        var source = segment.Text;
        var mayHavePracticeParagraphs = includeListJoins && source.Contains('\n') &&
            source.Contains("{{", StringComparison.Ordinal) && AiForms.Token.IsMatch(source);
        if (!mayHavePracticeParagraphs && !CouldContainBlockStructure(source)) return ([], null, null, null, null, null, null, null, null, null);
        var math = source.AsSpan().ContainsAny('$', '\\') ? new ChatMath() : null;
        var prepared = math?.Prepare(source, ChatMarkdown.ReadingPipeline) ?? source;
        var document = ChatMarkdown.Parse(prepared, ChatMarkdown.ReadingPipeline, out _, segment.IsRevision);
        int Original(int offset) => Math.Clamp(math?.OriginalPosition(offset) ?? offset, 0, source.Length);
        var result = new List<MacReadingHeading>();
        var hasContainers = source.Contains(":::", StringComparison.Ordinal);
        var headings = hasContainers ? document.Descendants<HeadingBlock>() : document.OfType<HeadingBlock>();
        foreach (var heading in headings)
        {
            var wideInline = false;
            if (heading.Parent != document)
            {
                var insideContainer = false;
                for (var parent = heading.Parent; parent is not null && parent != document; parent = parent.Parent)
                {
                    if (parent is not CustomContainer container) continue;
                    insideContainer = true;
                    wideInline |= container.Info == "columns" &&
                        container.OfType<CustomContainer>().Count(cell => cell.Info == "column") >= 2;
                }
                if (!insideContainer) continue;
            }
            var start = Original(heading.Span.Start);
            var end = Original(heading.Span.End + 1);
            while (start > 0 && source[start - 1] is not ('\r' or '\n')) start--;
            while (end < source.Length && source[end] is not ('\r' or '\n')) end++;
            if (end < source.Length && source[end] == '\r') end++;
            if (end < source.Length && source[end] == '\n') end++;
            var titleStart = heading.Inline?.FirstChild is { } first ? Original(first.Span.Start) : start;
            var titleEnd = heading.Inline?.LastChild is { } last ? Original(last.Span.End + 1) : titleStart;
            if (start < end && start <= titleStart && titleStart <= titleEnd && titleEnd <= end)
                result.Add(new(segment.Id + ":" + heading.Span.Start, heading.Level, start, end, titleStart, titleEnd - titleStart, wideInline));
        }
        if (!includeListJoins) return ([.. result], null, null, null, null, null, null, null, null, null);
        var (joins, listItems, listHidden, listIndents) = ReadingLists(document, source, Original);
        var (quotes, quoteHidden) = source.Contains('>') ? ReadingQuotes(document, source, Original, listIndents) : default;
        List<MacReadingStyle>? rules = null;
        foreach (var rule in document.Descendants<ThematicBreakBlock>())
        {
            var start = Original(rule.Span.Start);
            var end = Original(rule.Span.End + 1);
            // The thematic block owns all non-content on its physical line.
            // Keep the original Markdown in the segment and address it as an atom.
            while (start > 0 && source[start - 1] is not ('\r' or '\n')) start--;
            while (end > start && source[end - 1] is '\r' or '\n') end--;
            while (end < source.Length && source[end] is not ('\r' or '\n')) end++;
            if (start < end) (rules ??= []).Add(new(start, end - start, (int)MacReadingTrait.ThematicBreak));
        }
        if (rules is not null)
        {
            // A shallow thematic rule can end the list. Do not carry the
            // indentation of the following root paragraph over to its glyphs.
            Block? previous = null;
            foreach (var block in document)
            {
                if (previous is ThematicBreakBlock && block is ParagraphBlock paragraph)
                {
                    var start = Original(paragraph.Span.Start);
                    var row = start;
                    while (row > 0 && source[row - 1] is ' ' or '\t') row--;
                    if (row < start && (row == 0 || source[row - 1] is '\r' or '\n'))
                        rules.Add(new(row, start - row, (int)MacReadingTrait.Hidden));
                }
                previous = block;
            }
        }
        var (fences, columns, containerJoins) = hasContainers
            ? ReadingContainers(document, source, Original) : default;
        if (containerJoins is not null)
            joins = joins is null ? containerJoins : joins.Concat(containerJoins).OrderBy(join => join.Start).ToArray();
        List<MacHiddenRange>? practice = null;
        if (mayHavePracticeParagraphs)
        {
            foreach (var paragraph in document.Descendants<ParagraphBlock>())
            {
                var start = Original(paragraph.Span.Start);
                var end = Original(paragraph.Span.End + 1);
                if (end <= start) continue;
                var text = source.AsSpan(start, end - start);
                if (text.Contains('\n') && AiForms.Token.IsMatch(text))
                    (practice ??= []).Add(new(start, end - start));
            }
        }
        return ([.. result], joins, quotes, quoteHidden, listItems, listHidden, rules?.OrderBy(rule => rule.Start).ToArray(),
            fences, columns, practice?.ToArray());
    }

    private static (MacHiddenRange[]? Fences, MacReadingColumns[]? Columns, MacListJoin[]? Joins) ReadingContainers(
        MarkdownDocument document, string source, Func<int, int> original)
    {
        List<MacHiddenRange>? fences = null;
        List<MacReadingColumns>? groups = null;
        List<MacListJoin>? joins = null;
        var visitedParents = new HashSet<ContainerBlock>();
        foreach (var node in document.Descendants<CustomContainer>())
        {
            var first = original(node.Span.Start);
            var last = original(node.Span.End + 1);
            if (first >= last || source[first] != ':') continue;
            var start = LineStart(first);
            var openingEnd = AfterLine(first);
            AddFence(start, openingEnd);
            var end = last;
            if (node.ClosingFencedCharCount > 0)
            {
                var closingStart = last;
                while (closingStart > openingEnd && source[closingStart - 1] is '\n' or '\r') closingStart--;
                closingStart = LineStart(closingStart);
                if (closingStart >= openingEnd)
                {
                    end = AfterLine(closingStart);
                    AddFence(closingStart, end);
                }
            }
            if (node.Count > 0) (joins ??= []).Add(new(original(node[0].Span.Start), false));
            if (node.Parent is { } parent && visitedParents.Add(parent))
            {
                Block? previous = null;
                foreach (var sibling in parent)
                {
                    if (previous is CustomContainer) (joins ??= []).Add(new(original(sibling.Span.Start), false));
                    previous = sibling;
                }
            }
            if (node.Info != "columns") continue;
            var cells = node.OfType<CustomContainer>().Where(cell => cell.Info == "column").Select(cell =>
            {
                var bodyStart = AfterLine(original(cell.Span.Start));
                var bodyEnd = original(cell.Span.End + 1);
                if (cell.ClosingFencedCharCount > 0)
                {
                    while (bodyEnd > bodyStart && source[bodyEnd - 1] is '\n' or '\r') bodyEnd--;
                    bodyEnd = LineStart(bodyEnd);
                }
                return new MacHiddenRange(bodyStart, Math.Max(0, bodyEnd - bodyStart));
            }).ToArray();
            if (cells.Length >= 2)
                (groups ??= []).Add(new(start, end - start, cells));
        }
        return (fences?.OrderBy(fence => fence.Start).ToArray(), groups?.OrderBy(group => group.Start).ToArray(),
            joins?.Distinct().OrderBy(join => join.Start).ToArray());

        int LineStart(int offset)
        {
            while (offset > 0 && source[offset - 1] is not ('\r' or '\n')) offset--;
            return offset;
        }
        int AfterLine(int offset)
        {
            while (offset < source.Length && source[offset] is not ('\r' or '\n')) offset++;
            if (offset < source.Length && source[offset] == '\r') offset++;
            if (offset < source.Length && source[offset] == '\n') offset++;
            return offset;
        }
        void AddFence(int start, int end)
        {
            if (end > start) (fences ??= []).Add(new(start, end - start));
        }
    }

    private static (MacListJoin[]?, MacReadingListItem[]?, MacHiddenRange[]?, Dictionary<ListBlock,(int Level,int Leading)>?) ReadingLists(
        MarkdownDocument document, string source, Func<int,int> original)
    {
        List<MacListJoin>? joins = null;
        List<MacReadingListItem>? projection = null;
        List<MacHiddenRange>? prefixes = null;
        Dictionary<ListBlock,(int Level,int Leading)>? groups = null;
        foreach (var list in document.Descendants<ListBlock>())
        {
            var items = list.OfType<ListItemBlock>().ToArray();
            if (items.Length == 0) continue;
            var firstNumber = list.IsOrdered && int.TryParse(list.OrderedStart, out var initial) && initial > 0 ? initial : 1;
            var columns = list.IsOrdered ? ((long)firstNumber + items.Length - 1).ToString().Length : 1;
            var level = 1;
            var leading = 27 + (columns - 1) * 9;
            for (var parent = list.Parent; groups is not null && parent is not null; parent = parent.Parent)
            {
                if (parent is not ListBlock owner || !groups.TryGetValue(owner, out var prior)) continue;
                level += prior.Level;
                leading += prior.Leading;
                break;
            }
            (groups ??= []).Add(list, (level,leading));
            var group = original(list.Span.Start);
            for (var index = 0; index < items.Length; index++)
            {
                var item = items[index];
                var marker = original(item.Span.Start);
                var end = original(item.Span.End + 1);
                if (end > marker && source[end - 1] is not ('\r' or '\n'))
                {
                    while (end < source.Length && source[end] is not ('\r' or '\n')) end++;
                    if (end < source.Length && source[end] == '\r') end++;
                    if (end < source.Length && source[end] == '\n') end++;
                }
                if (marker >= end) continue;
                var start = marker;
                while (start > 0 && source[start - 1] is not ('\r' or '\n')) start--;
                var prefix = marker;
                if (char.IsAsciiDigit(source[prefix]))
                {
                    while (prefix < end && char.IsAsciiDigit(source[prefix])) prefix++;
                    if (prefix < end && source[prefix] is '.' or ')') prefix++;
                }
                else if (source[prefix] is '-' or '+' or '*') prefix++;
                if (prefix == marker) continue;
                while (prefix < end && source[prefix] is ' ' or '\t') prefix++;
                (prefixes ??= []).Add(new(start, prefix - start));
                foreach (var paragraph in item.OfType<ParagraphBlock>())
                    ListParagraphWhitespace(paragraph, start, source, original, prefixes);
                (joins ??= []).Add(new(prefix, index != 0));
                (projection ??= []).Add(new(start, end, group, level, leading, list.IsOrdered ? (long)firstNumber + index : null));
            }
        }
        return (joins?.OrderBy(j => j.Start).ToArray(),
                projection?.OrderBy(p => p.Start).ThenBy(p => p.Level).ToArray(),
                prefixes?.OrderBy(p => p.Start).ToArray(), groups);
    }

    private static void ListParagraphWhitespace(ParagraphBlock paragraph, int markerLine, string source,
        Func<int,int> original, List<MacHiddenRange> hidden)
    {
        var start = original(paragraph.Span.Start);
        var end = original(paragraph.Span.End + 1);
        var quoteDepth = 0;
        for (var parent = paragraph.Parent; parent is not null; parent = parent.Parent)
            if (parent is QuoteBlock) quoteDepth++;
        var firstLine = start;
        while (firstLine > 0 && source[firstLine - 1] is not ('\r' or '\n')) firstLine--;
        if (firstLine != markerLine && firstLine < start) hidden.Add(new(firstLine, start - firstLine));

        // Markdig's list paragraph has already resolved continuations.
        // Preserve their line breaks but not padding syntax from the source.
        for (var row = start; row < end;)
        {
            var stop = row;
            while (stop < end && source[stop] is not ('\r' or '\n')) stop++;
            var tail = stop;
            while (tail > row && source[tail - 1] is ' ' or '\t') tail--;
            if (tail < stop) hidden.Add(new(tail, stop - tail));
            if (stop >= end) break;
            var following = stop;
            if (source[following] == '\r') following++;
            if (following < end && source[following] == '\n') following++;
            var ink = following;
            for (var level = 0; level < quoteDepth; level++)
            {
                var marker = ink;
                while (marker < end && source[marker] is ' ' or '\t') marker++;
                if (marker == end || source[marker] != '>') break;
                ink = marker + 1;
            }
            while (ink < end && source[ink] is ' ' or '\t') ink++;
            if (ink > following) hidden.Add(new(following, ink - following));
            row = ink;
        }
    }

    private static (MacReadingQuote[]?, MacHiddenRange[]?) ReadingQuotes(MarkdownDocument document, string source,
        Func<int,int> original, Dictionary<ListBlock,(int Level,int Leading)>? listIndents)
    {
        var blocks = document.Descendants<QuoteBlock>().ToArray();
        if (blocks.Length == 0) return (null, null);
        var quotes = new List<MacReadingQuote>(blocks.Length);
        var top = new List<MacReadingQuote>();
        var topBlocks = new List<QuoteBlock>();
        foreach (var quote in blocks)
        {
            int level = 1, listLeading = 0;
            for (var parent = quote.Parent; parent is not null; parent = parent.Parent)
            {
                if (parent is QuoteBlock) level++;
                if (listLeading == 0 && parent is ListBlock list && listIndents is not null &&
                    listIndents.TryGetValue(list, out var indent)) listLeading = indent.Leading;
            }
            var start = original(quote.Span.Start);
            var end = original(quote.Span.End + 1);
            while (start > 0 && source[start - 1] is not ('\r' or '\n')) start--;
            while (end < source.Length && source[end] is not ('\r' or '\n')) end++;
            if (end < source.Length && source[end] == '\r') end++;
            if (end < source.Length && source[end] == '\n') end++;
            if (end <= start) continue;
            var span = new MacReadingQuote(start, end, level, listLeading);
            quotes.Add(span);
            if (level == 1) { top.Add(span); topBlocks.Add(quote); }
        }
        var ordered = quotes.OrderBy(q => q.Start).ThenBy(q => q.Level).ToArray();
        var active = new List<MacReadingQuote>();
        var hidden = new List<MacHiddenRange>();
        var next = 0;
        foreach (var outer in top)
        {
            for (var row = outer.Start; row < outer.End;)
            {
                active.RemoveAll(q => q.End <= row);
                while (next < ordered.Length && ordered[next].Start <= row)
                {
                    if (ordered[next].End > row) active.Add(ordered[next]);
                    next++;
                }
                var depth = active.Max(q => q.Level);
                var cursor = row;
                for (var i = 0; i < depth; i++)
                {
                    var marker = cursor;
                    while (marker < outer.End && marker - cursor < 3 && source[marker] == ' ') marker++;
                    if (marker >= outer.End || source[marker] != '>') break;
                    cursor = marker + 1;
                    if (cursor < outer.End && source[cursor] is ' ' or '\t') cursor++;
                }
                if (cursor > row) hidden.Add(new(row, cursor - row));
                while (row < outer.End && source[row] is not ('\r' or '\n')) row++;
                if (row < outer.End && source[row] == '\r') row++;
                if (row < outer.End && source[row] == '\n') row++;
            }
        }
        // Quote syntax and a literal greater-than are different source tokens.
        // Only remove Markdown backslash escapes from literal inline runs in quotes.
        var escaped = new HashSet<int>();
        foreach (var literal in topBlocks.SelectMany(q => q.Descendants<LiteralInline>()))
        {
            var start = original(literal.Span.Start);
            var end = original(literal.Span.End + 1);
            if (start > 0 && start < source.Length && source[start] == '>' && source[start - 1] == '\\') start--;
            for (var i = start; i + 1 < end; i++)
            {
                if (source[i] != '\\') continue;
                var escape = source[i + 1];
                if (escape == '>' && escaped.Add(i)) hidden.Add(new(i, 1));
                if (escape is '\\' or '>') i++;
            }
        }
        return (ordered, hidden.Count == 0 ? null : hidden.OrderBy(r => r.Start).ToArray());
    }

    private static bool CouldContainBlockStructure(string source)
    {
        var end = 0;
        while (end < source.Length)
        {
            var row = source.AsSpan(end);
            var length = row.IndexOfAny('\r', '\n');
            if (length < 0) length = row.Length;
            var line = row[..length].TrimStart();
            if (!line.IsEmpty)
            {
                if (line[0] is '#' or '=' or '-' or '>' || line.StartsWith(":::")) return true;
                if (line.Length >= 3 && line[0] is '*' or '_' &&
                    line.TrimEnd().IndexOfAnyExcept(line[0], ' ', '\t') < 0) return true;
                if (line.Length > 1 && line[0] is '+' or '*' && line[1] is ' ' or '\t') return true;
                var digits = 0;
                while (digits < line.Length && digits < 9 && char.IsAsciiDigit(line[digits])) digits++;
                if (digits > 0 && digits + 1 < line.Length && line[digits] is '.' or ')' && line[digits + 1] is ' ' or '\t') return true;
            }
            end += length + 1;
        }
        return false;
    }

    private static ChatMath.Token[] ReadingMath(string source, MarkdownDocument? document = null)
    {
        if (!source.AsSpan().ContainsAny('$', '\\')) return [];
        var math = MarkdownView.RevisionMath(source, 0);
        if (math.Tokens.Count == 0) return [];
        var parsed = document ?? Markdown.Parse(source, ChatMarkdown.ReadingPipeline);
        var protectedSpans = parsed.Descendants<LinkInline>().SelectMany(link => new[] { link.UrlSpan, link.TitleSpan })
            .Concat(parsed.Descendants<AutolinkInline>().Select(link => link.Span))
            .Concat(parsed.Descendants<LinkReferenceDefinition>().Select(reference => reference.Span))
            .Where(span => span.Start > 0 && span.End >= span.Start)
            .Concat(parsed.Descendants<CodeInline>().Select(inline => inline.Span))
            .Concat(parsed.Descendants<CodeBlock>().Select(block => block.Span))
            .OrderBy(span => span.Start).ToArray();
        var spanIndex = 0;
        var result = new List<ChatMath.Token>();
        foreach (var token in math.Tokens.Values)
        {
            var start = token.OriginalOffset;
            while (spanIndex < protectedSpans.Length && protectedSpans[spanIndex].End < start) spanIndex++;
            if (spanIndex < protectedSpans.Length && protectedSpans[spanIndex].Start < start + token.OriginalLength) continue;
            result.Add(token);
        }
        return [.. result];
    }

    private static MacReadingTable[] ReadingTables(string source, ChatMath.Token[] formulas)
    {
        if (!source.Contains('|') || !source.AsSpan().ContainsAny('\r', '\n')) return [];
        // A TeX atom can contain raw pipes, backticks and emphasis characters. Mask it
        // with equal-length text before reading the physical table, keeping all UTF-16
        // positions in the original segment including cells containing formulas.
        char[]? masked = null;
        foreach (var token in formulas)
        {
            var raw = source.AsSpan(token.OriginalOffset, token.OriginalLength);
            if (raw.ContainsAny('\r', '\n') || !raw.ContainsAny('|', '\\', '`')) continue;
            masked ??= source.ToCharArray();
            masked.AsSpan(token.OriginalOffset, token.OriginalLength).Fill('x');
        }
        var layoutSource = masked is null ? source : new string(masked);
        var document = Markdown.Parse(layoutSource, MarkdownDocumentLayout.Pipeline);
        var tables = new List<MacReadingTable>();
        foreach (var table in document.OfType<Table>())
        {
            var start = table.Span.Start;
            while (start > 0 && source[start - 1] is not ('\r' or '\n')) start--;
            var end = Math.Min(source.Length, table.Span.End + 1);
            while (end < source.Length && source[end] is not ('\r' or '\n')) end++;
            if (MarkdownTableLayout.Parse(layoutSource[start..end]) is not { } layout) continue;
            var rows = layout.Rows.Select(row => row.Cells.Select((cell, column) => new MacReadingCell(
                start + cell.Start, cell.Length, source.Substring(start + cell.Start, cell.Length),
                layout.Columns[column] switch
                {
                    TableColumnAlign.Left => "left",
                    TableColumnAlign.Center => "center",
                    TableColumnAlign.Right => "right",
                    _ => null
                })).ToArray()).ToArray();
            tables.Add(new(start, end - start, rows));
        }
        return [.. tables];
    }
}
