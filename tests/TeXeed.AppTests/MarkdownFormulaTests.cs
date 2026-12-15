using TeXeed.App.Controls;
using TeXeed.App;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using ICSharpCode.AvalonEdit.Rendering;

internal static partial class Program
{
    private static async Task CheckLongMarkdownFormulasAsync(MainWindow window, string output)
    {
        var path = Path.Combine(output, "long.md");
        var sum = string.Join("+", Enumerable.Range(1, 32).Select(i => $"a_{{{i}}}^2"));
        var text = "开头\r\n\r\n前文 $" + sum + "$ 后文\r\n\r\n$$\r\n" + sum + "\r\n$$\r\n\r\n结束";
        File.WriteAllText(path, text);
        await CallAsync(window, "OpenAsync", path);
        var editor = (LatexEditor)window.FindName("Editor");
        Keyboard.Focus(editor.TextArea);
        editor.CaretOffset = 1;
        await SettleMarkdownAsync(window, editor);
        await WaitForMarkdownAssetsAsync(window, editor);
        Capture(window, Path.Combine(output, "long.png"));
        var line = editor.TextArea.TextView.GetOrConstructVisualLine(editor.Document.GetLineByNumber(3));
        var parts = line.Elements.OfType<InlineObjectElement>().ToArray();
        var errors = string.Join(" ", Descendants<ChatFormula>(editor).Select(f => f.Error));
        if (parts.Length < 2 || line.TextLines.Count < 2 || parts.Sum(p => p.DocumentLength) != sum.Length + 2)
            throw new Exception($"Inline wrap failed: {parts.Length} pieces, {line.TextLines.Count} lines. {errors}");
        var display = Descendants<ChatFormulaHost>(editor).Single();
        if (display.Child is not ScrollViewer { ScrollableWidth: > 0 } viewer) throw new Exception("Display overflow: " + errors);
        viewer.ScrollToRightEnd();
        await SettleMarkdownAsync(window, editor);
        if (viewer.HorizontalOffset <= 0) throw new Exception("Unable to scroll display math");
        parts[^1].Element.RaiseEvent(new MouseButtonEventArgs(Mouse.PrimaryDevice, Environment.TickCount, MouseButton.Left)
            { RoutedEvent = UIElement.PreviewMouseLeftButtonDownEvent });
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != text || editor.CaretOffset <= text.IndexOf('$') ||
            editor.TextArea.TextView.GetOrConstructVisualLine(editor.Document.GetLineByNumber(3)).Elements.OfType<InlineObjectElement>().Any())
            throw new Exception("Wrapped equation failed to reveal as one source span");
        Console.WriteLine($"PASS: {parts.Length} inline pieces, editable as one formula, independent display scroll.");
    }

    private static async Task CheckFormulaEditingAsync(MainWindow window, string output)
    {
        var path = Path.Combine(output, "formula-edit.md");
        var text = "普通段落\r\n\r\n" + @"甲 $a$ 乙 $$b$$ 丙 \(c\) 丁 \[d\]" +
            "\r\n\r\n$$\r\nx^2$$\r\n\r\n\\[\r\ny^2\r\n\\]\r\n\r\n结束";
        File.WriteAllText(path, text);
        await CallAsync(window, "OpenAsync", path);
        var editor = (LatexEditor)window.FindName("Editor");
        Keyboard.Focus(editor.TextArea);
        editor.CaretOffset = 1;
        await SettleMarkdownAsync(window, editor);
        var doc = editor.Document;
        Border[] Objects(int offset) => editor.TextArea.TextView.GetOrConstructVisualLine(doc.GetLineByOffset(offset))
            .Elements.OfType<InlineObjectElement>().Select(el => el.Element).OfType<Border>().ToArray();
        Capture(window, Path.Combine(output, "formula-reading.png"));
        foreach (var (i, value) in new[] { "a", "b", "c", "d", "x^2", "y^2" }.Index())
        {
            var offset = doc.Text.IndexOf(value, StringComparison.Ordinal);
            var first = i < 4 ? offset : doc.GetLineByOffset(offset).PreviousLine!.Offset;
            var items = Objects(first);
            var count = i < 4 ? 4 : 1;
            if (items.Length != count) throw new Exception($"Formula {value} missing from reading view ({items.Length})");
            var click = new MouseButtonEventArgs(Mouse.PrimaryDevice, Environment.TickCount, MouseButton.Left)
                { RoutedEvent = UIElement.PreviewMouseLeftButtonDownEvent };
            items[i < 4 ? i : 0].RaiseEvent(click);
            await SettleMarkdownAsync(window, editor);
            if (!click.Handled || editor.CaretOffset != offset || Objects(first).Length != count - 1)
                throw new Exception($"Formula {value} entry: expected {offset}, got {editor.CaretOffset}, objects {Objects(first).Length}");
            Capture(window, Path.Combine(output, $"formula-edit-{i}.png"));
            editor.CaretOffset = 1;
            await SettleMarkdownAsync(window, editor);
            if (Objects(first).Length != count || doc.Text != text) throw new Exception("Formula exit lost preview or changed document");
        }
        Console.WriteLine("PASS: six formula forms enter inside delimiters and restore without changing Markdown.");
    }

    private static void CheckDocumentFormulas()
    {
        string[] inline = [@"$x^2$", @"$$x^2$$", @"\(x^2\)", @"\[x^2\]"];
        foreach (var token in inline)
        foreach (var source in new[] { token, $"前文 {token} 后文", $"第一段\r\n\r\n{token} 结束" })
        {
            var layout = MarkdownDocumentLayout.Parse(source);
            var math = layout.Inlines.ToArray().Where(x => x.Kind == MarkdownInlineKind.Math).ToArray();
            if (math.Length != 1 || math[0].Value != "x^2" || source[math[0].Start..math[0].End] != token ||
                layout.Blocks.Any(b => b.Kind == MarkdownBlockKind.Math))
                throw new Exception($"Inline formula mismatch {source}: {string.Join(", ", math.Select(m => m.ToString()))}");
        }
        foreach (var newline in new[] { "\n", "\r\n" })
        foreach (var closingBreak in new[] { "", newline })
        foreach (var (open, close) in new[] { ("$$","$$"), (@"\[", @"\]") })
        {
            var token = open + newline + @"x^2" + closingBreak + close;
            var source = "前文" + newline + newline + token + newline + newline + "后文 $z$";
            var layout = MarkdownDocumentLayout.Parse(source);
            var math = layout.Blocks.SingleOrDefault(b => b.Kind == MarkdownBlockKind.Math);
            if (math.Value != "x^2" || source[math.Start..math.End] != token ||
                !layout.Inlines.ToArray().Any(i => i.Kind == MarkdownInlineKind.Math && i.Value == "z"))
                throw new Exception($"Display formula mismatch {source}: {math}");
        }
        foreach (var source in new[] { @"`\(x\)`", @"\\(x\\)", @"\$5 and \$10", "```tex\n$$\nx\n$$\n```" })
        {
            var layout = MarkdownDocumentLayout.Parse(source);
            if (layout.Blocks.Any(b => b.Kind == MarkdownBlockKind.Math) ||
                layout.Inlines.ToArray().Any(i => i.Kind == MarkdownInlineKind.Math))
                throw new Exception("Misread code or escape as formula: " + source);
        }
        Console.WriteLine("PASS: Markdown inline and display formula delimiters, offsets, escapes, code and following text.");
    }
}
