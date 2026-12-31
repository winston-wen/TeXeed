using Markdig.Syntax;
using Markdig.Extensions.Mathematics;
using Markdig.Syntax.Inlines;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.Json.Serialization.Metadata;
using TeXeed.App.Controls;

namespace TeXeed.Mac.MarkdownEdit;

internal sealed record CellPatch(MarkdownTableEdit Edit, MarkdownLiveCell Cell);

internal sealed record TableSnapshot(string Source, int Row, int Column, string?[] Columns, MarkdownLiveCell[][] Rows, int? Caret = null, TableTextRange? Selection = null,
    string? Leading = null, string? Trailing = null, int? ReplaceStart = null);

[JsonSerializable(typeof(MarkdownHtmlClipboard.Fragment))]
[JsonSerializable(typeof(MarkdownEmphasis))]
[JsonSerializable(typeof(int[]))]
[JsonSerializable(typeof(TableSnapshot))]
[JsonSerializable(typeof(CellPatch))]
[JsonSerializable(typeof(MarkdownLiveCell[][]))]
internal sealed partial class NativeMarkdownJson : JsonSerializerContext;

internal static class NativeMarkdownTable
{
    private static readonly NativeMarkdownJson Json = new(new(JsonSerializerDefaults.Web)
    {
        Converters = { new JsonStringEnumConverter<MarkdownInlineKind>(JsonNamingPolicy.CamelCase) }
    });

    [UnmanagedCallersOnly(EntryPoint = "texeed_markdown_edit_known_cell")]
    public static unsafe nint EditCell(ushort* source, int sourceLength, ushort* value, int valueLength,
        int row, int column, int columns, ushort* previous, int previousLength, int* outputLength)
    {
        try
        {
            var raw = new string((char*)source, 0, sourceLength);
            var container = MarkdownBlockContainer.ForTable(raw);
            raw = container?.Source ?? raw;
            var input = new string((char*)value, 0, valueLength);
            var normalized = MarkdownTableLayout.NormalizeInput(input);
            var oldValue = new ReadOnlySpan<char>((char*)previous, previousLength);
            if (MarkdownTableLayout.TryEditPaddedLiteral(raw, row, column, columns, oldValue, normalized, out var literal))
            {
                if (normalized.AsSpan().SequenceEqual(oldValue)) return Fail(outputLength, 0);
                return Encode(new(container?.MapCell(literal) ?? literal, new(normalized, normalized, [])), Json.CellPatch, outputLength);
            }
            var table = MarkdownTableLayout.Parse(raw);
            if (table is null || (uint)row >= (uint)table.Rows.Count || (uint)column >= (uint)table.Columns.Count)
                return Fail(outputLength, -1);
            if (normalized == table.Rows[row].Cells[column].Text)
                return Fail(outputLength, 0);
            if (!table.TryReplaceCell(row, column, input, out var edit, out var next)) return Fail(outputLength, -1);
            if (string.Equals(table.Source, next!.Source, StringComparison.Ordinal)) return Fail(outputLength, 0);
            var cell = MarkdownDocumentLayout.BuildLiveCell(next.Rows[row].Cells[column]);
            return Encode(new(container?.MapCell(edit) ?? edit, cell), Json.CellPatch, outputLength);
        }
        catch (Exception)
        {
            return Fail(outputLength, -2);
        }
    }

    private static TableSnapshot Snapshot(MarkdownTableLayout table, int row, int column, int? caret = null) =>
        new(table.Source, row, column, table.Columns.Select(value => value?.ToString().ToLowerInvariant()).ToArray(),
            table.Rows.Select(r => r.Cells.Select(MarkdownDocumentLayout.BuildLiveCell).ToArray()).ToArray(), caret);

    [UnmanagedCallersOnly(EntryPoint = "texeed_markdown_read_html")]
    public static unsafe nint ReadHtml(ushort* source, int length, int hasText, int* outputLength)
    {
        try
        {
            if (length is <= 0 or > 4_000_000) return Fail(outputLength, -2);
            var fragment = MarkdownHtmlClipboard.Parse(new string((char*)source, 0, length), hasText != 0);
            return Encode(fragment, Json.Fragment, outputLength);
        }
        catch (Exception)
        {
            return Fail(outputLength, -2);
        }
    }

    [UnmanagedCallersOnly(EntryPoint = "texeed_markdown_format_line")]
    public static unsafe nint FormatLine(ushort* source, int length, int start, int end, int operation,
        int segment, int* outputLength)
    {
        try
        {
            if (start < 0 || end < start || end > length || operation is < 3 or > 5) return Fail(outputLength, -1);
            var text = length == 0 ? "" : new string((char*)source, 0, length);
            var next = MarkdownEmphasis.Line(text, start, end, (EmphasisKey)operation, segment != 0);
            return next.Text == text ? Fail(outputLength, 0) : Encode(next, Json.MarkdownEmphasis, outputLength);
        }
        catch (Exception)
        {
            return Fail(outputLength, -2);
        }
    }

