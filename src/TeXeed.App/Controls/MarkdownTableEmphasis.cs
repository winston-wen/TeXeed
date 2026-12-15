using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Controls;
using System.Windows.Input;

namespace TeXeed.App.Controls;

internal sealed partial class MarkdownTableEditor
{
    private static int ExpandedIndex(string text, int offset)
    {
        var i = 0;
        while (i < text.Length && (offset > 0 || text[i] is '\r' or '\n'))
        {
            if (text[i] is not ('\r' or '\n')) offset--;
            i++;
        }
        return i;
    }

    private void ToggleEmphasis(Cell origin, TextBox input, Key key)
    {
        var index = Index(origin);
        var target = _selection ?? new TableTextRange(index, SourceIndex(input.Text, input.SelectionStart),
            index, SourceIndex(input.Text, input.SelectionStart + input.SelectionLength));
        if (_layout.FormatCells(target, key) is not { } applied) return;
        CancelTracking();
        if (!_replace(Source, CollectionsMarshal.AsSpan(applied.Changes), applied.Layout.Source)) return;
        UpdateLayoutSource(applied.Layout);
        var range = applied.Range;
        if (range.First == range.Last)
        {
            var start = ExpandedIndex(input.Text, range.Start);
            input.Select(start, ExpandedIndex(input.Text, range.End) - start);
            return;
        }
        bool forward = index == range.First;
        var end = forward ? range.Last : range.First;
        PrepareEndpoint(index, _cells[end], null);
        PaintRange(input, ExpandedIndex(input.Text, forward ? range.Start : range.End), index, end,
            ExpandedIndex(_endSource, forward ? range.End : range.Start));
    }
}

internal sealed partial class MarkdownTableLayout
{
    internal (List<MarkdownTableEdit> Changes, MarkdownTableLayout Layout, TableTextRange Range)? FormatCells(
        TableTextRange range, Key key)
    {
        // Apply the cells as one undo group. Keep alignment, pipes and
        // original row separators untouched, and validate the parsed table.
        var expected = new Dictionary<int, string>();
        var result = new StringBuilder();
        var changes = new List<MarkdownTableEdit>();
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
            changes.Add(edit);
            result.Append(Source, offset, edit.Start - offset).Append(edit.Text);
            offset = edit.Start + edit.Length;
            expected[i] = format.Text;
            if (i == range.First) range = range with { Start = format.Start };
            if (i == range.Last) range = range with { End = format.End };
        }
        if (changes.Count == 0) return null;
        var next = Parse(result.Append(Source.AsSpan(offset)).ToString());
        if (next == null || next.Rows.Count != Rows.Count || !next.Columns.SequenceEqual(Columns)) return null;
        for (int i = 0; i < Rows.Count * Columns.Count; i++)
            if (next.AtIndex(i).Text != expected.GetValueOrDefault(i, AtIndex(i).Text)) return null;
        return (changes, next, range);
    }
}
