using System.IO;
using System.Windows.Controls;
using System.Windows.Input;
using TeXeed.App;
using TeXeed.App.Controls;

internal static partial class Program
{
    [System.Runtime.InteropServices.DllImport("imm32.dll")]
    private static extern bool ImmGetOpenStatus(nint context);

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

            var hwnd = GetFocus();
            nint Context()
            {
                var value = ImmGetContext(hwnd);
                if (value != 0) ImmReleaseContext(hwnd, value);
                return value;
            }
            var previous = Context();
            var open = previous != 0 && ImmGetOpenStatus(previous);
            Console.WriteLine($"Original IMM context present={previous != 0}, open={open}");
            void State(bool direct, string where)
            {
                var context = Context();
                Console.WriteLine($"Math keyboard {where}: direct={direct}, IMM {previous} -> {context}");
                if (InputMethod.GetIsInputMethodEnabled(editor.TextArea) == direct ||
                    context != (direct ? 0 : previous) || !direct && context != 0 && ImmGetOpenStatus(context) != open)
                    throw new Exception("Wrong IME state at " + where);
            }
            async Task At(string marked, bool direct)
            {
                var at = marked.IndexOf('|');
                editor.Text = marked.Remove(at, 1);
                editor.Select(at, 0);
                await SettleMarkdownAsync(window, editor);
                State(direct, marked);
            }
            async Task KeyStroke(int vk, int scan)
            {
                var old = new byte[256];
                if (!GetKeyboardState(old)) throw new Exception("Missing keyboard state");
                try
                {
                    var keys = new byte[256];
                    keys[0x10] = keys[0xa0] = keys[vk] = 128;
                    int data = (scan << 16) | 1;
                    if (!SetKeyboardState(keys) || !PostMessage(hwnd, 0x100, vk, data)) throw new Exception("Key down failed");
                    await SettleMarkdownAsync(window, editor);
                    keys[vk] = 0;
                    if (!SetKeyboardState(keys) || !PostMessage(hwnd, 0x101, vk, data | unchecked((int)0xc0000000)))
                        throw new Exception("Key up failed");
                    await SettleMarkdownAsync(window, editor);
                }
                finally { SetKeyboardState(old); }
            }

