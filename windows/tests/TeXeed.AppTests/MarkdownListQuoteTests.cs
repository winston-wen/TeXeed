using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using ICSharpCode.AvalonEdit;
using ICSharpCode.AvalonEdit.Rendering;
using TeXeed.App;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static async Task CheckListedQuotesAsync(MainWindow window, string output)
    {
        WriteMarkdownSampleImage(Path.Combine(output, "quote-item.png"), 360);
        const string original = "开头\n\n- > 首行 `abc` $x+1$\n  > 续行\n  >\n  > ![图](quote-item.png)\n\n" +
            "隔开\n\n- > > 两层\n  > > 继续\n\n隔开\n\n- 父项\n  - > 子项\n    > 第二行\n\n" +
            "隔开\n\n10. > 有序\n省略标记\n\n隔开\n\n> - > 内外\n>   > 末行\n\n末段";
        var path = Path.Combine(output, "quote-item.md");
        File.WriteAllText(path, original);
        var editor = await OpenMarkdownFixtureAsync(window, path, original);
        var area = editor.TextArea;
        var view = area.TextView;
        async Task Ready()
        {
            await SettleMarkdownAsync(window, editor);
            await WaitForMarkdownAssetsAsync(window, editor);
            await SettleMarkdownAsync(window, editor);
        }
        window.Activate();
        Keyboard.Focus(area);
        editor.Select(0, 0);
        editor.ScrollToHome();
        await Ready();
        Point At(string word) => view.GetVisualPosition(new TextViewPosition(
            editor.Document.GetLocation(editor.Text.IndexOf(word, StringComparison.Ordinal))), VisualYPosition.LineMiddle);
        double CheckColumn(string first, string second)
        {
            var a = At(first);
            var b = At(second);
            if (Math.Abs(a.X - b.X) > 1 || Math.Abs(b.Y - a.Y - 27) > 1)
                throw new Exception($"Quote alignment {first} {a} {second} {b}");
            return a.X;
        }
        var left = CheckColumn("首行", "续行");
        var image = Descendants<MarkdownPicture>(editor).Single();
        var box = (Border)image.Parent;
        if (left <= 36 || CheckColumn("两层", "继续") <= left ||
            Math.Abs(CheckColumn("子项", "第二行") - left - 36) > 1 ||
            Math.Abs(CheckColumn("有序", "省略标记") - left) > 1 ||
            CheckColumn("内外", "末行") <= left ||
            Math.Abs(box.TranslatePoint(default, view).X - left) > 1)
            throw new Exception($"Quote columns, text={left} picture={box.TranslatePoint(default, view).X}");
        Capture(window, Path.Combine(output, "listed-quote.png"));
        int count = 0;
        foreach (var (head, prefix, outdent, afterBack) in new[]
        {
            ("- > ", "  > ", "\n\n  ", "- "),
            ("1. > ", "   > ", "\n\n   ", "1. "),
            ("- > > ", "  > > ", "\n  >\n  > ", "- > "),
            ("> - ", ">   ", "\n>\n> ", "> "),
            ("- > 前文\n  > ", "  > ", "\n  \n  ", "- > 前文"),
            ("- 之前\n\n  > ", "  > ", "\n  \n  ", "- 之前\n\n  ")
        })
        {
            var item = head == "> - ";
            var paragraph = item ? "\n> - " : "\n" + prefix.TrimEnd() + "\n" + prefix;
            async Task Edit(string action, string expected)
            {
                var nl = count++ % 2 == 0 ? "\r\n" : "\n";
                string Text(string body) => ("开头\n\n" + body + "\n\n末尾").ReplaceLineEndings(nl);
                var source = Text(head + "ABCDEF");
                editor.Text = source;
                bool end = action.StartsWith("End", StringComparison.Ordinal);
                editor.Select(source.IndexOf("DEF", StringComparison.Ordinal) + (end ? 3 : 0), 0);
                await Ready();
                if (action.StartsWith("Home", StringComparison.Ordinal))
                {
                    await SendMarkdownArrow(window, editor, Key.Home);
                    if (action == "HomeBack") await SendMarkdownArrow(window, editor, Key.Back);
                }
                else if (action != "Paste")
                {
                    await SendMarkdownArrow(window, editor, Key.Enter, shift: action == "Soft");
                    if (action.StartsWith("EndExit", StringComparison.Ordinal))
                    {
                        await Ready();
                        await SendMarkdownArrow(window, editor, Key.Enter);
                    }
                }
                await Ready();
                if (action.EndsWith("Paste", StringComparison.Ordinal))
                {
                    var data = new DataObject(DataFormats.UnicodeText, "甲\n乙");
                    var paste = new DataObjectPastingEventArgs(data, false, DataFormats.UnicodeText);
                    area.RaiseEvent(paste);
                    if (!paste.CommandCancelled) area.Selection.ReplaceSelectionWithText("甲" + nl + "乙");
                }
                else area.PerformTextInput("Z");
                await Ready();
                var result = Text(expected);
                if (editor.Text != result || editor.CaretOffset != result.IndexOfAny(['Z', '乙']) + 1)
                    throw new Exception($"Quote {action} expected {result}, got {editor.Text} at {editor.CaretOffset}");
                int steps = 0;
                while (editor.Text != source && steps < 3 && editor.Undo()) steps++;
                if (editor.Text != source) throw new Exception($"Quote undo {action}: {editor.Text}");
                while (steps-- > 0) if (!editor.Redo()) throw new Exception("Quote redo");
                await Ready();
                if (editor.Text != result) throw new Exception($"Quote redo {action}: {editor.Text}");
            }
            await Edit("Enter", head + "ABC" + paragraph + "ZDEF");
            await Edit("Soft", head + "ABC\n" + prefix + "ZDEF");
            await Edit("Home", head + "ZABCDEF");
            await Edit("HomeBack", afterBack + "ZABCDEF");
            await Edit("EndExit", head + "ABCDEF" + outdent + "Z");
            await Edit("Paste", head + "ABC甲\n" + prefix + "乙" + (item ? "\n> - " : "") + "DEF");
            await Edit("EndPaste", head + "ABCDEF" + paragraph + "甲\n" + prefix + "乙");
            await Edit("EndExitPaste", head + "ABCDEF" + outdent + "甲\n" + outdent[(outdent.LastIndexOf('\n') + 1)..] + "乙");
        }
        editor.Text = original;
        editor.Select(0, 0);
        await Ready();
        Console.WriteLine($"PASS: {count} nested quote and list edits, columns, paste, caret, undo and redo.");
    }
}
