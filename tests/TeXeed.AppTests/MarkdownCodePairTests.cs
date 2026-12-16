using System.IO;
using System.Windows.Input;
using ICSharpCode.AvalonEdit;
using ICSharpCode.AvalonEdit.Editing;
using TeXeed.App;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static async Task CheckCodePairsAsync(MainWindow window, LatexEditor editor, string output)
    {
        const string head = "Intro\r\n\r\n";
        const string tail = "\r\n\r\nEnd";
        async Task<TextEditor> Open(string block, int start, int length = 0, bool reverse = false)
        {
            Keyboard.Focus(editor.TextArea);
            editor.Text = head + block + tail;
            editor.Select(1, 0);
            editor.ScrollToHome();
            await SettleMarkdownAsync(window, editor);
            var body = Descendants<MarkdownCodeEditor>(editor).Single().Body;
            var area = body.TextArea;
            Keyboard.Focus(area);
            body.CaretOffset = reverse ? start : start + length;
            area.Selection = Selection.Create(area, reverse ? start + length : start, body.CaretOffset);
            await SettleMarkdownAsync(window, editor);
            if (!area.IsKeyboardFocused || body.SelectionLength != length) throw new Exception("Code input lost focus");
            return body;
        }
        void Check(TextEditor body, string block, int caret, string selected = "")
        {
            if (body.Text != block || editor.Text != head + block + tail || body.CaretOffset != caret ||
                body.SelectedText != selected || !body.TextArea.IsKeyboardFocused)
                throw new Exception($"Code pair expected {block} at {caret} [{selected}], got {editor.Text} at {body.CaretOffset} [{body.SelectedText}]");
        }
        void Type(char key) => SendUnicodeInput(GetFocus(), 0x0102, key, 1);
        const string fence = "~~~js\r\n";
        const string end = "\r\n~~~";
        var code = await Open(fence + "call" + end, fence.Length + 4);
        Type('(');
        Type('[');
        Type('字');
        Type(']');
        Type(')');
        await SettleMarkdownAsync(window, editor);
        Check(code, fence + "call([字])" + end, fence.Length + 9);
        RevisionShortcut(window, code.TextArea, Key.Z);
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != head + fence + "call([])" + end + tail)
            throw new Exception("Skipping closers added undo entries");
        RevisionShortcut(window, code.TextArea, Key.Y);
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != head + fence + "call([字])" + end + tail) throw new Exception("Code pair redo failed");

        foreach (var (lang, before, after, key, expected) in new[]
        {
            ("js", "f", ";", '(', "f(Z);"), ("js", "f", ",", '(', "f(Z,"),
            ("js", "f", "abc", '(', "f(Zabc"), ("", "f", ")", '[', "f[Z])"),
            ("js", "a = ", "", '`', "a = `Z`"), ("", "a = ", "", '`', "a = `Z"),
            ("python", "s = ", "", '"', "s = \"Z\""), ("js", "x", "", '\'', "x'Z"),
            ("python", "s = \"abc", "\"", '"', "s = \"abc\"Z"), ("js", "x = ", "\"s\"", '"', "x = \"Z\"\"s\"")
        })
        {
            var header = "~~~" + lang + "\n";
            code = await Open(header + before + after + "\n~~~", header.Length + before.Length);
            Type(key);
            Type('Z');
            await SettleMarkdownAsync(window, editor);
            Check(code, header + expected + "\n~~~", header.Length + expected.IndexOf('Z') + 1);
        }
        foreach (var pair in new[] { "{}", "()", "[]", "''", "\"\"", "``" })
        {
            code = await Open(fence + pair + end, fence.Length + 1);
            await SendMarkdownArrow(window, editor, Key.Back);
            Check(code, fence + end, fence.Length);
            RevisionShortcut(window, code.TextArea, Key.Z);
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != head + fence + pair + end + tail) throw new Exception("Empty pair undo failed");
        }

        const string lines = "alpha\r\nbeta";
        foreach (var reverse in new[] { true, false })
        {
            code = await Open(fence + lines + end, fence.Length, lines.Length, reverse);
            Type('{');
            await SettleMarkdownAsync(window, editor);
            Check(code, fence + "{" + lines + "}" + end, fence.Length + 1 + (reverse ? 0 : lines.Length), lines);
            if (reverse) Capture(window, Path.Combine(output, "code-pair-selection.png"));
            Type('Z');
            await SettleMarkdownAsync(window, editor);
            Check(code, fence + "{Z}" + end, fence.Length + 2);
            RevisionShortcut(window, code.TextArea, Key.Z);
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != head + fence + "{" + lines + "}" + end + tail) throw new Exception("Lost wrapped lines");
            RevisionShortcut(window, code.TextArea, Key.Z);
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != head + fence + lines + end + tail) throw new Exception("Wrapping took multiple edits");
        }
        code = await Open(fence + "()" + end, fence.Length + 1);
        code.IsReadOnly = true;
        try
        {
            Type('[');
            await SendMarkdownArrow(window, editor, Key.Back);
            Check(code, fence + "()" + end, fence.Length + 1);
        }
        finally { code.IsReadOnly = false; }
        code.CaretOffset = 5;
        Type('(');
        await SettleMarkdownAsync(window, editor);
        Check(code, "~~~js(\r\n()" + end, 6);
        Console.WriteLine("PASS: code pairs, skip, empty deletion, reverse multiline wrapping, undo/redo, read-only and fence editing");
    }
}
