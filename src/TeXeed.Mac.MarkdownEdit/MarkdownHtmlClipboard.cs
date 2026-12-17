using System.Buffers;
using System.IO;
using System.Net;
using System.Text;
using System.Text.RegularExpressions;

namespace TeXeed.App.Controls;

internal static partial class MarkdownHtmlClipboard
{
    internal sealed record Fragment(string? Text, bool Mixed, PastedBlocks? Blocks);

    internal static Fragment Parse(string html, bool hasText)
    {
        var text = ReadMarkdownHtml(html, hasText, out var mixed, out var blocks);
        return new(text, mixed, blocks);
    }

    private static bool IsLocalPicture(string path) =>
        Path.IsPathFullyQualified(path) && Path.GetExtension(path).ToLowerInvariant() is
            ".png" or ".jpg" or ".jpeg" or ".bmp" or ".gif" or ".tif" or ".tiff" or ".ico";

    private static string ImageReference(string path, string? description)
    {
        var alt = WebUtility.HtmlEncode(description ?? Path.GetFileNameWithoutExtension(path).ReplaceLineEndings(" "))
            .Replace("[", "&#91;").Replace("]", "&#93;");
        var target = new Uri(path).AbsoluteUri.Replace("(", "%28").Replace(")", "%29")
            .Replace("[", "%5B").Replace("]", "%5D").Replace("&", "%26");
        return $"![{alt}]({target})";
    }

    [GeneratedRegex("""\s+(?<name>[^\s=/>]+)(?:\s*=\s*(?:"(?<value>[^"]*)"|'(?<value>[^']*)'|(?<value>[^\s>]+)))?""",
        RegexOptions.NonBacktracking)]
    private static partial Regex PasteAttributes();

    private static class PasteFormats
    {
        internal static readonly SearchValues<string> BlockTags = SearchValues.Create(
            ["<blockquote", "<ul", "<ol", "<li", "<h1", "<h2", "<h3", "<h4", "<h5", "<h6"],
            StringComparison.OrdinalIgnoreCase);

        // Plain editor copies commonly include a span for each colour run.
        internal static readonly SearchValues<string> RichTags = SearchValues.Create(
            ["<img", "<a ", "<a\n", "<a\t", "<a\r", "<b>", "<b ", "<strong", "<em", "<i>", "<i ",
                "<code", "<pre", "<del", "<s>", "<s ", "<strike"], StringComparison.OrdinalIgnoreCase);
    }

    internal readonly record struct PastedBlocks(bool First, bool Last, bool Only, string? SingleLine, WebEdges? Web = null);

    // Convert a complete fragment before changing the document. Never render HTML,
    // fetch linked content, or replace surrounding prose with a bitmap fallback.
    private static string? ReadMarkdownHtml(string html, bool hasText, out bool mixed, out PastedBlocks? blocks)
    {
        blocks = default;
        mixed = html.Length > 4_000_000;
        if (mixed) return null;
        const string marker = "<!--StartFragment-->";
        var first = html.IndexOf(marker, StringComparison.OrdinalIgnoreCase);
        var last = html.LastIndexOf("<!--EndFragment-->", StringComparison.OrdinalIgnoreCase);
        var bounded = first >= 0 && last >= first + marker.Length;
        var fragment = bounded ? html.AsSpan(first + marker.Length, last - first - marker.Length) : html.AsSpan();
        // AppKit also supplies standalone public.html fragments without CF_HTML boundaries.
        if (first < 0 && last < 0 && !fragment.Contains("<html", StringComparison.OrdinalIgnoreCase) &&
            !fragment.Contains("<body", StringComparison.OrdinalIgnoreCase) &&
            !fragment.Contains("<!doctype", StringComparison.OrdinalIgnoreCase)) bounded = true;
        if (fragment.ContainsAny(PasteFormats.BlockTags) && HasWebBlock(fragment))
        {
            mixed = true;
            return hasText && !bounded ? null : ReadWebBlocks(fragment, out blocks);
        }
        if (hasText && !fragment.ContainsAny(PasteFormats.RichTags)) return null;
        return ReadMarkdownRuns(fragment, hasText, bounded, out mixed, out blocks);
    }