    // UTF-16 intervals for the source editor, including closing delimiters so
    // that a closing dollar on its own line cannot start another formula.
    [UnmanagedCallersOnly(EntryPoint = "texeed_markdown_input_regions")]
    public static unsafe nint InputRegions(ushort* source, int length, int* outputLength)
    {
        try
        {
            var raw = new string((char*)source, 0, length);
            var regions = new List<int>();
            foreach (var node in Markdig.Markdown.Parse(raw, MarkdownDocumentLayout.Pipeline).Descendants())
            {
                var (start, end) = (node.Span.Start, node.Span.End + 1);
                if (start < 0 || start >= end || end > length) continue;
                switch (node)
                {
                    case DocumentFormulaBlock block:
                        regions.AddRange([start, end, block.ContentStart, block.ContentEnd]);
                        break;
                    case MathInline math when raw.AsSpan(start, end - start).IndexOfAny('\r', '\n') >= 0:
                        regions.AddRange([start, end, start + math.DelimiterCount, end - math.DelimiterCount]);
                        break;
                    case CodeBlock:
                    case CodeInline:
                        regions.AddRange([start, end, -1, -1]);
                        break;
                }
            }
            return Encode(regions.ToArray(), Json.Int32Array, outputLength);
        }
        catch (Exception) { return Fail(outputLength, -2); }
    }

    // A paste immediately following a cut can beat the async document layout.
    // Check only this command against current text, never against stale offsets.
    [UnmanagedCallersOnly(EntryPoint = "texeed_markdown_table_destination")]
    public static unsafe int TableDestination(ushort* source, int length, int lineStart, int lineEnd, int start, int end)
    {
        if (lineStart < 0 || lineStart > start || start > end || end > lineEnd || lineEnd > length) return 0;
        try
        {
            var layout = MarkdownDocumentLayout.Parse(new string((char*)source, 0, length));
            foreach (var block in layout.Blocks)
                if (block.Start <= lineEnd && block.End > lineStart) return 0;
            foreach (var span in layout.Inlines)
                if (span.RevealStart < end && span.RevealStart + span.RevealLength > start) return 0;
            return 1;
        }
        catch (Exception) { return 0; }
    }

    [UnmanagedCallersOnly(EntryPoint = "texeed_markdown_block_edges")]
    public static unsafe nint BlockEdges(ushort* source, int length, int* outputLength)
    {
        try
        {
            var raw = new string((char*)source, 0, length);
            var document = Markdig.Markdown.Parse(raw, MarkdownDocumentLayout.Pipeline);
            var starts = document.LineStartIndexes!;
            var edges = document.Where(b => b.Line >= 0 && b.Line < starts.Count)
                .Select(b => starts[b.Line]).Where(i => i < length && raw[i] is not ('\r' or '\n'))
                .Append(length).Distinct().Order().ToArray();
            return Encode(edges, Json.Int32Array, outputLength);
        }
        catch (Exception) { return Fail(outputLength, -2); }
    }

    [UnmanagedCallersOnly(EntryPoint = "texeed_markdown_table_selection")]
    public static unsafe nint TableSelection(ushort* source, int length, int first, int start, int last, int end, int* outputLength)
    {
        try
        {
            var raw = new string((char*)source, 0, length);
            var container = MarkdownBlockContainer.ForTable(raw);
            var table = MarkdownTableLayout.Parse(container?.Source ?? raw);
            if (table == null || first < 0 || first > last || last >= table.Rows.Count * table.Columns.Count)
                return Fail(outputLength, -1);
            int Physical(int index, int offset)
            {
                var cell = table.Rows[index / table.Columns.Count].Cells[index % table.Columns.Count];
                if ((uint)offset > cell.Text.Length || cell.IsMissing) return -1;
                // Cell editing removes one escape before each literal pipe.
                var position = cell.Start + offset + cell.Text.AsSpan(0, offset).Count('|');
                return container?.Physical(position) ?? position;
            }
            int left = Physical(first, start), right = Physical(last, end);
            if (left < 0 || right <= left || right > length) return Fail(outputLength, 0);
            return Encode(new[] { left, right - left }, Json.Int32Array, outputLength);
        }
        catch (Exception) { return Fail(outputLength, -2); }
    }

