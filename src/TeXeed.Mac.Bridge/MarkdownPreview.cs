using System.Globalization;
using System.Text;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using Markdig;
using Markdig.Extensions.Tables;
using Markdig.Renderers;
using Markdig.Renderers.Html;
using Markdig.Renderers.Html.Inlines;
using Markdig.Syntax;
using Markdig.Syntax.Inlines;
using TeXeed.App.Controls;

namespace TeXeed.Mac.Bridge;

internal static class MarkdownPreview
{
    private static readonly MarkdownPipeline Pipeline = new MarkdownPipelineBuilder()
        .UsePreciseSourceLocation().UsePipeTables().UseTaskLists().UseEmphasisExtras()
        .UseCjkFriendlyEmphasis().UseAutoLinks().DisableHtml().Build();

    internal sealed record Result(string Html, IReadOnlyList<Formula> Formulas, IReadOnlyList<EditableTable> Tables);
    internal sealed record EditableTable(string Id, int Start, string Source, string[][] Cells, string Kind = "table");
    internal sealed record LiveMarkdownCell(string Text, string Markdown, MarkdownInlineDecoration[] Inlines);
    internal sealed record CellResult(MarkdownTableEdit Edit, string Source, string[][] Cells, string Html,
        IReadOnlyList<Formula> Formulas, LiveMarkdownCell? LiveCell = null);

    internal sealed record Formula(string Id, string Source, bool Display, string? Number, string? Reference, bool Parenthesize)
    {
        [JsonIgnore] public string Original { get; init; } = "";
        [JsonIgnore] public string? EditId { get; init; }
    }

    internal static Result Render(string markdown, bool editable = true)
    {
        var math = new ChatMath();
        if (markdown.Contains('$') || markdown.Contains('\\')) math.Prepare(markdown, Pipeline);

        var original = Markdown.Parse(markdown, Pipeline);
        var protectedSpans = original.Descendants<LinkInline>().SelectMany(link => new[] { link.UrlSpan, link.TitleSpan })
            .Concat(original.Descendants<AutolinkInline>().Select(link => link.Span))
            .Concat(original.Descendants<LinkReferenceDefinition>().Select(reference => reference.Span))
            .Where(span => span.Start > 0 && span.End >= span.Start).OrderBy(span => span.Start).ToArray();
        var replacements = new Dictionary<string, Formula>(StringComparer.Ordinal);
        var offsets = new List<(int Start, int Delta)>();
        var prepared = new StringBuilder();
        var copied = 0;
        var protectedIndex = 0;
        foreach (var (id, token) in math.Tokens.OrderBy(pair => pair.Value.OriginalOffset))
        {
            var start = token.OriginalOffset;
            var end = start + token.OriginalLength;
            while (protectedIndex < protectedSpans.Length && protectedSpans[protectedIndex].End < start) protectedIndex++;
            if (protectedIndex < protectedSpans.Length && protectedSpans[protectedIndex].Start < end) continue;
            var number = token.Reference is { } reference ? math.Labels.GetValueOrDefault(reference) : token.Number;
            replacements[id] = new Formula(id, token.Source, token.Display, number, token.Reference, token.Parenthesize)
            {
                Original = markdown[start..end]
            };
            offsets.Add((start, id.Length - token.OriginalLength));
            // Keep the original block indentation; inserting display breaks here
            // would pull formulas out of nested lists and block quotes.
            prepared.Append(markdown, copied, start - copied).Append(id);
            copied = end;
        }
        var renderedSource = replacements.Count == 0 ? markdown : prepared.Append(markdown, copied, markdown.Length - copied).ToString();
        var document = replacements.Count == 0 ? original : Markdown.Parse(renderedSource, Pipeline);
        List<EditableTable> tables = [];
        if (editable)
        {
            tables = TagEditableTables(markdown, renderedSource, document, offsets);
            TagEditableText(markdown, original, document, offsets, tables);
            TagEditableMath(original, math, replacements, tables);
        }

        using var writer = new StringWriter(CultureInfo.InvariantCulture);
        var renderer = new HtmlRenderer(writer);
        Pipeline.Setup(renderer);
        var formulas = new FormulaRenderer(math.Prefix, replacements);
        if (replacements.Count != 0) renderer.ObjectRenderers.Replace<LiteralInlineRenderer>(formulas);
        renderer.Render(document);
        return new(writer.ToString(), formulas.Rendered, tables);
    }

