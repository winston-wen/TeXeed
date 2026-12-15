using System.Text;
using System.Text.RegularExpressions;
using System.Windows.Controls;
using System.Windows.Input;
using Markdig;
using Markdig.Syntax;
using Markdig.Syntax.Inlines;

namespace TeXeed.App.Controls;

// A pipe row always occupies one physical source line. The editable projection
// keeps the actual spelling of each break and adds a visual newline after it.
internal static partial class MarkdownTableBreaks
{
    private const string Marker = "<br />";
    private const string NewLine = "\r\n";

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

    internal static void Refresh(TextBox input, string value)
    {
        var previous = input.Text;
        if (value.Length == previous.Length && !value.Contains("<br", StringComparison.OrdinalIgnoreCase)) return;
        var projected = Expand(value);
        if (projected == previous) return;

        // Keep the insertion point on the same source character when typing
        // a closing '>' or breaking a tag by editing its letters.
        var sourceIndex = previous[..input.CaretIndex].ReplaceLineEndings("").Length;
        var caret = 0;
        while (caret < projected.Length && (sourceIndex > 0 || projected[caret] is '\r' or '\n'))
        {
            if (projected[caret] is not ('\r' or '\n')) sourceIndex--;
            caret++;
        }
        input.Text = projected;
        input.Select(caret, 0);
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

    internal static void Insert(TextBox input)
    {
        var start = input.SelectionStart;
        input.SelectedText = Marker + NewLine;
        input.Select(Math.Min(input.Text.Length, start + Marker.Length + NewLine.Length), 0);
    }

    internal static bool Remove(TextBox input, Key key)
    {
        if (input.SelectionLength != 0) return false;
        var text = input.Text;
        var caret = input.CaretIndex;
        var boundary = key == Key.Back ? caret - NewLine.Length : caret;
        if (boundary < 0 || !text.AsSpan(boundary).StartsWith(NewLine)) return false;
        var start = text.AsSpan(0, boundary).LastIndexOf('<');
        if (start < 0 || Tag().Match(text, start) is not { Success: true } match ||
            match.Index != start || start + match.Length != boundary) return false;
        input.Select(start, boundary + NewLine.Length - start);
        input.SelectedText = "";
        return true;
    }
}
