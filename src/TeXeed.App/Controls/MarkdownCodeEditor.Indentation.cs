namespace TeXeed.App.Controls;

internal sealed partial class MarkdownCodeEditor
{
    private enum IndentMode { Plain, Python, Braces, JavaScript, Rust, Css }

    private bool InsertCodeLine()
    {
        if (Body.IsReadOnly) return false;
        var caret = Body.SelectionStart;
        var end = caret + Body.SelectionLength;
        if (!InCode(caret, end - caret)) return false;

        var mode = _token?.ToLowerInvariant() switch
        {
            "py" or "python" or "python3" => IndentMode.Python,
            "rust" or "rs" => IndentMode.Rust,
            "css" or "scss" or "less" => IndentMode.Css,
            "javascript" or "js" or "jsx" or "typescript" or "ts" or "tsx" => IndentMode.JavaScript,
            "c" or "cpp" or "c++" or "cs" or "csharp" or "c#" or "java" or "go" or "swift" or
                "kotlin" or "kt" or "json" or "jsonc" => IndentMode.Braces,
            _ => IndentMode.Plain
        };
        var pair = caret == end && (_source[caret - 1], _source[caret]) is ('{', '}') or ('[', ']');

        var line = Body.Document.GetLineByOffset(caret);
        var before = _source.AsSpan(line.Offset, caret - line.Offset);
        var last = end <= line.EndOffset ? line : Body.Document.GetLineByOffset(end);
        var after = _source.AsSpan(end, last.EndOffset - end);
        var rest = after.TrimStart(" \t");
        var prefix = before[..(before.Length - before.TrimStart(" \t").Length)];
        var outer = Columns(prefix);
        var inner = outer;
        if (mode != IndentMode.Plain)
        {
            var first = Body.Document.GetLineByNumber(2).Offset;
            // Never walk a very long fence on the input thread. If context is
            // missing, only infer indentation from the current line.
            var local = caret - first > 32768;
            if (!local || before.Length <= 32768)
            {
                var context = local ? before : _source.AsSpan(first, caret - first);
                var next = rest.IsEmpty ? '\0' : rest[0];
                (inner, outer) = Indentation(context, mode, outer, pair, next, local);
            }
        }

        // A single document change also gives the containing Markdown editor
        // one undo step, even with quote/list prefixes on both new lines.
        var newline = _source.Substring(line.EndOffset, line.DelimiterLength);
        var indent = mode == IndentMode.Plain ? prefix.ToString() : new string(' ', inner);
        var insert = newline + indent;
        var nextCaret = caret + insert.Length;
        if (pair) insert += newline + (mode == IndentMode.Plain ? indent : new string(' ', outer));
        Body.Document.Replace(caret, end - caret + after.Length - rest.Length, insert);
        Body.Select(nextCaret, 0);
        return true;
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
