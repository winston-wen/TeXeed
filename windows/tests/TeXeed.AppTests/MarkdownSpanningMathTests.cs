using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using ICSharpCode.AvalonEdit.Rendering;
using TeXeed.App;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static async Task CheckSpanningMathAsync(MainWindow window, string output)
    {
        var file = Path.Combine(output, "spanning.md");
        const string original = "前文\r\n\r\n甲$x+\r\ny$乙和$z+\r\nw$丙\r\n\r\n后文";
        File.WriteAllText(file, original);
        var editor = await OpenMarkdownFixtureAsync(window, file, original);
        var area = editor.TextArea;
        var view = area.TextView;
        async Task Ready()
        {
            await SettleMarkdownAsync(window, editor);
            await WaitForMarkdownAssetsAsync(window, editor);
            await SettleMarkdownAsync(window, editor);
        }
        VisualLine Row(int n) => view.GetOrConstructVisualLine(editor.Document.GetLineByNumber(n));
        Border[] Boxes(int n) => Row(n).Elements.OfType<InlineObjectElement>()
            .Select(e => e.Element).OfType<Border>().Where(b => b.Child is ChatFormula).ToArray();
        async Task Click(Border box)
        {
            await Task.Delay(510);
            await MarkdownDragAsync(window, box, new Point(box.ActualWidth / 2, box.ActualHeight / 2), default, null);
            await SettleMarkdownAsync(window, editor);
        }
        int test = 0;
        foreach (var nl in new[] { "\r\n", "\n" })
        foreach (var (body, index, value, count) in new[]
        {
            ("甲$x+\ny$乙和$z+\nw$丙", 1, "z+\nw", 2),
            ("甲$x+\ny$乙和$z+\nw$丙", 0, "x+\ny", 2),
            ("甲$$x+\ny$$乙，继续 $z$ 与 `abc`。", 0, "x+\ny", 2),
            ("甲$x+\ny+\nz$乙", 0, "x+\ny+\nz", 1),
            ("> 甲$x+\n> y$乙", 0, "x+\n> y", 1),
            ("- 甲$x+\n  y$乙", 0, "x+\n  y", 1)
        })
        {
            var source = ("前文\n\n" + body + "\n\n后文").ReplaceLineEndings(nl);
            var selected = value.ReplaceLineEndings(nl);
            var start = source.IndexOf(selected, StringComparison.Ordinal);
            var changed = source.Remove(start, selected.Length).Insert(start, "a^2");
            var last = 3 + body.Count(c => c == '\n');
            editor.Text = source;
            Keyboard.Focus(area);
            editor.Select(0, 0);
            await Ready();
            var boxes = Boxes(3);
            if (Row(3).LastDocumentLine.LineNumber != last || boxes.Length != count ||
                boxes.Any(b => b.Child is not ChatFormula { Asset: not null }))
                throw new Exception($"Spanning formula projection failed at {test}");
            CheckMarkdownBaselines(editor, 3);
            var formula = (ChatFormula)boxes[index].Child;
            if (formula.Source.ReplaceLineEndings("\n") != value.Replace("> ", ""))
                throw new Exception($"Wrong TeX content at {test}: {formula.Source}");
            if (test == 0) Capture(window, Path.Combine(output, "spanning-read.png"));
            await Click(boxes[index]);
            if (editor.SelectedText != selected || editor.CaretOffset != start || !area.IsKeyboardFocused)
                throw new Exception($"Wrong formula selection at {test}");
            await CheckFormulaTipAsync(editor, formula.Source);
            if (test < 6) Capture(window, Path.Combine(output, $"spanning-edit-{test}.png"));
            area.PerformTextInput("a^2");
            await Ready();
            if (editor.Text != changed || editor.CaretOffset != start + 3 || !editor.Undo())
                throw new Exception($"Spanning formula replacement failed at {test}: {editor.Text}");
            await Ready();
            if (editor.Text != source || editor.SelectedText != selected)
                throw new Exception($"Spanning formula undo failed at {test}");
            await SendMarkdownArrow(window, editor, Key.Right);
            if (editor.SelectionLength != 0 || editor.CaretOffset != start + selected.Length)
                throw new Exception($"End of spanning formula missed at {test}");
            await CheckFormulaTipAsync(editor, formula.Source);
            editor.Select(0, 0);
            await Ready();
            if (Row(3).LastDocumentLine.LineNumber != last || Boxes(3).Length != boxes.Length ||
                !editor.Redo() || editor.Text != changed || !editor.Undo() || editor.Text != source)
                throw new Exception($"Spanning formula restoration failed at {test}");
            test++;
        }

        var sum1 = string.Join("+", Enumerable.Range(1, 13).Select(i => $"a_{{{i}}}^2"));
        var sum2 = string.Join("+", Enumerable.Range(14, 16).Select(i => $"a_{{{i}}}^2"));
        foreach (var prefix in new[] { "", "> ", "- " })
        {
            var between = prefix == "- " ? "  " : prefix;
            var body = sum1 + "+\r\n" + between + sum2;
            var source = "前文\r\n\r\n" + prefix + "甲$" + body + "$乙，测试 `abc` 及 $m$。\r\n\r\n后文";
            editor.Text = source;
            editor.Select(0, 0);
            await Ready();
            var pieces = Boxes(3);
            CheckMarkdownBaselines(editor, 3);
            if (prefix == "> ") Capture(window, Path.Combine(output, "spanning-quote-wrap.png"));
            if (pieces.Length < 3 || Row(3).TextLines.Count < 2 ||
                Row(3).LastDocumentLine.LineNumber != 4 || ((ChatFormula)pieces[^1].Child).Source != "m")
                throw new Exception("Multiline formula lost wrapping or following math");
            await Click(pieces[^2]);
            if (editor.SelectedText != body) throw new Exception("Wrong selection on last slice " + editor.SelectedText);
            await SendMarkdownArrow(window, editor, Key.Right);
            area.PerformTextInput("Z");
            await Ready();
            if (editor.Text != source.Replace("$乙", "Z$乙") || !editor.Undo() || editor.Text != source)
                throw new Exception("Wrong continuation edit");
            editor.Select(0, 0);
            await Ready();
        }

        const string input = "前文\r\n\r\n甲$x+y$乙和$z+w$丙，接下来 `code` 和 $t$。\r\n\r\n结尾";
        editor.Text = input;
        editor.Select(0, 0);
        await Ready();
        await Click(Boxes(3)[0]);
        await SendMarkdownArrow(window, editor, Key.Right);
        await SendMarkdownArrow(window, editor, Key.Left);
        if (!area.IsKeyboardFocused || editor.CaretOffset != input.IndexOf("y$", StringComparison.Ordinal))
            throw new Exception("Missing input focus or caret before soft break");
        await SendMarkdownArrow(window, editor, Key.Enter, shift: true);
        await Ready();
        if (editor.Text != input.Replace("x+y", "x+\r\ny")) throw new Exception("Soft break in formula");
        var active = MarkdownDocumentLayout.Parse(editor.Text).Inlines.ToArray().First(x => x.Kind == MarkdownInlineKind.Math);
        await CheckFormulaTipAsync(editor, active.Value!);
        area.PerformTextInput("k");
        await Ready();
        if (editor.Text != input.Replace("x+y", "x+\r\nky")) throw new Exception("Typing after soft break");
        editor.Select(0, 0);
        await Ready();
        if (Boxes(3).Length != 3 || Row(3).LastDocumentLine.LineNumber != 4 ||
            !editor.Undo() || !editor.Undo() || editor.Text != input)
            throw new Exception("Reflow or undo after soft break");

        editor.Text = original;
        editor.Select(0, 0);
        await Ready();
        editor.ToggleMarkdownSourceMode();
        await Ready();
        if (!editor.IsMarkdownSourceMode || Boxes(3).Length != 0 || editor.Text != original)
            throw new Exception("Spanning source toggle");
        editor.ToggleMarkdownSourceMode();
        await Ready();
        editor.Select(original.IndexOf("x+", StringComparison.Ordinal), 0);
        await Ready();
        editor.Select(original.IndexOf("乙和", StringComparison.Ordinal) + 1, 0);
        await Ready();
        if (Boxes(3).Length != 2 || Row(3).LastDocumentLine.LineNumber != 5)
            throw new Exception("Crossing from opening row to prose on closing row");
        var left = original.IndexOf("x+", StringComparison.Ordinal);
        var right = original.IndexOf("w$", StringComparison.Ordinal) + 1;
        editor.Select(left, right - left);
        await Ready();
        area.PerformTextInput("K");
        await Ready();
        if (editor.Text != original.Remove(left, right - left).Insert(left, "K") ||
            !editor.Undo() || editor.Text != original)
            throw new Exception("Replacement across adjacent formulas");
        editor.Text = original;
        editor.Select(0, 0);
        await Ready();
        Console.WriteLine("PASS: spanning math, click, caret, live preview, replacement, undo and redo.");
    }
}
