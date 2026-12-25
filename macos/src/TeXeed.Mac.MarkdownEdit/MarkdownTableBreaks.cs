using System.Text;
using System.Text.RegularExpressions;
using Markdig;
using Markdig.Syntax;
using Markdig.Syntax.Inlines;

namespace TeXeed.App.Controls;

// A pipe row always occupies one physical source line. The editable projection
// keeps the actual spelling of each break and adds a visual newline after it.
internal static partial class MarkdownTableBreaks
{
    private const string Marker = "<br />";
    private const string NewLine = "\n";

    [GeneratedRegex(@"<br[ \t]*/?>", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    internal static partial Regex Tag();

    internal static string Expand(string text)
    {
        if (!text.Contains("<br", StringComparison.OrdinalIgnoreCase)) return text;
        // Parse as inline content, even when the cell starts with a block marker.
        var parsed = Markdown.Parse("x " + text, MarkdownDocumentLayout.Pipeline);
        StringBuilder? result = null;
        var start = 0;
        foreach (var literal in parsed.Descendants<LiteralInline>())
        {
            var span = literal.Span;
            var left = Math.Max(0, span.Start - 2 + (literal.IsFirstCharacterEscaped ? 2 : 0));
            var end = Math.Min(text.Length, span.End - 1);
            if (end <= left) continue;
            foreach (var match in Tag().EnumerateMatches(text.AsSpan(left, end - left)))
            {
                var after = left + match.Index + match.Length;
                result ??= new StringBuilder(text.Length + 8);
                result.Append(text, start, after - start).Append(NewLine);
                start = after;
            }
        }
        return result == null ? text : result.Append(text, start, text.Length - start).ToString();
    }

    internal static string Paste(string text)
    {
        if (text.AsSpan().IndexOfAny('\r', '\n') < 0) return Expand(text);
        var rows = text.ReplaceLineEndings("\n").Split('\n');
        var result = new StringBuilder(text.Length);
        for (var i = 0; i < rows.Length; i++)
        {
            var row = Expand(rows[i]);
            result.Append(row);
            if (i < rows.Length - 1 && !row.EndsWith(NewLine, StringComparison.Ordinal))
                result.Append(Marker).Append(NewLine);
        }
        return result.ToString();
    }

}
