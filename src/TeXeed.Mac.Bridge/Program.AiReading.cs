using Markdig;
using Markdig.Extensions.Tables;
using Markdig.Syntax;
using Markdig.Syntax.Inlines;
using TeXeed.App.AI;
using TeXeed.App.Controls;

namespace TeXeed.Mac.Bridge;

internal static partial class Program
{
    private sealed record MacHiddenRange(int Start, int Length);
    private sealed record MacAnswerPresentation(MacReadingFormula[] Formulas, MacReadingTable[] Tables, MacReadingHeading[] Headings);
    private sealed record MacReadingHeading(string Key, int Level, int Start, int End, int TitleStart, int TitleLength);
    private sealed record MacReadingFormula(int Start, int Length, string Source, string CopyTex, bool Display,
        string? Number, string? Reference, bool Parenthesize, string? Label, MacFormulaTarget? Target = null);
    private sealed record MacFormulaTarget(string TurnId, string SegmentId, int Offset, int Length);
    private sealed record MacReadingTable(int Start, int Length, MacReadingCell[][] Rows);
    private sealed record MacReadingCell(int Start, int Length, string Text, string? Alignment);

    private static MacAnswerSegment[] RenderAnswerSegments(AiConversation conversation, AiTurn turn)
    {
        var segments = AnswerSegments(turn);
        var source = ReadingSegments(segments);
        if (AiFormGrading.IsApplied(turn))
            source = source.Select(segment => AiFormGrading.HasCandidate(segment.Text)
                ? segment with { Hidden = AiFormGrading.HiddenRanges(segment.Text).Select(range => new MacHiddenRange(range.Start, range.Length)).ToArray() }
                : segment).ToArray();
        var candidates = new Dictionary<string, MacAnswerSegment[]>(StringComparer.Ordinal) { [turn.Id] = source };
        var equations = new Dictionary<(string Turn, string? Segment, string Key), (MacFormulaTarget Target, string Number)?>();
        return source.Select(segment =>
        {
            if (segment.Presentation is not { } presentation || !presentation.Formulas.Any(formula => formula.Reference is not null))
                return segment;
            var formulas = presentation.Formulas.Select(formula => formula.Reference is { } reference
                ? ResolveReference(segment.Id, formula, reference) : formula).ToArray();
            return segment with { Presentation = presentation with { Formulas = formulas } };
        }).ToArray();

        MacReadingFormula ResolveReference(string ownerSegment, MacReadingFormula formula, string reference)
        {
            var qualified = AiEquationIndex.TrySplit(reference, out _, out var local);
            var cited = turn;
            var number = 0;
            if (qualified)
            {
                cited = AiEquationIndex.TargetTurn(conversation.Turns, turn, reference, out number);
                if (cited is null) return formula;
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
            if (match is not { } resolved) return formula;
            return formula with
            {
                Number = cited.Id == turn.Id ? resolved.Number : $"{number}:{resolved.Number}",
                Target = resolved.Target
            };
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
        var formulas = ReadingMath(source);
        var tables = ReadingTables(source, formulas);
        var headings = includeHeadings ? ReadingHeadings(segment) : [];
        if (formulas.Length == 0 && tables.Length == 0 && headings.Length == 0) return segment;
        return segment with
        {
            Presentation = new(formulas.Select(token => new MacReadingFormula(token.OriginalOffset, token.OriginalLength,
                token.Source, token.CopyTex, token.Display, token.Number, token.Reference, token.Parenthesize, token.Label)).ToArray(), tables, headings)
        };
    }).ToArray();

    private static MacReadingHeading[] ReadingHeadings(MacAnswerSegment segment)
    {
        var source = segment.Text;
        if (!CouldContainHeading(source)) return [];
        var math = source.AsSpan().ContainsAny('$', '\\') ? new ChatMath() : null;
        var prepared = math?.Prepare(source, ChatMarkdown.ReadingPipeline) ?? source;
        var document = ChatMarkdown.Parse(prepared, ChatMarkdown.ReadingPipeline, out _, segment.IsRevision);
        int Original(int offset) => Math.Clamp(math?.OriginalPosition(offset) ?? offset, 0, source.Length);
        var result = new List<MacReadingHeading>();
        foreach (var heading in document.OfType<HeadingBlock>())
        {
            var start = Original(heading.Span.Start);
            var end = Original(heading.Span.End + 1);
            while (start > 0 && source[start - 1] is not ('\r' or '\n')) start--;
            while (end < source.Length && source[end] is not ('\r' or '\n')) end++;
            if (end < source.Length && source[end] == '\r') end++;
            if (end < source.Length && source[end] == '\n') end++;
            var titleStart = heading.Inline?.FirstChild is { } first ? Original(first.Span.Start) : start;
            var titleEnd = heading.Inline?.LastChild is { } last ? Original(last.Span.End + 1) : titleStart;
            if (start < end && start <= titleStart && titleStart <= titleEnd && titleEnd <= end)
                result.Add(new(segment.Id + ":" + heading.Span.Start, heading.Level, start, end, titleStart, titleEnd - titleStart));
        }
        return [.. result];
    }

    private static bool CouldContainHeading(string source)
    {
        var end = 0;
        while (end < source.Length)
        {
            var row = source.AsSpan(end);
            var length = row.IndexOfAny('\r', '\n');
            if (length < 0) length = row.Length;
            var line = row[..length].TrimStart();
            if (!line.IsEmpty && line[0] is '#' or '=' or '-') return true;
            end += length + 1;
        }
        return false;
    }

    private static ChatMath.Token[] ReadingMath(string source)
    {
        if (!source.AsSpan().ContainsAny('$', '\\')) return [];
        var math = MarkdownView.RevisionMath(source, 0);
        if (math.Tokens.Count == 0) return [];
        var parsed = Markdown.Parse(source, ChatMarkdown.ReadingPipeline);
        var protectedSpans = parsed.Descendants<LinkInline>().SelectMany(link => new[] { link.UrlSpan, link.TitleSpan })
            .Concat(parsed.Descendants<AutolinkInline>().Select(link => link.Span))
            .Concat(parsed.Descendants<LinkReferenceDefinition>().Select(reference => reference.Span))
            .Where(span => span.Start > 0 && span.End >= span.Start).OrderBy(span => span.Start).ToArray();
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
