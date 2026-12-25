using System.Text;
using Markdig.Extensions.Tables;
using Markdig.Syntax;
using Markdig.Syntax.Inlines;

namespace TeXeed.App.Controls;

internal readonly record struct MarkdownTableEdit(int Start, int Length, string Text);

internal record MarkdownTableCell(int Start, int Length, string Text, string Markdown, bool IsMissing)
{
    internal bool CanEdit => true;
    internal readonly record struct Part(string Content, bool Code);
    internal sealed record WithCode : MarkdownTableCell
    {
        internal Part[] Parts { get; }
        internal WithCode(MarkdownTableCell cell, Part[] parts)
            : base(cell.Start, cell.Length, cell.Text, cell.Markdown, cell.IsMissing) => Parts = parts;
    }

    internal string PreviewText => Text;
}

internal sealed record MarkdownTableRow(bool IsHeader, IReadOnlyList<MarkdownTableCell> Cells)
{
    internal int End { get; init; }
    internal int? ClosingPipe { get; init; }
    internal bool HasOpeningPipe { get; init; }
    internal int SourceCellCount { get; init; }
}

/// <summary>Maps rendered table cells to editable slices of a pipe table's source.</summary>
internal sealed partial class MarkdownTableLayout
{
    internal string Source { get; }
    internal IReadOnlyList<TableColumnAlign?> Columns { get; }
    internal IReadOnlyList<MarkdownTableRow> Rows { get; }

    private MarkdownTableLayout(string source, TableColumnAlign?[] columns, MarkdownTableRow[] rows)
    {
        Source = source;
        Columns = columns;
        Rows = rows;
    }

    internal static MarkdownTableLayout? Parse(string source)
    {
        var document = Markdig.Markdown.Parse(source, MarkdownDocumentLayout.Pipeline);
        // TrackTrivia can leave a placeholder paragraph alongside a table, such
        // as when the final row ends in spaces. Validate the physical range below.
        var table = document.OfType<Table>().FirstOrDefault();
        if (table is null ||
            document.LineStartIndexes is not { Count: >= 2 } starts || table.Count == 0 || starts[0] != 0 ||
            table.Span.Start >= starts[1] || !source.AsSpan(0, table.Span.Start).Trim().IsEmpty ||
            starts.Count < table.Count + 1) return null;

        var separator = ReadRow(source, starts[1], LineEnd(source, starts[1]), null);
        var columns = new TableColumnAlign?[separator.Cells.Count];
        for (var i = 0; i < columns.Length; i++)
        {
            var cell = separator.Cells[i].Markdown.AsSpan();
            if (cell.IsEmpty) return null;
            var left = cell[0] == ':';
            var right = cell[^1] == ':';
            var start = left ? 1 : 0;
            var length = cell.Length - start - (right ? 1 : 0);
            if (length <= 0 || cell.Slice(start, length).ContainsAnyExcept('-')) return null;
            columns[i] = (left, right) switch
            {
                (true, true) => TableColumnAlign.Center,
                (true, false) => TableColumnAlign.Left,
                (false, true) => TableColumnAlign.Right,
                _ => null
            };
        }

        var rows = new MarkdownTableRow[table.Count];
        for (var i = 0; i < rows.Length; i++)
        {
            if (table[i] is not TableRow row) return null;
            var start = starts[i == 0 ? 0 : i + 1];
            var layout = ReadRow(source, start, LineEnd(source, start), row);
            if (layout.Cells.Count == columns.Length) rows[i] = layout;
            else
            {
                var cells = new MarkdownTableCell[columns.Length];
                for (var col = 0; col < cells.Length; col++)
                    cells[col] = col < layout.Cells.Count ? layout.Cells[col]
                        : new(layout.ClosingPipe ?? layout.End, 0, "", "", true);
                rows[i] = layout with { Cells = cells };
            }
        }
#if TEXEED_MAC_MARKDOWN
        return source.AsSpan(rows[^1].End).Trim().IsEmpty ? new(source, columns, rows) : null;
#else
        // The separator remains the last physical line when there are no data rows.
        var end = rows.Length == 1 ? separator.End : rows[^1].End;
        return source.AsSpan(end).Trim().IsEmpty ? new(source, columns, rows) : null;
#endif
    }

