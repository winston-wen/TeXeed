using System.Text;
using Markdig.Syntax;
using Markdig.Syntax.Inlines;

namespace TeXeed.App.Controls;

// Cell indices follow reading order, offsets refer to unescaped cell text.
internal readonly record struct TableTextRange(int First, int Start, int Last, int End);

internal sealed partial class MarkdownTableLayout
{
    private MarkdownTableCell AtIndex(int index) => Rows[index / Columns.Count].Cells[index % Columns.Count];

    internal (string Text, string? Html) SelectedContent(TableTextRange range)
    {
        var result = new StringBuilder();
        // A reading-order selection crossing rows only forms a grid when it spans full rows.
        var width = Columns.Count;
        var rectangular = range.First / width == range.Last / width ||
            (range.First % width == 0 && range.Last % width == width - 1);
        var table = rectangular ? new StringBuilder("<table><tr>") : null;
        for (var i = range.First; i <= range.Last; i++)
        {
            if (i != range.First) result.Append(i % Columns.Count == 0 ? "\r\n" : "\t");
            var text = AtIndex(i).Text;
            var start = i == range.First ? range.Start : 0;
            var end = i == range.Last ? range.End : text.Length;
            var value = text.AsSpan(start, end - start);
            result.Append(value);
            if (table == null) continue;
            if (i != range.First && i % width == 0) table.Append("</tr><tr>");
            table.Append("<td>").Append(System.Net.WebUtility.HtmlEncode(value.ToString())).Append("</td>");
        }
        return (result.ToString(), table == null ? null :
            MarkdownTableClipboard.WrapHtml(table.Append("</tr></table>").ToString()));
    }

    internal TableChange? ReplaceSelection(TableTextRange range, string inserted) =>
        ReplaceSelection(range, inserted, out _);

    private TableChange? ReplaceSelection(TableTextRange range, string inserted, out MarkdownTableLayout? parsed)
    {
        parsed = null;
        if (range.First < 0 || range.Last < range.First ||
            range.First == range.Last && range.Start > range.End || range.Last >= Rows.Count * Columns.Count ||
            (uint)range.Start > AtIndex(range.First).Text.Length || (uint)range.End > AtIndex(range.Last).Text.Length ||
            Rows.Any(r => r.SourceCellCount > Columns.Count)) return null;

        var first = AtIndex(range.First).Text;
        var last = AtIndex(range.Last).Text;
        var (start, closing) = RetainedMarkers(first, range.Start, true);
        var (end, opening) = RetainedMarkers(last, range.End, false);
        var left = first[..start] + inserted;
        var right = opening + last[end..];
        var caret = MarkdownTableBreaks.Expand(left.TrimStart(' ', '\t')).Length;
        left += closing;
        if (range.First == range.Last) left += right;
        var result = new StringBuilder(Source.Length);
        var offset = 0;
        for (int i = range.First; i <= range.Last; i++)
        {
            var value = i == range.First ? left : i == range.Last ? right : "";
            if (!TryGetEdit(i / Columns.Count, i % Columns.Count, value, out var edit)) continue;
            result.Append(Source, offset, edit.Start - offset).Append(edit.Text);
            offset = edit.Start + edit.Length;
        }
        var next = result.Append(Source.AsSpan(offset)).ToString();
        parsed = Parse(next);
        if (parsed == null || parsed.Rows.Count != Rows.Count || !parsed.Columns.SequenceEqual(Columns)) return null;
        for (int i = 0; i < Rows.Count * Columns.Count; i++)
        {
            if (i < range.First || i > range.Last)
            {
                if (parsed.AtIndex(i).Markdown != AtIndex(i).Markdown) return null;
            }
            else if (parsed.AtIndex(i).Text != NormalizeInput(i == range.First ? left : i == range.Last ? right : ""))
                return null;
        }
        return new(next, range.First / Columns.Count, range.First % Columns.Count, caret);
    }

    // A cut inside emphasis removes one delimiter. Balance only the retained
    // fragment, leaving deliberate edits to the delimiters themselves alone.
    private static (int Cut, string Markers) RetainedMarkers(string text, int cut, bool prefix)
    {
        if (cut == 0 || cut == text.Length || text.AsSpan().IndexOfAny('*', '_', '~') < 0) return (cut, "");
        var document = Markdig.Markdown.Parse("x " + text, MarkdownDocumentLayout.Pipeline);
        var markers = "";
        foreach (var token in document.Descendants<EmphasisInline>())
        {
            var n = token.DelimiterCount;
            var start = token.Span.Start - 2 + n;
            var end = token.Span.End - 1 - n;
            if (cut < start || cut > end) continue;
            if (prefix && cut == start) cut -= n;
            else if (!prefix && cut == end) cut += n;
            else
            {
                var marker = new string(token.DelimiterChar, n);
                markers = prefix ? marker + markers : markers + marker;
            }
        }
        return (cut, markers);
    }
}
