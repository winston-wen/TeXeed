using System.Runtime.InteropServices;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.Json.Serialization.Metadata;
using TeXeed.App.Controls;

namespace TeXeed.Mac.MarkdownEdit;

internal sealed record CellPatch(MarkdownTableEdit Edit, MarkdownLiveCell Cell);

internal sealed record TableSnapshot(string Source, int Row, int Column, string?[] Columns, MarkdownLiveCell[][] Rows);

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
            var input = new string((char*)value, 0, valueLength);
            var normalized = MarkdownTableLayout.NormalizeInput(input);
            var oldValue = new ReadOnlySpan<char>((char*)previous, previousLength);
            if (MarkdownTableLayout.TryEditPaddedLiteral(raw, row, column, columns, oldValue, normalized, out var literal))
            {
                if (normalized.AsSpan().SequenceEqual(oldValue)) return Fail(outputLength, 0);
                return Encode(new(literal, new(normalized, normalized, [])), Json.CellPatch, outputLength);
            }
            var table = MarkdownTableLayout.Parse(raw);
            if (table is null || (uint)row >= (uint)table.Rows.Count || (uint)column >= (uint)table.Columns.Count)
                return Fail(outputLength, -1);
            if (normalized == table.Rows[row].Cells[column].Text)
                return Fail(outputLength, 0);
            if (!table.TryReplaceCell(row, column, input, out var edit, out var next)) return Fail(outputLength, -1);
            if (string.Equals(table.Source, next!.Source, StringComparison.Ordinal)) return Fail(outputLength, 0);
            var cell = MarkdownDocumentLayout.BuildLiveCell(next.Rows[row].Cells[column]);
            return Encode(new(edit, cell), Json.CellPatch, outputLength);
        }
        catch (Exception)
        {
            return Fail(outputLength, -2);
        }
    }

    // A negative action reads the complete shape after undo or redo.
    [UnmanagedCallersOnly(EntryPoint = "texeed_markdown_table_change")]
    public static unsafe nint Change(ushort* source, int sourceLength, int action, int row, int column,
        int target, int width, int* outputLength)
    {
        try
        {
            var table = MarkdownTableLayout.Parse(new string((char*)source, 0, sourceLength));
            if (table is null) return Fail(outputLength, -1);
            if (action >= 0)
            {
                if (table.Change((TableAction)action, row, column, target, width) is not { } change)
                    return Fail(outputLength, -1);
                if (change.Markdown.Length == 0)
                    return Encode(new("", 0, 0, [], []), Json.TableSnapshot, outputLength);
                table = MarkdownTableLayout.Parse(change.Markdown);
                if (table == null) return Fail(outputLength, -1);
                row = change.Row;
                column = change.Column;
            }
            var columns = table.Columns.Select(value => value?.ToString().ToLowerInvariant()).ToArray();
            var rows = table.Rows.Select(r => r.Cells.Select(MarkdownDocumentLayout.BuildLiveCell).ToArray()).ToArray();
            return Encode(new(table.Source, row, column, columns, rows), Json.TableSnapshot, outputLength);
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
            var table = MarkdownTableLayout.Parse(new string((char*)source, 0, sourceLength));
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