    private static string? ReadMarkdownRuns(ReadOnlySpan<char> fragment, bool hasText, bool bounded,
        out bool mixed, out PastedBlocks? blocks)
    {
        mixed = false;
        blocks = default;
        var output = new StringBuilder();
        var stack = new Stack<(string Tag, string Close, int Start)>();
        var formatted = false;
        var prose = false;
        var link = false;
        var space = false;
        var breaks = 0;
        var pictures = 0;
        var invalid = false;
        StringBuilder? pre = null;
        string? language = null, singleLine = null;
        var continued = false;
        var firstBlockEnd = -1;
        var lastBlockEnd = -1;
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
            if (continued)
            {
                if (token.IsWhiteSpace()) continue;
                if (token[^1] != '>') return null;
                // A sequence of adjacent pre elements can represent rows of
                // one listing. Keep the language from its first row.
                continued = false;
                continue;
            }
            if (token[0] != '<')
            {
                var text = WebUtility.HtmlDecode(token.ToString());
                if (pre != null)
                {
                    pre.Append(text);
                    continue;
                }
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
            if (pre != null)
            {
                if (name == "br") pre.Append('\n');
                else if (name is "code" or "span" or "b" or "i" or "em" or "strong")
                {
                    if (stack.Count >= 64) return null;
                    if (name == "code" && pre.Length == 0) language = Language(tag, split) ?? language;
                    stack.Push((name, "", 0));
                }
                else if (name == "/pre")
                {
                    if (stack.Count != 0) return null;
                    var next = fragment[(match.Index + match.Length)..].TrimStart();
                    if (next.Length > 4 && next.StartsWith("<pre", StringComparison.OrdinalIgnoreCase) &&
                        (next[4] == '>' || char.IsWhiteSpace(next[4])))
                    {
                        if (pre.Length != 0 && pre[^1] is not ('\r' or '\n')) pre.Append('\n');
                        continued = true;
                        continue;
                    }
                    var body = pre.ToString().ReplaceLineEndings("\n").Trim('\n');
                    if (string.IsNullOrWhiteSpace(body)) return null;
                    breaks = 2;
                    Flush();
                    var firstCode = output.Length == 0;
                    var fence = CodeFence(body);
                    output.Append(fence).Append(language).Append('\n').Append(body).Append('\n').Append(fence);
                    if (firstCode)
                    {
                        firstBlockEnd = output.Length;
                        if (!body.Contains('\n')) singleLine = body;
                    }
                    lastBlockEnd = output.Length;
                    breaks = 2;
                    pre = null;
                }
                else if (!name.StartsWith('/') || !stack.TryPop(out var wrapper) || wrapper.Tag != name[1..])
                    return null;
                continue;
            }
            if (name == "pre")
            {
                mixed = prose = formatted = true;
                if (stack.Count != 0) return null;
                pre = new StringBuilder();
                language = Language(tag, split);
                continue;
            }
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

        if (invalid || pre != null || stack.Count != 0 || output.Length == 0 || (hasText && pictures == 0 && !formatted)) return null;
        // Unframed HTML may contain material outside the copied selection.
        // Preserve the ordinary text path for ambiguous, mixed selections.
        if (hasText && !bounded && prose) return null;
        if (lastBlockEnd >= 0)
            blocks = new(firstBlockEnd >= 0, lastBlockEnd == output.Length, firstBlockEnd == output.Length, singleLine);
        return output.ToString();

        static string? Language(ReadOnlySpan<char> tag, int split)
        {
            var classes = Attributes(tag, split, "class").Target;
            if (classes == null) return null;
            foreach (var token in classes.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries))
            {
                var value = token.StartsWith("language-", StringComparison.OrdinalIgnoreCase) ? token[9..] :
                    token.StartsWith("lang-", StringComparison.OrdinalIgnoreCase) ? token[5..] : "";
                if (value.Length is > 0 and <= 80 && value.All(c => char.IsAsciiLetterOrDigit(c) || c is '-' or '_' or '.' or '+' or '#'))
                    return value;
            }
            return null;
        }

        static string CodeFence(string body)
        {
            if (!body.Contains("```", StringComparison.Ordinal)) return "```";
            var size = 3;
            var run = 0;
            foreach (var c in body)
            {
                run = c == '~' ? run + 1 : 0;
                if (run >= size) size = run + 1;
            }
            return new string('~', size);
        }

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

    private readonly record struct WebPart(string Tag, string Text, bool Loose = false);
    internal sealed record WebEdges(string First, string Last, int CodeLength, int CodeBreaks);

    // Tag-like text in a comment or attribute must not change how a single
    // code listing is placed or where its caret returns.
    private static bool HasWebBlock(ReadOnlySpan<char> fragment)
    {
        foreach (var match in MarkdownTableClipboard.Tokens().EnumerateMatches(fragment))
        {
            var token = fragment.Slice(match.Index, match.Length);
            if (token.Length > 2 && token[0] == '<' && char.IsAsciiLetter(token[1]) &&
                token.IndexOfAny(PasteFormats.BlockTags) == 0) return true;
        }
        return false;
    }

    // Build Markdown from the inside out. Inline runs use the same validation
    // as ordinary rich paste, including links, local images and code fences.
    private static string? ReadWebBlocks(ReadOnlySpan<char> fragment, out PastedBlocks? blocks)
    {
        blocks = null;
        var stack = new Stack<(string Tag, List<WebPart> Parts)>();
        var parts = new List<WebPart>();
        var parent = "";
        var from = 0;
        var count = 0;
        long budget = 16_000_000;
        foreach (var match in MarkdownTableClipboard.Tokens().EnumerateMatches(fragment))
        {
            var token = fragment.Slice(match.Index, match.Length);
            if (token.Length < 3 || token[0] != '<' || token[1] == '!') continue;
            var tag = token[1..^1];
            var closing = tag[0] == '/';
            if (closing) tag = tag[1..];
            var split = tag.IndexOfAny(" \t\r\n");
            var name = (split < 0 ? tag : tag[..split]).ToString().ToLowerInvariant();
            if (name is not ("blockquote" or "ul" or "ol" or "li" or "p" or "div" or "pre" or
                "h1" or "h2" or "h3" or "h4" or "h5" or "h6")) continue;
            if (++count > 40_000 || (closing && parent != name)) return null;
            var end = match.Index + match.Length;
            if (parent == "pre")
            {
                if (!closing) return null;
                var code = ReadMarkdownRuns(fragment[from..end], false, true, out _, out var fence);
                if (code == null || fence is not { Only: true }) return null;
                (parent, parts) = stack.Pop();
                parts.Add(new("pre", code));
                from = end;
                continue;
            }
            if (!AddRun(fragment[from..match.Index])) return null;
            from = end;
            if (!closing)
            {
                if (stack.Count >= 32 || (parent is "ul" or "ol") != (name == "li") ||
                    parent == "p" || parent.StartsWith('h')) return null;
                stack.Push((parent, parts));
                parent = name;
                parts = [];
                if (name == "pre") from = match.Index;
                continue;
            }
            var children = parts;
            (parent, parts) = stack.Pop();
            if (name == "div")
            {
                parts.AddRange(children);
                continue;
            }
            if (children.Count == 0 || (budget -= children.Sum(c => (long)c.Text.Length)) < 0) return null;
            var part = AssembleWebBlock(name, children);
            if (part.Text.Length > 4_000_000) return null;
            parts.Add(part);
        }
        if (stack.Count > 0 || !AddRun(fragment[from..]) || parts.Count == 0 ||
            parts.Sum(p => (long)p.Text.Length + 2) > 4_000_000) return null;
        var first = parts[0].Tag;
        var last = parts[^1].Tag;
        blocks = new(first is "list" or "pre", last is "list" or "pre", parts.Count == 1, null, new(first, last,
            last == "pre" ? parts[^1].Text.Length : 0, last == "pre" ? parts[^1].Text.AsSpan().Count('\n') : 0));
        return string.Join("\n\n", parts.Select(p => p.Text));

        bool AddRun(ReadOnlySpan<char> run)
        {
            if (run.IsWhiteSpace()) return true;
            if (parent is "ul" or "ol") return false;
            var value = ReadMarkdownRuns(run, false, true, out _, out _);
            if (value == null) return false;
            parts.Add(new("text", value));
            return true;
        }
    }

    private static WebPart AssembleWebBlock(string name, List<WebPart> children)
    {
        if (name is "ol" or "ul")
        {
            var list = new StringBuilder();
            var separator = children.Any(c => c.Loose) ? "\n\n" : "\n";
            for (var i = 0; i < children.Count; i++)
            {
                if (i > 0) list.Append(separator);
                var marker = name == "ul" ? "- " : FormattableString.Invariant($"{i + 1}. ");
                list.Append(marker);
                var indent = new string(' ', marker.Length);
                var item = children[i].Text.AsSpan();
                int at;
                while ((at = item.IndexOf('\n')) >= 0)
                {
                    list.Append(item[..at]).Append('\n');
                    item = item[(at + 1)..];
                    if (!item.StartsWith("\n")) list.Append(indent);
                }
                list.Append(item);
            }
            return new("list", list.ToString());
        }
        var body = new StringBuilder();
        var loose = false;
        foreach (var child in children)
        {
            if (body.Length > 0)
            {
                if (name == "li" && child.Tag == "list") body.Append('\n');
                else
                {
                    loose = true;
                    body.Append("\n\n");
                }
            }
            body.Append(child.Text);
        }
        var text = body.ToString();
        if (name == "blockquote")
        {
            var kind = children.Count == 1 && children[0].Tag == "list" ? "list" : name;
            return new(kind, "> " + text.Replace("\n", "\n> ").Replace("\n> \n", "\n>\n"));
        }
        if (name.StartsWith('h')) text = new string('#', name[1] - '0') + " " + text;
        return new(name, text, loose);
    }
}
