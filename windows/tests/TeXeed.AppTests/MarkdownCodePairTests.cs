using System.IO;
using System.Windows.Input;
using ICSharpCode.AvalonEdit;
using ICSharpCode.AvalonEdit.Editing;
using ICSharpCode.AvalonEdit.Rendering;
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
            await SendMarkdownArrow(window, editor, Key.Enter);
            await SendMarkdownArrow(window, editor, Key.Back);
            Check(code, fence + "()" + end, fence.Length + 1);
        }
        finally { code.IsReadOnly = false; }
        code.CaretOffset = 5;
        Type('(');
        await SettleMarkdownAsync(window, editor);
        Check(code, "~~~js(\r\n()" + end, 6);
        Console.WriteLine("PASS: code pairs, skip, empty deletion, reverse multiline wrapping, undo/redo, read-only and fence editing");

        async Task CheckReturn(string language, string marked, string result, string eol = "\r\n")
        {
            var header = "~~~" + language + eol;
            var input = marked.ReplaceLineEndings(eol);
            var outputText = result.ReplaceLineEndings(eol);
            var start = header.Length + input.IndexOf('|');
            var selection = Math.Max(0, input.LastIndexOf('|') - input.IndexOf('|') - 1);
            var original = header + input.Replace("|", "") + eol + "~~~";
            var changed = header + outputText.Replace("|", "") + eol + "~~~";
            var caret = header.Length + outputText.IndexOf('|');
            var body = await Open(original, start, selection, reverse: selection > 0);
            await SendMarkdownArrow(window, editor, Key.Enter);
            Check(body, changed, caret);
            if (language == "js" && marked == "function f() {|}")
                Capture(window, Path.Combine(output, "code-return.png"));
            Type('Z');
            await SettleMarkdownAsync(window, editor);
            Check(body, changed.Insert(caret, "Z"), caret + 1);
            foreach (var expected in new[] { changed, original })
            {
                RevisionShortcut(window, body.TextArea, Key.Z);
                await SettleMarkdownAsync(window, editor);
                if (editor.Text != head + expected + tail) throw new Exception($"Code Enter undo failed: {marked}");
            }
            RevisionShortcut(window, body.TextArea, Key.Y);
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != head + changed + tail) throw new Exception($"Code Enter redo failed: {marked}");
        }

        await CheckReturn("js", "function f() {|}", "function f() {\n    |\n}");
        await CheckReturn("json", "    \"items\": [|]", "    \"items\": [\n        |\n    ]", "\n");
        await CheckReturn("py", "if ok: # note|", "if ok: # note\n    |");
        await CheckReturn("python", "if ok:\n\tif x:|", "if ok:\n\tif x:\n        |");
        await CheckReturn("python", "def f():\n    return x|", "def f():\n    return x\n|");
        await CheckReturn("python", "out = f(a,|", "out = f(a,\n        |");
        await CheckReturn("python", "if ok:|  run()", "if ok:\n    |run()");
        await CheckReturn("python", "    # if x:|", "    # if x:\n    |");
        await CheckReturn("cpp", "void f() {\n    if (ok) { // yes|", "void f() {\n    if (ok) { // yes\n        |");
        await CheckReturn("c", "f(|)", "f(\n|)");
        await CheckReturn("js", "const r = /{/;|", "const r = /{/;\n|");
        await CheckReturn("js", "/* multi\n  if(x) {|", "/* multi\n  if(x) {\n  |");
        await CheckReturn("js", "if (x) {|old|", "if (x) {\n    |");
        await CheckReturn("", "\titems = [|]", "\titems = [\n\t|\n\t]", "\n");
        await CheckReturn("text", "  alpha|", "  alpha\n  |");
        Console.WriteLine("PASS: code Enter with bracket expansion, indentation, comments, strings, selection, typing, undo and redo.");

        var wide = await Open(fence + new string('k', 350) + end, fence.Length);
        await SendMarkdownArrow(window, editor, Key.End);
        if (wide.HorizontalOffset <= 0) throw new Exception("Missing horizontal overflow");
        Type('{');
        await SettleMarkdownAsync(window, editor);
        var inner = wide.TextArea.TextView;
        var x = inner.GetVisualPosition(wide.TextArea.Caret.Position, VisualYPosition.LineMiddle).X - wide.HorizontalOffset;
        if (x < 0 || x >= inner.ActualWidth) throw new Exception($"Offscreen code pair at {x}");
        await SendMarkdownArrow(window, editor, Key.Enter);
        if (wide.HorizontalOffset != 0 || wide.TextArea.Caret.Column != 5)
            throw new Exception("New code row started beyond the horizontal viewport");

        var lines120 = string.Join("\r\n", Enumerable.Range(1, 120).Select(i => $"execute({i});"));
        var tall = await Open(fence + lines120 + end, fence.Length);
        var viewport = editor.TextArea.TextView;
        var view = tall.TextArea.TextView;
        double Middle(int line) => view.TranslatePoint(view.GetVisualPosition(new(line, 1),
            VisualYPosition.LineMiddle) - view.ScrollOffset, viewport).Y;
        var target = Enumerable.Range(2, 118).Last(i => Middle(i) + view.DefaultLineHeight / 2 < viewport.ActualHeight);
        tall.Select(tall.Document.GetLineByNumber(target).EndOffset, 0);
        await SettleMarkdownAsync(window, editor);
        Type('{');
        for (var i = 0; i < 6; i++)
        {
            await SendMarkdownArrow(window, editor, Key.Enter);
            if (tall.TextArea.Caret.Line != target + i + 1 || tall.TextArea.Caret.Column != 5 ||
                Middle(tall.TextArea.Caret.Line) + view.DefaultLineHeight / 2 > viewport.ActualHeight + 0.5 ||
                tall.VerticalOffset != 0 || !tall.TextArea.IsKeyboardFocused)
                throw new Exception($"Code caret outside viewport after Enter {i}");
            if (i < 5)
                foreach (var key in "call(2);") Type(key);
        }
        if (editor.VerticalOffset <= 0) throw new Exception("Outer document did not follow code input");
        Capture(window, Path.Combine(output, "code-return-bottom.png"));
        var beforeWheel = editor.VerticalOffset;
        view.RaiseEvent(new MouseWheelEventArgs(Mouse.PrimaryDevice, Environment.TickCount, 120)
            { RoutedEvent = Mouse.PreviewMouseWheelEvent });
        await SettleMarkdownAsync(window, editor);
        var afterWheel = editor.VerticalOffset;
        await Task.Delay(120);
        await SettleMarkdownAsync(window, editor);
        if (afterWheel >= beforeWheel || Math.Abs(editor.VerticalOffset - afterWheel) > .5)
            throw new Exception("Code caret reveal overrode manual scroll");
        await SendMarkdownArrow(window, editor, Key.Home, control: true);
        if (tall.TextArea.Caret.Line != 1 || Middle(1) < view.DefaultLineHeight / 2 - .5)
            throw new Exception("Opening fence not revealed");
        await SendMarkdownArrow(window, editor, Key.End, control: true);
        if (tall.TextArea.Caret.Line != tall.Document.LineCount ||
            Middle(tall.Document.LineCount) + view.DefaultLineHeight / 2 > viewport.ActualHeight + .5)
            throw new Exception("Closing fence not revealed");
        Console.WriteLine("PASS: code input follows a tall block, respects wheel and reveals new lines from horizontal overflow.");
    }
}
