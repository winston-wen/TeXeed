using System.Text;
using ICSharpCode.AvalonEdit.Document;

namespace TeXeed.App.Controls;

public sealed partial class LatexEditor
{
    private readonly record struct WebPart(string Tag, string Text, bool Loose = false);
    private sealed record WebEdges(string First, string Last, int CodeLength, int CodeBreaks);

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

    private sealed partial class MarkdownPresentation
    {
        private sealed class WebPasteCaret(MarkdownPresentation owner, int offset, bool code) : IUndoableOperation
        {
            private readonly WeakReference<MarkdownPresentation> _owner = new(owner);

            public void Undo() { } // AvalonEdit restores the original selection.

            public void Redo()
            {
                if (!_owner.TryGetTarget(out var target) || !target._attached) return;
                target._editor.Select(offset, 0);
                if (code) target.FocusPastedCode(offset);
            }
        }

        private bool PasteWebBlocks(int start, int length, string value, PastedBlocks blocks, WebEdges edges)
        {
            var line = _document.GetLineByOffset(start);
            var last = _document.GetLineByOffset(start + length);
            if (_lines.GetValueOrDefault(line) is { ListDepth: > 0 } or { QuoteDepth: > 0 } or { Heading: > 0 } ||
                _lines.GetValueOrDefault(last) is { ListDepth: > 0 } or { QuoteDepth: > 0 } or { Heading: > 0 })
                return false;
            var nl = TextUtilities.GetNewLineFromDocument(_document, line.LineNumber);
            var gap = nl + nl;
            var left = start > line.Offset;
            var right = start + length < last.EndOffset;
            var inline = value;
            string? detached = null;
            if (left)
            {
                // A heading or the first paragraph of a quote can continue a
                // sentence. A list must start on a fresh line.
                if (edges.First.StartsWith('h')) inline = value[(edges.First[1] - '0' + 1)..];
                else if (edges.First == "blockquote")
                {
                    var end = value.IndexOf(gap, StringComparison.Ordinal);
                    var blank = nl + ">" + nl;
                    var next = value.IndexOf(blank, StringComparison.Ordinal);
                    if (next >= 0 && (end < 0 || next < end))
                    {
                        if (blocks.Only) detached = value[(next + blank.Length)..];
                        end = next;
                    }
                    var head = value[2..(end < 0 ? value.Length : end)].Replace(nl + "> ", nl);
                    inline = end < 0 || detached != null ? head :
                        head + gap + value[(end + (end == next ? blank.Length : gap.Length))..];
                }
                else if (blocks.First)
                {
                    if (blocks.Only)
                    {
                        inline = "";
                        detached = value;
                    }
                    else inline = gap + value;
                }
            }

            // Insert after the untouched suffix without replacing it. Both
            // edits belong to one undo group, even for a backwards selection.
            if (detached != null && !_editor.CanReplaceRange(last.EndOffset, 0, true)) return false;
            var caret = start + inline.Length;
            using (_document.RunUpdate())
            {
                if (detached != null)
                {
                    _document.Insert(last.EndOffset, gap + detached);
                    if (length != 0 || inline.Length != 0) _document.Replace(start, length, inline);
                }
                else
                {
                    if (right && blocks.Last) inline += gap;
                    _document.Replace(start, length, inline);
                }
                var code = edges.Last == "pre";
                if (code) caret += right ? gap.Length : -edges.CodeLength - (nl.Length - 1) * edges.CodeBreaks;
                var history = new WebPasteCaret(this, caret, code && !right);
                _document.UndoStack.PushOptional(history);
                history.Redo();
            }
            _editor.TextArea.Caret.BringCaretToView();
            return true;
        }
    }
}