    internal static CellResult EditCell(string source, int? row, int? column, string value)
    {
        var table = MarkdownTableLayout.Parse(source) ?? throw new InvalidDataException("此处的表格已有改动，请重新打开单元格。");
        if (row is not { } r || column is not { } c || (uint)r >= (uint)table.Rows.Count || (uint)c >= (uint)table.Columns.Count)
            throw new ArgumentException("找不到所选单元格。");
        if (MarkdownTableLayout.NormalizeInput(value) == table.Rows[r].Cells[c].Text)
            return ResultFor(table, new(0, 0, ""));
        if (TryCellEdit(table, r, c, value, out var edit, out var next)
            || TryCellEdit(table, r, c, EscapeCellSyntax(value), out edit, out next)) return ResultFor(next!, edit);
        throw new InvalidDataException("本次修改会改变表格结构，请调整单元格内容。");

        CellResult ResultFor(MarkdownTableLayout layout, MarkdownTableEdit changed)
        {
            var position = layout.Rows[r].Cells[c];
            var cell = Render(position.Markdown, editable: false);
            return new(changed, layout.Source, CellTexts(layout), cell.Html, cell.Formulas, BuildLiveCell(position));
        }
    }

    internal static LiveMarkdownCell BuildLiveCell(MarkdownTableCell cell)
    {
        if (cell.Markdown.IndexOfAny(['*', '_', '`', '[', '<', '$', '~', '&', '\\']) < 0)
            return new(cell.Text, cell.Markdown, []);
        var layout = MarkdownDocumentLayout.Parse(cell.Markdown, renderLiteralEscapes: true);
        var inlines = layout.Inlines.ToArray();
        var block = layout.Blocks.FirstOrDefault(item => item.Kind is MarkdownBlockKind.Image or MarkdownBlockKind.Math);
        if (block.Length > 0)
        {
            var kind = block.Kind == MarkdownBlockKind.Image ? MarkdownInlineKind.Image : MarkdownInlineKind.Math;
            inlines = inlines.Append(new(block.Start, block.Length, kind, block.Value)).OrderBy(item => item.Start).ToArray();
        }
        return new(cell.Text, cell.Markdown, inlines);
    }

    internal static CellResult EditText(string source, string kind, string value)
    {
        var text = kind switch
        {
            "paragraph" or "formula" => value.ReplaceLineEndings(source.Contains("\r\n", StringComparison.Ordinal) ? "\r\n" : "\n"),
            "heading" or "emphasis" => value.ReplaceLineEndings(" "),
            _ => throw new ArgumentException("找不到所选文字。")
        };
        var content = Render(text, editable: false);
        var html = content.Html.TrimEnd('\r', '\n');
        if (html.StartsWith("<p", StringComparison.Ordinal) && html.EndsWith("</p>", StringComparison.Ordinal)
            && html.IndexOf("</p>", StringComparison.Ordinal) == html.Length - 4)
        {
            // Preview already contains the outer heading, paragraph or emphasis element.
            html = html[(html.IndexOf('>') + 1)..^4];
        }
        return new(new(0, source.Length, text), text, [[text]], html, content.Formulas);
    }

    private static bool TryCellEdit(MarkdownTableLayout table, int row, int column, string value,
        out MarkdownTableEdit edit, out MarkdownTableLayout? next)
    {
        next = null;
        if (!table.TryGetEdit(row, column, value, out edit)) return false;
        next = MarkdownTableLayout.Parse(string.Concat(table.Source.AsSpan(0, edit.Start), edit.Text, table.Source.AsSpan(edit.Start + edit.Length)));
        if (next is null || !table.Columns.SequenceEqual(next.Columns) || table.Rows.Count != next.Rows.Count) return false;
        for (var r = 0; r < table.Rows.Count; r++)
        {
            if (table.Rows[r].IsHeader != next.Rows[r].IsHeader) return false;
            for (var c = 0; c < table.Columns.Count; c++)
                if ((r != row || c != column) && table.Rows[r].Cells[c].Markdown != next.Rows[r].Cells[c].Markdown) return false;
        }
        return true;
    }

