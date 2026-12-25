using System.IO;
using System.Windows;
using System.Windows.Input;
using ICSharpCode.AvalonEdit.Editing;
using ICSharpCode.AvalonEdit.Rendering;
using TeXeed.App;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static async Task CheckMathPasteAsync(MainWindow window, string output)
    {
        var file = Path.Combine(output, "paste-inline-math.md");
        var sum = string.Join("+", Enumerable.Range(1, 32).Select(i => $"a_{{{i}}}^2"));
        var original = "开头\r\n\r\n甲$" + sum + "$乙\r\n\r\n结束";
        File.WriteAllText(file, original);
        var editor = await OpenMarkdownFixtureAsync(window, file, original);
        var area = editor.TextArea;
        Keyboard.Focus(area);
        editor.Select(0, 0);
        await SettleMarkdownAsync(window, editor);
        await WaitForMarkdownAssetsAsync(window, editor);
        var line = area.TextView.GetOrConstructVisualLine(editor.Document.GetLineByNumber(3));
        var parts = line.Elements.OfType<InlineObjectElement>().ToArray();
        if (parts.Length < 2) throw new Exception("Missing wrapped inline math");
        var box = (FrameworkElement)parts[^1].Element;
        await MarkdownDragAsync(window, box, new Point(box.ActualWidth / 2, box.ActualHeight / 2), default, null);
        await SettleMarkdownAsync(window, editor);
        if (editor.SelectedText != sum) throw new Exception("Missing source selection on last slice");
        Paste("x^2\r\n");
        editor.Select(0, 0);
        await SettleMarkdownAsync(window, editor);
        await WaitForMarkdownAssetsAsync(window, editor);
        if (editor.Text != original.Replace(sum, "x^2") ||
            Descendants<ChatFormula>(editor).Single() is not { Source: "x^2", Asset: not null })
            throw new Exception("Pasted formula split the line or failed to render");
        Capture(window, Path.Combine(output, "paste-math.png"));
        if (!editor.Undo() || editor.Text != original || editor.SelectedText != sum)
            throw new Exception("Undo lost wrapped formula or selection");

        void Paste(string text, bool intercept = true, bool drag = false)
        {
            if (!area.IsKeyboardFocused) throw new Exception("Missing formula paste focus");
            var data = new DataObject(DataFormats.UnicodeText, text);
            var args = new DataObjectPastingEventArgs(data, drag, DataFormats.UnicodeText);
            area.RaiseEvent(args);
            if (args.CommandCancelled != intercept) throw new Exception($"Unexpected paste handler: {editor.Text}");
        }

        foreach (var nl in new[] { "\n", "\r\n" })
        {
            async Task Check(string marked, string text, string? replacement, bool reverse = false, bool drag = false)
            {
                var input = ("前文\n\n" + marked + "\n\n后文").ReplaceLineEndings(nl);
                var start = input.IndexOf('|');
                var length = input.LastIndexOf('|') - start - 1;
                var source = input.Replace("|", "");
                editor.Text = source;
                Keyboard.Focus(area);
                area.Caret.Offset = reverse ? start : start + length;
                area.Selection = Selection.Create(area, reverse ? start + length : start, area.Caret.Offset);
                await SettleMarkdownAsync(window, editor);
                Paste(text, replacement != null, drag);
                await SettleMarkdownAsync(window, editor);
                if (replacement == null || length == 0 && replacement.Length == 0)
                {
                    if (editor.Text != source || editor.CanUndo || editor.SelectionLength != length)
                        throw new Exception($"Unexpected edit at {marked}");
                    return;
                }
                var value = replacement.ReplaceLineEndings(nl);
                var changed = source.Remove(start, length).Insert(start, value);
                if (editor.Text != changed || editor.SelectionLength != 0 || editor.CaretOffset != start + value.Length ||
                    !editor.Undo() || editor.Text != source || editor.SelectedText != source.Substring(start, length) ||
                    !editor.Redo() || editor.Text != changed)
                    throw new Exception($"Paste, caret or history failed at {marked}: {editor.Text}");
            }

            foreach (var (open, close) in new[] { ("$", "$"), ("$$", "$$"), (@"\(", @"\)"), (@"\[", @"\]") })
            {
                string InMath(string body) => "甲$a$乙" + open + body + close + "丙";
                await Check(InMath("|p+q|"), "\r\n\nx^2\r\r\n", "x^2");
                await Check(InMath("||p+q"), "\ny", "y");
                await Check(InMath("p+q||"), "z\r", "z");
                await Check(InMath("p+|q|"), "\n u\n v \n", " u\n v ", reverse: true);
                await Check(InMath("|p|+q"), "\r\n", "");
                await Check(InMath("|p+q|"), "\n\n", "");
                await Check(InMath("p||+q"), "\r", "");
                await Check(InMath("|p+q|"), " \nz\n ", null);
            }
            await Check("甲$|p+q$|乙", "z\n", null);
            await Check("甲$|p+q$乙$r|$丙", "z\n", null);
            // Dollar signs inside backticks stay literal. Code now trims
            // copied line endings too, without creating a math preview.
            await Check("甲`$|p+q|$`乙", "z\n", "z");
            editor.Select(0, 0);
            await SettleMarkdownAsync(window, editor);
            var literal = area.TextView.GetOrConstructVisualLine(editor.Document.GetLineByNumber(3));
            if (literal.Elements.Count(e => e.GetType().Name == "InlineCodeText") != 1 ||
                literal.Elements.OfType<InlineObjectElement>().Any())
                throw new Exception("Pasted dollar signs in inline code became a formula");
            await Check("甲`$|p+q|$`乙", "z", null);
            await Check("甲`$|p+q|$`乙", "z\n", null, drag: true);
            await Check("甲`$|p+q$`|乙", "z\n", null);
            await Check("$$\n|p+q|\n$$", "z\n", null);
            await Check("甲$|p+q|$乙", "z\n", null, drag: true);
            editor.ToggleMarkdownSourceMode();
            await Check("甲$|p+q|$乙", "z\n", null);
            await Check("甲`$|p+q|$`乙", "z\n", null);
            editor.ToggleMarkdownSourceMode();
        }
        editor.Text = original;
        editor.Select(0, 0);
        await SettleMarkdownAsync(window, editor);
        Console.WriteLine("PASS: pasted TeX, wrapped selection, four delimiters, history and source boundaries.");
    }
}