    internal bool TryGetEdit(int row, int column, string value, out MarkdownTableEdit edit)
    {
        edit = default;
        if ((uint)row >= (uint)Rows.Count || (uint)column >= (uint)Columns.Count) return false;
        var tableRow = Rows[row];
        var cell = tableRow.Cells[column];
        value = NormalizeInput(value);
        if (value == cell.Text) return false;

        var escaped = EscapePipes(value);
        if (cell.IsMissing)
        {
            // Insert before the existing closing pipe when present, leaving the
            // row's original cells, separators and trailing whitespace intact.
            var suffix = tableRow.ClosingPipe is null ? "" : " ";
            var prefix = string.Concat(Enumerable.Repeat("| ", column - tableRow.SourceCellCount + 1));
            edit = new(cell.Start, 0, prefix + escaped + suffix);
            return true;
        }
        var end = cell.Start + cell.Length;
        if (end < Source.Length && Source[end] == '|' && TrailingBackslashes(escaped) % 2 != 0)
            escaped += '\\';

        if (escaped.Length == 0)
        {
            // Keep a cleared edge cell explicit when the original row omitted
            // an outer pipe. Otherwise its neighbor can shift into the cleared
            // slot, or an all-empty last row can lose its source span.
            if (column == 0 && !tableRow.HasOpeningPipe) escaped = "| ";
            if (column == tableRow.SourceCellCount - 1 && tableRow.ClosingPipe is null) escaped += " |";
        }
        edit = new(cell.Start, cell.Length, escaped);
        return true;
    }

    internal static string NormalizeInput(string value) => value.ReplaceLineEndings(" ").Trim(' ', '\t');

    internal bool TryReplaceCell(int row, int column, string value, out MarkdownTableEdit edit, out MarkdownTableLayout? next)
    {
        return TryCellEdit(row, column, value, out edit, out next) ||
            TryCellEdit(row, column, EscapeCellSyntax(value), out edit, out next);
    }

    internal static bool TryEditPaddedLiteral(string verifiedSource, int row, int column, int columns,
        ReadOnlySpan<char> oldValue, string value, out MarkdownTableEdit edit)
    {
        edit = default;
        if (row < 0 || (uint)column >= (uint)columns || !IsLiteral(value) || !IsLiteral(oldValue)) return false;
        // A verified pipe table maps its header to line 0 and its data rows after the alignment line.
        var offset = 0;
        for (var line = 0; row > 0 && line <= row; line++)
        {
            var end = LineEnd(verifiedSource, offset);
            if (end == verifiedSource.Length) return false;
            offset = end + 1;
            if (verifiedSource[end] == '\r' && offset < verifiedSource.Length && verifiedSource[offset] == '\n') offset++;
        }
        var endOfRow = LineEnd(verifiedSource, offset);
        while (endOfRow > offset && IsPadding(verifiedSource[endOfRow - 1])) endOfRow--;
        if (endOfRow - offset < 2 || verifiedSource[offset] != '|' || verifiedSource[endOfRow - 1] != '|') return false;

        var start = offset + 1;
        var replacement = default(MarkdownTableEdit);
        for (var index = 0; index < columns; index++)
        {
            var width = verifiedSource.AsSpan(start, endOfRow - start).IndexOf('|');
            if (width < 3) return false;
            var end = start + width;
            var first = start;
            var last = end;
            while (first < end && IsPadding(verifiedSource[first])) first++;
            while (last > first && IsPadding(verifiedSource[last - 1])) last--;
            // Explicit padding and literal cells throughout this row preserve every pipe boundary.
            var literal = verifiedSource.AsSpan(first, last - first);
            if (first == start || last == end || !IsLiteral(literal)) return false;
            if (index == column)
            {
                if (!literal.SequenceEqual(oldValue)) return false;
                replacement = new(first, literal.Length, value);
            }
            start = end + 1;
        }
        if (start != endOfRow) return false;
        edit = replacement;
        return true;
    }

    private static bool IsLiteral(ReadOnlySpan<char> value)
    {
        if (value.IsEmpty) return false;
        foreach (var unit in value) if (!char.IsLetterOrDigit(unit)) return false;
        return true;
    }