    private static string EscapeCellSyntax(string value)
    {
        var escaped = new StringBuilder(value.Length);
        foreach (var character in value)
        {
            if (character is '`' or '[' or ']' or '$' or '\\') escaped.Append('\\');
            escaped.Append(character);
        }
        return escaped.ToString();
    }

    private static string[][] CellTexts(MarkdownTableLayout table) => table.Rows.Select(row => row.Cells.Select(cell => cell.Text).ToArray()).ToArray();

    private static List<EditableTable> TagEditableTables(string source, string rendered, MarkdownDocument document,
        IReadOnlyList<(int Start, int Delta)> substitutions)
    {
        var result = new List<EditableTable>();
        var nodes = document.OfType<Table>().ToDictionary(table => LineStart(rendered, table.Span.Start));
        if (nodes.Count == 0) return result;
        var originals = Markdown.Parse(source, MarkdownDocumentLayout.Pipeline).OfType<Table>();
        var delta = 0;
        var replacement = 0;
        foreach (var original in originals)
        {
            var start = LineStart(source, original.Span.Start);
            while (replacement < substitutions.Count && substitutions[replacement].Start < start) delta += substitutions[replacement++].Delta;
            if (!nodes.TryGetValue(start + delta, out var node)) continue;
            var end = original.Span.End + 1;
            while (end < source.Length && source[end] is not ('\r' or '\n')) end++;
            var plain = source[start..end];
            if (MarkdownTableLayout.Parse(plain) is not { } model) continue;
            var rows = node.OfType<TableRow>().Select(row => row.OfType<TableCell>().ToArray()).ToArray();
            if (rows.Length != model.Rows.Count || rows.Any(row => row.Length != model.Columns.Count)) continue;
            var id = result.Count.ToString(CultureInfo.InvariantCulture);
            for (var row = 0; row < rows.Length; row++)
                for (var col = 0; col < rows[row].Length; col++)
                {
                    Tag(rows[row][col], id, row, col);
                }
            result.Add(new(id, start, plain, CellTexts(model)));
        }
        return result;
    }

    private static void TagEditableText(string source, MarkdownDocument original, MarkdownDocument document,
        IReadOnlyList<(int Start, int Delta)> substitutions, List<EditableTable> entries)
    {
        var renderedBlocks = document.OfType<LeafBlock>().Where(block => block is ParagraphBlock or HeadingBlock)
            .ToLookup(block => block.Span.Start);
        var starts = substitutions.Select(substitution => substitution.Start).ToArray();
        var delta = new int[starts.Length + 1];
        for (var i = 0; i < starts.Length; i++) delta[i + 1] = delta[i] + substitutions[i].Delta;
        foreach (var block in original.OfType<LeafBlock>())
        {
            if (block is not (ParagraphBlock or HeadingBlock) || block.Inline?.FirstChild is not { } first
                || renderedBlocks[PreparedOffset(block.Span.Start)].FirstOrDefault(candidate => block.GetType() == candidate.GetType())
                    is not { Inline: not null } rendered) continue;
            var emphasized = false;
            var renderedEmphasis = rendered.Inline.Descendants<EmphasisInline>()
                .ToLookup(inline => inline.Span.Start);
            foreach (var inline in block.Inline.Descendants<EmphasisInline>())
            {
                if (inline.Parent is EmphasisInline or LinkInline || inline.DelimiterCount == 0
                    || renderedEmphasis[PreparedOffset(inline.Span.Start)].FirstOrDefault() is not { } preview) continue;
                emphasized |= Add(preview, inline.Span.Start + inline.DelimiterCount,
                    inline.Span.End + 1 - inline.DelimiterCount, "emphasis");
            }
            if (emphasized || block.Inline.LastChild is not { } last) continue;
            Add(rendered, first.Span.Start, last.Span.End + 1, block is HeadingBlock ? "heading" : "paragraph");
        }

        int PreparedOffset(int originalOffset) => originalOffset + delta[LowerBound(originalOffset)];
        int LowerBound(int originalOffset) => Array.BinarySearch(starts, originalOffset) is var index && index < 0 ? ~index : index;

        bool Add(MarkdownObject target, int start, int end, string kind)
        {
            if (start < 0 || end <= start || end > source.Length || LowerBound(start) != LowerBound(end)) return false;
            var id = entries.Count.ToString(CultureInfo.InvariantCulture);
            var text = source[start..end];
            Tag(target, id, 0, 0);
            entries.Add(new(id, start, text, [[text]], kind));
            return true;
        }
    }

