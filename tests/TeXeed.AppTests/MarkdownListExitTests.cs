using System.IO;
using System.Windows;
using System.Windows.Input;
using ICSharpCode.AvalonEdit.Rendering;
using TeXeed.App;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static async Task CheckListExitAsync(MainWindow window, string output)
    {
        var path = Path.Combine(output, "exit-list.md");
        const string original = "前文\r\n\r\n- 事项\r\n\r\n后文";
        File.WriteAllText(path, original);
        var editor = await OpenMarkdownFixtureAsync(window, path, original);
        var area = editor.TextArea;
        var view = area.TextView;
        window.Activate();
        Keyboard.Focus(area);
        async Task Ready()
        {
            await SettleMarkdownAsync(window, editor);
            await WaitForMarkdownAssetsAsync(window, editor);
            await SettleMarkdownAsync(window, editor);
        }
        int index = 0;
        async Task Exit(string item, string tail, string expected, bool paste = false)
        {
            var nl = index % 2 == 0 ? "\r\n" : "\n";
            var start = ("前文\n\n" + item).ReplaceLineEndings(nl);
            var source = start + tail.ReplaceLineEndings(nl);
            var result = start + expected.ReplaceLineEndings(nl);
            editor.Text = source;
            editor.Select(start.Length, 0);
            editor.ScrollToHome();
            await Ready();
            await SendMarkdownArrow(window, editor, Key.Enter);
            await Ready();
            var continued = editor.Text;
            await SendMarkdownArrow(window, editor, Key.Enter);
            await Ready();
            var blank = editor.Text;
            var caret = editor.CaretOffset;
            if (caret <= start.Length || !area.IsKeyboardFocused)
                throw new Exception($"List exit {index} moved to {caret} after {start.Length}: {blank}");
            var insertion = area.Caret.CalculateCaretRectangle();
            if (index == 0) Capture(window, Path.Combine(output, "list-exit-blank.png"));
            if (paste)
            {
                var data = new DataObject(DataFormats.UnicodeText, "甲\r\n乙");
                var e = new DataObjectPastingEventArgs(data, false, DataFormats.UnicodeText);
                area.RaiseEvent(e);
                if (!e.CommandCancelled) area.Selection.ReplaceSelectionWithText("甲" + nl + "乙");
            }
            else SendUnicodeInput(GetFocus(), 0x0102, 'Z', 1);
            await Ready();
            int end = result.IndexOf(paste ? '乙' : 'Z', start.Length) + 1;
            if (editor.Text != result || editor.CaretOffset != end)
                throw new Exception($"List exit {index} at {editor.CaretOffset}, expected {end}: {editor.Text}");
            if (index == 0)
            {
                var position = editor.Document.GetLocation(end - 1);
                Point At(int row) => view.GetVisualPosition(new(row, 1), VisualYPosition.LineMiddle);
                var p = At(position.Line);
                if (Math.Abs(insertion.Top - area.Caret.CalculateCaretRectangle().Top) > 1)
                    throw new Exception("Typing after exiting a list moved the paragraph");
                if (Math.Abs(p.X) > 1 || Math.Abs(p.Y - At(3).Y - 51) > 1 || Math.Abs(At(7).Y - p.Y - 51) > 1)
                    throw new Exception($"List exit paragraph position {p}, neighbors {At(3)} and {At(7)}");
                Capture(window, Path.Combine(output, "list-exit-prose.png"));
            }
            if (!editor.Undo()) throw new Exception("Cannot undo input after list");
            await Ready();
            if (editor.Text != blank || editor.CaretOffset != caret)
                throw new Exception($"Undo list input {index} at {editor.CaretOffset}, expected {caret}: {editor.Text}");
            if (!editor.Undo() || editor.Text != continued || !editor.Undo() || editor.Text != source)
                throw new Exception($"Cannot undo both list actions at {index}: {editor.Text}");
            await Ready();
            if (!editor.Redo() || !editor.Redo()) throw new Exception("Cannot redo list exit");
            await Ready();
            if (editor.Text != blank || editor.CaretOffset != caret || !editor.Redo() || editor.Text != result)
                throw new Exception($"List exit redo {index} at {editor.CaretOffset}, expected {caret}: {editor.Text}");
            index++;
        }
        foreach (var marker in new[] { "- ", "10. ", "- [x] ", "- [ ] " })
        {
            await Exit(marker + "事项", "\n\n后文", "\n\nZ\n\n后文");
            await Exit(marker + "事项", "\n- 后项", "\n\nZ\n\n- 后项");
            await Exit(marker + "事项", "", "\n\nZ");
            await Exit(marker + "事项", "", "\n\n甲\n乙", paste: true);
        }
        await Exit("- 事项", "\n", "\n\nZ\n");
        await Exit("- 事项", "\n\n\n\n后文", "\n\nZ\n\n\n\n后文");
        await Exit("- 事项", "\n\n后文", "\n\n甲\n乙\n\n后文", paste: true);
        await Exit("- 父项\n  - 子项", "\n\n后文", "\n  \n  Z\n\n后文");
        await Exit("1. 父项\n   - [x] 子项", "", "\n   \n   甲\n   乙", paste: true);
        await Exit("- 父项\n  - 子项\n    - 孙项", "\n\n后文", "\n    \n    甲\n    乙\n\n后文", paste: true);
        await Exit("> - 引用", "\n\n后文", "\n>\n> Z\n\n后文");
        await Exit("> - 引用", "\n\n后文", "\n>\n> 甲\n> 乙\n\n后文", paste: true);
        // Deliver both key events and the first character before the long
        // document's next parse. The bottom line must remain fully readable.
        var longText = string.Concat(Enumerable.Repeat("这是一个很长的段落。\r\n\r\n", 1500));
        foreach (var (item, expected) in new[]
        {
            ("- 末项", "\r\n\r\nZ"), ("> - 引用", "\r\n>\r\n> Z"),
            ("- 父项\r\n  - 子项", "\r\n  \r\n  Z")
        })
        {
            var source = longText + item;
            editor.Text = source;
            editor.Select(source.Length, 0);
            area.Caret.BringCaretToView();
            await Ready();
            for (var i = 0; i < 2; i++)
            {
                var key = CreateKey(window, Key.Enter, Keyboard.PreviewKeyDownEvent);
                area.RaiseEvent(key);
                if (!key.Handled) throw new Exception("Missed consecutive Enter");
            }
            area.PerformTextInput("Z");
            await Ready();
            var rect = area.Caret.CalculateCaretRectangle();
            if (editor.Text != source + expected || editor.CaretOffset != editor.Text.Length ||
                rect.Top < view.VerticalOffset - 1 || rect.Bottom > view.VerticalOffset + view.ActualHeight + 1)
                throw new Exception($"List input clipped or misplaced: {item}, {rect}, {view.VerticalOffset}");
            if (!editor.Undo()) throw new Exception("Cannot undo first character");
            await Ready();
            area.PerformTextInput("K");
            await Ready();
            if (editor.Text != source + expected.Replace('Z', 'K'))
                throw new Exception("Retyping lost the paragraph after an empty list item");
        }
        editor.Text = original;
        editor.Select(0, 0);
        await Ready();
        Console.WriteLine($"PASS: {index} list exits, subsequent input, paste, caret, undo and redo.");
    }
}
