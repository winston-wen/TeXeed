using System.IO;
using System.Windows.Controls;
using System.Windows.Input;
using TeXeed.App;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static async Task CheckInlineMathWordKeysAsync(MainWindow window, string output)
    {
        const string original = @"甲$p+q$乙\(x+y\)丙";
        var file = Path.Combine(output, "formula-words.md");
        File.WriteAllText(file, original);
        var editor = await OpenMarkdownFixtureAsync(window, file, original);
        window.Activate();
        Keyboard.Focus(editor.TextArea);
        async Task Ready()
        {
            await SettleMarkdownAsync(window, editor);
            await WaitForMarkdownAssetsAsync(window, editor);
            await SettleMarkdownAsync(window, editor);
        }

        async Task FormulaInput()
        {
            const string blank = "前文\r\n\r\n甲 $ $ 乙 \\(\\) 丙 \\(  \\) 丁 $$  $$ 戊 \\[ \\]\r\n\r\n$$\r\n\r\n$$\r\n\r\n\\[\r\n  \r\n\\]\r\n\r\n后文";
            editor.Text = blank;
            editor.Select(0, 0);
            editor.ScrollToHome();
            await Ready();
            var view = editor.TextArea.TextView;
            if (editor.Text != blank || Descendants<ChatFormula>(editor).Any(f => f.IsVisible) ||
                new[] { 3, 5, 7, 9, 11 }.Any(n => view.GetVisualLine(n)?.FirstDocumentLine.LineNumber != n))
                throw new Exception("Blank formula delimiters were folded or rendered");
            Capture(window, Path.Combine(output, "blank-formulas.png"));

            async Task Type(string marked, string input, string expected)
            {
                var at = marked.IndexOf('|');
                editor.Text = marked.Remove(at, 1);
                editor.Select(at, 0);
                await SettleMarkdownAsync(window, editor);
                editor.TextArea.PerformTextInput(input);
                if (editor.Text != marked.Replace("|", expected) || editor.CaretOffset != at + expected.Length)
                    throw new Exception($"Math typing {marked} produced [{editor.Text}] at {editor.CaretOffset}");
                editor.Undo();
                if (editor.Text != marked.Remove(at, 1)) throw new Exception("Undo changed the formula delimiters");
            }

            foreach (var mode in new[] { false, true })
            {
                if (editor.IsMarkdownSourceMode != mode) { RevisionShortcut(window, editor.TextArea, Key.Oem2); await Ready(); }
                if (editor.IsMarkdownSourceMode != mode) throw new Exception("Formula input mode mismatch");
                await Type(@"甲\(x|\)乙", "·～！＠＃￥％……＆＊（）——＋【】｛｝、｜；：“”‘’，。、《》？",
                    "\x60~!@#$%^&*()_+[]{}\\|;:\"\"'',.\\<>?");
                await Type("甲$|$乙", "（", "(");
                await Type("甲$x|$乙", "中文，……——", "中文,^_");
                await Type(@"甲\(|\)乙", "【", "[");
                await Type(@"甲\[|\]乙", "。", ".");
                await Type("甲$$x|$$乙", "、", "\\");
                await Type("$$\r\n|\r\n$$", "……", "^");
                await Type("\\[\n  |\n\\]", "——", "_");
                await Type("$$\nx|\n$$", "；", ";");
                await Type("文$x$|尾", "。", "。");
                await Type("甲$x|", "……", "^");
                await Type("甲$x$、$y|", "——", "_");
                await Type("甲$5|", "，", "，");
                await Type("甲$5.00|", "，", "，");
                await Type("甲$5|$", "，", ",");
                editor.Text = @"甲\(x\)乙";
                editor.Select(4, 0);
                await SettleMarkdownAsync(window, editor);
                SendUnicodeInput(GetFocus(), 0x0102, '，', 1);
                await SettleMarkdownAsync(window, editor);
                if (editor.Text != @"甲\(x,\)乙") throw new Exception("Native formula punctuation " + editor.Text);
                await Type("甲$ $|", "，", "，");
                await Type(@"甲\(\)|", "，", "，");
                editor.Text = "$已有，x$";
                editor.Select(5, 0);
                await SettleMarkdownAsync(window, editor);
                const string pasted = "……，——";
                var paste = new System.Windows.DataObjectPastingEventArgs(new System.Windows.DataObject(
                    System.Windows.DataFormats.UnicodeText, pasted), false, System.Windows.DataFormats.UnicodeText);
                editor.TextArea.RaiseEvent(paste);
                if (!paste.CommandCancelled) editor.TextArea.Selection.ReplaceSelectionWithText(pasted);
                if (editor.Text != "$已有，x" + pasted + "$") throw new Exception("Math paste changed punctuation " + editor.Text);
                await Type(@"文\$x|乙", "，", "，");
                await Type("\x60$x|$\x60", "，", "，");
                await Type("~~~\n$x|$\n~~~", "，", "，");
            }
            RevisionShortcut(window, editor.TextArea, Key.Oem2);
            await Ready();
            editor.Text = "正文\n\n| 甲 | 乙 |\n| --- | --- |\n| $x$ | \\(  \\) |";
            editor.Select(0, 0);
            await Ready();
            var table = Descendants<MarkdownTableEditor>(editor).Single();
            var emptyCell = ((Border)table.Children[3]).Child;
            if (emptyCell is not MarkdownView rich || !new System.Windows.Documents.TextRange(
                rich.Document.ContentStart, rich.Document.ContentEnd).Text.Contains(@"\(  \)"))
                throw new Exception("Table hid the blank formula delimiters");
            Capture(window, Path.Combine(output, "blank-table.png"));
            table.FocusCell(1, 0, 2);
            await SettleMarkdownAsync(window, editor);
            var cell = Descendants<TextBox>(table).First(b => b.IsVisible);
            cell.Select(2, 0);
            TextCompositionManager.StartComposition(new TextComposition(InputManager.Current, cell, "……"));
            if (cell.Text != "$x^$" || !editor.Text.Contains("$x^$")) throw new Exception("Table formula input " + editor.Text);
            Keyboard.Focus(editor.TextArea);
            await Ready();
            editor.Text = original;
            editor.Select(0, 0);
            await Ready();
            Console.WriteLine("PASS: blank Markdown delimiters, US punctuation in both modes and table input");
        }

        int cases = 0;
        async Task Check(string input, string expected, Key key, bool control = true, bool shift = false)
        {
            ++cases;
            var source = input.Replace("|", "");
            editor.Text = source;
            editor.Select(input.IndexOf('|'), 0);
            editor.ScrollToHome();
            await Ready();
            await SendMarkdownArrow(window, editor, key, control: control, shift: shift);
            await Ready();
            if (!editor.TextArea.IsKeyboardFocused || editor.Text != source ||
                editor.CaretOffset != expected.IndexOf('|') || editor.SelectedText != (shift ? "$" : ""))
                throw new Exception($"Inline math key {cases} at {editor.CaretOffset}, selected [{editor.SelectedText}], expected {expected}");
            editor.TextArea.PerformTextInput("Z");
            await Ready();
            if (editor.Text != expected.Replace("|", "Z"))
                throw new Exception($"Inline math input {cases}: {editor.Text}");
            await SendMarkdownArrow(window, editor, Key.Z, control: true);
            await Ready();
            if (editor.Text != source) throw new Exception($"Inline math undo {cases}: {editor.Text}");
        }

        try
        {
            await FormulaInput();
            foreach (var formula in new[] { "$p+q$", "$$p+q$$", @"\(p+q\)", @"\[p+q\]" })
            {
                var prefix = "第一段\r\n\r\n甲" + formula + "，";
                await Check(prefix + formula + "|乙", prefix + "|" + formula + "乙", Key.Left);
                await Check("甲" + formula.Replace("+", "+|"), "甲|" + formula, Key.Left);
                var forward = formula[0] == '$' ? formula.Replace("p", "|p") : formula + "|";
                await Check("|" + formula + "乙", forward + "乙", Key.Right);
            }
            await Check(@"甲\(p|+q\)乙", @"甲\(p+q\)|乙", Key.Right);
            await Check("甲$p|+q$乙", "甲$p+|q$乙", Key.Right);
            await Check("甲$p| + q$乙", "甲$p + q$|乙", Key.Right);
            await Check("甲$a|+b+c$乙", "甲$a+|b+c$乙", Key.Right);
            await Check("甲$a|+b+c+d$乙", "甲$a+b+c+d$|乙", Key.Right);
            await Check("甲$|a+b+c$乙", "甲$a+b+c$|乙", Key.Right);
            await Check("甲$a|/b/c/d$乙", "甲$a/|b/c/d$乙", Key.Right);
            await Check("甲$x|^{a+b+c+d}$乙", "甲$x^{|a+b+c+d}$乙", Key.Right);
            await Check(@"甲$\|frac{a+b}{c+d}$乙", @"甲$\frac|{a+b}{c+d}$乙", Key.Right);
            await Check("甲$p+q$|乙", "甲$p+q|$乙", Key.Left, control: false);
            await Check("甲$p+q$|乙", "甲$p+q|乙", Key.Left, shift: true);
            await Check("> 甲$p+q$|乙", "> 甲|$p+q$乙", Key.Left);
            await Check(@"- 甲|\[p+q\]乙", @"- 甲\[p+q\]|乙", Key.Right);
            var wide = @"\(" + string.Join("+", Enumerable.Repeat("x_{n}^2", 27)) + @"\)";
            await Check("甲|" + wide + "乙", "甲" + wide + "|乙", Key.Right);
            await Check("甲" + wide + "|乙", "甲|" + wide + "乙", Key.Left);
            RevisionShortcut(window, editor.TextArea, Key.Oem2);
            await Ready();
            if (!editor.IsMarkdownSourceMode) throw new Exception("Expected Markdown source mode");
            await Check("甲$p+q$|乙", "甲$p+q|$乙", Key.Left);
        }
        finally
        {
            if (editor.IsMarkdownSourceMode) RevisionShortcut(window, editor.TextArea, Key.Oem2);
            editor.Text = original;
            editor.Select(0, 0);
            await Ready();
        }
        Console.WriteLine($"PASS: {cases} inline formula key sequences, typing, undo and source mode.");
    }
}
