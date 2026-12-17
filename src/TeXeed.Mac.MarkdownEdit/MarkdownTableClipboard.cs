using System.Net;
using System.Text;
using System.Text.RegularExpressions;

namespace TeXeed.App.Controls;

internal static partial class MarkdownTableClipboard
{
    // Windows CF_HTML offsets count UTF-8 bytes from the beginning of the ASCII header.
    internal static string WrapHtml(string fragment)
    {
        const string header = "Version:1.0\r\nStartHTML:{0:D10}\r\nEndHTML:{1:D10}\r\nStartFragment:{2:D10}\r\nEndFragment:{3:D10}\r\n";
        const string prefix = "<html><body><!--StartFragment-->";
        const string suffix = "<!--EndFragment--></body></html>";
        var start = string.Format(header, 0, 0, 0, 0).Length;
        var first = start + prefix.Length;
        var last = first + Encoding.UTF8.GetByteCount(fragment);
        return string.Format(System.Globalization.CultureInfo.InvariantCulture, header,
            start, last + suffix.Length, first, last) + prefix + fragment + suffix;
    }

    // Accept a single rectangular HTML table. Never instantiate an HTML view or resolve URLs.
    // Unsupported structures keep the ordinary plain-text paste path.
    [GeneratedRegex("""<!--.*?-->|</?[A-Za-z][\w:-]*(?:"[^"]*"|'[^']*'|[^'"><])*>|[^<]+|<""",
        RegexOptions.Singleline | RegexOptions.NonBacktracking)]
    internal static partial Regex Tokens();

    [GeneratedRegex(@"\s(?:rowspan|colspan)\s*=", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex Merged();

    internal static List<List<string>>? Read(string html)
    {
        if (html.Length > 4_000_000 || !html.Contains("<table", StringComparison.OrdinalIgnoreCase)) return null;
        var start = html.IndexOf("<!--StartFragment-->", StringComparison.OrdinalIgnoreCase);
        var end = html.LastIndexOf("<!--EndFragment-->", StringComparison.OrdinalIgnoreCase);
        if (start >= 0 && end > start && html.AsSpan(start, end - start).Contains("<table", StringComparison.OrdinalIgnoreCase))
            html = html[start..end];
        var rows = new List<List<string>>();
        List<string>? row = null;
        StringBuilder? cell = null;
        bool table = false, ended = false, head = false;
        foreach (var match in Tokens().EnumerateMatches(html))
        {
            var token = html.AsSpan(match.Index, match.Length);
            if (token.StartsWith("<!--")) continue;
            if (token[0] != '<')
            {
                if (cell != null) cell.Append(WebUtility.HtmlDecode(token.ToString()).ReplaceLineEndings(" "));
                else if (!head && !token.Trim().IsEmpty && (table || ended || !token.StartsWith("Version:"))) return null;
                continue;
            }
            if (token.Length < 3) return null;
            var tag = token[1..^1].TrimEnd('/');
            var space = tag.IndexOfAny(" \t\r\n");
            if (space >= 0) tag = tag[..space];
            var name = tag.ToString().ToLowerInvariant();
            if (!table && name is "head" or "/head") head = name == "head";
            if (name == "table")
            {
                if (table || ended) return null;
                table = true;
                continue;
            }
            if (!table) continue;
            switch (name)
            {
                case "/table":
                    if (row != null) return null;
                    table = false;
                    ended = true;
                    break;
                case "tr" when row == null:
                    row = [];
                    break;
                case "/tr" when row is { Count: > 0 } && cell == null:
                    if (rows.Count > 0 && rows[0].Count != row.Count) return null;
                    rows.Add(row);
                    row = null;
                    break;
                case "td" or "th" when row != null && cell == null:
                    if (Merged().IsMatch(token)) return null;
                    cell = new();
                    break;
                case "/td" or "/th" when row != null && cell != null:
                    row.Add(cell.ToString());
                    cell = null;
                    break;
                case "br": cell?.Append(' '); break;
                case "b" or "/b" or "strong" or "/strong": cell?.Append("**"); break;
                case "i" or "/i" or "em" or "/em": cell?.Append('*'); break;
                case "thead" or "/thead" or "tbody" or "/tbody" or "tfoot" or "/tfoot":
                case "colgroup" or "/colgroup" or "col" or "/col":
                case "span" or "/span" or "font" or "/font": break;
                default: return null;
            }
        }
        return ended && rows.Count > 0 ? rows : null;
    }
}

internal sealed partial class MarkdownTableLayout
{
    internal TableChange? PasteGrid(TableTextRange range, List<List<string>> grid)
    {
        // Replace in reading order first, balancing any formatting cut at the endpoints.
        // Only the final table reaches the document, as a single undoable edit.
        if (ReplaceSelection(range, grid[0][0], out var cleared) is not { } first || cleared == null)
            return null;
        if (grid.Count == 1 && grid[0].Count == 1) return first;
        return cleared.PasteGrid(first.Row, first.Column, "", 0, 0, grid, first);
    }

    internal TableChange? PasteGrid(int row, int column, string input, int start, int length,
        List<List<string>> grid, TableChange? replaced = null)
    {
        var bottom = Math.Min(Rows.Count, row + grid.Count) - 1;
        var right = Math.Min(Columns.Count, column + grid[0].Count) - 1;
        var result = new StringBuilder(Source.Length);
        if (Rows.Any(r => r.SourceCellCount > Columns.Count)) return null;
        var counts = Rows.Select(r => r.SourceCellCount).ToArray();
        int offset = 0, caret = replaced?.Caret ?? 0;
        for (int r = row; r <= bottom; r++)
        {
            int nextMissing = counts[r];
            for (int c = column; c <= right; c++)
            {
                bool first = r == row && c == column;
                if (first && replaced.HasValue) continue;
                var cell = Rows[r].Cells[c];
                var inserted = grid[r - row][c - column];
                var prefix = first ? input[..start].ReplaceLineEndings("") : "";
                var suffix = first ? input[(start + length)..].ReplaceLineEndings("") : cell.Text;
                var before = prefix + inserted;
                var value = NormalizeInput(before + suffix);
                if (r == bottom && c == right)
                    caret = MarkdownTableBreaks.Expand(before.TrimStart(' ', '\t')).Length;
                if (!TryGetEdit(r, c, value, out var edit)) continue;
                result.Append(Source, offset, edit.Start - offset);
                offset = edit.Start + edit.Length;
                // Missing cells share a source offset. Supply intervening separators just once.
                if (cell.IsMissing)
                {
                    result.Append(edit.Text.AsSpan(2 * (counts[r] - nextMissing)));
                    counts[r] = c + 1;
                }
                else result.Append(edit.Text);
            }
        }
        var markdown = result.Append(Source.AsSpan(offset)).ToString();
        var parsed = Parse(markdown);
        if (parsed == null || parsed.Rows.Count != Rows.Count || !parsed.Columns.SequenceEqual(Columns)) return null;
        for (int r = 0; r < Rows.Count; r++)
        {
            if (parsed.Rows[r].SourceCellCount != counts[r]) return null;
            for (int c = 0; c < Columns.Count; c++)
                if ((r < row || r > bottom || c < column || c > right) &&
                    Rows[r].Cells[c].Markdown != parsed.Rows[r].Cells[c].Markdown) return null;
        }
        return new(markdown, bottom, right, caret);
    }
}
