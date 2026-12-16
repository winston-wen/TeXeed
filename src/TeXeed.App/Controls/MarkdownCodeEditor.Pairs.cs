using System.Windows.Input;
using ICSharpCode.AvalonEdit.Editing;

namespace TeXeed.App.Controls;

internal sealed partial class MarkdownCodeEditor
{
    // Pair typed characters only in the code. Fence markers and language names
    // remain ordinary editable text, including selections crossing either edge.
    protected override void OnPreviewTextInput(TextCompositionEventArgs e)
    {
        base.OnPreviewTextInput(e);
        if (e.Handled || e.Text.Length == 0 || !Body.TextArea.IsKeyboardFocused || Body.IsReadOnly) return;
        RevealAfterInput();
        if (e.Text.Length != 1) return;
        var key = e.Text[0];
        if (key is not ('(' or '[' or '{' or ')' or ']' or '}' or '"' or '\'' or '`')) return;
        if (TryTypePair(key)) e.Handled = true;
    }

    private bool InCode(int start, int length)
    {
        if (Body.Document.LineCount < 3 || Body.TextArea.Selection is RectangleSelection) return false;
        var range = ContentRange();
        return start >= range.Start && start + length <= range.Start + range.Length;
    }

    private char ClosingCharacter(char key) => key switch
    {
        '(' => ')', '[' => ']', '{' => '}',
        '"' or '\'' => key,
        '`' when _token?.ToLowerInvariant() is "js" or "javascript" or "jsx" or "ts" or "typescript" or
            "tsx" or "json" or "go" or "sh" or "bash" or "shell" or "sql" => key,
        _ => '\0'
    };

    private bool TryTypePair(char key)
    {
        var start = Body.SelectionStart;
        var length = Body.SelectionLength;
        if (!InCode(start, length)) return false;
        var close = ClosingCharacter(key);
        var area = Body.TextArea;
        if (length > 0)
        {
            if (close == '\0') return false;
            var reverse = Body.CaretOffset == start;
            Body.Document.Replace(start, length, $"{key}{Body.SelectedText}{close}");
            var end = start + 1 + length;
            Body.CaretOffset = reverse ? start + 1 : end;
            area.Selection = Selection.Create(area, reverse ? end : start + 1, Body.CaretOffset);
            return true;
        }

        var next = _source[start];
        var previous = _source[start - 1];
        var quote = close == key;
        if (next == key && (key is ')' or ']' or '}' ||
            quote && (string.IsNullOrEmpty(_token) || InQuotedText(start, key))))
        {
            Body.CaretOffset = start + 1;
            return true;
        }
        if (close == '\0') return false;
        if (quote)
        {
            if (previous == key || Word(previous) || Word(next)) return false;
        }
        else if (!char.IsWhiteSpace(next) && next is not (')' or ']' or '}' or '>' or ':' or ';' or '"' or '\''))
            return false;

        Body.Document.Insert(start, new string([key, close]));
        Body.CaretOffset = start + 1;
        return true;

        static bool Word(char c) => c == '_' || char.IsLetterOrDigit(c);
    }

    private bool InQuotedText(int start, char key)
    {
        // Only inspect the current line when the next character is the same
        // quote. An opening string ahead of the cursor must not be consumed.
        var quoted = false;
        var line = Body.Document.GetLineByOffset(start);
        for (var i = line.Offset; i < start; i++)
        {
            if (_source[i] == '\\') i++;
            else if (_source[i] == key) quoted = !quoted;
        }
        return quoted;
    }

    private bool RemoveEmptyPair()
    {
        var start = Body.CaretOffset - 1;
        if (Body.IsReadOnly || Body.SelectionLength != 0 || !InCode(start, 2)) return false;
        var close = ClosingCharacter(_source[start]);
        if (close == '\0' || close != _source[start + 1]) return false;
        Body.Document.Remove(start, 2);
        Body.CaretOffset = start;
        return true;
    }
}
