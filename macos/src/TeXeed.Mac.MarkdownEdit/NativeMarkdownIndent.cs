using System.Runtime.InteropServices;

namespace TeXeed.Mac.MarkdownEdit;

internal static class NativeMarkdownIndent
{
    private enum IndentMode { Plain, Python, Braces, JavaScript, Rust, Css }

    // AppKit supplies the prefix of the current fence, excluding list and quotation markers.
    [UnmanagedCallersOnly(EntryPoint = "texeed_markdown_code_indent")]
    public static unsafe int Calculate(ushort* token, int tokenLength, ushort* source, int length, int current,
        int pair, ushort next, int local, int* outer)
    {
        if (tokenLength is <= 0 or > 64 || length is < 0 or > 32768) return -1;
        var mode = new string((char*)token, 0, tokenLength).ToLowerInvariant() switch
        {
            "py" or "python" or "python3" => IndentMode.Python,
            "rust" or "rs" => IndentMode.Rust,
            "css" or "scss" or "less" => IndentMode.Css,
            "javascript" or "js" or "jsx" or "typescript" or "ts" or "tsx" => IndentMode.JavaScript,
            "c" or "cpp" or "c++" or "cs" or "csharp" or "c#" or "java" or "go" or "swift" or
                "kotlin" or "kt" or "json" or "jsonc" => IndentMode.Braces,
            _ => IndentMode.Plain
        };
        if (mode == IndentMode.Plain) return -1;
        var result = Indentation(new ReadOnlySpan<char>(source, length), mode, current, pair != 0, (char)next, local != 0);
        *outer = result.Outer;
        return result.Inner;
    }

    private const int IndentSize = 4;

    private static int Columns(ReadOnlySpan<char> text)
    {
        var columns = 0;
        foreach (var c in text)
            columns += c == '\t' ? IndentSize - columns % IndentSize : 1;
        return columns;
    }

    private readonly record struct Scope(char Close, int Base, int Continuation);

    private static (int Inner, int Outer) Indentation(ReadOnlySpan<char> context, IndentMode mode,
        int current, bool pair, char next, bool local)
    {
        var python = mode == IndentMode.Python;
        Span<Scope> scopes = stackalloc Scope[96];
        var depth = 0;
        var suite = 0;
        var quote = '\0';
        var triple = false;
        var comment = false;
        var last = '\0';
        var unmatched = false;
        ReadOnlySpan<char> code = default;
        // Scan the prefix only. Delimiters inside comments, strings and
        // JavaScript regex literals do not open a continuation scope.
        foreach (var row in context.EnumerateLines())
        {
            var text = row.TrimStart(" \t");
            var indent = Columns(row[..(row.Length - text.Length)]);
            var initialDepth = depth;
            var colon = -1;
            last = '\0';
            code = text;
            for (var i = 0; i < text.Length; i++)
            {
                var c = text[i];
                var tail = text[(i + 1)..];
                if (comment)
                {
                    if (c == '*' && tail.StartsWith("/")) { i++; comment = false; }
                    continue;
                }
                if (quote != '\0')
                {
                    if (c == '\\') { i++; continue; }
                    if (c != quote) continue;
                    if (triple)
                    {
                        if (tail.Length < 2 || tail[0] != c || tail[1] != c) continue;
                        i += 2;
                    }
                    quote = '\0';
                    last = 's';
                    continue;
                }
                if (python ? c == '#' : c == '/' && tail.StartsWith("/"))
                {
                    code = text[..i];
                    break;
                }
                if (!python && c == '/' && tail.StartsWith("*")) { i++; comment = true; continue; }
                if (char.IsWhiteSpace(c)) continue;
                if (c == '/' && mode == IndentMode.JavaScript && last is '\0' or '=' or '(' or ',' or ':' or '[')
                {
                    var closeSlash = RegexEnd(tail);
                    if (closeSlash >= 0)
                    {
                        i += closeSlash + 1;
                        last = 's';
                        continue;
                    }
                }
                last = c;
                if (c == ':' && depth == 0) colon = i;
                if (c is '"' or '\'' || !python && c == '`')
                {
                    quote = c;
                    triple = python && tail.Length >= 2 && tail[0] == c && tail[1] == c;
                    if (triple) i += 2;
                    continue;
                }
                if (c is '(' or '[' or '{')
                {
                    if (depth == scopes.Length) return (current, current);
                    var close = c == '(' ? ')' : c == '[' ? ']' : '}';
                    var continuation = indent + IndentSize;
                    var arguments = tail.TrimStart(" \t");
                    if (!arguments.IsEmpty && (python || c != '{') &&
                        !(python ? arguments.StartsWith("#") : arguments.StartsWith("//")))
                        continuation = indent + Columns(text[..(text.Length - arguments.Length)]);
                    scopes[depth++] = new Scope(close, indent, continuation);
                }
                else if (c is ')' or ']' or '}')
                {
                    if (depth > 0 && scopes[depth - 1].Close == c) depth--;
                    else unmatched = true;
                }
            }
            if (quote != '`' && !triple) quote = '\0';
            if (python && initialDepth == 0 && !row.IsEmpty)
            {
                suite = indent < suite ? indent / IndentSize * IndentSize :
                    (indent + IndentSize - 1) / IndentSize * IndentSize;
                if (last == ':') suite += IndentSize;
                else if (ExitsSuite(code) || colon >= 0 && ExitsSuite(code[(colon + 1)..].TrimStart()))
                    suite = Math.Max(0, suite - IndentSize);
            }
        }
        if (comment || quote != '\0') return (current, current);
        if (depth > 0)
        {
            var top = scopes[depth - 1];
            if (!pair && top.Close == next) return (top.Base, top.Base);
            var outer = mode is IndentMode.Rust or IndentMode.Css
                ? depth > 1 ? scopes[depth - 2].Continuation : 0
                : top.Base;
            return (top.Continuation, outer);
        }
        if (unmatched || local) return (current, current);
        if (python) return (suite, current);
        if (mode == IndentMode.Braces && last is '"' or '\'' ||
            last == ')' && (StartsWord(code, "if") || StartsWord(code, "while") || StartsWord(code, "for")) ||
            last is '+' or '=' or '&' or '|')
            return (current + IndentSize, current);
        return (0, current);

        static bool ExitsSuite(ReadOnlySpan<char> text) => StartsWord(text, "return") || StartsWord(text, "pass");

        static bool StartsWord(ReadOnlySpan<char> text, string word) =>
            text.StartsWith(word) && (text.Length == word.Length ||
                !(char.IsLetterOrDigit(text[word.Length]) || text[word.Length] == '_'));
    }

    private static int RegexEnd(ReadOnlySpan<char> tail)
    {
        var inClass = false;
        for (var i = 0; i < tail.Length; i++)
        {
            if (tail[i] == '\\') i++;
            else if (tail[i] == '[') inClass = true;
            else if (tail[i] == ']') inClass = false;
            else if (tail[i] == '/' && !inClass) return i;
        }
        return -1;
    }
}