    private bool TryCellEdit(int row, int column, string value, out MarkdownTableEdit edit, out MarkdownTableLayout? next)
    {
        next = null;
        if (!TryGetEdit(row, column, value, out edit)) return false;
        next = Parse(string.Concat(Source.AsSpan(0, edit.Start), edit.Text, Source.AsSpan(edit.Start + edit.Length)));
        if (next is null || !Columns.SequenceEqual(next.Columns) || Rows.Count != next.Rows.Count) return false;
        for (var r = 0; r < Rows.Count; r++)
        {
            if (Rows[r].IsHeader != next.Rows[r].IsHeader) return false;
            for (var c = 0; c < Columns.Count; c++)
                if ((r != row || c != column) && Rows[r].Cells[c].Markdown != next.Rows[r].Cells[c].Markdown) return false;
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

    private static MarkdownTableRow ReadRow(string source, int start, int end, TableRow? ast)
    {
        var spans = ast?.OfType<TableCell>().Select(cell => cell.Span)
            .Where(span => span.Start >= start && span.End >= span.Start && span.End < end)
            .OrderBy(span => span.Start).ToArray() ?? [];
        var pipes = new List<int>();
        var spanIndex = 0;
        for (var offset = start; offset < end; offset++)
        {
            if (source[offset] != '|') continue;
            while (spanIndex < spans.Length && spans[spanIndex].End < offset) spanIndex++;
            if (spanIndex == spans.Length || spans[spanIndex].Start > offset) pipes.Add(offset);
        }

        var first = start;
        while (first < end && IsPadding(source[first])) first++;
        var last = end;
        while (last > first && IsPadding(source[last - 1])) last--;
        var opening = pipes.Count > 0 && pipes[0] == first;
        var closing = pipes.Count > (opening ? 1 : 0) && pipes[^1] == last - 1;
        var cells = new List<MarkdownTableCell>();

        var cellStart = opening ? pipes[0] + 1 : start;
        for (var i = opening ? 1 : 0; i < pipes.Count - (closing ? 1 : 0); i++)
        {
            cells.Add(ReadCell(source, cellStart, pipes[i]));
            cellStart = pipes[i] + 1;
        }
        cells.Add(ReadCell(source, cellStart, closing ? pipes[^1] : end));
#if !TEXEED_MAC_MARKDOWN
        // Reuse the table parser's inline nodes only for exact, unescaped slices.
        // Math and chat-specific syntax still need the full cell renderer.
        if (ast != null && ast.Count == cells.Count)
        {
            for (var i = 0; i < cells.Count; i++)
            {
                var cell = cells[i];
                if (!cell.Markdown.Contains('`') || cell.Markdown.IndexOfAny(['$', '\\', '<', '&', '*', '~']) >= 0 ||
                    ast[i] is not TableCell { Count: 1 } node || node[0] is not ParagraphBlock { Inline: { } inline }) continue;
                if (ReadSimpleParts(source, cell, inline) is { } parts) cells[i] = new MarkdownTableCell.WithCode(cell, parts);
            }
        }
#endif
        return new(ast?.IsHeader == true, cells)
        {
            End = end, ClosingPipe = closing ? pipes[^1] : null, HasOpeningPipe = opening,
            SourceCellCount = cells.Count
        };
    }

    private static MarkdownTableCell.Part[]? ReadSimpleParts(string source, MarkdownTableCell cell, ContainerInline inline)
    {
        var parts = new List<MarkdownTableCell.Part>();
        var offset = cell.Start;
        foreach (var token in inline)
        {
            // Markdig includes outer padding in literal spans, but strips it from Content.
            if (token is LiteralInline literal && source.AsSpan(offset).StartsWith(literal.Content.AsSpan(), StringComparison.Ordinal))
            {
                parts.Add(new(literal.Content.ToString(), false));
                offset += literal.Content.Length;
            }
            else if (token is CodeInline code && token.Span.Start == offset && token.Span.End < cell.Start + cell.Length)
            {
                parts.Add(new(code.Content, true));
                offset = token.Span.End + 1;
            }
            else return null;
        }
        return offset == cell.Start + cell.Length && parts.Any(part => part.Code) ? parts.ToArray() : null;
    }

    private static MarkdownTableCell ReadCell(string source, int start, int end)
    {
        var first = start;
        while (first < end && IsPadding(source[first])) first++;
        if (first == end)
        {
            // Retain both margins in a blank but explicitly delimited field.
            return new(start + (end - start) / 2, 0, "", "", false);
        }
        while (end > first && IsPadding(source[end - 1])) end--;
        var markup = source[first..end];
        return new(first, end - first, UnescapePipes(markup), markup, false);
    }

    private static int LineEnd(string source, int start)
    {
        var length = source.AsSpan(start).IndexOfAny('\r', '\n');
        return length < 0 ? source.Length : start + length;
    }

    private static bool IsPadding(char c) => c is ' ' or '\t';

    internal static string UnescapePipes(string text)
    {
        if (!text.Contains("\\|", StringComparison.Ordinal)) return text;
        var result = new StringBuilder(text.Length);
        var slashes = 0;
        foreach (var character in text)
        {
            if (character == '|' && slashes % 2 != 0) result.Length--;
            result.Append(character);
            slashes = character == '\\' ? slashes + 1 : 0;
        }
        return result.ToString();
    }

    private static string EscapePipes(string text)
    {
        if (!text.Contains('|')) return text;
        var result = new StringBuilder(text.Length);
        var slashes = 0;
        foreach (var character in text)
        {
            if (character == '|' && slashes % 2 == 0) result.Append('\\');
            result.Append(character);
            slashes = character == '\\' ? slashes + 1 : 0;
        }
        return result.ToString();
    }

    private static int TrailingBackslashes(string text)
    {
        var offset = text.Length;
        while (offset > 0 && text[offset - 1] == '\\') offset--;
        return text.Length - offset;
    }
}