    private static void TagEditableMath(MarkdownDocument original, ChatMath math, Dictionary<string, Formula> replacements,
        List<EditableTable> entries)
    {
        if (replacements.Count == 0) return;
        var protectedSpans = original.Descendants<Table>().Select(table => table.Span)
            .Concat(original.Descendants<LinkInline>().Select(link => link.Span)).OrderBy(span => span.Start).ToArray();
        var spanIndex = 0;
        foreach (var (key, token) in math.Tokens)
        {
            var start = token.OriginalOffset;
            while (spanIndex < protectedSpans.Length && protectedSpans[spanIndex].End < start) spanIndex++;
            if (!replacements.TryGetValue(key, out var formula) || formula.Reference is not null
                || (spanIndex < protectedSpans.Length && protectedSpans[spanIndex].Start < start + token.OriginalLength)) continue;
            var id = entries.Count.ToString(CultureInfo.InvariantCulture);
            entries.Add(new(id, start, formula.Original, [[formula.Original]], "formula"));
            replacements[key] = formula with { EditId = id };
        }
    }

    private static void Tag(MarkdownObject node, string id, int row, int column)
    {
        var attributes = node.GetAttributes();
        attributes.AddProperty("data-texeed-table", id);
        attributes.AddProperty("data-texeed-row", row.ToString(CultureInfo.InvariantCulture));
        attributes.AddProperty("data-texeed-column", column.ToString(CultureInfo.InvariantCulture));
    }

    private static int LineStart(string text, int offset)
    {
        while (offset > 0 && text[offset - 1] is not ('\r' or '\n')) offset--;
        return offset;
    }

    private sealed class FormulaRenderer(string prefix, Dictionary<string, Formula> formulas) : LiteralInlineRenderer
    {
        private readonly Regex markers = new(Regex.Escape(prefix) + "[0-9]+END", RegexOptions.CultureInvariant);
        internal List<Formula> Rendered { get; } = [];

        protected override void Write(HtmlRenderer renderer, LiteralInline literal)
        {
            var text = literal.Content.ToString();
            var copied = 0;
            foreach (var match in markers.EnumerateMatches(text))
            {
                var id = text.Substring(match.Index, match.Length);
                if (!formulas.TryGetValue(id, out var formula)) continue;
                renderer.WriteEscape(text.AsSpan(copied, match.Index - copied), softEscape: false);
                if (renderer.EnableHtmlForInline)
                {
                    if (formula.EditId is { } editId)
                    {
                        renderer.Write("<span data-texeed-table=\"").Write(editId)
                            .Write("\" data-texeed-row=\"0\" data-texeed-column=\"0\"");
                        if (formula.Display) renderer.Write(" class=\"texeed-edit-display\"");
                        renderer.Write(">");
                    }
                    renderer.Write("<span data-texeed-formula=\"").Write(id).Write("\"></span>");
                    if (formula.EditId is not null) renderer.Write("</span>");
                    Rendered.Add(formula);
                }
                // Markdig disables inline HTML inside image alternative text.
                else renderer.WriteEscape(formula.Original);
                copied = match.Index + match.Length;
            }
            if (copied == 0) base.Write(renderer, literal);
            else renderer.WriteEscape(text.AsSpan(copied), softEscape: false);
        }
    }
}