    [UnmanagedCallersOnly(EntryPoint = "texeed_markdown_table_range")]
    public static unsafe nint EditRange(ushort* source, int length, int first, int start, int last, int end,
        int operation, ushort* value, int valueLength, int* outputLength)
    {
        try
        {
            var raw = new string((char*)source, 0, length);
            var container = MarkdownBlockContainer.ForTable(raw);
            var table = MarkdownTableLayout.Parse(container?.Source ?? raw);
            if (table == null || first < 0 || first > last || last >= table.Rows.Count * table.Columns.Count)
                return Fail(outputLength, -1);
            var width = table.Columns.Count;
            var cell = table.Rows[first / width].Cells[first % width].Text;
            if ((uint)start > cell.Length || (uint)end > table.Rows[last / width].Cells[last % width].Text.Length ||
                first == last && start > end) return Fail(outputLength, -1);
            var range = new TableTextRange(first, start, last, end);
            if (operation is >= 3 and <= 5)
            {
                if (table.FormatCells(range, (EmphasisKey)operation) is not { } format) return Fail(outputLength, 0);
                var snapshot = Snapshot(format.Layout, first / width, first % width);
                return Encode(snapshot with { Selection = format.Range, Source = container?.RestoreTable(raw, snapshot.Source) ?? snapshot.Source }, Json.TableSnapshot, outputLength);
            }
            var input = valueLength == 0 ? "" : new string((char*)value, 0, valueLength);
            TableChange? change;
            if (operation == 1)
                change = table.ReplaceSelection(range, MarkdownTableBreaks.Paste(input).ReplaceLineEndings(""));
            else
            {
                var grid = MarkdownTableClipboard.Read(input);
                if (grid == null) return Fail(outputLength, 0);
                change = first == last
                    ? table.PasteGrid(first / width, first % width, cell, start, end - start, grid)
                    : table.PasteGrid(range, grid);
            }
            if (change is not { } updated || MarkdownTableLayout.Parse(updated.Markdown) is not { } parsed)
                return Fail(outputLength, -1);
            var result = Snapshot(parsed, updated.Row, updated.Column, updated.Caret);
            if (container != null) result = result with { Source = container.RestoreTable(raw, result.Source) };
            return Encode(result, Json.TableSnapshot, outputLength);
        }
        catch (Exception)
        {
            return Fail(outputLength, -2);
        }
    }

    // Validate the completed block in its real document. A sequence of
    // pipes in a fence or a four-space code paragraph is never a table.
    private static TableSnapshot? CompleteHeader(string source, int start, int end, string newline)
    {
        if (start < 0 || end > source.Length || end - start < 3 || source[end - 1] != '|') return null;
        var line = source.AsSpan(start, end - start);
        var opening = MarkdownBlockContainer.PrefixLength(line);
        var header = line[opening..];
        if (header.Length < 3 || header[0] != '|') return null;
        int columns = -1;
        bool escaped = false;
        foreach (var ch in header)
        {
            if (ch == '|' && !escaped) columns++;
            escaped = ch == '\\' && !escaped;
        }
        if (columns < 1 || escaped) return null;
        var blank = MarkdownTableLayout.EmptyTable(2, columns, newline);
        var suffix = blank[blank.IndexOf(newline, StringComparison.Ordinal)..];
        if (MarkdownTableLayout.Parse(header.ToString() + suffix) is not { } parsed ||
            parsed.Columns.Count != columns || parsed.Rows[0].SourceCellCount != columns) return null;
        if (opening > 0)
            suffix = suffix.Replace(newline, newline + MarkdownBlockContainer.Continue(line[..opening]));
        var completed = source.Insert(end, suffix);
        if (!MarkdownDocumentLayout.Parse(completed).Blocks.Any(block => block.Kind == MarkdownBlockKind.Table &&
            block.Start == start && block.End == end + suffix.Length)) return null;
        return Snapshot(parsed, 1, 0) with { Source = line.ToString() + suffix };
    }