            foreach (var mode in new[] { false, true })
            {
                if (editor.IsMarkdownSourceMode != mode) { RevisionShortcut(window, editor.TextArea, Key.Oem2); await Ready(); }
                if (editor.IsMarkdownSourceMode != mode) throw new Exception("Formula input mode mismatch");
                await At("正文|", false);
                var originalSetting = CurrencyInput.Enabled;
                CurrencyInput.Enabled = true;
                try { editor.TextArea.PerformTextInput("￥"); }
                finally { CurrencyInput.Enabled = originalSetting; }
                await SettleMarkdownAsync(window, editor);
                State(true, "yuan");
                editor.TextArea.PerformTextInput("2");
                await SettleMarkdownAsync(window, editor);
                State(true, "digit");
                await KeyStroke(0xdb, 0x1a);
                await KeyStroke(0xdd, 0x1b);
                await KeyStroke(0x36, 7);
                await KeyStroke(0xbd, 0xc);
                await KeyStroke(0x34, 5);
                if (editor.Text != "正文$2{}^_$") throw new Exception("US keys: " + editor.Text);
                State(false, "closed");
                editor.Select(4, 0);
                await SettleMarkdownAsync(window, editor);
                State(true, "reenter");
                editor.Select(editor.Text.Length, 0);
                await SettleMarkdownAsync(window, editor);
                State(false, "exit");
                await At("甲$|$乙", true);
                await At("甲$x|$乙", true);
                await At(@"甲\(|\)乙", true);
                await At(@"甲\[|\]乙", true);
                await At("甲$$x|$$乙", true);
                await At("$$\r\n|\r\n$$", true);
                await At("\\[\n  |\n\\]", true);
                await At("$$\nx|\n$$", true);
                await At("$$\nx\n$$|", false);
                await At("\\[\nx\n\\]|", false);
                await At("甲$x\n+y|$乙", true);
                await At("甲$x\n+y$|乙", false);
                await At("文$x$|尾", false);
                await At(@"甲\(x|\)乙", true);
                Keyboard.ClearFocus();
                await SettleMarkdownAsync(window, editor);
                if (!InputMethod.GetIsInputMethodEnabled(editor.TextArea)) throw new Exception("IME disabled after blur");
                Keyboard.Focus(editor.TextArea);
                await SettleMarkdownAsync(window, editor);
                State(true, "refocus");
                await At("甲$x|", true);
                await At("甲$x $|", false);
                await At(@"甲$x\$y|$乙", true);
                await At(@"甲$x\$y$|乙", false);
                await At(@"甲$$x$$|乙", false);
                await At(@"甲\[y\]|乙", false);
                await At("甲$x$、$y|", true);
                await At("甲$5|$", true);
                await At("甲$ $|", false);
                await At(@"甲\(\)|", false);
                editor.Text = "$已有，x$";
                editor.Select(5, 0);
                await SettleMarkdownAsync(window, editor);
                const string pasted = @"\text{中文……，——}";
                var paste = new System.Windows.DataObjectPastingEventArgs(new System.Windows.DataObject(
                    System.Windows.DataFormats.UnicodeText, pasted), false, System.Windows.DataFormats.UnicodeText);
                editor.TextArea.RaiseEvent(paste);
                if (!paste.CommandCancelled) editor.TextArea.Selection.ReplaceSelectionWithText(pasted);
                if (editor.Text != "$已有，x" + pasted + "$") throw new Exception("Math paste changed punctuation " + editor.Text);
                await At(@"文\$x|乙", false);
                await At("\x60$x|$\x60", false);
                await At("~~~\n$x|$\n~~~", false);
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
            await SettleMarkdownAsync(window, editor);
            if (InputMethod.GetIsInputMethodEnabled(cell) || !InputMethod.GetIsInputMethodEnabled(editor.TextArea))
                throw new Exception("Table formula did not take direct input from editor");
            TextCompositionManager.StartComposition(new TextComposition(InputManager.Current, cell, "^"));
            if (cell.Text != "$x^$" || !editor.Text.Contains("$x^$")) throw new Exception("Table formula input " + editor.Text);
            cell.Select(cell.Text.Length, 0);
            await SettleMarkdownAsync(window, editor);
            if (!InputMethod.GetIsInputMethodEnabled(cell)) throw new Exception("Table did not restore IME");
            Keyboard.Focus(editor.TextArea);
            await Ready();
            editor.Text = original;
            editor.Select(0, 0);
            await Ready();
            await At("甲$y|$乙", true);
            var other = Path.Combine(output, "other.md");
            File.WriteAllText(other, "普通正文");
            await CallAsync(window, "OpenExplorerFileAsync", other);
            Keyboard.Focus(editor.TextArea);
            await Ready();
            if (editor.CurrentFilePath != other) throw new Exception("Did not switch Markdown tabs");
            State(false, "other tab");
            await CallAsync(window, "OpenExplorerFileAsync", file);
            Keyboard.Focus(editor.TextArea);
            await Ready();
            if (editor.CurrentFilePath != file) throw new Exception("Did not restore formula tab");
            State(true, "return tab");
            editor.Text = original;
            editor.Select(0, 0);
            await Ready();
            Console.WriteLine("PASS: blank Markdown delimiters, direct US keyboard in both modes and table input");
        }

        async Task MeasureInput()
        {
            for (int i = 0; i < 8; i++)
            {
                editor.Text = "正文";
                editor.Select(2, 0);
                await SettleMarkdownAsync(window, editor);
                var before = GC.GetTotalAllocatedBytes(true);
                var timer = System.Diagnostics.Stopwatch.StartNew();
                foreach (var value in new[] { "$", "2", "^", "{", "3", "}", "$" })
                {
                    editor.TextArea.PerformTextInput(value);
                    await SettleMarkdownAsync(window, editor);
                }
                timer.Stop();
                var bytes = GC.GetTotalAllocatedBytes(true) - before;
                Console.WriteLine($"MathKeys,{i},{timer.Elapsed.TotalMilliseconds:F3},{bytes},{Descendants<System.Windows.FrameworkElement>(editor).Count(e => e.IsVisible)}");
                if (editor.Text != "正文$2^{3}$") throw new Exception("Bracket typing " + editor.Text);
            }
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
            await MeasureInput();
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
