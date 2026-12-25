using Markdig.Extensions.Tables;

namespace TeXeed.App.Controls;

internal enum TableAction
{
    InsertAbove, InsertBelow, InsertLeft, InsertRight, DeleteRow, DeleteColumn, MoveRow, MoveColumn,
    AlignLeft, AlignCenter, AlignRight, AlignDefault, Resize, DeleteTable, Format
}

internal readonly record struct TableChange(string Markdown, int Row, int Column, int? Caret = null, int SelectionLength = 0);

internal sealed partial class MarkdownTableLayout
{
    internal static string EmptyTable(int rows, int columns, string newline)
    {
        var empty = "| " + string.Join(" | ", Enumerable.Repeat("", columns)) + " |";
        var divider = "| " + string.Join(" | ", Enumerable.Repeat("---", columns)) + " |";
        return string.Join(newline, new[] { empty, divider }.Concat(Enumerable.Repeat(empty, rows - 1)));
    }

    private string FormatSource(string newline)
    {
        static int Width(string source)
        {
            int width = 0;
            for (int i = 0; i < source.Length;)
            {
                var length = System.Globalization.StringInfo.GetNextTextElementLength(source, i);
                width += FixedGridUnicode.CellCount(source.AsSpan(i, length), width, 4);
                i += length;
            }
            return width;
        }

        // Measure source, including escapes and delimiters, in editor grid cells.
        var widths = Enumerable.Repeat(4, Columns.Count).ToArray();
        foreach (var row in Rows)
            for (var c = 0; c < widths.Length; c++)
                widths[c] = Math.Max(widths[c], Width(row.Cells[c].Markdown));
        var result = new System.Text.StringBuilder(Source.Length);
        foreach (var row in Rows)
        {
            if (!row.IsHeader) result.Append(newline);
            result.Append('|');
            for (var c = 0; c < widths.Length; c++)
            {
                var value = row.Cells[c].Markdown;
                var pad = widths[c] - Width(value);
                var left = Columns[c] switch
                {
                    TableColumnAlign.Right => pad,
                    TableColumnAlign.Center => pad / 2,
                    _ => 0
                };
                result.Append(' ', left + 1).Append(value).Append(' ', pad - left + 1).Append('|');
            }
            if (!row.IsHeader) continue;
            result.Append(newline).Append('|');
            for (var c = 0; c < widths.Length; c++)
            {
                var left = Columns[c] is TableColumnAlign.Left or TableColumnAlign.Center;
                var right = Columns[c] is TableColumnAlign.Right or TableColumnAlign.Center;
                result.Append(left ? " :" : " -").Append('-', widths[c] - 2).Append(right ? ": |" : "- |");
            }
        }
        var end = Rows[^1].End;
        if (Rows.Count == 1)
        {
            while (end < Source.Length && Source[end] is '\r' or '\n') end++;
            end = LineEnd(Source, end);
        }
        return result.Append(Source.AsSpan(end)).ToString();
    }