    private static TableSnapshot? InsertTable(string source, int offset, int rows, int columns)
    {
        if ((uint)offset > source.Length || rows < 2 || columns < 1 || (long)rows * columns > 10000) return null;
        var start = source.AsSpan(0, offset).LastIndexOfAny('\r', '\n') + 1;
        int end = offset;
        while (end < source.Length && source[end] is not ('\r' or '\n')) end++;
        var newline = end < source.Length ? (source.AsSpan(end).StartsWith("\r\n") ? "\r\n" : "\n")
            : start > 0 && (start < 2 || source[start - 2] != '\r') ? "\n" : "\r\n";
        var opening = MarkdownBlockContainer.PrefixLength(source.AsSpan(start, end - start));
        if (offset < start + opening && offset != start) return null;
        var marker = offset >= start + opening ? source.Substring(start, opening) : "";
        var continuation = MarkdownBlockContainer.Continue(marker);
        var gap = newline + continuation.TrimEnd() + newline;
        var leading = offset == start + marker.Length ? "" : gap;
        var trailing = offset == end ? "" : gap + continuation;
        var replaceStart = leading.Length == 0 ? start : offset;
        var blank = MarkdownTableLayout.EmptyTable(rows, columns, newline);
        var raw = (leading.Length == 0 ? marker : continuation) + blank.Replace(newline, newline + continuation);
        var completed = source[..replaceStart] + leading + raw + trailing + source[offset..];
        var first = replaceStart + leading.Length;
        if (!MarkdownDocumentLayout.Parse(completed).Blocks.Any(block => block.Kind == MarkdownBlockKind.Table &&
            block.Start == first && block.Length == raw.Length)) return null;
        if (MarkdownTableLayout.Parse(blank) is not { } table) return null;
        return Snapshot(table, 0, 0) with { Source = raw, Leading = leading, Trailing = trailing, ReplaceStart = replaceStart };
    }

    // Negative actions create a new block or read a snapshot after undo.
    [UnmanagedCallersOnly(EntryPoint = "texeed_markdown_table_change")]
    public static unsafe nint Change(ushort* source, int sourceLength, int action, int row, int column,
        int target, int width, int* outputLength)
    {
        try
        {
            var raw = new string((char*)source, 0, sourceLength);
            if (action == -3)
            {
                var insertedTable = InsertTable(raw, row, target, width);
                return insertedTable == null ? Fail(outputLength, 0) : Encode(insertedTable, Json.TableSnapshot, outputLength);
            }
            if (action == -2)
            {
                var completed = CompleteHeader(raw, row, column, target == 2 ? "\r\n" : "\n");
                return completed == null ? Fail(outputLength, 0) : Encode(completed, Json.TableSnapshot, outputLength);
            }
            var container = MarkdownBlockContainer.ForTable(raw);
            var table = MarkdownTableLayout.Parse(container?.Source ?? raw);
            if (table is null) return Fail(outputLength, -1);
            int removed = action == (int)TableAction.DeleteRow ? Math.Max(1, row) + 1 : -1;
            if (action >= 0)
            {
                if ((TableAction)action == TableAction.Resize && (target < 2 || width < 1 || (long)target * width > 10000))
                    return Fail(outputLength, -1);
                if (table.Change((TableAction)action, row, column, target, width) is not { } change)
                    return Fail(outputLength, -1);
                if (change.Markdown.Length == 0)
                    return Encode(new("", 0, 0, [], []), Json.TableSnapshot, outputLength);
                table = MarkdownTableLayout.Parse(change.Markdown);
                if (table == null) return Fail(outputLength, -1);
                row = change.Row;
                column = change.Column;
            }
            var result = Snapshot(table, row, column);
            if (container != null)
            {
                int inserted = (TableAction)action is TableAction.InsertAbove or TableAction.InsertBelow ? row + 1 : -1;
                result = result with { Source = container.RestoreTable(raw, table.Source, inserted, removed) };
            }
            return Encode(result, Json.TableSnapshot, outputLength);
        }
        catch (Exception)
        {
            return Fail(outputLength, -2);
        }
    }

    [UnmanagedCallersOnly(EntryPoint = "texeed_markdown_table_cells")]
    public static unsafe nint TableCells(ushort* source, int sourceLength, int* outputLength)
    {
        try
        {
            var raw = new string((char*)source, 0, sourceLength);
            var container = MarkdownBlockContainer.ForTable(raw);
            var table = MarkdownTableLayout.Parse(container?.Source ?? raw);
            if (table is null) return Fail(outputLength, -1);
            var rows = table.Rows.Select(row => row.Cells.Select(MarkdownDocumentLayout.BuildLiveCell).ToArray()).ToArray();
            return Encode(rows, Json.MarkdownLiveCellArrayArray, outputLength);
        }
        catch (Exception)
        {
            return Fail(outputLength, -2);
        }
    }

    [UnmanagedCallersOnly(EntryPoint = "texeed_markdown_free")]
    public static unsafe void Free(nint data) => NativeMemory.Free((void*)data);

    private static unsafe nint Fail(int* outputLength, int status)
    {
        *outputLength = status;
        return 0;
    }

    private static unsafe nint Encode<T>(T value, JsonTypeInfo<T> type, int* outputLength)
    {
        var json = JsonSerializer.SerializeToUtf8Bytes(value, type);
        var buffer = (byte*)NativeMemory.Alloc((nuint)json.Length);
        json.CopyTo(new Span<byte>(buffer, json.Length));
        *outputLength = json.Length;
        return (nint)buffer;
    }
}
