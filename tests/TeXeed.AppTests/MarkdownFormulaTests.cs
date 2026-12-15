using TeXeed.App.Controls;
using TeXeed.App;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using ICSharpCode.AvalonEdit.Rendering;

internal static partial class Program
{
    private static async Task CheckDocumentCodeBlockAsync(MainWindow window, string output)
    {
        var path = Path.Combine(output, "code.md");
        var lines = string.Join("\r\n", Enumerable.Range(1, 18).Select(n => $"const x{n} = {n};"));
        var text = "前文 Code 0123 [链接](https://example.org)\r\n\r\n`" + new string('x', 140) + "`\r\n\r\n~~~js\r\n" + lines + "\r\n~~~\r\n\r\n结束";
        File.WriteAllText(path, text);
        await CallAsync(window, "OpenAsync", path);
        var editor = (LatexEditor)window.FindName("Editor");
        Keyboard.Focus(editor.TextArea);
        editor.CaretOffset = 1;
        await SettleMarkdownAsync(window, editor);
        var code = Descendants<MarkdownCodeEditor>(editor).Single();
        var body = code.Body;
        if (body.Text != lines || !body.ShowLineNumbers || body.FontFamily != editor.FontFamily ||
            body.FontWeight != editor.FontWeight || body.FontSize != editor.FontSize) throw new Exception("Code presentation mismatch");
        if (editor.TextArea.TextView.GetOrConstructVisualLine(editor.Document.GetLineByNumber(3)).TextLines.Count < 2)
            throw new Exception("Inline code did not wrap.");
        code.Fold.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        await SettleMarkdownAsync(window, editor);
        Capture(window, Path.Combine(output, "code-fold.png"));
        if (Math.Abs(body.ViewportHeight / body.TextArea.TextView.DefaultLineHeight - 10) > 0.1 || body.ExtentHeight <= body.ViewportHeight)
            throw new Exception($"Fold viewport {body.ViewportHeight}, line {body.TextArea.TextView.DefaultLineHeight}, extent {body.ExtentHeight}");
        foreach (var right in new[] { true, false })
        {
            var y = body.VerticalOffset;
            await MarkdownDragAsync(window, body, new Point(120, 115), new Vector(0, -35), right);
            await SettleMarkdownAsync(window, editor);
            if (Math.Abs(body.VerticalOffset - y - 35) > 1)
                throw new Exception($"Folded code drag {y} -> {body.VerticalOffset}, right first {right}");
        }
        body.ScrollToEnd();
        await SettleMarkdownAsync(window, editor);
        if (body.VerticalOffset <= 0) throw new Exception("Folded code did not scroll");
        window.Activate();
        Keyboard.Focus(body.TextArea);
        if (!body.TextArea.IsKeyboardFocused || GetFocus() == 0) throw new Exception("Code missing native focus");
        // Start a fresh insertion after the pointer test, including when
        // AvalonEdit retained a selection from the first mouse button.
        body.Select(body.Document.TextLength, 0);
        body.CaretOffset = body.Document.TextLength;
        await SettleMarkdownAsync(window, editor);
        if (body.SelectionLength != 0 || body.CaretOffset != lines.Length || !body.TextArea.IsKeyboardFocused)
            throw new Exception($"Code insertion point {body.CaretOffset}, selection {body.SelectionLength}, focus {Keyboard.FocusedElement}");
        SendUnicodeInput(GetFocus(), 0x0102, '字', 1);
        await SettleMarkdownAsync(window, editor);
        if (!body.Text.EndsWith('字') || editor.Text != text.Replace(lines, lines + "字")) throw new Exception($"Code character input failed, body={body.Text}, document={editor.Text}, focus={Keyboard.FocusedElement}, caret={body.CaretOffset}");
        editor.Document.UndoStack.Undo();
        await SettleMarkdownAsync(window, editor);
        body.Document.Insert(body.Document.TextLength, "\r\n// 新行");
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != text.Replace(lines, lines + "\r\n// 新行") || !body.IsKeyboardFocusWithin)
            throw new Exception($"Editing code lost text or focus {body.IsKeyboardFocusWithin} {editor.Text}");
        editor.Document.UndoStack.Undo();
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != text || body.Text != lines) throw new Exception("Code undo failed");
        code.Fold.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        await SettleMarkdownAsync(window, editor);
        if (body.ExtentHeight > body.ViewportHeight + 1) throw new Exception("Expand failed");
        Console.WriteLine("PASS: inline code wraps, numbered code folds to ten lines, scrolls, edits and undoes.");
    }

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
        foreach (var right in new[] { false, true })
        {
            var x = viewer.HorizontalOffset;
            await MarkdownDragAsync(window, viewer, new Point(200, 12), new Vector(-48, 0), right);
            await SettleMarkdownAsync(window, editor);
            if (!viewer.IsVisible || Math.Abs(viewer.HorizontalOffset - x - 48) > 1)
                throw new Exception($"Display chord switched to source or missed movement: {viewer.HorizontalOffset} vs {x}");
        }
        viewer.ScrollToRightEnd();
        await SettleMarkdownAsync(window, editor);
        if (viewer.HorizontalOffset <= 0) throw new Exception("Unable to scroll display math");
        var last = (FrameworkElement)parts[^1].Element;
        await MarkdownDragAsync(window, last, new Point(last.ActualWidth / 2, last.ActualHeight / 2), new Vector(), null);
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != text || editor.CaretOffset <= text.IndexOf('$') ||
            editor.TextArea.TextView.GetOrConstructVisualLine(editor.Document.GetLineByNumber(3)).Elements.OfType<InlineObjectElement>().Any())
            throw new Exception($"Wrapped equation failed to reveal as one source span, caret={editor.CaretOffset}, focus={Keyboard.FocusedElement}, loaded={last.IsLoaded}");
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
            items[i < 4 ? i : 0].RaiseEvent(new MouseButtonEventArgs(Mouse.PrimaryDevice, Environment.TickCount, MouseButton.Left)
                { RoutedEvent = UIElement.PreviewMouseLeftButtonUpEvent });
            await SettleMarkdownAsync(window, editor);
            if (!click.Handled || editor.CaretOffset != offset || Objects(first).Length != count - 1)
                throw new Exception($"Formula {value} entry: expected {offset}, got {editor.CaretOffset}, objects {Objects(first).Length}");
            if (i >= 4)
            {
                var last = doc.GetLineByOffset(doc.Text.IndexOf(i == 4 ? "$$" : @"\]", offset, StringComparison.Ordinal));
                if (Objects(last.Offset).SingleOrDefault()?.Child is not ChatFormulaHost ||
                    editor.TextArea.TextView.GetOrConstructVisualLine(last).TextLines.Count < 2)
                    throw new Exception("Display edit lost its live preview");
                editor.TextArea.PerformTextInput("2");
                await SettleMarkdownAsync(window, editor);
                if (!Descendants<ChatFormula>(editor).Any(f => f.Source == "2" + value))
                    throw new Exception($"Display edit left a stale preview for {value}");
                editor.Undo();
                editor.CaretOffset = offset;
                await SettleMarkdownAsync(window, editor);
                await WaitForMarkdownAssetsAsync(window, editor);
            }
            Capture(window, Path.Combine(output, $"formula-edit-{i}.png"));
            editor.CaretOffset = 1;
            await SettleMarkdownAsync(window, editor);
            if (Objects(first).Length != count || doc.Text != text) throw new Exception("Formula exit lost preview or changed document");
        }
        Console.WriteLine("PASS: six formula forms enter inside delimiters and restore without changing Markdown.");
    }

    private static void CheckDocumentFormulas()
    {
        foreach (var start in new[] { "$$", @"\[" })
        {
            var incomplete = MarkdownDocumentLayout.Parse(start + "\r\nx\r\n\r\n# 标题\r\n\r\n正文 $z$");
            if (!incomplete.Blocks.Any(b => b.Kind == MarkdownBlockKind.Heading) ||
                !incomplete.Inlines.ToArray().Any(i => i.Kind == MarkdownInlineKind.Math && i.Value == "z"))
                throw new Exception("Incomplete display swallowed the rest of the document");
        }
        var notation = MarkdownDocumentLayout.Parse(@"$\eqref{foo}$ and $\Z$" + "\n\n$$\n" +
            @"\begin{align} a&=1\\" + "\n\n" + @"b&=2\end{align}\label{foo}\tag{A}" + "\n$$");
        var tagged = notation.Blocks.Single(b => b.Kind == MarkdownBlockKind.Math);
        if (tagged.EquationTag != "A" || !tagged.Value!.Contains(@"\begin{aligned}") || tagged.Value.Contains("\n\n") ||
            !notation.Inlines.ToArray().Any(i => i.Value == @"\text{(A)}") ||
            !notation.Inlines.ToArray().Any(i => i.Value == @"\mathbb{Z}"))
            throw new Exception("Markdown equation notation lost reference, tag or integer symbol");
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
