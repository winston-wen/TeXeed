using System.IO;
using System.Windows.Input;
using ICSharpCode.AvalonEdit.Rendering;
using TeXeed.App;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static async Task CheckSoftBreaksAsync(MainWindow window, LatexEditor editor, string output)
    {
        var view = editor.TextArea.TextView;
        async Task Expect(string text, int caret)
        {
            await SettleMarkdownAsync(window, editor);
            await WaitForMarkdownAssetsAsync(window, editor);
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != text || editor.CaretOffset != caret || editor.SelectionLength != 0)
                throw new Exception($"Soft break: got [{editor.Text}] at {editor.CaretOffset}, expected [{text}] at {caret}");
        }
        double X(int offset) => view.GetVisualPosition(new ICSharpCode.AvalonEdit.TextViewPosition(
            editor.Document.GetLocation(offset)), VisualYPosition.LineMiddle).X;

        foreach (var (head, prefix) in new (string, string)[]
        {
            ("", ""), ("> ", "> "), ("> > ", "> > "), ("- ", "  "), ("- [x] ", "  "),
            ("10. ", "    "), ("> - ", ">   "), ("- 父\n  1. ", "     "),
            ("- 父\n  - 子\n    1. 第三层\n       - ", "         "), ("- 现有\n  ", "  ")
        })
        {
            var nl = head.Contains('\n') ? "\n" : "\r\n";
            var left = head + "正文";
            var tail = nl + nl + "下一段";
            var source = left + tail;
            var split = left + nl + prefix;
            editor.Text = source;
            Keyboard.Focus(editor.TextArea);
            editor.Select(left.Length, 0);
            await Expect(source, left.Length);
            var column = X(left.Length - 2);
            await SendMarkdownArrow(window, editor, Key.Enter, shift: true);
            await Expect(split + tail, split.Length);
            if (Math.Abs(X(split.Length) - column) > .5)
                throw new Exception($"Empty soft line in {head} moved from {column} to {X(split.Length)}");
            SendUnicodeInput(GetFocus(), 0x0102, 'Z', 1);
            await Expect(split + "Z" + tail, split.Length + 1);
            if (Math.Abs(X(split.Length) - column) > .5)
                throw new Exception($"Typed soft line in {head} moved from {column} to {X(split.Length)}");
            if (head.Contains("第三层")) Capture(window, Path.Combine(output, "soft-nested.png"));
            if (!editor.Undo()) throw new Exception("Cannot undo typing on soft line");
            await Expect(split + tail, split.Length);
            if (!editor.Undo()) throw new Exception("Cannot undo soft break");
            await Expect(source, left.Length);
            if (!editor.Redo()) throw new Exception("Cannot redo soft break");
            await Expect(split + tail, split.Length);
            await SendMarkdownArrow(window, editor, Key.Back);
            await Expect(source, left.Length);
        }

        foreach (var (item, spaces) in new[]
        {
            ("- ", "  "), ("1. ", "   "), ("> - ", ">   "), ("- 父\r\n  - ", "    "),
            ("- 父\r\n  1. ", "     "), ("- 父\r\n  - 子\r\n    1. 第三层\r\n       - ", "         ")
        })
        {
            var text = "前文\r\n\r\n" + item;
            editor.Text = text + "正文\r\n\r\n下段";
            editor.Select(text.Length, 0);
            await SettleMarkdownAsync(window, editor);
            var column = X(text.Length);
            await SendMarkdownArrow(window, editor, Key.End);
            await SendMarkdownArrow(window, editor, Key.Home);
            await Expect(text + "正文\r\n\r\n下段", text.Length);
            await SendMarkdownArrow(window, editor, Key.Enter, shift: true);
            var start = text + "\r\n" + spaces;
            await Expect(start + "正文\r\n\r\n下段", start.Length);
            if (Math.Abs(X(start.Length) - column) > .5 || Math.Abs(X(text.Length) - column) > .5)
                throw new Exception($"Shift+Enter before the first character changed the list columns in {item}");
        }

        const string original = "- [x] 甲乙\n\n尾段";
        editor.Text = original;
        editor.Select(7, 0);
        await SendMarkdownArrow(window, editor, Key.Enter, shift: true);
        SendUnicodeInput(GetFocus(), 0x0102, 'Z', 1);
        await Expect("- [x] 甲\n  Z乙\n\n尾段", 11);
        await SendMarkdownArrow(window, editor, Key.Enter, shift: true);
        SendUnicodeInput(GetFocus(), 0x0102, 'Q', 1);
        await Expect("- [x] 甲\n  Z\n  Q乙\n\n尾段", 15);
        await SendMarkdownArrow(window, editor, Key.Enter);
        await Expect("- [x] 甲\n  Z\n  Q\n- [ ] 乙\n\n尾段", 22);
        editor.Text = "甲\n\n乙";
        editor.Select(1, 0);
        await SendMarkdownArrow(window, editor, Key.Enter, shift: true);
        await Expect("甲\n\n\n乙", 2);
        await SendMarkdownArrow(window, editor, Key.Up);
        await Expect("甲\n\n\n乙", 0);
        await SendMarkdownArrow(window, editor, Key.Right);
        await Expect("甲\n\n\n乙", 1);
        await SendMarkdownArrow(window, editor, Key.Right);
        await Expect("甲\n\n\n乙", 4);

        foreach (var tail in new[] { "", "\r\n\r\n" + new string('春', 16300) })
        {
            editor.Text = "开头\r\n\r\n- 甲" + tail;
            editor.Select(9, 0);
            await SettleMarkdownAsync(window, editor);
            SendUnicodeInput(GetFocus(), 0x0102, 'a', 1);
            await SendMarkdownArrow(window, editor, Key.Enter, shift: true);
            await Expect("开头\r\n\r\n- 甲a\r\n  " + tail, 14);
            SendUnicodeInput(GetFocus(), 0x0102, 'b', 1);
            await Expect("开头\r\n\r\n- 甲a\r\n  b" + tail, 15);
        }
        editor.Text = "甲\n乙";
        editor.Select(1, 0);
        await Expect("甲\n乙", 1);
        Console.WriteLine("PASS: Shift+Enter caret, continuation columns, re-entry, list Enter, undo/redo and Backspace.");
    }
}
