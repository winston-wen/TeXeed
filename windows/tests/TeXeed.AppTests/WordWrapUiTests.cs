using System.IO;
using System.Runtime.InteropServices;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Threading;
using TeXeed.App;
using TeXeed.App.Controls;
using TeXeed.Core;

internal static partial class Program
{
    private static async Task CheckWordWrapAsync(MainWindow window, string output)
    {
        var editor = (LatexEditor)window.FindName("Editor");
        var item = (MenuItem)window.FindName("WordWrapMenuItem");
        if (!editor.WordWrap || !item.IsChecked) throw new Exception("Automatic wrapping must start enabled");
        var directory = Path.Combine(output, "wrap-project"); Directory.CreateDirectory(directory);
        var path = Path.Combine(directory, "main.tex");
        var paragraph = string.Concat(Enumerable.Repeat("这是用于自动换行的测试文字，包含 LaTeX $a^2+b^2=c^2$ 和英文文字。", 40));
        var text = "\\documentclass{article}\n\\begin{document}\n\\section{自动换行}\n" + paragraph + "\n\\end{document}\n";
        File.WriteAllText(path, text);
        await CallAsync(window, "OpenAsync", path);
        async Task Settle() { await window.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ContextIdle); window.UpdateLayout(); }
        await Settle();
        if (!editor.TextArea.TextView.VisualLines.Any(l => l.TextLines.Count > 1)) throw new Exception("Long source line was not wrapped");
        var document = editor.Document;
        var revision = Field(window, "_revision");
        Capture(window, Path.Combine(output, "word-wrap-enabled.png"));
        var shortcut = CreateKey(window, Key.Z, Keyboard.PreviewKeyDownEvent);
        await CallAsync(window, "HandleShortcutAsync", shortcut, ModifierKeys.Alt); await Settle();
        if (!shortcut.Handled || editor.WordWrap || item.IsChecked) throw new Exception("Alt+Z did not disable wrapping");
        var reloaded = new MainWindow { ShowInTaskbar = false };
        try
        {
            if (((LatexEditor)reloaded.FindName("Editor")).WordWrap || ((MenuItem)reloaded.FindName("WordWrapMenuItem")).IsChecked)
                throw new Exception("New window did not restore the saved wrap-off preference");
        }
        finally
        {
            ((PdfPreview)reloaded.FindName("Preview")).Dispose();
            reloaded.GetType().GetField("_allowClose", System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic)!.SetValue(reloaded, true);
            reloaded.Close();
        }
        Invoke(window, "ShowMainMenu", (MenuItem)((Menu)window.FindName("MainMenu")).Items[2]);
        Invoke(window, "OpenTitleSubmenu", (MenuItem)((Menu)window.FindName("MainMenu")).Items[2]);
        item.RaiseEvent(new RoutedEventArgs(MenuItem.ClickEvent)); await Settle();
        if (!editor.WordWrap || !item.IsChecked) throw new Exception("View menu did not re-enable wrapping");
        window.Width = window.MinWidth; await Settle();
        ((Button)window.FindName("CompactMenuButton")).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        var popup = (Popup)Field(window, "_compactMenu")!;
        var panel = (CompactMenuPanel)popup.Child;
        panel.NavigateTo((MenuItem)((Menu)window.FindName("MainMenu")).Items[2]); await Settle();
        Descendants<Button>(panel).Single(b => ReferenceEquals(b.Tag, item)).RaiseEvent(new RoutedEventArgs(Button.ClickEvent)); await Settle();
        if (editor.WordWrap || item.IsChecked || popup.IsOpen) throw new Exception("Compact View menu did not toggle wrapping and close");
        await CallAsync(window, "HandleShortcutAsync", CreateKey(window, Key.Z, Keyboard.PreviewKeyDownEvent), ModifierKeys.Alt); await Settle();
        if (!editor.WordWrap || !ReferenceEquals(editor.Document, document) || editor.Text != text || !Equals(Field(window, "_revision"), revision))
            throw new Exception("Wrapping modified document content, revision or session");
        window.Width = 1440; await Settle();
        editor.NavigateTo(new SourceLocation(path, 4, 500), center: true); await Settle();
        if (editor.CurrentLocation?.Line != 4 || editor.CurrentLocation.Column != 500 || editor.ViewportLocation?.Line != 4)
            throw new Exception("Wrapped source navigation changed logical line/column");
        Capture(window, Path.Combine(output, "word-wrap-source-location.png"));
        const string mixed = @"挑战 & {$x$\\$c=y$} \\ 响应 $z$ 正文";
        var sample = mixed + "\n" + @"\$普通 \\$x$ 后文 \\\$仍是正文 \\$$x$$ 结束" + "\n" +
            "严格地说，实际的 SHAKE256 是确定性函数，给定种子 $c$ " + string.Concat(Enumerable.Repeat("后，整列系数就已经确定了。上述严格均匀性证明针对理想随机字节流，", 5));
        var samplePath = Path.Combine(directory, "mixed.tex");
        File.WriteAllText(samplePath, sample);
        await CallAsync(window, "OpenAsync", samplePath);
        if (editor.Text != sample) throw new Exception("Mixed source fixture was not opened");
        editor.ScrollToHome();
        await Settle();
        var view = editor.TextArea.TextView;
        for (var i = 0; i < 8; i++)
        {
            var bytes = GC.GetAllocatedBytesForCurrentThread();
            var start = System.Diagnostics.Stopwatch.GetTimestamp();
            view.Redraw();
            await Settle();
            var elapsed = System.Diagnostics.Stopwatch.GetElapsedTime(start).TotalMilliseconds;
            var allocated = GC.GetAllocatedBytesForCurrentThread() - bytes;
            Console.WriteLine($"Reflow {i}: {elapsed:F3} ms {allocated} B {Descendants<Control>(editor).Count(c => c.IsVisible)} controls");
        }
        Capture(window, Path.Combine(output, "mixed-wrap.png"));
        var rows = view.VisualLines.Single(l => l.FirstDocumentLine.LineNumber == 3).TextLines;
        Console.WriteLine($"Widths {string.Join(", ", rows.Select(r => r.Width))}");
        if (rows.Count < 2 || rows[0].Width < rows.Max(r => r.Width) - editor.FontSize * 2)
            throw new Exception("Chinese text broke prematurely at a distant space");
        using var highlighter = new ICSharpCode.AvalonEdit.Highlighting.DocumentHighlighter(editor.Document, editor.SyntaxHighlighting);
        foreach (var number in new[] { 1, 2 })
        {
            var line = editor.Document.GetLineByNumber(number);
            var spans = highlighter.HighlightLine(number).Sections.Where(s => s.Color.Name == "Math")
                .Select(s => editor.Document.GetText(s.Offset, s.Length)).ToArray();
            Console.WriteLine(string.Join(" / ", spans));
            if (!spans.SequenceEqual(number == 1 ? new[] { "$x$", "$c=y$", "$z$" } : new[] { "$x$", "$$x$$" }))
                throw new Exception($"Math color leaked on line {line.LineNumber}");
        }
        var startColumn = 0;
        var visual = view.VisualLines.Single(l => l.FirstDocumentLine.LineNumber == 3);
        foreach (var row in rows)
        {
            var offset = visual.FirstDocumentLine.Offset + visual.GetRelativeOffset(startColumn);
            if ("，。！？、".Contains(editor.Document.GetCharAt(offset)))
                throw new Exception("Wrapped row starts with punctuation");
            startColumn += row.Length;
        }
        await CheckEditorCompositionAsync(window, editor, Settle);
        Console.WriteLine("PASS: automatic soft wrap, Alt+Z/View/compact menu, settings restore, untouched document and wrapped source navigation");
    }

    private static async Task CheckEditorCompositionAsync(Window window, LatexEditor editor, Func<Task> settle)
    {
        var hwnd = new WindowInteropHelper(window).Handle;
        window.Activate();
        Keyboard.Focus(editor.TextArea);
        await settle();
        var control = editor.TextArea;
        var font = EditorCompositionFont.Resolve(control);
        Console.WriteLine($"Composition: {font.Face} {font.Height}px weight={font.Weight} focus={control.IsKeyboardFocused}");
        if (font.Face.Contains(',') || font.Height != -(int)Math.Round(editor.FontSize * VisualTreeHelper.GetDpi(editor).DpiScaleY)
            || font.Weight != editor.FontWeight.ToOpenTypeWeight())
            throw new Exception("Composition font does not match editor");
        foreach (var box in new Control[] { new TextBox(), new RichTextBox(), new PasswordBox(), new ICSharpCode.AvalonEdit.TextEditor().TextArea })
        {
            box.FontFamily = new FontFamily("Consolas, Courier New");
            box.FontSize = 19;
            box.FontWeight = FontWeights.Bold;
            var custom = EditorCompositionFont.Resolve(box);
            if (custom.Face != "Consolas" || custom.Weight != 700 || custom.Height != -(int)Math.Round(19 * VisualTreeHelper.GetDpi(box).DpiScaleY))
                throw new Exception($"Unexpected font for {box.GetType().Name}: {custom.Face}");
        }
        if (!control.IsKeyboardFocused) { Console.WriteLine("No native keyboard focus for IMM"); return; }
        var context = ImmGetContext(hwnd);
        if (context == 0) { Console.WriteLine("No IMM context on this desktop"); return; }
        try
        {
            SendMessageW(hwnd, 0x10D, 0, 0);
            SendMessageW(hwnd, 0x10F, 0, 0);
            if (!ImmGetCompositionFontW(context, out var actual))
                throw new Exception("No native composition font");
            Console.WriteLine($"IMM readback: {actual.Face} {actual.Height}px weight={actual.Weight}");
            if (actual.Face != font.Face || actual.Height != font.Height || actual.Weight != font.Weight)
                throw new Exception("Windows composition font changed after focus");
        }
        finally
        {
            SendMessageW(hwnd, 0x10E, 0, 0);
            ImmReleaseContext(hwnd, context);
        }
    }

    [DllImport("imm32.dll")] private static extern nint ImmGetContext(nint hwnd);
    [DllImport("imm32.dll")] private static extern bool ImmReleaseContext(nint hwnd, nint context);
    [DllImport("imm32.dll")] private static extern bool ImmGetCompositionFontW(nint context, out EditorCompositionFont.LogFont font);
    [DllImport("user32.dll")] private static extern nint SendMessageW(nint hwnd, int msg, nint wParam, nint lParam);
}
