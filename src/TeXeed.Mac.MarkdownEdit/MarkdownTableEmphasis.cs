using System.Text;

namespace TeXeed.App.Controls;

internal sealed partial class MarkdownTableLayout
{
    internal (MarkdownTableLayout Layout, TableTextRange Range)? FormatCells(
        TableTextRange range, EmphasisKey key)
    {
        // Apply the cells as one undo group. Keep alignment, pipes and
        // original row separators untouched, and validate the parsed table.
        var expected = new Dictionary<int, string>();
        var result = new StringBuilder();
        int offset = 0;
        for (int i = range.First; i <= range.Last; i++)
        {
            var cell = AtIndex(i);
            int start = i == range.First ? range.Start : 0;
            int end = i == range.Last ? range.End : cell.Text.Length;
            if (start < 0 || end < start || end > cell.Text.Length) return null;
            if (cell.Text.Contains("<br", StringComparison.OrdinalIgnoreCase))
            {
                foreach (var tag in MarkdownTableBreaks.Tag().EnumerateMatches(cell.Text))
                    if (start > tag.Index && start < tag.Index + tag.Length ||
                        end > tag.Index && end < tag.Index + tag.Length) return null;
            }
            var format = MarkdownEmphasis.Toggle(cell.Text, start, end, key, range.First != range.Last);
            if (format.Text == cell.Text) continue;
            if (!TryGetEdit(i / Columns.Count, i % Columns.Count, format.Text, out var edit)) return null;
            result.Append(Source, offset, edit.Start - offset).Append(edit.Text);
            offset = edit.Start + edit.Length;
            expected[i] = format.Text;
            if (i == range.First) range = range with { Start = format.Start };
            if (i == range.Last) range = range with { End = format.End };
        }
        if (expected.Count == 0) return null;
        var next = Parse(result.Append(Source.AsSpan(offset)).ToString());
        if (next == null || next.Rows.Count != Rows.Count || !next.Columns.SequenceEqual(Columns)) return null;
        for (int i = 0; i < Rows.Count * Columns.Count; i++)
            if (next.AtIndex(i).Text != expected.GetValueOrDefault(i, AtIndex(i).Text)) return null;
        return (next, range);
    }
}
