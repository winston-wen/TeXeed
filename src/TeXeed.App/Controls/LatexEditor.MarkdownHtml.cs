using System.Buffers;
using System.IO;
using System.Net;
using System.Text;
using System.Text.RegularExpressions;

namespace TeXeed.App.Controls;

public sealed partial class LatexEditor
{
    [GeneratedRegex("""\s+(?<name>[^\s=/>]+)(?:\s*=\s*(?:"(?<value>[^"]*)"|'(?<value>[^']*)'|(?<value>[^\s>]+)))?""",
        RegexOptions.NonBacktracking)]
    private static partial Regex PasteAttributes();

    private static class PasteFormats
    {
        // Plain editor copies commonly include a span for each colour run.
        internal static readonly SearchValues<string> RichTags = SearchValues.Create(
            ["<img", "<a ", "<a\n", "<a\t", "<a\r", "<b>", "<b ", "<strong", "<em", "<i>", "<i ",
                "<code", "<del", "<s>", "<s ", "<strike"], StringComparison.OrdinalIgnoreCase);
    }

    // Convert a complete fragment before changing the document. Never render HTML,
    // fetch linked content, or replace surrounding prose with a bitmap fallback.
    private static string? ReadMarkdownHtml(string html, bool hasText, out bool mixed)
    {
        mixed = html.Length > 4_000_000;
        if (mixed) return null;
        const string marker = "<!--StartFragment-->";
        var first = html.IndexOf(marker, StringComparison.OrdinalIgnoreCase);
        var last = html.LastIndexOf("<!--EndFragment-->", StringComparison.OrdinalIgnoreCase);
        var bounded = first >= 0 && last >= first + marker.Length;
        var fragment = bounded ? html.AsSpan(first + marker.Length, last - first - marker.Length) : html.AsSpan();
        if (hasText && !fragment.ContainsAny(PasteFormats.RichTags)) return null;
        var output = new StringBuilder();
        var stack = new Stack<(string Tag, string Close, int Start)>();
        var formatted = false;
        var prose = false;
        var link = false;
        var space = false;
        var breaks = 0;
        var pictures = 0;
        var invalid = false;
        void Flush()
        {
            if (output.Length != 0)
            {
                if (breaks > 0) output.Append('\n', breaks);
                else if (space) output.Append(' ');
            }
            space = false;
            breaks = 0;
        }

        foreach (var match in MarkdownTableClipboard.Tokens().EnumerateMatches(fragment))
        {
            var token = fragment.Slice(match.Index, match.Length);
            if (token.StartsWith("<!--")) continue;
            if (token[0] != '<')
            {
                var text = WebUtility.HtmlDecode(token.ToString());
                if (stack.TryPeek(out var top) && top.Tag == "code")
                {
                    output.Append(text.ReplaceLineEndings(" "));
                    continue;
                }
                foreach (var c in text)
                {
                    if (c is ' ' or '\n' or '\t' or '\r') { space = true; continue; }
                    mixed = prose = true;
                    if (space || breaks != 0) Flush();
                    if (c is '\\' or '[' or ']' or '*' or '`' or '<' or '$' or '_') output.Append('\\');
                    output.Append(c);
                }
                continue;
            }
            if (token.Length < 3 || token[^1] != '>') return null;
            var tag = token[1..^1].TrimEnd('/');
            var split = tag.IndexOfAny(" \t\r\n");
            var name = (split < 0 ? tag : tag[..split]).ToString().ToLowerInvariant();
            if (name is "html" or "/html" or "body" or "/body" or "span" or "/span" or "meta") continue;
            if (stack.TryPeek(out var parent) && parent.Tag == "code" && name != "/code") return null;
            if (name is "p" or "/p" or "div" or "/div" or "figure" or "/figure")
            {
                if (stack.Count != 0) return null;
                breaks = 2;
                continue;
            }
            if (name is "figcaption" or "/figcaption") continue;
            if (name == "br") { breaks = Math.Min(2, breaks + 1); continue; }
            if (name == "img")
            {
                if (++pictures > 1) mixed = true;
                var (src, alt) = Attributes(tag, split, "src");
                if (!Uri.TryCreate(src, UriKind.Absolute, out var uri) || !uri.IsFile || uri.IsUnc ||
                    uri.Host.Length != 0 || !IsLocalPicture(uri.LocalPath) || !File.Exists(uri.LocalPath))
                {
                    invalid = true;
                    continue;
                }
                Flush();
                output.Append(ImageReference(uri.LocalPath, alt?.ReplaceLineEndings(" ")));
                continue;
            }
            mixed = formatted = true;
            if (name.StartsWith('/'))
            {
                if (!stack.TryPop(out var open) || open.Tag != name[1..] || output.Length == open.Start) return null;
                if (open.Tag == "a") link = false;
                if (open.Tag == "code")
                {
                    var code = output.ToString(open.Start, output.Length - open.Start);
                    output.Length = open.Start;
                    AppendCode(output, code);
                }
                else output.Append(open.Close);
                continue;
            }
            if (stack.Count >= 64) return null;
            Flush();
            string? close;
            if (name == "a")
            {
                var (href, _) = Attributes(tag, split, "href");
                if (link || string.IsNullOrWhiteSpace(href) || href != href.Trim() || href.Any(char.IsControl) ||
                    href.Contains('\\') || href.StartsWith("//", StringComparison.Ordinal) ||
                    (Uri.TryCreate(href, UriKind.Absolute, out var url) && url.Scheme is not ("http" or "https" or "mailto")))
                    return null;
                link = true;
                output.Append('[');
                close = "](" + href.Replace(" ", "%20").Replace("(", "%28").Replace(")", "%29")
                    .Replace("<", "%3C").Replace(">", "%3E") + ")";
            }
            else
            {
                close = name switch
                {
                    "b" or "strong" => "**",
                    "em" or "i" => "*",
                    "del" or "s" or "strike" => "~~",
                    "code" => "",
                    _ => null
                };
                if (close == null) return null;
                output.Append(close);
            }
            stack.Push((name, close, output.Length));
        }

        if (invalid || stack.Count != 0 || output.Length == 0 || (hasText && pictures == 0 && !formatted)) return null;
        // Unframed HTML may contain material outside the copied selection.
        // Preserve the ordinary text path for ambiguous, mixed selections.
        if (hasText && !bounded && prose) return null;
        return output.ToString();

        static void AppendCode(StringBuilder output, string code)
        {
            var run = 0;
            var longest = 0;
            foreach (var c in code)
            {
                run = c == '`' ? run + 1 : 0;
                longest = Math.Max(longest, run);
            }
            var pad = code.StartsWith('`') || code.EndsWith('`') ||
                code.StartsWith(' ') && code.EndsWith(' ') && !string.IsNullOrWhiteSpace(code) ? " " : "";
            output.Append('`', longest + 1).Append(pad).Append(code).Append(pad).Append('`', longest + 1);
        }

        static (string? Target, string? Alt) Attributes(ReadOnlySpan<char> tag, int split, string target)
        {
            string? value = null, alt = null;
            if (split < 0) return (null, null);
            foreach (Match attribute in PasteAttributes().Matches(tag[split..].ToString()))
            {
                var key = attribute.Groups["name"].Value;
                if (key.Equals(target, StringComparison.OrdinalIgnoreCase)) value = WebUtility.HtmlDecode(attribute.Groups["value"].Value);
                if (key.Equals("alt", StringComparison.OrdinalIgnoreCase)) alt = WebUtility.HtmlDecode(attribute.Groups["value"].Value);
            }
            return (value, alt);
        }
    }
}