    internal TableChange? Change(TableAction action, int row, int column, int target = 0, int width = 0)
    {
        if ((uint)row >= Rows.Count || (uint)column >= Columns.Count) return null;
        if (action == TableAction.DeleteTable) return new("", 0, 0);
        // Extra fields are not rendered by GFM. Never silently discard them when restructuring.
        if (Rows.Any(r => r.SourceCellCount > Columns.Count)) return null;
        var rows = Enumerable.Range(0, Rows.Count).ToList();
        var cols = Enumerable.Range(0, Columns.Count).ToList();
        var align = Columns.ToArray();
        static void Move(List<int> order, int from, int to)
        {
            var value = order[from];
            order.RemoveAt(from);
            order.Insert(to, value);
        }
        switch (action)
        {
            case TableAction.Format: break;
            case TableAction.InsertAbove when row > 0: rows.Insert(row, -1); break;
            case TableAction.InsertBelow: rows.Insert(++row, -1); break;
            case TableAction.InsertLeft: cols.Insert(column, -1); break;
            case TableAction.InsertRight: cols.Insert(++column, -1); break;
            case TableAction.DeleteRow when rows.Count > 1: rows.RemoveAt(row); break;
            case TableAction.DeleteColumn when cols.Count > 1: cols.RemoveAt(column); break;
            case TableAction.MoveRow when row > 0 && target > 0 && target < rows.Count:
                Move(rows, row, target); row = target; break;
            case TableAction.MoveColumn when (uint)target < cols.Count:
                Move(cols, column, target); column = target; break;
            case TableAction.AlignLeft: align[column] = TableColumnAlign.Left; break;
            case TableAction.AlignCenter: align[column] = TableColumnAlign.Center; break;
            case TableAction.AlignRight: align[column] = TableColumnAlign.Right; break;
            case TableAction.AlignDefault: align[column] = null; break;
            case TableAction.Resize when target >= 2 && width >= 1:
                rows = Enumerable.Range(0, target).Select(i => i < Rows.Count ? i : -1).ToList();
                cols = Enumerable.Range(0, width).Select(i => i < Columns.Count ? i : -1).ToList();
                break;
            default: return null;
        }
        string Field(int r, int c) => r < 0 || c < 0 ? "" : Rows[r].Cells[c].Markdown;
        TableColumnAlign? Alignment(int c) => c < 0 ? null : align[c];
        static string Join(IEnumerable<string> fields) => "| " + string.Join(" | ", fields) + " |";
        var newline = Source.Contains("\r\n") ? "\r\n" : "\n";
        string text;
        if (action == TableAction.Format)
            text = FormatSource(newline);
        else if (action is TableAction.InsertAbove or TableAction.InsertBelow or TableAction.MoveRow or TableAction.DeleteRow)
        {
            // Keep the original divider and surviving rows verbatim. When a
            // short data row becomes the header, supply missing header fields.
            var divider = Rows[0].End;
            while (divider < Source.Length && Source[divider] is '\r' or '\n') divider++;
            var dividerEnd = LineEnd(Source, divider);
            var result = new System.Text.StringBuilder(Source.Length);
            if (rows[0] == 0)
                result.Append(Source, 0, dividerEnd);
            else
            {
                var promoted = Rows[rows[0]];
                if (promoted.SourceCellCount == Columns.Count)
                {
                    var start = Source.AsSpan(0, promoted.End).LastIndexOfAny('\r', '\n') + 1;
                    result.Append(Source, start, promoted.End - start);
                }
                else result.Append(Join(promoted.Cells.Select(cell => cell.Markdown)));
                result.Append(Source, Rows[0].End, dividerEnd - Rows[0].End);
            }
            foreach (var r in rows.Skip(1))
            {
                if (r < 0)
                {
                    result.Append(newline).Append(Join(Enumerable.Repeat("", Columns.Count)));
                    continue;
                }
                var end = Rows[r].End;
                var start = Source.AsSpan(0, end).LastIndexOfAny('\r', '\n');
                if (start < 0) return null;
                if (Source[start] == '\n' && start > 0 && Source[start - 1] == '\r') start--;
                result.Append(Source, start, end - start);
            }
            result.Append(Source.AsSpan(Rows.Count == 1 ? dividerEnd : Rows[^1].End));
            text = result.ToString();
        }
        else
        {
            var lines = rows.Select(r => Join(cols.Select(c => Field(r, c)))).ToList();
            lines.Insert(1, Join(cols.Select(c => Alignment(c) switch
            {
                TableColumnAlign.Left => ":---", TableColumnAlign.Center => ":---:",
                TableColumnAlign.Right => "---:", _ => "---"
            })));
            text = string.Join(newline, lines);
        }
        // Moving an unfinished inline token can alter its neighbors. Check every field before writing.
        var parsed = Parse(text);
        if (parsed == null || parsed.Rows.Count != rows.Count || !parsed.Columns.SequenceEqual(cols.Select(Alignment))) return null;
        for (var r = 0; r < rows.Count; r++)
            for (var c = 0; c < cols.Count; c++)
                if (parsed.Rows[r].Cells[c].Markdown != Field(rows[r], cols[c])) return null;
        return new(text, Math.Min(row, rows.Count - 1), Math.Min(column, cols.Count - 1));
    }
}
