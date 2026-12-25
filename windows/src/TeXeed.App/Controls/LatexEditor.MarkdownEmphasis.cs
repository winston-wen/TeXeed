using System.Text.RegularExpressions;
using System.Windows.Input;
using ICSharpCode.AvalonEdit.Editing;

namespace TeXeed.App.Controls;

public sealed partial class LatexEditor
{
    internal bool MarkdownTextFocused => IsLiveMarkdown && TextArea.IsKeyboardFocused;

    private sealed partial class MarkdownPresentation
    {
        // Leave block prefixes outside emphasis, including nested task lists.
        [GeneratedRegex(@"^[ \t]*(?:>[ \t]*)*(?:(?:[-+*]|\d{1,9}[.)])[ \t]+(?:\[[ xX]\][ \t]+)?)?(?:#{1,6}[ \t]+)?")]
        private static partial Regex EmphasisPrefix();

        internal void ToggleEmphasis(Key key)
        {
            if (_editor.IsReadOnly || _editor.HasMultipleCarets || _editor.TextArea.Selection is RectangleSelection) return;
            var start = _editor.SelectionStart;
            var end = start + _editor.SelectionLength;
            var first = _document.GetLineByOffset(start);
            var last = _document.GetLineByOffset(end);
            var edits = new List<(int Offset, int Length, string Text)>();
            int from = start, to = end, delta = 0;
            for (var line = first; line != null && line.LineNumber <= last.LineNumber; line = line.NextLine)
            {
                if (line == last) to = end + delta;
                if (line.Length == 0 && first != last) continue;
                var text = _document.GetText(line);
                var block = _lines.GetValueOrDefault(line);
                // An empty bold pair can temporarily parse as a thematic break.
                if (block is { Code: true } or { Rich: not null } &&
                    !(text == "****" && start == end && start == line.Offset + 2)) continue;
                var prefix = EmphasisPrefix().Match(text).Length;
                var offset = line.Offset + prefix;
                if (end < offset) continue;
                var body = text[prefix..];
                var a = Math.Max(0, start - offset);
                var b = Math.Min(body.Length, end - offset);
                var edit = MarkdownEmphasis.Toggle(body, a, b, key, first != last);
                if (body == edit.Text) continue;
                if (line == first) from = offset + edit.Start;
                if (line == last) to = offset + delta + edit.End;
                delta += edit.Text.Length - body.Length;
                // Only touch the changed span. Keep line anchors, untouched
                // blocks and the document's original line endings intact.
                int left = 0, right = 0;
                int limit = Math.Min(body.Length, edit.Text.Length);
                while (left < limit && body[left] == edit.Text[left]) left++;
                while (right < limit - left && body[^(right + 1)] == edit.Text[^(right + 1)]) right++;
                edits.Add((offset + left, body.Length - left - right, edit.Text[left..^right]));
            }
            if (edits.Count == 0) return;
            using (_document.RunUpdate())
            {
                for (int i = edits.Count - 1; i >= 0; i--)
                {
                    var edit = edits[i];
                    _document.Replace(edit.Offset, edit.Length, edit.Text);
                }
            }
            _editor.Select(from, to - from);
            _editor.TextArea.Caret.BringCaretToView();
        }
    }
}
