using System.IO;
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
