using System.Text;

namespace TeXeed.App.Controls;

// Embedded blocks exclude Markdown container prefixes. Each row
// keeps its own offset because ">x" and "> x" may occur in the same block.
internal sealed class MarkdownBlockContainer
{
    private readonly List<(int Start, int Removed)> _rows = [];
    internal string Source { get; }
    internal string Continuation { get; }
    internal string Label { get; }
    internal int Quotes { get; }
    internal int ListedQuotes { get; }
    internal int ListDepth { get; }
    internal int PrefixAt(int row) => _rows[row].Removed - (row == 0 ? 0 : _rows[row - 1].Removed);

    internal MarkdownBlockContainer(ReadOnlySpan<char> block, int opening, int listDepth = 0, int listedQuotes = 0)
    {
        ListDepth = listDepth;
        var prefix = block[..opening];
        Continuation = Continue(prefix);
        Quotes = prefix.Count('>');
        ListedQuotes = Math.Min(Quotes, listedQuotes);
        Label = prefix.ToString().Replace(">", "").Trim();
        var body = new StringBuilder(block.Length);
        for (int start = 0; start < block.Length;)
        {
            int end = block[start..].IndexOfAny('\r', '\n');
            end = end < 0 ? block.Length : start + end;
            int cut = start == 0 ? opening : Strip(block[start..end]);
            _rows.Add((body.Length, start + cut - body.Length));
            if (end < block.Length && block[end] == '\r') end++;
            if (end < block.Length && block[end] == '\n') end++;
            body.Append(block[(start + cut)..end]);
            start = end;
        }
        Source = body.ToString();
    }

    internal static MarkdownBlockContainer? ForTable(string raw)
    {
        var opening = PrefixLength(raw);
        if (opening == 0 || opening >= raw.Length) return null;
        var container = new MarkdownBlockContainer(raw, opening);
        if (container.Quotes > 0)
        {
            int offset = 0;
            for (int row = 0; row < container._rows.Count; row++)
            {
                var prefix = raw.AsSpan(offset, container.PrefixAt(row));
                if (prefix.Count('>') != container.Quotes) return null;
                int end = raw.IndexOf('\n', offset);
                if (end < 0) break;
                offset = end + 1;
            }
        }
        return container;
    }

    internal MarkdownTableEdit MapCell(MarkdownTableEdit edit) =>
        edit with { Start = Physical(edit.Start) };

    // Retain the original marker of every surviving physical row. The list
    // marker belongs to the header even when a body row becomes the header.
    internal string RestoreTable(string raw, string changed, int inserted = -1, int removed = -1)
    {
        if (changed == Source) return raw;
        if (changed.Length == 0) return "";
        var result = new StringBuilder(changed.Length + raw.Length - Source.Length);
        for (int start = 0, index = 0; start < changed.Length; index++)
        {
            int row = index;
            if (inserted >= 0 && index >= inserted) row = index == inserted ? -1 : index - 1;
            if (removed >= 0 && index >= removed) row = index + 1;
            if ((uint)row < _rows.Count)
            {
                int size = PrefixAt(row);
                result.Append(raw, _rows[row].Start + _rows[row].Removed - size, size);
            }
            else result.Append(Continuation);
            int end = changed.IndexOf('\n', start);
            if (end < 0) end = changed.Length;
            else end++;
            result.Append(changed, start, end - start);
            start = end;
        }
        return result.ToString();
    }

    private int Strip(ReadOnlySpan<char> row)
    {
        int column = 0;
        foreach (char marker in Continuation)
        {
            if (column >= row.Length) break;
            if (marker == '>')
            {
                while (column < row.Length && row[column] is ' ' or '\t') column++;
                if (column >= row.Length || row[column] != '>') break;
                column++;
            }
            else if (row[column] is ' ' or '\t') column++;
        }
        return column;
    }

    internal static string Continue(ReadOnlySpan<char> prefix)
    {
        var result = prefix.ToArray();
        for (int i = 0; i < result.Length; i++)
            if (result[i] is not ('>' or '\t')) result[i] = ' ';
        return new string(result);
    }

    // Only a candidate. Markdig still determines if this is a real opener.
    internal static int PrefixLength(ReadOnlySpan<char> line)
    {
        int i = 0;
        while (i < line.Length)
        {
            if (line[i] is ' ' or '\t' or '>') { i++; continue; }
            int end = i;
            while (end < line.Length && char.IsAsciiDigit(line[end])) end++;
            if (end + 1 >= line.Length || line[end + 1] is not (' ' or '\t') ||
                (end == i ? line[end] is not ('-' or '+' or '*') : line[end] is not ('.' or ')'))) break;
            i = end + 2;
        }
        return i;
    }

    internal int Physical(int offset)
    {
        int lo = 0, hi = _rows.Count;
        while (lo + 1 < hi)
        {
            var mid = (lo + hi) / 2;
            if (_rows[mid].Start > offset) hi = mid;
            else lo = mid;
        }
        return offset + _rows[lo].Removed;
    }

    internal (int Offset, int Length, string Value) Map(int offset, int length, string value)
    {
        // A common newline in the diff can hide the fact that a whole row
        // was inserted before the next row. Keep that next row's own marker.
        if (offset > 0 && Source[offset - 1] == '\n')
        {
            var nl = offset > 1 && Source[offset - 2] == '\r' ? "\r\n" : "\n";
            if (length == 0 && value.EndsWith(nl, StringComparison.Ordinal))
            {
                offset -= nl.Length;
                value = nl + value[..^nl.Length];
            }
            else if (value.Length == 0 && length >= nl.Length && Source.AsSpan(offset, length).EndsWith(nl))
                offset -= nl.Length;
        }
        int physical = Physical(offset);
        if (value.Contains('\n')) value = value.Replace("\n", "\n" + Continuation);
        return (physical, Physical(offset + length) - physical, value);
    }
}
