using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Text;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using ICSharpCode.AvalonEdit.Rendering;
using TeXeed.App;
using TeXeed.App.Controls;
using TeXeed.Core;

internal static partial class Program
{
    private const string MarkdownDocumentSample = """
        # 行内编辑与预览

        这是一段 **粗体文字**、*斜体*、`inline code` 和 [链接](https://example.com) 的样例。

        ## 样例清单

        > 可直接修改格式化的正文，保存为 Markdown。

        - [ ] 准备纸笔
        - [x] 写好草稿

        | 项目 | 数量 |
        | :--- | ---: |
        | 纸笔 | 2 |
        | 草稿 | 1 |

        ```text
        code block preview
        ```

        $$
        x^2 + y^2 = z^2
        $$

        ![进度图](sample.png)
        """;

    private const string MarkdownAdditionalTable = """
        | 标记 | 空值 |
        | :--- | :---: |
        | **加粗** |   |
        | 左\|右 | `尾值`  |
        """;

    private static readonly PropertyInfo? MarkdownLayoutTask = typeof(LatexEditor).GetProperty(
        "MarkdownLayoutTask", BindingFlags.Instance | BindingFlags.NonPublic);

    private static async Task CheckReferenceParagraphAsync(MainWindow window, string output)
    {
        const string prose = @"(1) 由公式 $\eqref{eq:a}$ 可得，第二个编号为 $\ref{eq:b}$。";
        const string first = "$$\nx=1\\label{eq:a}\\tag{A}\n$$\n\n";
        const string second = "$$\ny=2\\label{eq:b}\\tag{B}\n$$\n\n";
        var source = prose + "\n\n" + first + second + string.Concat(Enumerable.Repeat("正文 **文字** 与行内代码 \u0060x\u0060。\n\n", 1200));
        var path = Path.Combine(Directory.CreateDirectory(Path.Combine(output, "references")).FullName, "numbers.md");
        File.WriteAllText(path, source);
        var editor = await OpenMarkdownFixtureAsync(window, path, source);
        var timer = (DispatcherTimer)Field(window, "_indexTimer")!;
        async Task Settle()
        {
            await SettleMarkdownAsync(window, editor);
            if (timer.IsEnabled) await WaitUntilAsync(() => !timer.IsEnabled, "Waiting for reference index");
            await SettleMarkdownAsync(window, editor);
            await WaitForMarkdownAssetsAsync(window, editor);
        }
        async Task Verify(string number)
        {
            await Settle();
            var rendered = Descendants<ChatFormula>(editor).Where(f => f.IsVisible && f.Asset != null).Select(f => f.Source).ToArray();
            if (!rendered.Contains(@"\text{(" + number + ")}") || !rendered.Contains(@"\text{B}"))
                throw new Exception($"Expected reference {number} and B, rendered {string.Join(", ", rendered)}");
        }
        editor.CaretOffset = 4;
        await Verify("A");
        var presentation = Field(editor, "_markdown")!;
        var lines = Field(presentation, "_lines");
        bool Local() => ReferenceEquals(lines, Field(presentation, "_lines"));
        var before = GC.GetTotalAllocatedBytes(true);
        var watch = Stopwatch.StartNew();
        editor.TextArea.PerformTextInput("新");
        await SettleMarkdownAsync(window, editor);
        var layout = watch.Elapsed.TotalMilliseconds;
        await Settle();
        watch.Stop();
        var bytes = GC.GetTotalAllocatedBytes(true) - before;
        var visible = Descendants<FrameworkElement>(editor).Count(e => e.IsVisible);
        Console.WriteLine($"ReferenceInput,{layout:F2},{watch.Elapsed.TotalMilliseconds:F2},{bytes},{visible},{Local()}");
        if (editor.Text != source.Insert(4, "新") || editor.CaretOffset != 5) throw new Exception("Reference paragraph input drift");
        await Verify("A");
        editor.Undo();
        await Verify("A");
        editor.Document.Replace(prose.IndexOf("eq:a", StringComparison.Ordinal) + 3, 1, "b");
        await Verify("B");
        editor.Undo();
        await Verify("A");
        if (!Local()) throw new Exception("Rebuilt whole document for inline references");
        var start = prose.Length + 2;
        editor.Document.Replace(start + first.IndexOf("{A}", StringComparison.Ordinal) + 1, 1, "C");
        await Verify("C");
        editor.TextArea.PerformTextInput("新");
        await Verify("C");
        editor.Undo();
        await Verify("C");
        editor.Undo();
        await Verify("A");
        editor.Document.Replace(start, first.Length + second.Length, second + first);
        await Verify("A");
        Capture(window, Path.Combine(output, "reference-order.png"));
        editor.Document.Remove(start + second.Length, first.Length);
        await Verify("??");
        editor.Undo();
        await Verify("A");
        editor.Undo();
        await Verify("A");
        if (editor.Text != source) throw new Exception("Equation reference undo lost Markdown source");
    }

    private static async Task SettleMarkdownAsync(MainWindow window, LatexEditor editor)
    {
        window.UpdateLayout();
        await window.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
        if (MarkdownLayoutTask?.GetValue(editor) is Task rendering)
            await rendering.WaitAsync(TimeSpan.FromSeconds(10));
        await window.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
        window.UpdateLayout();
    }

    private static async Task WaitForMarkdownAssetsAsync(MainWindow window, LatexEditor editor)
    {
        var jobs = Descendants<ChatFormula>(editor).Select(formula => formula.RenderTask)
            .Concat(Descendants<MarkdownPicture>(editor).Select(picture => picture.LoadTask)).ToArray();
        if (jobs.Length == 0) return;
        await Task.WhenAll(jobs).WaitAsync(TimeSpan.FromSeconds(25));
        await SettleMarkdownAsync(window, editor);
    }

    private static async Task CheckQuotedPicturesAsync(MainWindow window, string output)
    {
        await CheckBrokenPictureEditingAsync(window, output);
        WriteMarkdownSampleImage(Path.Combine(output, "quoted.png"), 536);
        foreach (var nested in new[] { false, true })
        {
            var name = nested ? "nested-picture" : "quoted-picture";
            var prefix = nested ? "> > " : "> ";
            var image = nested ? "![进度图][pic]" : "![进度图](quoted.png)";
            var source = $"Intro\n\n{prefix}进度\n{prefix.TrimEnd()}\n{prefix}{image}\n{prefix.TrimEnd()}\n{prefix}末尾\n\nEnd";
            if (nested) source += "\n\n[pic]: quoted.png";
            else source = source.Replace("\n", "\r\n");
            var file = Path.Combine(output, name + ".md");
            File.WriteAllText(file, source);
            var editor = await OpenMarkdownFixtureAsync(window, file, source);
            editor.CaretOffset = 0;
            editor.ScrollToHome();
            await SettleMarkdownAsync(window, editor);
            await WaitForMarkdownAssetsAsync(window, editor);
            var view = editor.TextArea.TextView;
            for (int i = 0; i < 6; i++)
            {
                var before = GC.GetTotalAllocatedBytes(true);
                var watch = Stopwatch.StartNew();
                view.Redraw();
                await SettleMarkdownAsync(window, editor);
                watch.Stop();
                var bytes = GC.GetTotalAllocatedBytes(true) - before;
                var visible = Descendants<FrameworkElement>(editor).Count(e => e.IsVisible);
                Console.WriteLine($"QuotedPicture,{name},{i},{watch.Elapsed.TotalMilliseconds:F3},{bytes},{visible}");
            }
            Capture(window, Path.Combine(output, name + ".png"));
            var picture = Descendants<MarkdownPicture>(editor).Single();
            var box = (Border)picture.Parent;
            var x = picture.TranslatePoint(default, view).X;
            var frameLeft = box.TranslatePoint(default, view).X;
            void CheckImage()
            {
                var current = Descendants<MarkdownPicture>(editor).Single();
                var frame = (Border)current.Parent;
                var left = current.TranslatePoint(default, frame).X;
                if (Math.Abs(current.ActualWidth - Math.Min(536, frame.ActualWidth)) > 1 ||
                    Math.Abs(2 * left + current.ActualWidth - frame.ActualWidth) > 2 ||
                    Math.Abs(current.TranslatePoint(default, view).X - x) > 1 ||
                    frame.TranslatePoint(default, view).X < 30)
                    throw new Exception($"Quoted picture width={current.ActualWidth} frame={frame.ActualWidth} left={left} x={x}");
            }
            CheckImage();
            var bitmap = ((Image)picture.Child).Source;
            await MarkdownDragAsync(window, box, picture.TranslatePoint(new Point(30, 20), box), default, null);
            await SettleMarkdownAsync(window, editor);
            await WaitForMarkdownAssetsAsync(window, editor);
            Capture(window, Path.Combine(output, name + "-active.png"));
            CheckImage();
            var line = view.GetOrConstructVisualLine(editor.Document.GetLineByNumber(5));
            if (editor.SelectedText != "进度图" || line.TextLines.Count < 2 || line.TextLines[0].Height > 40)
                throw new Exception($"Quoted image selection '{editor.SelectedText}', height {line.TextLines[0].Height}");
            editor.TextArea.PerformTextInput("更新");
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != source.Replace("进度图", "更新") ||
                Descendants<MarkdownPicture>(editor).Single().Child is not Image loaded ||
                loaded.Source != bitmap || loaded.ToolTip as string != "更新") throw new Exception("Quoted image edit");
            editor.Undo();
            editor.CaretOffset = 0;
            await SettleMarkdownAsync(window, editor);
            CheckImage();
            if (editor.Text != source) throw new Exception("Quoted image undo");

            var originalWidth = editor.MaxWidth;
            try
            {
                editor.MaxWidth = 780;
                await SettleMarkdownAsync(window, editor);
                var before = GC.GetTotalAllocatedBytes(true);
                var watch = Stopwatch.StartNew();
                editor.MaxWidth = 470;
                await SettleMarkdownAsync(window, editor);
                watch.Stop();
                var bytes = GC.GetTotalAllocatedBytes(true) - before;
                var visible = Descendants<FrameworkElement>(editor).Count(e => e.IsVisible);
                var small = Descendants<MarkdownPicture>(editor).Single();
                Console.WriteLine($"PictureResize,{name},{watch.Elapsed.TotalMilliseconds:F3},{bytes},{visible},{small.ActualWidth:F2}");
                if (small.ActualWidth >= 536 || Math.Abs(small.ActualWidth - ((Border)small.Parent).ActualWidth) > 1 ||
                    Math.Abs(small.ActualHeight - small.ActualWidth * 60 / 536) > 1)
                    throw new Exception($"Quoted image resize {small.RenderSize} frame={((Border)small.Parent).Width} in {editor.ActualWidth} view={view.ActualWidth}");
                Capture(window, Path.Combine(output, name + "-narrow.png"));
                editor.CaretOffset = source.IndexOf("![", StringComparison.Ordinal) + 2;
                await SettleMarkdownAsync(window, editor);
                editor.MaxWidth = 780;
                await SettleMarkdownAsync(window, editor);
                var expanded = Descendants<MarkdownPicture>(editor).Single();
                if (Math.Abs(expanded.ActualWidth - 536) > 1 || editor.Text != source)
                    throw new Exception($"Active image stayed narrow at {expanded.ActualWidth}");
                editor.CaretOffset = 0;
            }
            finally { editor.MaxWidth = originalWidth; }
            await SettleMarkdownAsync(window, editor);
            CheckImage();
            editor.Document.Insert(source.IndexOf("![", StringComparison.Ordinal) + image.Length, " 后文");
            await SettleMarkdownAsync(window, editor);
            await WaitForMarkdownAssetsAsync(window, editor);
            var inline = Descendants<MarkdownPicture>(editor).Single();
            var inlineRow = view.GetOrConstructVisualLine(editor.Document.GetLineByNumber(5));
            var afterImage = view.GetVisualPosition(new ICSharpCode.AvalonEdit.TextViewPosition(
                editor.Document.GetLocation(editor.Text.IndexOf("后文", StringComparison.Ordinal))), VisualYPosition.LineMiddle)
                - view.ScrollOffset;
            var origin = inline.TranslatePoint(default, view);
            if (Math.Abs(inline.ActualWidth - 536) > 1 || inlineRow.TextLines.Count != 1 ||
                Math.Abs(origin.X - frameLeft - 2) > 1 || afterImage.X < origin.X + inline.ActualWidth + 4 ||
                Math.Abs(afterImage.Y - origin.Y - inline.ActualHeight / 2) > 2)
                throw new Exception($"Quoted inline picture at {origin} {inline.RenderSize}, following text at {afterImage}");
            try
            {
                editor.MaxWidth = 400;
                await SettleMarkdownAsync(window, editor);
                var constrained = Descendants<MarkdownPicture>(editor).Single();
                if (constrained.ActualWidth > 321)
                    throw new Exception("Text following a quoted image lost its inline layout");
                if (Math.Abs(constrained.ActualWidth - (view.ActualWidth - frameLeft - 14)) > 1 ||
                    Math.Abs(constrained.ActualHeight - constrained.ActualWidth * 60 / 536) > 1 ||
                    Math.Abs(constrained.TranslatePoint(default, view).X - origin.X) > 1)
                    throw new Exception($"Quoted inline picture did not fit the narrow column: {constrained.RenderSize}");
            }
            finally { editor.MaxWidth = originalWidth; }
            await SettleMarkdownAsync(window, editor);
            editor.Undo();
            await SettleMarkdownAsync(window, editor);
            await WaitForMarkdownAssetsAsync(window, editor);
            CheckImage();
            if (editor.Text != source) throw new Exception("Inline image undo");
        }
    }

    private static async Task CheckBrokenPictureEditingAsync(MainWindow window, string output)
    {
        var file = Path.Combine(output, "repair-image.md");
        WriteMarkdownSampleImage(Path.Combine(output, "small.png"));
        const string source = "Intro\r\n\r\n![chart](mall.png)\r\n\r\nEnd";
        File.WriteAllText(file, source);
        var editor = await OpenMarkdownFixtureAsync(window, file, source);
        var view = editor.TextArea.TextView;
        async Task Ready()
        {
            await SettleMarkdownAsync(window, editor);
            await WaitForMarkdownAssetsAsync(window, editor);
            await SettleMarkdownAsync(window, editor);
        }
        Point At(int offset) => view.GetVisualPosition(new ICSharpCode.AvalonEdit.TextViewPosition(
            editor.Document.GetLocation(offset)), VisualYPosition.LineMiddle) - view.ScrollOffset;
        async Task Click(int offset)
        {
            await MarkdownDragAsync(window, view, At(offset) + new Vector(1, 0), default, null);
            await Ready();
            if (editor.SelectionLength != 0 || editor.CaretOffset != offset)
                throw new Exception($"Image source click expected {offset}, got {editor.CaretOffset}/{editor.SelectionLength}");
        }
        void Verify(string text, bool loaded)
        {
            var picture = Descendants<MarkdownPicture>(view).Single(p => p.IsVisible);
            if (editor.Text != text || (loaded ? picture.Child is not Image { Source: not null } :
                picture.Child is not TextBlock { Text: "无法读取" }))
                throw new Exception($"Wrong image state for {text}, loaded={loaded}");
        }

        Keyboard.Focus(editor.TextArea);
        editor.Select(1, 0);
        editor.ScrollToHome();
        await Ready();
        Verify(source, false);
        var path = source.IndexOf("mall.png", StringComparison.Ordinal);
        var end = At(source.Length).Y;
        Capture(window, Path.Combine(output, "missing-image.png"));
        await Click(path);
        if (Math.Abs(end - At(source.Length).Y) > 1) throw new Exception("Clicking a missing image moved the next paragraph");
        SendUnicodeInput(GetFocus(), 0x0102, 's', 1);
        await Ready();
        var corrected = source.Insert(path, "s");
        Verify(corrected, true);
        await Click(1);
        Verify(corrected, true);
        if (!editor.Undo()) throw new Exception("Image repair did not undo");
        await Ready();
        Verify(source, false);
        if (!editor.Redo()) throw new Exception("Image repair did not redo");
        await Ready();
        Verify(corrected, true);

        foreach (var fragment in new[] { "![chart](mall.png)", "Before ![chart](mall.png) after",
            "> > ![图](mall.png)", "![](very-long-" + new string('a', 180) + "/mall.png)" })
        {
            var text = $"Intro\r\n\r\n{fragment}\r\n\r\nEnd";
            editor.Text = text;
            editor.Select(1, 0);
            editor.ScrollToHome();
            await Ready();
            Verify(text, false);
            var start = text.IndexOf("mall.png", StringComparison.Ordinal);
            if (fragment.Length > 100 && At(start).Y - At(text.IndexOf('!')).Y < 26)
                throw new Exception("Long image destination did not wrap");
            await Click(start + 3);
            var origin = view.GetVisualLine(5)!.VisualTop - view.VerticalOffset;
            double peak = 0;
            void Track(object? sender, EventArgs e)
            {
                if (view.VisualLinesValid && view.GetVisualLine(5) is { } row)
                    peak = Math.Max(peak, Math.Abs(row.VisualTop - view.VerticalOffset - origin));
            }
            view.VisualLinesChanged += Track;
            try
            {
                for (var i = 1; i <= 4; i++)
                {
                    SendUnicodeInput(GetFocus(), 0x0102, 'z', 1);
                    await Ready();
                    Verify(text.Insert(start + 3, new string('z', i)), false);
                }
            }
            finally { view.VisualLinesChanged -= Track; }
            if (peak > 1) throw new Exception($"Image path edit moved the next paragraph by {peak:F3} DIP");
            editor.Select(1, 0);
            await Ready();
            var left = At(start) + new Vector(1, 0);
            await MarkdownDragAsync(window, view, left, At(start + 5) + new Vector(1, 0) - left, null, steps: 4);
            if (editor.SelectedText != "malzz") throw new Exception($"Image path drag selected '{editor.SelectedText}'");
        }
        editor.Text = source;
        editor.Select(1, 0);
        await Ready();
        Console.WriteLine("PASS: missing image source, path hit, repair, exit, undo/redo, wrapping, drag and stable typing.");
    }

    private static void WriteMarkdownSampleImage(string path, int width = 180, int height = 60)
    {
        // Keep the progress-bar fixture identical even without a display device.
        var data = new byte[width * height * 4];
        for (var y = 0; y < height; y++)
        for (var x = 0; x < width; x++)
        {
            var color = y is < 24 or >= 36 || x < 12 || x >= width - 12 ? Colors.AliceBlue
                : x < 122 ? Colors.SteelBlue : Colors.LightSteelBlue;
            var offset = (y * width + x) * 4;
            data[offset] = color.B;
            data[offset + 1] = color.G;
            data[offset + 2] = color.R;
            data[offset + 3] = color.A;
        }
        var target = BitmapSource.Create(width, height, 96, 96, PixelFormats.Bgra32, null, data, width * 4);
        var encoder = new PngBitmapEncoder();
        encoder.Frames.Add(BitmapFrame.Create(target));
        using var stream = File.Create(path);
        encoder.Save(stream);
    }

    private static async Task<LatexEditor> OpenMarkdownFixtureAsync(MainWindow window, string path, string expected)
    {
        await CallAsync(window, "OpenAsync", path);
        var editor = (LatexEditor)window.FindName("Editor");
        // A repeated run can restore another active tab from this same project.
        if (editor.CurrentFilePath != path)
        {
            Console.WriteLine($"Restored {Path.GetFileName(editor.CurrentFilePath)}, selecting {Path.GetFileName(path)}.");
            await CallAsync(window, "OpenExplorerFileAsync", path);
        }
        if (editor.CurrentFilePath != path || editor.Text != expected)
            throw new Exception($"Expected original Markdown fixture {path}, got {editor.CurrentFilePath}");
        window.Activate();
        Keyboard.Focus(editor.TextArea);
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        return editor;
    }

    private static async Task SendMarkdownArrow(MainWindow window, LatexEditor editor, Key key, bool alt = false, bool shift = false, bool control = false)
    {
        var old = new byte[256];
        if (!GetKeyboardState(old)) throw new Exception("Cannot read arrow key state");
        var vk = KeyInterop.VirtualKeyFromKey(key);
        var scan = key switch { Key.Z => 0x2c, Key.Y => 0x15, Key.Back => 0x0e, Key.Delete => 0x53, Key.Enter => 0x1c, Key.Left => 0x4b, Key.Right => 0x4d, Key.Up => 0x48, Key.Down => 0x50, Key.Home => 0x47, Key.End => 0x4f, _ => throw new ArgumentException() };
        var handle = GetFocus();
        try
        {
            var state = new byte[256];
            var data = (scan << 16) | (key is Key.Z or Key.Y ? 1 : 0x01000001);
            state[vk] = 128;
            if (shift) state[0x10] = state[0xa0] = 128;
            if (control) state[0x11] = state[0xa2] = 128;
            if (alt)
            {
                state[0x12] = state[0xa4] = 128;
                data |= 0x20000000;
            }
            if (!SetKeyboardState(state) || !PostMessage(handle, alt ? 0x104u : 0x100u, vk, data)) throw new Exception("Arrow key down failed");
            await SettleMarkdownAsync(window, editor);
            state[vk] = 0;
            if (!SetKeyboardState(state) || !PostMessage(handle, alt ? 0x105u : 0x101u, vk, data | unchecked((int)0xc0000000)))
                throw new Exception("Arrow key up failed");
            await SettleMarkdownAsync(window, editor);
        }
        finally { SetKeyboardState(old); }
    }

    private static async Task CheckImageArrow(MainWindow window, LatexEditor editor, bool right, int offset)
    {
        await SendMarkdownArrow(window, editor, right ? Key.Right : Key.Left);
        if (editor.CaretOffset != offset || editor.SelectionLength != 0)
            throw new Exception($"Arrow at image boundary: {editor.CaretOffset} vs {offset}, right={right}, selection={editor.SelectionLength}, visual={editor.TextArea.Caret.VisualColumn}");
    }

    private static async Task CheckMarkdownImageDropAsync(MainWindow window, LatexEditor editor, string folder, string output)
    {
        var original = editor.Text;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        var view = editor.TextArea.TextView;
        var file = Path.GetFullPath(Path.Combine(folder, "图 [示例] (1) #50%.png"));
        var second = Path.GetFullPath(Path.Combine(folder, "next & item).png"));
        var offset = original.IndexOf("这是一段", StringComparison.Ordinal) + 2;
        var location = editor.Document.GetLocation(offset);
        var point = view.GetVisualPosition(new ICSharpCode.AvalonEdit.TextViewPosition(location), VisualYPosition.LineMiddle) - view.ScrollOffset;
        DragEventArgs Drag(IDataObject data, RoutedEvent routed, DragDropEffects allowed)
        {
            var args = (DragEventArgs)Activator.CreateInstance(typeof(DragEventArgs), BindingFlags.Instance | BindingFlags.NonPublic,
                null, [data, DragDropKeyStates.LeftMouseButton, allowed, view, point], null)!;
            args.RoutedEvent = routed;
            view.RaiseEvent(args);
            return args;
        }
        var files = new DataObject(DataFormats.FileDrop, new[] { file, second });
        var renderers = view.BackgroundRenderers.Count;
        var before = editor.CaretOffset;
        var over = Drag(files, DragDrop.PreviewDragOverEvent, DragDropEffects.Copy);
        await SettleMarkdownAsync(window, editor);
        Capture(window, Path.Combine(output, "picture-hover.png"));
        if (view.BackgroundRenderers.Count != renderers + 1 || editor.CaretOffset != before)
            throw new Exception("Image insertion marker moved the caret or did not appear");
        Drag(files, DragDrop.PreviewDragLeaveEvent, DragDropEffects.Copy);
        if (view.BackgroundRenderers.Count != renderers || editor.CaretOffset != before)
            throw new Exception("Leaving the document did not release the image insertion marker");
        if (!over.Handled || over.Effects != DragDropEffects.Copy || editor.Text != original)
            throw new Exception($"Image drag preview mismatch {over.Handled} {over.Effects} at {point}");
        if (Drag(files, DragDrop.PreviewDropEvent, DragDropEffects.Move).Effects != DragDropEffects.None || editor.Text != original)
            throw new Exception("Image reference must never move the original");
        var drop = Drag(files, DragDrop.PreviewDropEvent, DragDropEffects.Copy);
        await SettleMarkdownAsync(window, editor);
        var root = new Uri(Path.GetFullPath(folder) + Path.DirectorySeparatorChar).AbsoluteUri
            .Replace("(", "%28").Replace(")", "%29").Replace("[", "%5B").Replace("]", "%5D").Replace("&", "%26");
        var first = "![图 &#91;示例&#93; (1) #50%](" + root + Uri.EscapeDataString(Path.GetFileName(file)) + ")";
        var next = "![next &amp; item)](" + root + "next%20%26%20item%29.png)";
        var single = original.Insert(offset, first);
        var end = single.IndexOf("\r\n", offset, StringComparison.Ordinal);
        var expected = single.Insert(end, "\r\n\r\n" + next);
        if (!drop.Handled || editor.Text != expected || editor.CaretOffset != end + 4 + next.Length - 1)
            throw new Exception($"Image reference insertion mismatch {editor.CaretOffset} at {point}: {editor.Text}");
        editor.CaretOffset = 0;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        await WaitForMarkdownAssetsAsync(window, editor);
        var images = Descendants<MarkdownPicture>(editor).Select(p => p.Child).OfType<Image>().Where(i => i.Source != null).ToArray();
        if (!images.Any(i => i.ToolTip as string == "图 [示例] (1) #50%") || !images.Any(i => i.ToolTip as string == "next & item)"))
            throw new Exception($"Dropped image not rendered: {string.Join(",", images.Select(i => i.ToolTip))}");
        File.WriteAllText(Path.Combine(output, "picture-drop.md"), editor.Text);
        Capture(window, Path.Combine(output, "picture-drop.png"));
        var lastImage = end + 4 + next.Length;
        editor.CaretOffset = lastImage - 1;
        await SettleMarkdownAsync(window, editor);
        await CheckImageArrow(window, editor, true, lastImage);
        await SendMarkdownArrow(window, editor, Key.Right, shift: true);
        if (editor.SelectedText != "\r\n" || editor.CaretOffset != lastImage + 2)
            throw new Exception($"Selection stopped at preview: {editor.CaretOffset} vs {lastImage + 2}, length {editor.SelectionLength}");
        await SendMarkdownArrow(window, editor, Key.Left, shift: true);
        if (editor.SelectionLength != 0 || editor.CaretOffset != lastImage)
            throw new Exception("Shift+Left did not return to the image source");
        await CheckImageArrow(window, editor, true, lastImage + 4);
        await CheckImageArrow(window, editor, false, lastImage);
        await CheckImageArrow(window, editor, false, lastImage - 1);
        async Task VerticalArrow(bool down, int targetLine)
        {
            await SendMarkdownArrow(window, editor, down ? Key.Down : Key.Up);
            if (editor.TextArea.Caret.Line != targetLine)
                throw new Exception($"Vertical arrow at picture expected {targetLine}, got {editor.TextArea.Caret.Line}");
        }
        var imageLine = editor.Document.GetLineByOffset(lastImage).LineNumber;
        await VerticalArrow(true, imageLine + 2);
        await VerticalArrow(false, imageLine);
        await WaitForMarkdownAssetsAsync(window, editor);
        var imageVisual = view.GetOrConstructVisualLine(editor.Document.GetLineByNumber(imageLine));
        if (imageVisual.TextLines.Count > 2)
        {
            editor.CaretOffset = lastImage - 1;
            await SettleMarkdownAsync(window, editor);
            var lineEnd = editor.CaretOffset;
            await VerticalArrow(false, imageLine);
            if (editor.CaretOffset >= lineEnd) throw new Exception("Up skipped wrapped image source");
            await VerticalArrow(true, imageLine);
        }
        if (editor.Text != expected) throw new Exception("Crossing an image changed Markdown");
        var formulaEnd = expected.IndexOf("$$" + "\r\n\r\n![", StringComparison.Ordinal) + 2;
        if (formulaEnd < 2) throw new Exception("Missing display formula");
        editor.CaretOffset = formulaEnd - 1;
        await SettleMarkdownAsync(window, editor);
        await CheckImageArrow(window, editor, true, formulaEnd);
        await CheckImageArrow(window, editor, true, formulaEnd + 4);
        await CheckImageArrow(window, editor, false, formulaEnd);
        await CheckImageArrow(window, editor, false, formulaEnd - 1);
        var formulaLine = editor.Document.GetLineByOffset(formulaEnd).LineNumber;
        await VerticalArrow(false, formulaLine - 1);
        await VerticalArrow(true, formulaLine);
        await VerticalArrow(true, formulaLine + 2);
        editor.Undo();
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != single) throw new Exception("First undo did not remove the last picture and its paragraph");
        editor.Undo();
        await SettleMarkdownAsync(window, editor);
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != original) throw new Exception("Image drag changed surrounding text");
        var project = new DataObject(MainWindow.ExplorerDragFormat, file);
        if (Drag(project, DragDrop.PreviewDropEvent, DragDropEffects.Link).Effects != DragDropEffects.Link ||
            editor.Text != single || !File.Exists(file) || !File.Exists(second))
            throw new Exception("Project image reference failed");
        editor.Undo();
        editor.CaretOffset = 0;
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != original) throw new Exception("Project image undo failed");
        editor.TextArea.Focus();
        var data = new DataObject();
        data.SetData(DataFormats.UnicodeText, "fallback");
        var url = new Uri(Path.Combine(folder, "sample.png")).AbsoluteUri;
        data.SetData(DataFormats.Html, "Version:1.0\r\n<html><body><!--StartFragment--><span>" +
            $"<img title='not src=\"bad\"' alt='图 &amp; [甲]' src='{url}'/><IMG SRC=\"{url}\" alt=\"two\">" +
            "</span><!--EndFragment--></body></html>");
        var pair = $"![图 &amp; &#91;甲&#93;]({root}sample.png)![two]({root}sample.png)";
        editor.Select(offset, 2);
        var replaced = original.Remove(offset, 2).Insert(offset, pair);
        if (!ApplicationCommands.Paste.CanExecute(data, editor.TextArea)) throw new Exception("Paste disabled");
        ApplicationCommands.Paste.Execute(data, editor.TextArea);
        if (editor.Text != replaced || editor.CaretOffset != offset + pair.Length)
            throw new Exception($"Paste images over selection failed, focus={Keyboard.FocusedElement}, text={editor.Text[..Math.Min(200, editor.Text.Length)]}");
        editor.CaretOffset = 0;
        await SettleMarkdownAsync(window, editor);
        await WaitForMarkdownAssetsAsync(window, editor);
        var pictures = Descendants<MarkdownPicture>(editor).Select(p => p.Child).OfType<Image>().Where(i => i.Source != null).ToArray();
        if (!pictures.Any(i => i.ToolTip as string == "图 & [甲]") || !pictures.Any(i => i.ToolTip as string == "two"))
            throw new Exception("Pasted HTML lost picture or alt text");
        var left = pictures.Single(i => i.ToolTip as string == "图 & [甲]");
        var right = pictures.Single(i => i.ToolTip as string == "two");
        var distance = right.TranslatePoint(new Point(), editor).X - left.TranslatePoint(new Point(), editor).X - left.ActualWidth;
        if (distance < 4 || distance > 8) throw new Exception($"Adjacent pictures merged or separated by {distance} DIP");
        Capture(window, Path.Combine(output, "picture-paste.png"));
        editor.Undo();
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != original) throw new Exception("One undo must restore replaced text");
        editor.Select(offset, 0);
        if (!editor.PasteMarkdownImage(files) || editor.Text != original.Insert(offset, first + next))
            throw new Exception("Image file paste lost order or encoding");
        editor.Undo();
        await SettleMarkdownAsync(window, editor);
        editor.Select(offset, 1);
        foreach (var html in new[] { $"before<img src='{url}'>", "<img src='https://example.org/test.png'>",
            "<img src='file://server/private/test.png'>", $"<img data-src='{url}'>", $"<img src='{url}'><img src='missing.png'>" })
        {
            data.SetData(DataFormats.Html, html);
            if (editor.PasteMarkdownImage(data) || editor.Text != original || editor.SelectionLength != 1)
                throw new Exception("Mixed or invalid content must preserve ordinary paste");
        }
        var codeOffset = original.IndexOf("inline code", StringComparison.Ordinal) + 1;
        editor.Select(codeOffset, 0);
        if (editor.PasteMarkdownImage(files) || editor.Text != original) throw new Exception("Paste hijacked inline code");
        editor.Select(offset, 0);
        var selectionEnd = original.IndexOf("样例清单", StringComparison.Ordinal) + 4;
        editor.Select(offset, selectionEnd - offset);
        if (!editor.PasteMarkdownImage(files) || editor.Text != original.Remove(offset, selectionEnd - offset).Insert(offset, first + next))
            throw new Exception("Cross-paragraph picture paste failed");
        editor.Undo();
        await SettleMarkdownAsync(window, editor);
        editor.Select(offset, 1);
        var assetDir = Path.Combine(folder, "assets");
        var imageBytes = File.ReadAllBytes(file);
        if (!Directory.Exists(assetDir) && !File.Exists(assetDir))
        {
            using var occupied = new FileStream(assetDir, FileMode.CreateNew, FileAccess.Write, FileShare.Delete, 1, FileOptions.DeleteOnClose);
            var failure = "";
            void Failed(string message) => failure = message;
            editor.MarkdownPasteFailed += Failed;
            try
            {
                if (!editor.PasteMarkdownImage(new DataObject("PNG", new MemoryStream(imageBytes))) || failure == "" ||
                    editor.Text != original || editor.SelectionLength != 1) throw new Exception("Write failure lost selection or failed silently");
            }
            finally { editor.MarkdownPasteFailed -= Failed; }
        }
        editor.Select(offset, 0);
        foreach (var raw in new[] { true, false })
        {
            using var stream = new MemoryStream(imageBytes);
            var bitmap = new PngBitmapDecoder(stream, BitmapCreateOptions.PreservePixelFormat, BitmapCacheOption.OnLoad).Frames[0];
            var clipboard = raw ? new DataObject("PNG", stream) : new DataObject(DataFormats.Bitmap, bitmap);
            if (!ApplicationCommands.Paste.CanExecute(clipboard, editor.TextArea)) throw new Exception("Bitmap paste disabled");
            ApplicationCommands.Paste.Execute(clipboard, editor.TextArea);
            var inserted = editor.Text.Substring(offset, editor.Text.Length - original.Length);
            if (!inserted.StartsWith("![图片](assets/image-", StringComparison.Ordinal) || !inserted.EndsWith(".png)", StringComparison.Ordinal))
                throw new Exception("No portable image reference");
            var pngPath = Path.Combine(folder, inserted[(inserted.IndexOf('(') + 1)..^1]);
            editor.CaretOffset = 0;
            await SettleMarkdownAsync(window, editor);
            await WaitForMarkdownAssetsAsync(window, editor);
            if (!Descendants<MarkdownPicture>(editor).Any(p => p.SourceUri.LocalPath == Path.GetFullPath(pngPath) &&
                p.Child is Image { Source: not null })) throw new Exception("Relative screenshot failed to preview");
            using var saved = File.OpenRead(pngPath);
            var frame = new PngBitmapDecoder(saved, BitmapCreateOptions.PreservePixelFormat, BitmapCacheOption.OnLoad).Frames[0];
            if (frame.PixelWidth != bitmap.PixelWidth || frame.PixelHeight != bitmap.PixelHeight)
                throw new Exception("Saved image dimensions changed");
            editor.Undo();
            if (editor.Text != original || !File.Exists(pngPath)) throw new Exception("Bitmap undo broke asset");
            editor.Redo();
            if (editor.Text != original.Insert(offset, inserted)) throw new Exception("Bitmap redo changed reference");
            editor.Undo();
            await SettleMarkdownAsync(window, editor);
            editor.Select(offset, 0);
        }
        editor.CaretOffset = 0;
        Console.WriteLine("PASS: HTML images, file list, PNG and bitmap paste, selection, fallback, undo and redo.");
        Console.WriteLine("PASS: file and project image drops, position, paths, paragraph, preview and undo.");

        foreach (var nl in new[] { "\r\n", "\n" })
        {
            var tail = nl + "Before" + nl + nl + nl + nl + "![end](sample.png)";
            editor.Document.Insert(original.Length, tail);
            var start = original.Length + tail.IndexOf("![", StringComparison.Ordinal);
            var finish = original.Length + tail.Length;
            editor.CaretOffset = start;
            editor.TextArea.Caret.BringCaretToView();
            await SettleMarkdownAsync(window, editor);
            await CheckImageArrow(window, editor, false, start - nl.Length * 2);
            await CheckImageArrow(window, editor, true, start);
            editor.Select(start + 2, 3);
            await CheckImageArrow(window, editor, false, start + 2);
            editor.CaretOffset = finish - 1;
            await SettleMarkdownAsync(window, editor);
            await CheckImageArrow(window, editor, true, finish);
            await WaitForMarkdownAssetsAsync(window, editor);
            await CheckImageArrow(window, editor, true, finish);
            var last = view.GetOrConstructVisualLine(editor.Document.GetLineByOffset(finish));
            var preview = last.Elements.OfType<InlineObjectElement>().Single();
            var cursor = editor.TextArea.Caret.CalculateCaretRectangle();
            var previewTop = last.GetTextLineVisualYPosition(last.TextLines[^1], VisualYPosition.LineTop);
            Capture(window, Path.Combine(output, "picture-end.png"));
            Console.WriteLine($"Image end: caret Y={cursor.Top:F2}, preview Y={previewTop:F2}");
            if (cursor.Top >= previewTop || editor.TextArea.Caret.VisualColumn > preview.VisualColumn || editor.Text != original + tail)
                throw new Exception($"Caret entered preview at EOF: {editor.TextArea.Caret.VisualColumn} vs {preview.VisualColumn}");
            await CheckImageArrow(window, editor, false, finish - 1);
            editor.Undo();
            editor.CaretOffset = 0;
            editor.ScrollToHome();
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != original) throw new Exception("Image traversal damaged undo");
        }
        Console.WriteLine("PASS: display math and image traversal, label selection, extra blank, EOF and undo.");
    }

    private static async Task CheckSelectedProseAsync(MainWindow window, LatexEditor editor, string output)
    {
        var area = editor.TextArea;
        async Task Select(string text, string target, bool backwards)
        {
            editor.Text = text;
            Keyboard.Focus(area);
            var left = text.IndexOf(target, StringComparison.Ordinal);
            var right = left + target.Length;
            area.Caret.Offset = backwards ? left : right;
            area.Selection = ICSharpCode.AvalonEdit.Editing.Selection.Create(area, backwards ? right : left, area.Caret.Offset);
            await SettleMarkdownAsync(window, editor);
            if (!area.IsKeyboardFocused || editor.SelectedText != target) throw new Exception("Missing Markdown selection");
        }
        async Task Undo(string text)
        {
            if (!editor.Undo() || editor.Text != text) throw new Exception("Selected prose did not undo as one edit");
            await SettleMarkdownAsync(window, editor);
        }
        foreach (var nl in new[] { "\r\n", "\n" })
        {
            var source = "甲乙丙丁" + nl + nl + "后文";
            await Select(source, "乙丙", nl.Length == 1);
            await SendMarkdownArrow(window, editor, Key.Enter);
            if (editor.Text != "甲" + nl + nl + "丁" + nl + nl + "后文" ||
                editor.SelectionLength != 0 || editor.CaretOffset != 1 + 2 * nl.Length)
                throw new Exception("Selection Enter did not create a paragraph: " + editor.Text);
            Capture(window, Path.Combine(output, "selection-enter.png"));
            await Undo(source);
        }
        foreach (var pair in new[] { "()", "[]", "{}", "\"\"", "''" })
        {
            const string source = "甲中文 text 乙";
            var backwards = pair[0] is '[' or '\'';
            await Select(source, "中文 text", backwards);
            SendUnicodeInput(GetFocus(), 0x0102, pair[0], 1);
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != "甲" + pair[0] + "中文 text" + pair[1] + " 乙" ||
                editor.SelectedText != "中文 text" || editor.CaretOffset != (backwards ? 2 : 9))
                throw new Exception($"Pair {pair}: {editor.Text} [{editor.SelectedText}] at {editor.CaretOffset}");
            if (pair == "()") Capture(window, Path.Combine(output, "selection-wrap.png"));
            await Undo(source);
        }
        foreach (var source in new[] { "甲 `abc` 乙", "甲 $abc$ 乙", "甲 [abc](intro.md) 乙", "甲 [示例](abc) 乙" })
        {
            await Select(source, "abc", false);
            SendUnicodeInput(GetFocus(), 0x0102, '(', 1);
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != source.Replace("abc", "(")) throw new Exception("Unexpected pairing in " + source);
            await Undo(source);
        }
        Console.WriteLine("PASS: Enter over a prose selection, wrapping in either direction, inline source edits and undo.");
    }

    private static async Task CheckInlineClickAsync(MainWindow window, LatexEditor editor, string output)
    {
        const string prefix = "Intro\r\n\r\n";
        var area = editor.TextArea;
        var view = area.TextView;
        Point At(int column) => view.GetVisualPosition(new ICSharpCode.AvalonEdit.TextViewPosition(3, column + 1),
            VisualYPosition.LineMiddle) - view.ScrollOffset;
        async Task Click(string marked, bool right, bool open = false, bool twice = false)
        {
            var expected = prefix.Length + marked.IndexOf('|');
            var row = marked.Replace("|", "");
            var source = prefix + row + "\r\n\r\nEnd";
            var first = row.IndexOf("Alpha", StringComparison.Ordinal);
            editor.Text = source;
            Keyboard.Focus(area);
            editor.Select(open ? prefix.Length + first + 2 : 1, 0);
            editor.ScrollToHome();
            await SettleMarkdownAsync(window, editor);
            var column = first + (right ? 4 : 0);
            var width = At(column + 1).X - At(column).X;
            if (width <= 0) throw new Exception($"Missing glyph in {marked}");
            var point = At(column) + new Vector(width * (right ? .78 : .22), 0);
            SourceLocation? reported = null;
            void Observe(object? sender, SourceLocation location) => reported = location;
            editor.CursorLocationChanged += Observe;
            try
            {
                await MarkdownDragAsync(window, view, point, default, null);
                await SettleMarkdownAsync(window, editor);
            }
            finally { editor.CursorLocationChanged -= Observe; }
            if (reported == null || reported != editor.CurrentLocation)
                throw new Exception($"Stale reported column after click in {marked}: {reported}");
            if (!area.IsKeyboardFocused || editor.SelectionLength != 0 || editor.CaretOffset != expected)
                throw new Exception($"Click in {marked} (open={open}) landed at {editor.CaretOffset - prefix.Length}");
            if (row.StartsWith("[**", StringComparison.Ordinal))
                Capture(window, Path.Combine(output, "nested-link-click.png"));
            var edited = source.Insert(expected, "Z");
            if (twice)
            {
                await MarkdownDragAsync(window, view, point, default, null);
                await SettleMarkdownAsync(window, editor);
                if (editor.SelectedText != "Alpha" || editor.SelectionStart != prefix.Length + first)
                    throw new Exception($"Double click in {marked} selected [{editor.SelectedText}]");
                edited = source.Replace("Alpha", "Z");
            }
            SendUnicodeInput(GetFocus(), 0x0102, 'Z', 1);
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != edited || !editor.Undo() || editor.Text != source)
                throw new Exception($"Typing or undo at {marked} changed the surrounding markup");
            await SettleMarkdownAsync(window, editor);
        }

        await Click("A |`Alpha` B", false);
        await Click("A [Alpha](demo.md)| B", true);
        await Click("|**Alpha**", false);
        await Click("[**Alpha**](demo.md)|", true);
        await Click("A [Beta](demo.md)|[Alpha](next.md) B", false);
        await Click("A **Alpha**|`next` B", true);
        await Click("A `|Alpha` B", false, open: true);
        await Click("A [Alpha|](demo.md) B", true, open: true);
        await Click("## |Alpha", false);
        await Click("A [**Alpha**](demo.md)| B", true, twice: true);
        await Click("A |__Alpha__ B", false, twice: true);
        await Click("A [Alpha](demo.md)| B", true, twice: true);
        Console.WriteLine("PASS: single and double clicks on inline edges, adjacent links, headings, typing and undo.");

        async Task SelectWord(string row, string word, int index, double fraction, bool open = false)
        {
            var source = prefix + row + "\r\n\r\nEnd";
            var first = row.IndexOf(word, StringComparison.Ordinal);
            editor.Text = source;
            editor.Select(1, 0);
            editor.ScrollToHome();
            Keyboard.Focus(area);
            await SettleMarkdownAsync(window, editor);
            // Start away from the target to reset the native click count.
            await MarkdownDragAsync(window, view, view.GetVisualPosition(
                new ICSharpCode.AvalonEdit.TextViewPosition(1, 2), VisualYPosition.LineMiddle) - view.ScrollOffset, default, null);
            if (open) editor.Select(prefix.Length + first + 1, 0);
            await SettleMarkdownAsync(window, editor);
            var column = first + index;
            var width = At(column + 1).X - At(column).X;
            if (width <= 0) throw new Exception($"Missing character in {row}");
            var point = At(column) + new Vector(width * fraction, 0);
            await MarkdownDragAsync(window, view, point, default, null);
            await SettleMarkdownAsync(window, editor);
            if (editor.SelectionLength != 0) throw new Exception($"Unexpected single-click selection in {row}");
            string? held = null, releasing = null;
            var reports = new List<SourceLocation>();
            void Press(object sender, MouseButtonEventArgs e) => held = editor.SelectedText;
            void Release(object sender, MouseButtonEventArgs e) => releasing = editor.SelectedText;
            void Observe(object? sender, SourceLocation location) => reports.Add(location);
            area.AddHandler(Mouse.MouseDownEvent, new MouseButtonEventHandler(Press), true);
            area.AddHandler(Mouse.PreviewMouseUpEvent, new MouseButtonEventHandler(Release), true);
            editor.CursorLocationChanged += Observe;
            try
            {
                await MarkdownDragAsync(window, view, point, new Vector(1, 0), null);
                await SettleMarkdownAsync(window, editor);
            }
            finally
            {
                area.RemoveHandler(Mouse.MouseDownEvent, new MouseButtonEventHandler(Press));
                area.RemoveHandler(Mouse.PreviewMouseUpEvent, new MouseButtonEventHandler(Release));
                editor.CursorLocationChanged -= Observe;
            }
            if (held != word || releasing != word || reports.Any(location => location != editor.CurrentLocation))
                throw new Exception($"Transient selection or stale column in {row}: [{held}] to [{releasing}], {string.Join(", ", reports)}");
            if (editor.SelectedText != word || editor.SelectionStart != prefix.Length + first || !area.IsKeyboardFocused)
                throw new Exception($"Double click in {row} selected [{editor.SelectedText}] instead of {word}");
            if (row.Contains("next.md")) Capture(window, Path.Combine(output, "word-between-links.png"));
            SendUnicodeInput(GetFocus(), 0x0102, 'Z', 1);
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != source.Remove(prefix.Length + first, word.Length).Insert(prefix.Length + first, "Z") ||
                !editor.Undo() || editor.Text != source)
                throw new Exception($"Word replacement or undo changed surrounding text in {row}");
            await SettleMarkdownAsync(window, editor);
        }

        // A word step includes the following space even if the first
        // character spans two UTF-16 code units.
        if (MarkdownWordBreaks.Step("🙂 词", 0, false) != 3 || MarkdownWordBreaks.Step("🙂 词", 3, true) != 0 ||
            MarkdownWordBreaks.At("🙂 词", 0) != (0, 2) || MarkdownWordBreaks.At("🙂 词", 1) != (0, 2))
            throw new Exception("Supplementary character changed the word boundary");
        await SelectWord("请检查公式编号", "公式", 1, .30);
        await SelectWord("修改Markdown文档", "Markdown", 4, .30);
        await SelectWord("前面有两个变量 B", "变量", 0, .30);
        await SelectWord("甲**检查公式编号**乙", "检查", 0, .22);
        await SelectWord("甲`检查公式编号`乙", "公式", 0, .30);
        await SelectWord("甲[另见](a.md)[检查公式编号](b.md)[下文](next.md)乙", "编号", 1, .78);
        await SelectWord("甲[**检查公式编号**](demo.md)乙", "公式", 1, .30, open: true);
        await SelectWord("> 请检查公式编号", "公式", 0, .30);
        Console.WriteLine("PASS: Chinese and mixed-script double clicks, link edges, expanded markup, replacement and undo.");
    }

    private static async Task CheckProsePairsAsync(MainWindow window, LatexEditor editor, string output)
    {
        async Task Place(string marked)
        {
            var offset = marked.IndexOf('|');
            editor.Text = marked.Remove(offset, 1);
            editor.Select(offset, 0);
            editor.CaretOffset = offset;
            Keyboard.Focus(editor.TextArea);
            await SettleMarkdownAsync(window, editor);
            if (!editor.TextArea.IsKeyboardFocused) throw new Exception("No focus for bracket input");
            Check(marked);
        }
        void Check(string expected)
        {
            var actual = editor.Text.Insert(editor.CaretOffset, "|");
            if (actual != expected || editor.SelectionLength != 0)
                throw new Exception($"Prose bracket input expected {expected}, got {actual}, selection {editor.SelectionLength}");
        }
        async Task Type(string text)
        {
            foreach (var c in text)
            {
                SendUnicodeInput(GetFocus(), 0x0102, c, 1);
                await SettleMarkdownAsync(window, editor);
            }
        }
        async Task Undo(string expected)
        {
            if (!editor.Undo() || editor.Text != expected) throw new Exception("Undo after pairing: " + editor.Text);
            await SettleMarkdownAsync(window, editor);
        }
        foreach (var pair in new[] { "()", "[]", "{}" })
        {
            await Place("甲| 乙");
            await Type(pair[..1]);
            Check("甲" + pair[0] + "|" + pair[1] + " 乙");
            if (pair == "()") Capture(window, Path.Combine(output, "prose-pair.png"));
            await SendMarkdownArrow(window, editor, Key.Back);
            Check("甲| 乙");
            await Undo("甲" + pair + " 乙");
            await Undo("甲 乙");
            await Place("Ab|");
            await Type(pair);
            Check("Ab" + pair + "|");
            await Undo("Ab");
        }
        await Place("Ab(|)");
        await SendMarkdownArrow(window, editor, Key.Delete);
        Check("Ab(|");
        await Undo("Ab()");
        await Place("Ab|");
        await Type("((x))");
        Check("Ab((x))|");
        await Place("甲|\r\n\r\n乙");
        await Type("[x](x)");
        Check("甲[x](x)|\r\n\r\n乙");
        foreach (var prefix in new[] { "- 正文", "- " })
        {
            await Place(prefix + "|");
            await Type("[x](x)");
            Check(prefix + "[x](x)|");
        }
        const string tasks = "- 正文[x](x)\n- [x] done\n- [x](x) test\n- 正文[x]";
        var markers = MarkdownDocumentLayout.Parse(tasks).Inlines.ToArray();
        if (markers.Count(m => m.Kind == MarkdownInlineKind.Task) != 1 ||
            markers.Count(m => m.Kind == MarkdownInlineKind.Link) != 2)
            throw new Exception("List links and task markers were confused");
        await Place(tasks + "\n\n后文|");
        Capture(window, Path.Combine(output, "list-task-links.png"));
        await Place("首段\n\n|");
        await Type("(");
        Check("首段\n\n(|)");
        foreach (var (marked, input, result) in new[] { (@"A\|", "(", @"A\(|\)"), (@"\|", "[", @"\[|\]") })
        {
            await Place(marked);
            await Type(input);
            Check(result);
            await Undo(marked.Replace("|", ""));
        }
        foreach (var (marked, input) in new[]
        {
            ("A|b", "("), ("甲|，乙", "["), ("A|", "'"), ("A|", "\""),
            (@"A\\|", "("), (@"\\|", "["), ("甲 `a| b` 乙", "("),
            ("甲 $a| + b$ 乙", "("), ("甲 [a| b](x) 乙", "("), ("甲 [x](a|) 乙", "("),
            ("```cs\nx| \n```", "(")
        })
        {
            await Place(marked);
            await Type(input);
            Check(marked.Replace("|", input + "|"));
            await Undo(marked.Replace("|", ""));
        }
        // Deliver the next character before background paragraph parsing can
        // finish. Compare the entire source, including the untouched tail.
        var tail = string.Concat(Enumerable.Repeat("\r\n\r\n后文 " + new string('x', 90), 180));
        foreach (var prefix in new[] { "正文", "- 正文", "> 正文", "# 正文", "正文\r\n续行" })
        foreach (var keys in new[] { "((x))", "[x](x)", "![a](a.png)", @"\(x\)" })
        {
            await Place(prefix + "|" + tail);
            var handle = GetFocus();
            foreach (var c in keys) SendUnicodeInput(handle, 0x0102, c, 1);
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != prefix + keys + tail || editor.CaretOffset != prefix.Length + keys.Length)
                throw new Exception($"Rapid input after {prefix}: {keys} at {editor.CaretOffset}, got {editor.Text[..32]}");
        }
        Console.WriteLine("PASS: empty prose pairs, skip, Backspace, Delete, URL entry, escapes, code, math, rapid input and undo.");
    }

    private static async Task CheckInlineBreaksAsync(MainWindow window, LatexEditor editor, string output)
    {
        var area = editor.TextArea;
        // Bars mark the caret or the two selection boundaries.
        async Task Check(string before, string after, bool backwards = false, string nl = "\r\n", bool soft = false)
        {
            var first = before.IndexOf('|');
            var last = Math.Max(first, before.LastIndexOf('|') - 1);
            var source = before.Replace("|", "") + nl + nl + "尾段";
            var result = after.Replace("\n", nl) + nl + nl + "尾段";
            var caret = result.IndexOf('|');
            var split = result.Remove(caret, 1);
            editor.Text = source;
            Keyboard.Focus(area);
            area.Caret.Offset = backwards ? first : last;
            area.Selection = ICSharpCode.AvalonEdit.Editing.Selection.Create(area, backwards ? last : first, area.Caret.Offset);
            await SettleMarkdownAsync(window, editor);
            if (!area.IsKeyboardFocused || editor.SelectedText != source[first..last]) throw new Exception("Inline selection lost");
            await SendMarkdownArrow(window, editor, Key.Enter, shift: soft);
            if (editor.Text != split || editor.SelectionLength != 0 || editor.CaretOffset != caret)
                throw new Exception($"Inline Enter {before} gave {editor.Text} at {editor.CaretOffset}, expected {result}");
            if (before == "甲 `be|ta` 乙") Capture(window, Path.Combine(output, "inline-code-enter.png"));
            SendUnicodeInput(GetFocus(), 0x0102, 'Z', 1);
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != split.Insert(caret, "Z") || !editor.Undo() || editor.Text != split ||
                !editor.Undo() || editor.Text != source)
                throw new Exception("Typing or undo after splitting inline content failed for " + before);
            await SettleMarkdownAsync(window, editor);
        }

        foreach (var backwards in new[] { false, true })
        {
            var nl = backwards ? "\n" : "\r\n";
            foreach (var item in new[] { "$p+q$", "$$p+q$$", @"\(p+q\)", @"\[p+q\]", "`beta`",
                "[link](demo.md)", "**bold**", "*text*", "~~cross~~", "![pic](missing.png)",
                "$p+q$ 和 `code`、[link](demo.md)", "**a `code` b**" })
                await Check($"Alp|ha {item} Br|avo", "Alp\n\n|avo", backwards, nl);
            await Check("**Alp|ha $x$ Br|avo**", "**Alp**\n\n**|avo**", backwards, nl);
            await Check("*Alp|ha Br|avo*", "*Alp*\n\n*|avo*", backwards, nl);
            await Check("~~Alp|ha Br|avo~~", "~~Alp~~\n\n~~|avo~~", backwards, nl);
            await Check("<u>Alp|ha Br|avo</u>", "<u>Alp</u>\n\n<u>|avo</u>", backwards, nl);
            await Check("**Alp|ha** [Br|avo](demo.md)", "**Alp\n\n|avo](demo.md)", backwards, nl);
            await Check("Alp|ha `Br|avo`", "Alp\n\n|avo`", backwards, nl);
        }
        await Check("甲 **ab|cd** 乙", "甲 **ab**\n\n**|cd** 乙");
        await Check("甲 **ab|cd** 乙", "甲 **ab**\n|**cd** 乙", soft: true);
        await Check("> *ab|cd*", "> *ab*\n> |*cd*", soft: true);
        await Check("- `ab|cd`", "- `ab`\n  |`cd`", soft: true);
        await Check("甲 `ab|`", "甲 `ab`\n|", soft: true);
        await Check("~~ab|cd~~", "~~ab~~\n|~~cd~~", soft: true);
        await Check("<u>ab|cd</u>", "<u>ab</u>\n|<u>cd</u>", soft: true);
        await Check("## ab|cd", "## ab\n\n## |cd", soft: true);
        await Check("[ab|cd](demo.md)", "[ab](demo.md)\n|[cd](demo.md)", soft: true);
        await Check("A `a|bc|d` B", "A `a`\n|`d` B", backwards: true, soft: true);
        foreach (var (open, close) in new[] { ("$", "$"), ("$$", "$$"), (@"\(", @"\)"), (@"\[", @"\]") })
        {
            await Check($"A {open}|p+q|{close} B", $"A {open}\n\n|{close} B");
            var source = $"A {open}p+q{close} B\r\n\r\n尾段";
            foreach (var onBody in new[] { true, false })
            {
                editor.Text = source;
                Keyboard.Focus(area);
                var start = 2 + open.Length + (onBody ? 0 : 3);
                var length = onBody ? 3 : 0;
                editor.Select(start, length);
                await SettleMarkdownAsync(window, editor);
                var tab = CreateKey(window, Key.Tab, Keyboard.PreviewKeyDownEvent);
                area.RaiseEvent(tab);
                await SettleMarkdownAsync(window, editor);
                var inserted = source.Remove(start, length).Insert(start, "\t");
                if (!tab.Handled || editor.Text != inserted || editor.CaretOffset != start + 1 ||
                    editor.SelectionLength != 0 || !area.IsKeyboardFocused)
                    throw new Exception($"Tab inside {open} lost its source position");
                SendUnicodeInput(GetFocus(), 0x0102, 'Z', 1);
                await SettleMarkdownAsync(window, editor);
                if (editor.Text != inserted.Insert(start + 1, "Z") || !editor.Undo() || editor.Text != inserted ||
                    !editor.Undo() || editor.Text != source) throw new Exception($"Tab undo failed in {open}");
            }
        }
        await Check("甲 `be|ta` 乙", "甲 `be`\n\n`|ta` 乙");
        await Check("`be|ta`", "`be`\n\n`|ta`", nl: "\n");
        await Check("A `|beta` B", "A \n\n|`beta` B");
        await Check("A `beta|` B", "A `beta`\n\n| B");
        await Check("A `|beta|` B", "A \n\n| B", backwards: true);
        await Check("A `|be|ta` B", "A \n\n`|ta` B");
        await Check("A `be|ta|` B", "A `be`\n\n| B");
        foreach (var backwards in new[] { false, true })
            await Check("A `b|et|a` B", "A `b`\n\n`|a` B", backwards);
        await Check("甲 ``ab|`cd`` 乙", "甲 ``ab``\n\n`` |`cd `` 乙");
        await Check("甲 ``ab`|cd`` 乙", "甲 `` ab` ``\n\n``|cd`` 乙");
        await Check("A **`be|ta`** B", "A **`be`**\n\n**`|ta`** B");
        await Check("A [`be|ta`](demo.md) B", "A [`be`](demo.md)\n\n[`|ta`](demo.md) B");
        await Check("> > 甲 `be|ta`", "> > 甲 `be`\n> >\n> > `|ta`");
        await Check("9. A `be|ta`", "9. A `be`\n10. `|ta`");
        await Check("> - [x] A `b|et|a`", "> - [x] A `b`\n> - [ ] `|a`", backwards: true);
        var tail = "\r\n\r\n" + new string('春', 16300);
        const string row = "> - [x] A **`beta`** B";
        editor.Text = row + tail;
        Keyboard.Focus(area);
        editor.Select(row.IndexOf("ta", StringComparison.Ordinal), 0);
        await SettleMarkdownAsync(window, editor);
        // Keep the keystrokes together while the new layout is still pending.
        SendUnicodeInput(GetFocus(), 0x0102, 'K', 1);
        await SendMarkdownArrow(window, editor, Key.Enter);
        const string head = "> - [x] A **`beK`**\r\n> - [ ] **`";
        if (editor.Text != head + "ta`** B" + tail || editor.CaretOffset != head.Length)
            throw new Exception("Fast inline code Enter used stale positions: " + editor.Text[..50]);
        Console.WriteLine("PASS: inline code Enter, delimiters, selection, wrappers, quotes, lists, input and undo.");

        await Check("A [li|nk](demo.md) B", "A [li](demo.md)\n\n[|nk](demo.md) B", nl: "\n");
        await Check("A [|link](demo.md) B", "A \n\n[|link](demo.md) B");
        await Check("A [link|](demo.md) B", "A [link](demo.md)\n\n[|](demo.md) B");
        await Check("A [|link|](demo.md) B", "A \n\n[|](demo.md) B", backwards: true);
        foreach (var backwards in new[] { false, true })
            await Check("A [l|in|k](demo.md) B", "A [l](demo.md)\n\n[|k](demo.md) B", backwards);
        await Check("A [li|nk]() B", "A [li]()\n\n[|nk]() B");
        await Check("A [link](de|mo.md) B", "A [link](demo.md)\n\n| B");
        await Check("A [link](de|mo|.md) B", "A [link](de.md)\n\n| B", backwards: true);
        await Check("A [link](|demo.md|) B", "A [link]()\n\n| B");
        await Check("[a\\|]b](#local)", "[a](#local)\n\n[|\\]b](#local)");
        await Check("[**li|nk**](x.md)", "[**li**](x.md)\n\n[**|nk**](x.md)");
        await Check("> - [x] [li|nk](#local)", "> - [x] [li](#local)\n> - [ ] [|nk](#local)");
        await Check("A [li|nk](<a b.md> \"T\")", "A [li](<a b.md> \"T\")\n\n[|nk](<a b.md> \"T\")");
        await Check("[li|nk][ref]\n\n[ref]: demo.md", "[li][ref]\n\n[|nk][ref]\n\n[ref]: demo.md", nl: "\n");
        await Check("[re|f][]\n\n[ref]: demo.md", "[re][ref]\n\n[|f][ref]\n\n[ref]: demo.md", nl: "\n");
        const string linkRow = "> - [x] A **[link](demo.md)** B";
        editor.Text = linkRow + tail;
        editor.Select(linkRow.IndexOf("nk", StringComparison.Ordinal), 0);
        await SettleMarkdownAsync(window, editor);
        SendUnicodeInput(GetFocus(), 0x0102, 'K', 1);
        await SendMarkdownArrow(window, editor, Key.Enter);
        const string left = "> - [x] A **[liK](demo.md)**\r\n> - [ ] **[";
        if (editor.Text != left + "nk](demo.md)** B" + tail || editor.CaretOffset != left.Length)
            throw new Exception("Fast link Enter used stale positions: " + editor.Text[..65]);
        Console.WriteLine("PASS: link labels, destinations, references, selection, nesting, rapid input and undo.");
    }

    private static async Task CheckParagraphGapsAsync(MainWindow window, LatexEditor editor, string output)
    {
        var original = editor.Text;
        await CheckSelectedProseAsync(window, editor, output);
        await CheckInlineClickAsync(window, editor, output);
        await CheckInlineBreaksAsync(window, editor, output);
        await CheckSoftBreaksAsync(window, editor, output);
        await CheckProsePairsAsync(window, editor, output);
        var view = editor.TextArea.TextView;
        foreach (var nl in new[] { "\r\n", "\n" })
        {
            for (int count = 1; count <= 5; count++)
            {
                var source = "甲" + string.Concat(Enumerable.Repeat(nl, count + 1)) + "乙";
                editor.Text = source;
                editor.CaretOffset = 1;
                await SettleMarkdownAsync(window, editor);
                var lines = Enumerable.Range(3, Math.Max(0, count - 2)).Append(count + 2).ToArray();
                foreach (var number in lines)
                {
                    await SendMarkdownArrow(window, editor, Key.Right);
                    if (editor.CaretOffset != editor.Document.GetLineByNumber(number).Offset)
                        throw new Exception($"Right arrow crossed {count} blanks to {editor.TextArea.Caret.Line}, expected {number}");
                }
                foreach (var number in lines.SkipLast(1).Reverse().Append(1))
                {
                    await SendMarkdownArrow(window, editor, Key.Left);
                    if (editor.CaretOffset != editor.Document.GetLineByNumber(number).EndOffset)
                        throw new Exception($"Left arrow crossed {count} blanks to {editor.TextArea.Caret.Line}, expected {number}");
                }
                for (int i = 1; i <= count; i++)
                {
                    var pos = new ICSharpCode.AvalonEdit.TextViewPosition(i + 1, 1);
                    var point = view.GetVisualPosition(pos, VisualYPosition.LineMiddle) - view.ScrollOffset;
                    await MarkdownDragAsync(window, view, point + new Vector(30, 0), default, null);
                    await SettleMarkdownAsync(window, editor);
                    var expected = i == 1 ? 1 : i == count ? count + 2 : i + 1;
                    if (editor.TextArea.Caret.Line != expected || editor.Text != source)
                        throw new Exception($"Click {i}/{count} landed at {editor.TextArea.Caret.Line}, expected {expected}");
                    if (i > 1 && i < count)
                    {
                        var offset = editor.Document.GetLineByNumber(i + 1).Offset;
                        for (var pass = 0; pass < 2; pass++)
                        {
                            RevisionShortcut(window, editor.TextArea, Key.Oem2);
                            await SettleMarkdownAsync(window, editor);
                            if (editor.CaretOffset != offset || editor.IsMarkdownSourceMode != (pass == 0))
                                throw new Exception($"Empty paragraph {i}/{count}, source={editor.IsMarkdownSourceMode}, {editor.CaretOffset} vs {offset}");
                        }
                        editor.TextArea.PerformTextInput("新");
                        if (editor.Text != source.Insert(offset, "新")) throw new Exception("Wrong empty paragraph changed");
                        editor.Undo();
                        await SettleMarkdownAsync(window, editor);
                    }
                }
            }
            foreach (var blanks in new[] { 2, 3, 4 })
            {
                editor.Text = "甲" + string.Concat(Enumerable.Repeat(nl, blanks + 1)) + "乙";
                editor.CaretOffset = 1;
                await SettleMarkdownAsync(window, editor);
                editor.TextArea.RaiseEvent(CreateKey(window, Key.Enter, Keyboard.PreviewKeyDownEvent));
                await SettleMarkdownAsync(window, editor);
                if (editor.TextArea.Caret.Line != 3 || editor.Document.LineCount != blanks + 3)
                    throw new Exception($"Enter created more than one new paragraph after {blanks} blanks");
            }
            editor.Text = "甲" + nl + nl + "乙";
            editor.CaretOffset = 1;
            await SettleMarkdownAsync(window, editor);
            await SendMarkdownArrow(window, editor, Key.Down);
            if (editor.TextArea.Caret.Line != 3) throw new Exception("Down stopped inside a paragraph gap");
            await SendMarkdownArrow(window, editor, Key.Up);
            if (editor.TextArea.Caret.Line != 1) throw new Exception("Up stopped inside a paragraph gap");
            editor.CaretOffset = 1;
            editor.TextArea.RaiseEvent(CreateKey(window, Key.Enter, Keyboard.PreviewKeyDownEvent));
            await SettleMarkdownAsync(window, editor);
            if (editor.TextArea.Caret.Line != 3 || editor.Document.LineCount != 5) throw new Exception("Enter lost the new paragraph");
            Capture(window, Path.Combine(output, "paragraph-gap.png"));
            editor.TextArea.RaiseEvent(CreateKey(window, Key.Back, Keyboard.PreviewKeyDownEvent));
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != "甲" + nl + nl + "乙" || editor.CaretOffset != 1) throw new Exception("Backspace did not restore paragraph gap");
            editor.TextArea.RaiseEvent(CreateKey(window, Key.Delete, Keyboard.PreviewKeyDownEvent));
            if (editor.Text != "甲乙" || editor.CaretOffset != 1) throw new Exception("Delete failed to join paragraphs");
        }
        RevisionShortcut(window, editor.TextArea, Key.Oem2);
        var large = "甲\n\n乙\n\n" + new string('文', 17000);
        editor.Text = large;
        editor.CaretOffset = 2;
        await SettleMarkdownAsync(window, editor);
        if (!editor.IsMarkdownSourceMode || editor.CaretOffset != 2)
            throw new Exception("Source mode disallowed an edit on the separator");
        RevisionShortcut(window, editor.TextArea, Key.Oem2);
        await SettleMarkdownAsync(window, editor);
        if (editor.IsMarkdownSourceMode || editor.CaretOffset != 1 || editor.Text != large)
            throw new Exception($"Deferred layout left a live caret on the separator: {editor.CaretOffset}");
        Console.WriteLine("PASS: source separator remains editable, asynchronous live layout skips it.");
        editor.Text = original;
        editor.CaretOffset = 0;
        await SettleMarkdownAsync(window, editor);
        Console.WriteLine("PASS: 1-5 paragraph blanks, click, arrows, source mapping, input, Enter, merge and undo.");
    }

    private static async Task CheckMarkdownDocumentAsync(MainWindow window, string output)
    {
        await CheckMarkdownAiReadingAsync(window, output);
        CheckDocumentFormulas();
        var folder = Path.Combine(output, "markdown-fixture");
        Directory.CreateDirectory(folder);
        var file = Path.Combine(folder, "阅读笔记.MARKDOWN");
        var original = (MarkdownDocumentSample + "\n\n" + MarkdownAdditionalTable).ReplaceLineEndings("\r\n") + "\r\n";
        var encoding = new UTF8Encoding(encoderShouldEmitUTF8Identifier: true);
        File.WriteAllText(file, original, encoding);
        WriteMarkdownSampleImage(Path.Combine(folder, "sample.png"));
        WriteMarkdownSampleImage(Path.Combine(folder, "图 [示例] (1) #50%.png"));
        WriteMarkdownSampleImage(Path.Combine(folder, "next & item).png"));

        var settings = (AppSettings)Field(window, "_settings")!;
        typeof(MainWindow).GetField("_settings", BindingFlags.Instance | BindingFlags.NonPublic)!
            .SetValue(window, settings with { LivePreview = true });
        await CallAsync(window, "OpenAsync", file);
        var editor = (LatexEditor)window.FindName("Editor");
        await SettleMarkdownAsync(window, editor);
        Console.WriteLine("Markdown opened; checking keyboard focus.");
        window.Activate();
        Keyboard.Focus(editor.TextArea);
        await SettleMarkdownAsync(window, editor);
        var document = editor.Document;
        var tabs = (TabWorkspace)Field(window, "_workspaceTabs")!;
        if (!editor.TextArea.IsKeyboardFocused || editor.CurrentFilePath != file || document.Text.ReplaceLineEndings("\r\n") != original ||
            editor.IsMarkdownSourceMode || tabs.Owner(TabWorkspace.PreviewKey) is not null ||
            window.Title != new FileInfo(file).Directory!.Name + " — TeXeed")
        {
            Capture(window, Path.Combine(output, "markdown-open-failure.png"));
            throw new Exception($"Standalone Markdown open: keyboard focus={editor.TextArea.IsKeyboardFocused}, " +
                $"focused={Keyboard.FocusedElement?.GetType().Name}, path={editor.CurrentFilePath}, title={window.Title}, " +
                $"source mode={editor.IsMarkdownSourceMode}, preview tab={tabs.Owner(TabWorkspace.PreviewKey)}, " +
                $"matches source={document.Text.ReplaceLineEndings("\r\n") == original}.");
        }

        await CheckParagraphGapsAsync(window, editor, output);
        await CheckMarkdownImageDropAsync(window, editor, folder, output);

        VisualLine ReadLine(int number) => editor.TextArea.TextView.GetOrConstructVisualLine(document.GetLineByNumber(number));
        double LineWidth(int number) => ReadLine(number).TextLines.Sum(line => line.WidthIncludingTrailingWhitespace);
        Console.WriteLine("Markdown keyboard focus established; checking rendered blocks.");
        var caretLayer = editor.TextArea.TextView.Layers.OfType<UIElement>().Single(l => l.GetType().Name == "CaretLayer");
        foreach (var (number, size) in new[] { (1, 33.3), (3, 18d), (5, 26.64) })
        {
            editor.CaretOffset = document.GetLineByNumber(number).Offset + 4;
            editor.TextArea.Caret.BringCaretToView();
            await SettleMarkdownAsync(window, editor);
            if (editor.TextArea.TextView.GetVisualLine(number) == null)
                throw new Exception($"Caret line {number} is outside the viewport");
            var line = ReadLine(number);
            var row = line.TextLines[0];
            var bounds = editor.TextArea.Caret.CalculateCaretRectangle();
            bounds.Offset(0, -editor.TextArea.TextView.VerticalOffset);
            var paint = caretLayer.RenderTransform.TransformBounds(bounds);
            var top = line.VisualTop - editor.TextArea.TextView.VerticalOffset;
            Console.WriteLine($"Markdown caret {number}: height {paint.Height:F2}, inset {paint.Top - top:F2}, offset {editor.VerticalOffset}, line top {top}, focus {editor.TextArea.IsKeyboardFocused}");
            if (Math.Abs(paint.Height - size) > .1 || Math.Abs(paint.Top + paint.Height / 2 - top - row.Height / 2) > 1)
                throw new Exception($"Caret did not follow Markdown font at {number}");
            await Task.Delay(80);
            Capture(window, Path.Combine(output, $"markdown-caret-{number}.png"));
        }
        foreach (var position in new[] { 0, 4, document.GetLineByNumber(1).EndOffset })
        {
            editor.CaretOffset = position;
            await SettleMarkdownAsync(window, editor);
            if (ReadLine(1).Elements[0] is not VisualLineText) throw new Exception($"Hidden heading prefix at {position}");
        }
        editor.CaretOffset = document.GetLineByNumber(3).Offset;
        await SettleMarkdownAsync(window, editor);
        if (ReadLine(1).Elements[0] is VisualLineText) throw new Exception("Heading prefix remained after exit");
        editor.CaretOffset = 0;
        await SettleMarkdownAsync(window, editor);
        var headingHeight = ReadLine(1).Height;
        if (headingHeight <= ReadLine(3).Height + 2)
            throw new Exception("Markdown heading did not render larger than the paragraph.");
        foreach (var block in new[] { "| 项目 |", "$$", "![进度图]" })
        {
            var sourceLine = document.GetLineByOffset(document.Text.IndexOf(block, StringComparison.Ordinal)).LineNumber;
            if (!ReadLine(sourceLine).Elements.OfType<InlineObjectElement>().Any())
                throw new Exception($"No rich Markdown rendering for the block starting with {block}.");
        }
        var imageOffset = document.Text.IndexOf("![进度图]", StringComparison.Ordinal);
        var imageLine = document.GetLineByOffset(imageOffset).LineNumber;
        editor.ScrollToLine(imageLine);
        await SettleMarkdownAsync(window, editor);
        await WaitForMarkdownAssetsAsync(window, editor);
        var picture = (FrameworkElement)ReadLine(imageLine).Elements.OfType<InlineObjectElement>().Single().Element;
        var loaded = (MarkdownPicture)((Border)picture).Child;
        var dimensions = (MarkdownPicture.Dimensions?)Field(loaded, "_dimensions");
        if (dimensions == null || loaded.Child is not Image { Source: { } bitmap } ||
            dimensions.Intrinsic != new Size(bitmap.Width, bitmap.Height))
            throw new Exception("Loaded Markdown image did not retain its intrinsic dimensions");
        var originalPixels = ImagePreview.LoadBitmap(File.OpenRead(loaded.SourceUri.LocalPath));
        using (File.Open(loaded.SourceUri.LocalPath, FileMode.Open, FileAccess.ReadWrite, FileShare.None))
        {
            if (bitmap is not BitmapSource { IsFrozen: true } pixels)
                throw new Exception("Expected an independently decoded Markdown picture");
            var bgra = new FormatConvertedBitmap(pixels, PixelFormats.Bgra32, null, 0);
            if (pixels.PixelWidth != originalPixels.PixelWidth || pixels.PixelHeight != originalPixels.PixelHeight)
                throw new Exception("Standalone PNG resolution changed");
            var stride = bgra.PixelWidth * 4;
            var expected = new byte[stride * bgra.PixelHeight];
            var actual = new byte[expected.Length];
            new FormatConvertedBitmap(originalPixels, PixelFormats.Bgra32, null, 0).CopyPixels(expected, stride, 0);
            bgra.CopyPixels(actual, stride, 0);
            if (!actual.SequenceEqual(expected)) throw new Exception("Standalone PNG changed pixels");
            var pixel = new byte[4];
            bgra.CopyPixels(new Int32Rect(24, 30, 1, 1), pixel, 4, 0);
            if (Color.FromArgb(pixel[3], pixel[2], pixel[1], pixel[0]) != Colors.SteelBlue)
                throw new Exception("Incorrect image pixels after releasing the source file");
        }
        var probed = await Task.Run(() => MarkdownPicture.ReadDimensions(loaded.SourceUri));
        if (probed?.Intrinsic != dimensions.Intrinsic)
            throw new Exception($"Image metadata disagreed with decoded size: {probed?.Intrinsic}");
        using (File.Open(loaded.SourceUri.LocalPath, FileMode.Open, FileAccess.ReadWrite, FileShare.None))
        {
            if (await Task.Run(() => MarkdownPicture.ReadDimensions(loaded.SourceUri)) != null)
                throw new Exception("Locked image metadata reused a cached file");
        }
        if (MarkdownPicture.ReadDimensions(new Uri(file)) != null ||
            MarkdownPicture.ReadDimensions(new Uri("https://example.invalid/pic.png")) != null)
            throw new Exception("Unexpected dimensions for a non-image or remote URI");
        var reentered = new MarkdownPicture(loaded.SourceUri, "进度图", () => { }, dimensions);
        foreach (var width in new[] { 90d, 360d })
        {
            var constraint = new Size(width, double.PositiveInfinity);
            var reference = new Image { Source = bitmap, Stretch = Stretch.Uniform, StretchDirection = StretchDirection.DownOnly };
            reference.Measure(constraint);
            reentered.Measure(constraint);
            if (reentered.Child != null || Math.Abs(reentered.DesiredSize.Height - reference.DesiredSize.Height) > .01 ||
                Math.Abs(reentered.DesiredSize.Width - reference.DesiredSize.Width) > .01)
                throw new Exception($"Image reentry placeholder {reentered.DesiredSize} vs {reference.DesiredSize}");
        }
        void CheckCenteredPicture()
        {
            var x = loaded.TranslatePoint(new Point(), picture).X;
            if (picture.ActualWidth < 300 || Math.Abs(2 * x + loaded.ActualWidth - picture.ActualWidth) > 2)
                throw new Exception($"Standalone image shifted: {x}, {loaded.ActualWidth}, {picture.ActualWidth}");
        }
        CheckCenteredPicture();
        await MarkdownDragAsync(window, picture, loaded.TranslatePoint(new Point(20, 20), picture), new Vector(), null);
        await SettleMarkdownAsync(window, editor);
        if (editor.SelectedText != "进度图") throw new Exception($"Image click selected '{editor.SelectedText}'.");
        for (var i = imageOffset + 5; i <= document.GetLineByNumber(imageLine).EndOffset; i++)
            await CheckImageArrow(window, editor, true, i);
        editor.Select(imageOffset + 3, 0);
        editor.CaretOffset = imageOffset + 3;
        await SettleMarkdownAsync(window, editor);
        await WaitForMarkdownAssetsAsync(window, editor);
        CheckCenteredPicture();
        Capture(window, Path.Combine(output, "picture-edit.png"));
        if (!ReadLine(imageLine).Elements.OfType<InlineObjectElement>().Any(e => e.DocumentLength == 0) ||
            ReadLine(imageLine).TextLines.Count < 2 || !Descendants<MarkdownPicture>(editor).Any(p => p.Child is Image { Source: not null }))
            throw new Exception("Image editing lost its preview or covered the source.");
        editor.TextArea.PerformTextInput("新");
        await SettleMarkdownAsync(window, editor);
        var editedPicture = Descendants<Image>(ReadLine(imageLine).Elements.OfType<InlineObjectElement>().Single().Element).Single();
        if (editedPicture.Source != bitmap || editedPicture.ToolTip as string != "进新度图")
            throw new Exception("Standalone alt edit reloaded the image or lost its label");
        if (!document.Text.Contains("![进新度图](sample.png)")) throw new Exception("Image source edit landed at the wrong offset.");
        editor.Undo();
        editor.CaretOffset = 0;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        if (document.Text != original || !ReadLine(imageLine).Elements.OfType<InlineObjectElement>().Any(e => e.DocumentLength > 0))
            throw new Exception("Image undo or exit lost the rendering.");
        var quote = document.Text.IndexOf("> 可直接", StringComparison.Ordinal);
        var extra = string.Concat(Enumerable.Repeat("引用折行后仍应保留左侧缩进。", 48));
        document.Insert(quote + 2, extra);
        editor.CaretOffset = quote + 4;
        await SettleMarkdownAsync(window, editor);
        Capture(window, Path.Combine(output, "quote-edit.png"));
        var wrapped = ReadLine(document.GetLineByOffset(quote).LineNumber);
        double Margin(int row, int column) => wrapped.TextLines[row].GetDistanceFromCharacterHit(new System.Windows.Media.TextFormatting.CharacterHit(column, 0));
        if (wrapped.TextLines.Count < 2 || Margin(0, 2) < 30 || Math.Abs(Margin(0, 2) - Margin(1, wrapped.TextLines[0].Length)) > 1)
            throw new Exception($"Quote wrap margins differ: {Margin(0, 2)} / {Margin(1, wrapped.TextLines[0].Length)}");
        foreach (var rightFirst in new[] { true, false })
        {
            var view = editor.TextArea.TextView;
            editor.ScrollToHome();
            await SettleMarkdownAsync(window, editor);
            await MarkdownDragAsync(window, view, new Point(200, 255), new Vector(0, -66), rightFirst);
            await SettleMarkdownAsync(window, editor);
            if (view.ScrollOffset.Y < 40) throw new Exception($"Markdown body did not drag, right first={rightFirst}, y={view.ScrollOffset.Y}");
        }
        editor.ScrollToHome();
        editor.Undo();
        editor.CaretOffset = 0;
        await SettleMarkdownAsync(window, editor);
        var liveWidth = LineWidth(3);
        var bold = document.Text.IndexOf("粗体文字", StringComparison.Ordinal);
        editor.CaretOffset = bold + 2;
        await SettleMarkdownAsync(window, editor);
        Console.WriteLine("Markdown rendered blocks available; checking text input.");
        if (LineWidth(3) <= liveWidth + 2)
            throw new Exception("Caret inside bold content did not reveal its Markdown delimiters.");

        editor.TextArea.PerformTextInput("新");
        var edited = document.Text;
        if (!edited.Contains("**粗体新文字**", StringComparison.Ordinal))
            throw new Exception("Typing in the rendered span did not change the correct Markdown source position.");
        await SettleMarkdownAsync(window, editor);
        var editedOffset = editor.CaretOffset;
        Console.WriteLine("Markdown edit applied; checking Ctrl+/.");
        for (var i = 0; i < 2; i++)
        {
            RevisionShortcut(window, editor.TextArea, Key.Oem2);
            await SettleMarkdownAsync(window, editor);
            if (!ReferenceEquals(document, editor.Document) || document.Text != edited || editor.CaretOffset != editedOffset ||
                editor.IsMarkdownSourceMode != (i == 0))
                throw new Exception("Ctrl+/ did not toggle source mode while preserving the document and caret.");
            var action = i == 0 ? "切换到即时编辑" : "切换到源码";
            var toggle = new[] { "LeftMarkdownMode", "RightMarkdownMode" }
                .Select(name => (Button)window.FindName(name)).Single(button => button.IsVisible);
            if (!Equals(toggle.Content, action) || !Equals(toggle.ToolTip, action + "（Ctrl+/）") ||
                System.Windows.Automation.AutomationProperties.GetName(toggle) != action ||
                !Equals(((MenuItem)window.FindName("SourceModeMenuItem")).Header, action) ||
                toggle.ActualWidth + toggle.Margin.Left + toggle.Margin.Right < toggle.DesiredSize.Width - 0.5)
                throw new Exception($"Markdown mode action missing or clipped: {action} vs {toggle.Content}, {toggle.ToolTip}, {System.Windows.Automation.AutomationProperties.GetName(toggle)}, {((MenuItem)window.FindName("SourceModeMenuItem")).Header}, {toggle.ActualWidth}/{toggle.DesiredSize.Width}");
            if (i == 1) Capture(window, Path.Combine(output, "markdown-instant.png"));
            if (i == 0)
            {
                if (!caretLayer.RenderTransform.Value.IsIdentity) throw new Exception("Live caret transform leaked into source mode");
                if (ReadLine(1).Height >= headingHeight - 2)
                    throw new Exception("Source mode still uses the live heading geometry.");
                Capture(window, Path.Combine(output, "markdown-source.png"));
            }
        }

        Console.WriteLine("Markdown preview modes checked; checking undo, redo and save.");
        ApplicationCommands.Undo.Execute(null, editor.TextArea);
        await SettleMarkdownAsync(window, editor);
        if (document.Text.ReplaceLineEndings("\r\n") != original)
            throw new Exception("Undo did not survive switching between live and source views.");
        ApplicationCommands.Redo.Execute(null, editor.TextArea);
        await SettleMarkdownAsync(window, editor);
        if (document.Text != edited) throw new Exception("Redo did not restore the same Markdown source.");

        editor.CaretOffset = editedOffset;
        await SettleMarkdownAsync(window, editor);
        var activeWidth = LineWidth(3);
        editor.CaretOffset = document.GetLineByNumber(2).Offset;
        editor.ScrollToVerticalOffset(0);
        await SettleMarkdownAsync(window, editor);
        if (LineWidth(3) >= activeWidth - 2)
            throw new Exception("Markdown delimiters remained visible after the caret moved to another block.");
        await Task.Delay(600);
        if (File.ReadAllText(file) != original || Field(window, "_pdfPath") is not null)
            throw new Exception("Live preview compiled or wrote an unsaved standalone Markdown document.");

        await CallAsync(window, "HandleShortcutAsync", CreateKey(window, Key.S, Keyboard.PreviewKeyDownEvent), ModifierKeys.Control);
        var savedBytes = File.ReadAllBytes(file);
        if (!savedBytes.AsSpan().StartsWith(encoding.Preamble) ||
            encoding.GetString(savedBytes.AsSpan(encoding.Preamble.Length)) != edited.ReplaceLineEndings("\r\n"))
            throw new Exception("Saving Markdown did not preserve its BOM, CRLF and untouched source.");

        foreach (var (theme, image) in new[] { ("ristretto", "markdown-dark.png"), ("github-light-default", "markdown-light.png") })
        {
            Console.WriteLine("Checking Markdown preview under theme " + theme);
            Invoke(window, "SelectTheme", theme, false);
            await SettleMarkdownAsync(window, editor);
            await WaitForMarkdownAssetsAsync(window, editor);
            if (Descendants<MarkdownPicture>(editor).FirstOrDefault()?.Child is not Image { Source: not null })
                throw new Exception("The local image did not render in the Markdown preview.");
            Capture(window, Path.Combine(output, image));
            editor.ScrollToLine(16);
            await SettleMarkdownAsync(window, editor);
            Capture(window, Path.Combine(output, Path.GetFileNameWithoutExtension(image) + "-blocks.png"));
            editor.ScrollToVerticalOffset(0);
        }
        Invoke(window, "SelectTheme", settings.ThemeId, true);
        await CheckMarkdownOutlineAsync(window, file, editor);
        await CheckMarkdownTableEditingAsync(window, editor, file, output, encoding);
        Console.WriteLine("PASS: standalone Markdown, input in a rendered span, Ctrl+/, undo/redo, themes and lossless save.");
    }

    private static async Task CheckMarkdownTableEditingAsync(MainWindow window, LatexEditor editor, string file,
        string output, UTF8Encoding encoding)
    {
        const string firstTable = "| 项目 |";
        const string secondTable = "| 标记 |";
        var document = editor.Document;
        var original = document.Text;

        UIElement ReadTable(string marker)
        {
            var line = document.GetLineByOffset(document.Text.IndexOf(marker, StringComparison.Ordinal));
            var visual = editor.TextArea.TextView.GetOrConstructVisualLine(line);
            return visual.Elements.OfType<InlineObjectElement>().Single().Element;
        }

        TextBox ActiveCell(string marker, int row, int column)
        {
            var table = ReadTable(marker);
            var cell = Descendants<Border>(table).Single(border => Equals(border.Tag, (row, column)));
            var input = Descendants<TextBox>(cell).Single();
            if (!input.IsKeyboardFocused || Descendants<TextBox>(table).Count() != 1 || editor.IsMarkdownSourceMode)
                throw new Exception("Only the selected Markdown cell should have an input while its table remains rendered.");
            return input;
        }

        async Task<TextBox> ActivateCellAsync(string marker, int row, int column)
        {
            var line = document.GetLineByOffset(document.Text.IndexOf(marker, StringComparison.Ordinal)).LineNumber;
            editor.ScrollToLine(line);
            await SettleMarkdownAsync(window, editor);
            var cell = Descendants<Border>(ReadTable(marker)).Single(border => Equals(border.Tag, (row, column)));
            cell.RaiseEvent(new MouseButtonEventArgs(Mouse.PrimaryDevice, Environment.TickCount, MouseButton.Left)
                { RoutedEvent = Mouse.PreviewMouseDownEvent });
            cell.RaiseEvent(new MouseButtonEventArgs(Mouse.PrimaryDevice, Environment.TickCount, MouseButton.Left)
                { RoutedEvent = Mouse.PreviewMouseUpEvent });
            await SettleMarkdownAsync(window, editor);
            return ActiveCell(marker, row, column);
        }

        void PressCellKey(TextBox input, Key key, bool shift = false)
        {
            var originalKeys = new byte[256];
            if (!GetKeyboardState(originalKeys)) throw new Exception("Could not read keyboard state for Markdown table test.");
            var pressedKeys = new byte[256];
            if (shift) pressedKeys[0x10] = pressedKeys[0xA0] = 0x80;
            try
            {
                if (!SetKeyboardState(pressedKeys)) throw new Exception("Could not set keyboard state for Markdown table test.");
                var keypress = CreateKey(window, key, Keyboard.PreviewKeyDownEvent);
                input.RaiseEvent(keypress);
                if (!keypress.Handled) throw new Exception($"Markdown cell did not handle {key}.");
            }
            finally { SetKeyboardState(originalKeys); }
        }

        void TypeCellText(TextBox input, string text)
        {
            if (!input.IsKeyboardFocused || GetFocus() == 0)
                throw new Exception("The Markdown cell did not receive native keyboard focus.");
            input.Select(input.Text.Length, 0);
            foreach (var character in text) SendUnicodeInput(GetFocus(), 0x0102, character, 1);
        }

        var multiline = await ActivateCellAsync(firstTable, 1, 0);
        multiline.Select(1, 0);
        var oldKeys = new byte[256];
        if (!GetKeyboardState(oldKeys)) throw new Exception("Missing cell keyboard state");
        try
        {
            var handle = GetFocus();
            var keys = new byte[256];
            keys[0x10] = keys[0xA0] = keys[0x0D] = 128;
            if (!SetKeyboardState(keys) || !PostMessage(handle, 0x100, 0x0D, 0x1c0001))
                throw new Exception("Shift+Enter key down failed");
            await SettleMarkdownAsync(window, editor);
            keys[0x0D] = 0;
            if (!SetKeyboardState(keys) || !PostMessage(handle, 0x101, 0x0D, unchecked((int)0xc01c0001)))
                throw new Exception("Shift+Enter key up failed");
            await SettleMarkdownAsync(window, editor);
        }
        finally { SetKeyboardState(oldKeys); }
        await SettleMarkdownAsync(window, editor);
        var lineBreak = original.Replace("| 纸笔 | 2 |", "| 纸<br />笔 | 2 |", StringComparison.Ordinal);
        if (multiline.Text != "纸<br />\r\n笔" || multiline.LineCount != 2 || multiline.CaretIndex != 9 ||
            !multiline.IsKeyboardFocused || document.Text != lineBreak)
            throw new Exception($"Cell break lost source or caret: '{multiline.Text}' {multiline.LineCount} {multiline.CaretIndex}");
        SendUnicodeInput(GetFocus(), 0x0102, '墨', 1);
        await SettleMarkdownAsync(window, editor);
        if (document.Text != lineBreak.Replace("纸<br />笔", "纸<br />墨笔")) throw new Exception("Text after the break went to the wrong cell");
        Capture(window, Path.Combine(output, "cell-break-active.png"));
        ApplicationCommands.Undo.Execute(null, multiline);
        await SettleMarkdownAsync(window, editor);
        if (document.Text != lineBreak) throw new Exception("Undo after cell break lost the marker");
        var activeHeight = ((Border)multiline.Parent).ActualHeight;
        RevisionShortcut(window, multiline, Key.S);
        await WaitUntilAsync(() => File.ReadAllText(file) == lineBreak, "Ctrl+S lost cell break");
        var reopened = Path.Combine(output, "saved-cell-break.md");
        File.Copy(file, reopened, true);
        var diskLayout = MarkdownDocumentLayout.Parse(File.ReadAllText(file));
        var diskTable = diskLayout.Blocks.First(b => b.Kind == MarkdownBlockKind.Table);
        if (MarkdownTableLayout.Parse(lineBreak.Substring(diskTable.Start, diskTable.Length))?.Rows[1].Cells[0].Text != "纸<br />笔")
            throw new Exception("Saved table cell lost the break");
        PressCellKey(multiline, Key.Escape);
        await SettleMarkdownAsync(window, editor);
        var breakCell = Descendants<Border>(ReadTable(firstTable)).Single(b => Equals(b.Tag, (1, 0)));
        Console.WriteLine($"Cell height editing={activeHeight}, reading={breakCell.ActualHeight}");
        if (Math.Abs(activeHeight - breakCell.ActualHeight) > 1) throw new Exception("Cell height jumped after edit");
        var rich = Descendants<MarkdownView>(breakCell).Single();
        if (rich.Document.Blocks.OfType<System.Windows.Documents.Paragraph>().SelectMany(p => p.Inlines)
                .OfType<System.Windows.Documents.LineBreak>().Count() != 1)
            throw new Exception("Preview did not render the cell break");
        var marker = rich.Document.Blocks.OfType<System.Windows.Documents.Paragraph>().SelectMany(p => p.Inlines)
            .OfType<System.Windows.Documents.Run>().Single(r => r.Text.Contains('↵'));
        if (marker.FontSize >= rich.FontSize || marker.Text.Contains('<'))
            throw new Exception("Expected a compact return sign");
        Capture(window, Path.Combine(output, "cell-break-reading.png"));
        var face = new Typeface(rich.FontFamily, rich.FontStyle, rich.FontWeight, rich.FontStretch);
        const string firstLine = "非密码学随机源的输出";
        const string secondLine = "详见“黑名单随机源”";
        rich.Width = rich.FontSize * 11.5 + 10;
        rich.HorizontalAlignment = HorizontalAlignment.Left;
        foreach (var tag in new[] { "<br />", "<br>", "<br/>", "<BR />" })
        {
            rich.RenderTableCell(firstLine + tag + secondLine, TextAlignment.Left, face, rich.FontSize);
            await SettleMarkdownAsync(window, editor);
            var runs = rich.Document.Blocks.OfType<System.Windows.Documents.Paragraph>().SelectMany(p => p.Inlines)
                .OfType<System.Windows.Documents.Run>().ToArray();
            if (string.Concat(runs.Select(r => r.Text)).Replace("\u202f", "") != firstLine + "↵" + secondLine ||
                Math.Abs(breakCell.ActualHeight - activeHeight) > 1)
                throw new Exception($"Extra line for {tag}: {breakCell.ActualHeight} vs {activeHeight}");
            if (tag == "<br />") Capture(window, Path.Combine(output, "cell-return-narrow.png"));
        }
        rich.ClearValue(FrameworkElement.WidthProperty);
        rich.ClearValue(FrameworkElement.HorizontalAlignmentProperty);
        rich.RenderTableCell("纸<br />笔", TextAlignment.Left, face, rich.FontSize);
        await SettleMarkdownAsync(window, editor);
        multiline = await ActivateCellAsync(firstTable, 1, 0);
        if (multiline.LineCount != 2) throw new Exception("Cell lost its second line on reentry");
        multiline.Select(9, 0);
        PressCellKey(multiline, Key.Back);
        await SettleMarkdownAsync(window, editor);
        if (document.Text != original || multiline.Text != "纸笔") throw new Exception("Backspace did not join cell lines");
        ApplicationCommands.Undo.Execute(null, multiline);
        await SettleMarkdownAsync(window, editor);
        multiline.Select(7, 0);
        PressCellKey(multiline, Key.Delete);
        await SettleMarkdownAsync(window, editor);
        if (document.Text != original) throw new Exception("Delete did not join cell lines");
        multiline.Select(1, 0);
        foreach (var character in "<br>甲") SendUnicodeInput(GetFocus(), 0x0102, character, 1);
        await SettleMarkdownAsync(window, editor);
        if (multiline.Text != "纸<br>\r\n甲笔" || document.Text != original.Replace("| 纸笔 | 2 |", "| 纸<br>甲笔 | 2 |"))
            throw new Exception($"Typed marker mismatch: '{multiline.Text}'");
        multiline.Select(1, 4);
        multiline.SelectedText = "";
        await SettleMarkdownAsync(window, editor);
        if (multiline.Text != "纸甲笔") throw new Exception($"Orphaned newline after marker removal: '{multiline.Text}'");
        multiline.Select(1, 1);
        multiline.SelectedText = "";
        await SettleMarkdownAsync(window, editor);
        if (document.Text != original) throw new Exception("Break editing damaged source");
        multiline.SelectAll();
        var paste = new DataObjectPastingEventArgs(new DataObject(DataFormats.UnicodeText, "甲|乙\n丙"), false, DataFormats.UnicodeText);
        multiline.RaiseEvent(paste);
        multiline.SelectedText = (string)paste.DataObject.GetData(DataFormats.UnicodeText);
        await SettleMarkdownAsync(window, editor);
        if (document.Text != original.Replace("| 纸笔 | 2 |", "| 甲\\|乙<br />丙 | 2 |"))
            throw new Exception("Pasted line or pipe changed the neighboring cell");
        ApplicationCommands.Undo.Execute(null, multiline);
        await SettleMarkdownAsync(window, editor);
        PressCellKey(multiline, Key.Escape);
        await SettleMarkdownAsync(window, editor);
        if (document.Text != original || MarkdownTableBreaks.Expand(@"a<br>b<br/>c") != "a<br>\r\nb<br/>\r\nc" ||
            MarkdownTableBreaks.Expand(@"\<br> " + "\u0060<br>\u0060") != @"\<br> " + "\u0060<br>\u0060")
            throw new Exception("Cell line break round trip failed");
        Console.WriteLine("PASS: Shift+Enter inside a cell, input, preview, undo, deletion and multiline paste.");

        const string gridHtml = "Version:1.0\r\n<html><body><!--StartFragment--><TABLE><tbody>" +
            "<tr><th>甲&amp;乙</th><th>3|4</th></tr><tr><td>丙<br>丁</td><td><b>5</b></td></tr>" +
            "</tbody></TABLE><!--EndFragment--></body></html>";
        static void PasteTable(TextBox target)
        {
            var data = new DataObject(DataFormats.UnicodeText, "a\tb\r\nc\td");
            data.SetData(DataFormats.Html, gridHtml);
            var args = new DataObjectPastingEventArgs(data, false, DataFormats.UnicodeText);
            target.RaiseEvent(args);
            if (!args.CommandCancelled) throw new Exception("HTML grid fell through to single-cell paste");
        }
        var first = await ActivateCellAsync(firstTable, 1, 0);
        first.Select(1, 1);
        PasteTable(first);
        await SettleMarkdownAsync(window, editor);
        var last = ActiveCell(firstTable, 2, 1);
        if (document.Text != original.Replace("| 纸笔 | 2 |", @"| 纸甲&乙 | 3\|42 |")
                .Replace("| 草稿 | 1 |", "| 丙 丁草稿 | **5**1 |") || last.CaretIndex != 5)
            throw new Exception($"Grid paste mismatch at {last.CaretIndex}: {document.Text}");
        Capture(window, Path.Combine(output, "table-paste.png"));
        ApplicationCommands.Undo.Execute(null, last);
        await SettleMarkdownAsync(window, editor);
        if (document.Text != original) throw new Exception("Grid paste was not one undo step");
        last = await ActivateCellAsync(firstTable, 2, 1);
        last.Select(1, 0);
        PasteTable(last);
        await SettleMarkdownAsync(window, editor);
        last = ActiveCell(firstTable, 2, 1);
        if (document.Text != original.Replace("| 草稿 | 1 |", "| 草稿 | 1甲&乙 |") || last.CaretIndex != 4)
            throw new Exception("Grid paste extended the table or lost the insertion point");
        ApplicationCommands.Undo.Execute(null, last);
        await SettleMarkdownAsync(window, editor);
        if (document.Text != original || MarkdownTableClipboard.Read("<table><tr><td colspan='2'>a</td></tr></table>") != null ||
            MarkdownTableClipboard.Read("<table><tr><td><script>alert()</script></td></tr></table>") != null ||
            MarkdownTableClipboard.Read("<table><tr><td>x") != null)
            throw new Exception("Unsafe grid paste fallback");
        var gridSource = MarkdownTableLayout.Parse("| 甲🙂 | a\\|b |\n|---|---|\n| <br> | **&** |")!;
        var (gridPlain, copiedGridHtml) = gridSource.SelectedContent(new(0, 0, 3, 5));
        if (gridPlain != "甲🙂\ta|b\r\n<br>\t**&**" || copiedGridHtml == null || copiedGridHtml.Contains("<br>") ||
            MarkdownTableClipboard.Read(copiedGridHtml) is not [["甲🙂", "a|b"], ["<br>", "**&**"]] ||
            gridSource.SelectedContent(new(0, 1, 2, 2)).Html != null)
            throw new Exception($"Invalid grid clipboard: {gridPlain} {copiedGridHtml}");
        var utf8 = System.Text.Encoding.UTF8.GetBytes(copiedGridHtml);
        int GridOffset(string name) => int.Parse(copiedGridHtml.AsSpan(copiedGridHtml.IndexOf(name + ":", StringComparison.Ordinal) + name.Length + 1, 10));
        if (GridOffset("EndHTML") != utf8.Length || !utf8.AsSpan(GridOffset("StartHTML")).StartsWith("<html>"u8) ||
            !utf8.AsSpan(GridOffset("StartFragment")).StartsWith("<table>"u8) ||
            !utf8.AsSpan(GridOffset("EndFragment")).StartsWith("<!--EndFragment-->"u8))
            throw new Exception("Invalid CF_HTML byte offsets");
        var ragged = MarkdownTableLayout.Parse("| x | y | z |\n|---|---|---|\n| a |")!;
        if (ragged.PasteGrid(1, 1, "", 0, 0, [["b", "c"]])?.Markdown != "| x | y | z |\n|---|---|---|\n| a | b | c |" ||
            MarkdownTableClipboard.Read("leading text<table><tr><td>1</td></tr></table>") != null)
            throw new Exception("Grid paste did not preserve ragged rows or surrounding text");
        var plain = await ActivateCellAsync(firstTable, 1, 0);
        var tsv = new DataObjectPastingEventArgs(new DataObject(DataFormats.UnicodeText, "a\tb\r\nc\td"), false, DataFormats.UnicodeText);
        plain.RaiseEvent(tsv);
        if (tsv.CommandCancelled || !((string)tsv.DataObject.GetData(DataFormats.UnicodeText)).StartsWith("a\tb<br />"))
            throw new Exception("TSV should stay in the current cell");
        PressCellKey(plain, Key.Escape);
        await SettleMarkdownAsync(window, editor);
        Console.WriteLine("PASS: HTML grid selection, clipping, caret and one undo.");
        var input = await ActivateCellAsync(firstTable, 0, 1);
        if (input.Text != "数量" || input.TextAlignment != TextAlignment.Right)
            throw new Exception("The clicked Markdown header did not expose its own value and alignment.");
        TypeCellText(input, "项");
        await SettleMarkdownAsync(window, editor);
        var headerEdited = original.Replace("| 项目 | 数量 |", "| 项目 | 数量项 |", StringComparison.Ordinal);
        input = ActiveCell(firstTable, 0, 1);
        if (document.Text != headerEdited || input.Text != "数量项")
            throw new Exception("Editing the table header changed neighboring source or lost its inline focus.");

        PressCellKey(input, Key.Tab);
        input = ActiveCell(firstTable, 1, 0);
        PressCellKey(input, Key.Tab, shift: true);
        input = ActiveCell(firstTable, 0, 1);
        PressCellKey(input, Key.Tab);
        input = ActiveCell(firstTable, 1, 0);
        TypeCellText(input, "|册");
        await SettleMarkdownAsync(window, editor);
        var firstEdited = headerEdited.Replace("| 纸笔 | 2 |", "| 纸笔\\|册 | 2 |", StringComparison.Ordinal);
        if (document.Text != firstEdited || !ReadTable(firstTable).IsVisible)
            throw new Exception("A literal pipe escaped the Markdown cell or changed surrounding source.");
        PressCellKey(ActiveCell(firstTable, 1, 0), Key.Return);
        await SettleMarkdownAsync(window, editor);
        if (Descendants<TextBox>(ReadTable(firstTable)).Any() || document.Text != firstEdited)
            throw new Exception("Enter did not return the edited table to its rendered view.");

        input = await ActivateCellAsync(secondTable, 1, 1);
        if (input.Text != "" || input.TextAlignment != TextAlignment.Center)
            throw new Exception("The empty Markdown cell did not keep its position and alignment.");
        TypeCellText(input, "补");
        await SettleMarkdownAsync(window, editor);
        var edited = document.Text;
        var inserted = edited.IndexOf('补');
        var rowStart = edited.IndexOf("| **加粗** |", StringComparison.Ordinal);
        var rowEnd = rowStart < 0 ? -1 : edited.IndexOf('\n', rowStart);
        if (inserted <= rowStart + "| **加粗** |".Length - 1 || inserted >= rowEnd ||
            edited.Remove(inserted, 1) != firstEdited || ActiveCell(secondTable, 1, 1).Text != "补")
            throw new Exception("Editing the empty cell changed its delimiters, spacing, formatted neighbors, or other table.");

        input = ActiveCell(secondTable, 1, 1);
        Capture(window, Path.Combine(output, "markdown-table-cell-editing.png"));
        ApplicationCommands.Undo.Execute(null, input);
        await SettleMarkdownAsync(window, editor);
        if (document.Text != firstEdited || ActiveCell(secondTable, 1, 1).Text != "")
            throw new Exception("Undo in an active Markdown cell did not restore its source and displayed value.");
        ApplicationCommands.Redo.Execute(null, ActiveCell(secondTable, 1, 1));
        await SettleMarkdownAsync(window, editor);
        if (document.Text != edited || ActiveCell(secondTable, 1, 1).Text != "补")
            throw new Exception("Redo in an active Markdown cell did not restore its source and displayed value.");

        // Saving runs through the window shortcut while keyboard focus stays in the cell editor.
        RevisionShortcut(window, ActiveCell(secondTable, 1, 1), Key.S);
        await WaitUntilAsync(() => File.ReadAllText(file) == edited.ReplaceLineEndings("\r\n"),
            "Ctrl+S did not write the open Markdown cell to disk.");
        var saved = File.ReadAllBytes(file);
        if (!saved.AsSpan().StartsWith(encoding.Preamble) || encoding.GetString(saved.AsSpan(encoding.Preamble.Length)) != edited)
            throw new Exception("Saving edited Markdown cells changed BOM, CRLF, or unrelated source bytes.");
        PressCellKey(ActiveCell(secondTable, 1, 1), Key.Escape);
        await SettleMarkdownAsync(window, editor);
        if (Descendants<TextBox>(ReadTable(secondTable)).Any() || !editor.TextArea.IsKeyboardFocused || document.Text != edited)
            throw new Exception("Escape did not close the Markdown cell editor while keeping its text.");

        input = await ActivateCellAsync(secondTable, 2, 0);
        TypeCellText(input, "`");
        await SettleMarkdownAsync(window, editor);
        var literalTick = edited.Replace("| 左\\|右 | `尾值`  |", "| 左\\|右\\` | `尾值`  |", StringComparison.Ordinal);
        input = ActiveCell(secondTable, 2, 0);
        if (input.Text != "左|右`" || document.Text != literalTick)
            throw new Exception("An unfinished backtick absorbed the neighboring code cell or lost the typed character.");
        ApplicationCommands.Undo.Execute(null, input);
        await SettleMarkdownAsync(window, editor);
        if (document.Text != edited) throw new Exception("Undo did not restore the original escaped cell source.");
        PressCellKey(ActiveCell(secondTable, 2, 0), Key.Escape);

        input = await ActivateCellAsync(firstTable, 1, 0);
        RevisionShortcut(window, input, Key.Oem2);
        await SettleMarkdownAsync(window, editor);
        if (!editor.IsMarkdownSourceMode || !ReferenceEquals(editor.Document, document) || document.Text != edited)
            throw new Exception("Switching to Markdown source from a focused cell lost the edited text.");
        RevisionShortcut(window, editor.TextArea, Key.Oem2);
        await SettleMarkdownAsync(window, editor);
        if (editor.IsMarkdownSourceMode || !ReadTable(firstTable).IsVisible || !ReadTable(secondTable).IsVisible)
            throw new Exception("Returning from source mode did not render both edited tables.");
        await CallAsync(window, "OpenAsync", reopened);
        await SettleMarkdownAsync(window, editor);
        var savedDocument = editor.Document;
        if (savedDocument == document || savedDocument.Text != lineBreak) throw new Exception("Reopen lost saved cell break");
        var savedLine = savedDocument.GetLineByOffset(savedDocument.Text.IndexOf(firstTable, StringComparison.Ordinal));
        editor.ScrollToLine(savedLine.LineNumber);
        await SettleMarkdownAsync(window, editor);
        var savedTable = Descendants<MarkdownTableEditor>(editor).First(t => t.Source.StartsWith(firstTable, StringComparison.Ordinal));
        savedTable.FocusCell(1, 0);
        await SettleMarkdownAsync(window, editor);
        if (Keyboard.FocusedElement is not TextBox { Text: "纸<br />\r\n笔", LineCount: 2 })
            throw new Exception("Reopening the saved file did not restore the two-line cell");
        Console.WriteLine("PASS: native Markdown cell editing, Tab and Shift+Tab, pipes, empty cells, two tables, save, undo and redo.");
    }

    private static async Task CheckMarkdownProjectAsync(MainWindow window, string output)
    {
        var folder = Path.Combine(output, "markdown-in-tex");
        Directory.CreateDirectory(folder);
        var main = Path.Combine(folder, "main.tex");
        var markdown = Path.Combine(folder, "notes.md");
        const string tex = "\\documentclass{article}\n\\begin{document}Example\\end{document}\n";
        File.WriteAllText(main, tex);
        File.WriteAllText(markdown, MarkdownDocumentSample);
        WriteMarkdownSampleImage(Path.Combine(folder, "sample.png"));
        var settings = (AppSettings)Field(window, "_settings")!;
        typeof(MainWindow).GetField("_settings", BindingFlags.Instance | BindingFlags.NonPublic)!
            .SetValue(window, settings with { LivePreview = false });

        await CallAsync(window, "OpenAsync", main);
        var editor = (LatexEditor)window.FindName("Editor");
        // A repeated run may restore another file from this project.
        if (editor.CurrentFilePath != main) await CallAsync(window, "OpenExplorerFileAsync", main);
        if (editor.CurrentFilePath != main || editor.Text != tex)
            throw new Exception("Expected the original TeX source before inserting a draft.");
        window.Activate();
        editor.TextArea.Focus();
        var texDocument = editor.Document;
        texDocument.Insert(texDocument.TextLength, "% a pending TeX edit\n");
        await CallAsync(window, "OpenAsync", markdown);
        await SettleMarkdownAsync(window, editor);
        if (editor.CurrentFilePath != markdown || editor.IsMarkdownSourceMode ||
            ((TexProject)Field(window, "_project")!).MainPath != main ||
            ((TabWorkspace)Field(window, "_workspaceTabs")!).Owner(TabWorkspace.PreviewKey) is null)
            throw new Exception("Opening Markdown did not preserve the containing TeX project and its PDF tab.");

        var noteDocument = editor.Document;
        noteDocument.Insert(noteDocument.TextLength, "\nMarkdown saved on its own.\n");
        await CallAsync(window, "HandleShortcutAsync", CreateKey(window, Key.S, Keyboard.PreviewKeyDownEvent), ModifierKeys.Control);
        if (File.ReadAllText(main) != tex || File.ReadAllText(markdown) != noteDocument.Text)
            throw new Exception("Saving a Markdown tab in a TeX project touched another file or lost its own edit.");
        await CallAsync(window, "OpenExplorerFileAsync", main);
        if (editor.CurrentFilePath != main || editor.Text != texDocument.Text || editor.Text != tex + "% a pending TeX edit\n")
            throw new Exception("Switching from Markdown lost the unsaved TeX tab.");
        await CallAsync(window, "HandleShortcutAsync", CreateKey(window, Key.S, Keyboard.PreviewKeyDownEvent), ModifierKeys.Control);
        await CheckParagraphAsync(window, editor, folder, 30);
        await CheckParagraphAsync(window, editor, folder, 3000);
        await CheckUpcomingPictureAsync(window, editor, folder);
        await CheckMarkdownLinksAsync(window, folder);
        Console.WriteLine("PASS: Markdown in a TeX project kept the PDF tab and the TeX draft, and saved independently.");
    }

    private static async Task CheckMarkdownReloadTabsAsync(MainWindow window, string output)
    {
        const string source = "Intro\n\n| A | B |\n| --- | --- |\n| Echo five | Bravo |\n\nEnd";
        var folder = Directory.CreateDirectory(Path.Combine(output, "reload-tabs")).FullName;
        var files = Enumerable.Range(0, 8).Select(i => Path.Combine(folder, $"page{i}.md")).ToArray();
        foreach (var file in files) File.WriteAllText(file, source);
        var editor = await OpenMarkdownFixtureAsync(window, files[0], source);
        foreach (var path in files.Skip(1).Take(5))
        {
            await CallAsync(window, "OpenExplorerFileAsync", path);
            await SettleMarkdownAsync(window, editor);
        }
        var overlap = false;
        for (var i = 6; i < files.Length; i++)
        {
            var changed = source + $" external {i}";
            File.WriteAllText(files[1], changed);
            await WaitUntilAsync(() => (bool)Field(window, "_externalChangePending")!, "Missing Markdown file notification");
            var start = GC.GetTotalAllocatedBytes(true);
            var clock = Stopwatch.StartNew();
            var refresh = CallAsync(window, "ReloadExternalAsync");
            await Dispatcher.Yield(DispatcherPriority.Normal);
            await CallAsync(window, "OpenExplorerFileAsync", files[i]);
            overlap |= !refresh.IsCompleted;
            if (editor.CurrentFilePath != files[i]) throw new Exception("New Markdown tab did not open");
            await refresh;
            await SettleMarkdownAsync(window, editor);
            var opened = clock.Elapsed.TotalMilliseconds;
            await WaitUntilAsync(() => !(bool)Field(window, "_refreshing")! && !(bool)Field(window, "_externalChangePending")!,
                "External refresh did not settle");
            await SettleMarkdownAsync(window, editor);
            clock.Stop();
            var bytes = GC.GetTotalAllocatedBytes(true) - start;
            var project = (TexProject)Field(window, "_project")!;
            var visible = Descendants<FrameworkElement>(editor).Count(e => e.IsVisible);
            Console.WriteLine($"ReloadTab,{i},{opened:F2},{clock.Elapsed.TotalMilliseconds:F2},{bytes},{visible},{editor.CurrentFilePath == files[i]}");
            if (editor.CurrentFilePath != files[i] || editor.Text != source ||
                !project.Files.Any(f => f.Path == files[1] && f.Content == changed) ||
                !files.Take(i + 1).All(path => project.Files.Any(f => f.Path == path)))
                throw new Exception($"External reload lost a file or switched page{i} to {Path.GetFileName(editor.CurrentFilePath)}");
        }
        if (!overlap) throw new Exception("No file opened during the external refresh");
        var table = Descendants<MarkdownTableEditor>(editor).Single();
        table.FocusCell(1, 0, 2);
        await SettleMarkdownAsync(window, editor);
        await SendMarkdownArrow(window, editor, Key.Right, alt: true);
        if (editor.CurrentFilePath != files[^1] || !editor.Text.Contains("| Bravo | Echo five |"))
            throw new Exception("Row operation targeted the wrong document after refresh");
        editor.Undo();
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != source) throw new Exception("Could not undo after external refresh");
        Console.WriteLine("PASS: concurrent Markdown tab open, external edit, active table move and undo.");
    }

    private static async Task CheckFormattedParagraphInputAsync(MainWindow window, string output)
    {
        var rows = new[] { "正文示例", "**粗体**示例", "*斜体*示例", "「引文」示例", "2026年示例", "\u0060count\u0060示例" };
        var source = "# 开头\n\n" + string.Join("\n\n", rows) + "\n\n| 项目 | 数量 |\n|---|---|\n| 笔 | 2 |\n\n" +
            string.Concat(Enumerable.Range(1, 750).Select(i => $"## 节 {i}\n\n文本与 **重点** 和 *斜体*。\n\n"));
        var path = Path.Combine(output, "formatted-input.md");
        File.WriteAllText(path, source);
        var editor = await OpenMarkdownFixtureAsync(window, path, source);
        editor.ScrollToHome();
        var view = editor.TextArea.TextView;
        var timer = (DispatcherTimer)Field(window, "_indexTimer")!;
        async Task Settle()
        {
            await SettleMarkdownAsync(window, editor);
            if (timer.IsEnabled) await WaitUntilAsync(() => !timer.IsEnabled, "Waiting for paragraph index");
            await SettleMarkdownAsync(window, editor);
        }
        var failures = new List<int>();
        for (var i = 0; i < rows.Length; i++)
        {
            var offset = source.IndexOf(rows[i], StringComparison.Ordinal) + rows[i].Length - 1;
            editor.CaretOffset = offset;
            await Settle();
            var presentation = Field(editor, "_markdown")!;
            var lines = Field(presentation, "_lines");
            var index = Field(window, "_outlineIndex");
            var top = view.GetVisualLine(15)!.VisualTop - view.VerticalOffset;
            double shift = 0;
            void Check(object? sender, EventArgs e)
            {
                if (!view.VisualLinesValid) return;
                var table = view.GetVisualLine(15);
                shift = Math.Max(shift, table == null ? 10000 : Math.Abs(table.VisualTop - view.VerticalOffset - top));
            }
            view.VisualLinesChanged += Check;
            try
            {
                var before = GC.GetTotalAllocatedBytes(true);
                var watch = Stopwatch.StartNew();
                editor.TextArea.PerformTextInput("新");
                await SettleMarkdownAsync(window, editor);
                var layout = watch.Elapsed.TotalMilliseconds;
                await Settle();
                watch.Stop();
                var bytes = GC.GetTotalAllocatedBytes(true) - before;
                var visible = Descendants<FrameworkElement>(editor).Count(e => e.IsVisible);
                Check(null, EventArgs.Empty);
                var local = ReferenceEquals(lines, Field(presentation, "_lines"));
                var reused = index != null && ReferenceEquals(index, Field(window, "_outlineIndex"));
                Console.WriteLine($"ProseInput,{i},{layout:F2},{watch.Elapsed.TotalMilliseconds:F2},{bytes},{visible},{shift:F2},{local},{reused}");
                if (!local || !reused || shift > .1) failures.Add(i);
                if (editor.Text != source.Insert(offset, "新") || editor.CaretOffset != offset + 1)
                    throw new Exception("Paragraph input lost source or caret");
                editor.Undo();
                await Settle();
                if (editor.Text != source || shift > .1 || !ReferenceEquals(lines, Field(presentation, "_lines")))
                    failures.Add(i);
            }
            finally { view.VisualLinesChanged -= Check; }
        }
        if (failures.Count > 0) throw new Exception("Rebuilt or displaced formatted paragraphs " + string.Join(",", failures));

        // Both sides of an edit matter. Turning a rule, list, or reference
        // definition into prose must invalidate the old block and vice versa.
        foreach (var (block, prose) in new[] {
            ("***", "**粗体**"), ("___", "_斜体_"), ("* 列表", "*斜体*"),
            ("21. 数字", "21年"), ("1) 列表", "1项"), ("[链接]: file.md", "「链接」") })
        {
            var previous = "# 前文\n\n" + block + "\n\n[链接]\n\n# 后文";
            editor.Text = previous;
            await SettleMarkdownAsync(window, editor);
            var row = editor.Document.GetLineByNumber(3);
            var presentation = Field(editor, "_markdown")!;
            var oldLines = Field(presentation, "_lines");
            editor.Document.Replace(row.Offset, row.Length, prose);
            await SettleMarkdownAsync(window, editor);
            var next = Field(presentation, "_lines");
            if (ReferenceEquals(oldLines, next)) throw new Exception("Stale block after removing " + block);
            editor.Undo();
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != previous || ReferenceEquals(next, Field(presentation, "_lines")))
                throw new Exception("Stale block after restoring " + block);
        }
        editor.Text = source;
        await Settle();
        Console.WriteLine("PASS: formatted prose, adjacent table, outline reuse, structural conversion and undo.");
    }

    private static async Task CheckParagraphAsync(MainWindow window, LatexEditor editor, string folder, int repetitions)
    {
        var path = Path.Combine(folder, $"typing-{repetitions}.md");
        var paragraph = "这是**粗体**、*斜体*、\u0060a.b\u0060 和 [链接](https://example.com/" + new string('a', 150) + ")。";
        var prefix = "开头\n\n";
        var source = prefix + paragraph + "\n\n| 项目 | 数量 |\n|---|---|\n| 笔 | 2 |\n\n" +
            string.Concat(Enumerable.Repeat("后文段落\n\n", repetitions));
        File.WriteAllText(path, source);
        await CallAsync(window, "OpenExplorerFileAsync", path);
        Keyboard.Focus(editor.TextArea);
        var offset = source.IndexOf("粗体", StringComparison.Ordinal) + 1;
        editor.CaretOffset = offset;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        var view = editor.TextArea.TextView;
        var tableTop = view.GetVisualLine(5)!.VisualTop - view.VerticalOffset;
        var presentation = Field(editor, "_markdown")!;
        var lines = Field(presentation, "_lines");
        var frames = new List<(int Runs, double Top)>();
        void Observe(object? sender, EventArgs e) =>
            frames.Add((view.GetVisualLine(3)?.Elements.Count ?? 0,
                (view.GetVisualLine(5)?.VisualTop ?? double.NegativeInfinity) - view.VerticalOffset));
        view.VisualLinesChanged += Observe;
        try
        {
            for (var i = 0; i < 6; i++)
            {
                var insertion = i < 4 ? offset : i == 4 ? prefix.Length : prefix.Length + paragraph.Length;
                editor.CaretOffset = insertion;
                editor.TextArea.PerformTextInput("新");
                window.UpdateLayout();
                if (editor.Text != source.Insert(insertion, "新")) throw new Exception("Paragraph edit changed other text");
                if (!ReferenceEquals(lines, Field(presentation, "_lines")))
                    throw new Exception("An isolated paragraph edit rebuilt unrelated paragraphs");
                if (i == 0) await SettleMarkdownAsync(window, editor);
                editor.Undo();
                window.UpdateLayout();
                if (editor.Text != source) throw new Exception("Paragraph undo changed source");
            }
            await SettleMarkdownAsync(window, editor);
        }
        finally { view.VisualLinesChanged -= Observe; }
        if (frames.Count == 0 || frames.Any(f => f.Runs < 2 || Math.Abs(f.Top - tableTop) > .1))
            throw new Exception($"Paragraph flashed raw markup or shifted the table from {tableTop}: {string.Join(", ", frames)}");

        // Move the link beyond its former range without reparsing its row.
        // A subsequent structural edit must still hide and reveal its URL.
        var advance = new string('前', 24);
        editor.CaretOffset = 1;
        editor.TextArea.PerformTextInput(advance);
        await SettleMarkdownAsync(window, editor);
        var link = editor.Text.IndexOf("链接", StringComparison.Ordinal);
        void CheckLink(bool revealed)
        {
            var row = view.GetVisualLine(3) ?? throw new Exception("Missing shifted link row");
            var url = editor.Text.IndexOf("https:", StringComparison.Ordinal) - row.FirstDocumentLine.Offset;
            var visible = row.GetVisualColumn(url + 8) - row.GetVisualColumn(url) >= 8;
            if (visible != revealed) throw new Exception($"Shifted URL visibility mismatch at {editor.CaretOffset}");
        }
        CheckLink(false);
        editor.CaretOffset = link + 1;
        await SettleMarkdownAsync(window, editor);
        CheckLink(true);
        editor.Document.Insert(editor.Document.TextLength, "\n# 末尾");
        await SettleMarkdownAsync(window, editor);
        CheckLink(true);
        editor.CaretOffset = 1;
        await SettleMarkdownAsync(window, editor);
        CheckLink(false);
        editor.Undo();
        editor.Undo();
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != source) throw new Exception("Undo after shifted link failed");

        // Positions are in document coordinates even after updating only this paragraph.
        foreach (var sample in new[] { paragraph, "取 $[0,1)$ 和 `a[i]`，见 [甲](a) 和 [乙](b)。" })
        {
            var local = MarkdownDocumentLayout.ParseParagraph(sample, prefix.Length);
            var full = MarkdownDocumentLayout.Parse(prefix + sample);
            if (local == null || !local.Inlines.SequenceEqual(full.Inlines))
                throw new Exception("Local paragraph has incorrect document coordinates");
        }
        if (MarkdownDocumentLayout.ParseParagraph("看 [文][id]", 0) != null ||
            MarkdownDocumentLayout.ParseParagraph(@"看 $\eqref{a}$", 0) != null)
            throw new Exception("Paragraph parsing ignored document-wide dependencies");
        editor.Document.Insert(offset, "\n\n# 插入标题\n\n");
        await SettleMarkdownAsync(window, editor);
        if (view.GetVisualLine(5)?.Elements.FirstOrDefault() is not { } marker || marker is VisualLineText)
            throw new Exception("Structural edit did not rebuild the long document");
        editor.Undo();
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != source || !Descendants<MarkdownTableEditor>(editor).Any())
            throw new Exception("Paragraph structural undo did not restore the table");
        Console.WriteLine($"PASS: No raw line or table displacement in {frames.Count} paragraph layouts.");
    }

    private static async Task CheckUpcomingPictureAsync(MainWindow window, LatexEditor editor, string folder)
    {
        var path = Path.Combine(folder, "approach.md");
        var approach = string.Concat(Enumerable.Repeat(new string('文', 220) + "\n", 36));
        File.WriteAllText(path, approach + "\n![进度图](sample.png)\n\n后文");
        await CallAsync(window, "OpenExplorerFileAsync", path);
        editor.CaretOffset = 0;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        var view = editor.TextArea.TextView;
        editor.ScrollToLine(26);
        await SettleMarkdownAsync(window, editor);
        var probe = (Task)Field(Field(editor, "_markdown")!, "_pictureProbe")!;
        await probe.WaitAsync(TimeSpan.FromSeconds(10));
        if (Descendants<MarkdownPicture>(editor).Any()) throw new Exception("Upcoming image was already visible");

        double? initialHeight = null;
        void Observe(object? sender, EventArgs e)
        {
            if (initialHeight == null && view.GetVisualLine(38) is { } line)
                initialHeight = line.Height;
        }
        view.VisualLinesChanged += Observe;
        try
        {
            editor.ScrollToLine(38);
            await SettleMarkdownAsync(window, editor);
            await WaitForMarkdownAssetsAsync(window, editor);
        }
        finally { view.VisualLinesChanged -= Observe; }
        if (initialHeight == null || view.GetVisualLine(38) is not { } final ||
            Math.Abs(final.Height - initialHeight.Value) > .01 ||
            Descendants<MarkdownPicture>(editor).Single().Child is not Image { Source: not null })
            throw new Exception($"First image layout did not reserve its final height: {initialHeight} vs {view.GetVisualLine(38)?.Height}");
        Console.WriteLine($"PASS: First image layout and final height agree at {initialHeight} DIP.");

        var changed = Path.Combine(folder, "changed.png");
        WriteMarkdownSampleImage(changed);
        editor.ScrollToHome();
        editor.Document.Replace(0, editor.Document.TextLength, approach + "\n![替换图](changed.png)\n\n后文");
        editor.CaretOffset = 0;
        await SettleMarkdownAsync(window, editor);
        editor.ScrollToLine(26);
        await SettleMarkdownAsync(window, editor);
        var second = (Task)Field(Field(editor, "_markdown")!, "_pictureProbe")!;
        if (second == probe) throw new Exception("Replacement image reused a prior metadata task");
        await second.WaitAsync(TimeSpan.FromSeconds(10));
        File.WriteAllText(changed, "invalid image");
        editor.ScrollToLine(38);
        await SettleMarkdownAsync(window, editor);
        await WaitForMarkdownAssetsAsync(window, editor);
        if (Descendants<MarkdownPicture>(editor).Single().Child is not TextBlock error ||
            !error.Text.Contains("无法读取")) throw new Exception("Changed file retained a stale image");
        editor.Undo();
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != File.ReadAllText(path)) throw new Exception("Image fixture undo changed the source");
    }

    private static async Task CheckMarkdownLinksAsync(MainWindow window, string folder)
    {
        var file = Path.Combine(folder, "links.md");
        var other = Path.Combine(folder, "另 一篇.md");
        const string source = "阅读笔记\r\n\r\n[打开文件](另%20一篇.md#结论-1)";
        File.WriteAllText(file, source);
        File.WriteAllText(other, "引言\r\n\r\n##    结论 1 的详细说明\r\n\r\n## 结论 1\r\n");
        await CallAsync(window, "OpenExplorerFileAsync", file);
        var editor = (LatexEditor)window.FindName("Editor");
        Keyboard.Focus(editor.TextArea);
        editor.Select(0, 4);
        RevisionShortcut(window, editor.TextArea, Key.K);
        await SettleMarkdownAsync(window, editor);
        if (!editor.Text.StartsWith("[阅读笔记]()") || editor.CaretOffset != 7)
            throw new Exception($"Link insertion {editor.CaretOffset}: {editor.Text}");
        editor.Undo();
        editor.CaretOffset = 1;
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != source) throw new Exception("Link undo changed text");
        var view = editor.TextArea.TextView;
        var keys = new byte[256];
        if (!GetKeyboardState(keys)) throw new Exception("Cannot read modifier state");
        async Task ClickLink(int line, int column)
        {
            var point = view.GetVisualPosition(new ICSharpCode.AvalonEdit.TextViewPosition(line, column), VisualYPosition.LineMiddle) - view.ScrollOffset;
            await CtrlClick(point);
        }
        const string localLink = "阅读笔记\r\n\r\n[打开标题](#结论-1)\r\n\r\n## 结论 1 的详细说明\r\n\r\n## 结论 1";
        editor.Text = localLink;
        editor.Select(localLink.IndexOf("标题", StringComparison.Ordinal), 0);
        await SettleMarkdownAsync(window, editor);
        await SendMarkdownArrow(window, editor, Key.Enter);
        var split = localLink.Replace("打开标题", "打开](#结论-1)\r\n\r\n[标题");
        if (editor.Text != split) throw new Exception("Local link split changed its target");
        foreach (var line in new[] { 3, 5 })
        {
            editor.Select(1, 0);
            await SettleMarkdownAsync(window, editor);
            await ClickLink(line, 3);
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != split || editor.CaretOffset != editor.Document.GetLineByNumber(7).Offset)
                throw new Exception("Split link did not reach first matching heading from line " + line);
        }
        if (!editor.Undo() || editor.Text != localLink) throw new Exception("Link split undo after navigation");
        editor.Text = source;
        editor.Select(1, 0);
        await SettleMarkdownAsync(window, editor);
        await ClickLink(3, 4);
        await WaitUntilAsync(() => editor.CurrentFilePath == other, "Ctrl+click did not open relative Markdown link");
        await SettleMarkdownAsync(window, editor);
        if (editor.Document.GetLineByOffset(editor.CaretOffset).LineNumber != 3)
            throw new Exception($"Wrong link target at {editor.CaretOffset}");
        Console.WriteLine("PASS: Ctrl+K, undo, Ctrl+click relative Markdown path and heading fragment.");
        if (MarkdownView.TryResolveImage("https://example.org/test.png", folder, true, out _, out _) ||
            MarkdownView.TryResolveImage("file://example.org/shared/a.png", folder, true, out _, out _))
            throw new Exception("Local Markdown accepted remote images");
        var refs = Path.Combine(folder, "references.md");
        WriteMarkdownSampleImage(Path.Combine(folder, "ref-sample.png"));
        const string references = "前文\n\n请看 [说明][guide] 以及 [guide][] 和 [guide]。\n\n![进度图][pic]\n\n" +
            "[guide]: <另 一篇.md#结论-1> \"文档\"\n[pic]: ref-sample.png\n\n行内 ![同一图片][pic] 后文";
        File.WriteAllText(refs, references);
        await CallAsync(window, "OpenExplorerFileAsync", refs);
        Keyboard.Focus(editor.TextArea);
        editor.CaretOffset = 0;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        await WaitForMarkdownAssetsAsync(window, editor);
        VisualLine Row(int n) => view.GetOrConstructVisualLine(editor.Document.GetLineByNumber(n));
        double Width(int n) => Row(n).TextLines.Sum(l => l.WidthIncludingTrailingWhitespace);
        Point At(int row, int column) => view.GetVisualPosition(new ICSharpCode.AvalonEdit.TextViewPosition(row, column),
            VisualYPosition.LineMiddle) - view.ScrollOffset;
        int Pictures() => Descendants<MarkdownPicture>(editor).Count(p => p.Child is Image { Source: not null });
        if (Pictures() != 2) throw new Exception($"Expected two reference images, got {Pictures()}");
        var layout = MarkdownDocumentLayout.Parse(references);
        var labels = layout.Inlines.ToArray().Where(i => i.Kind == MarkdownInlineKind.Link).ToArray();
        if (labels.Length != 4 || !labels.Take(3).All(i => i.Value == "另 一篇.md#结论-1") ||
            references.Substring(labels[0].Start, labels[0].Length) != "说明" ||
            references.Substring(labels[1].Start, labels[1].Length) != "guide")
            throw new Exception($"Incorrect reference spans: {string.Join(", ", labels)}");
        Capture(window, Path.Combine(folder, "references-reading.png"));
        var width = Width(3);
        await MarkdownDragAsync(window, view, At(3, 6), new Vector(), null);
        await SettleMarkdownAsync(window, editor);
        if (Width(3) < width + 32 || editor.CaretOffset != editor.Document.GetLineByNumber(3).Offset + 5)
            throw new Exception("Failed to reveal the clicked reference link");
        Capture(window, Path.Combine(folder, "references-active.png"));
        var picture = Row(5).Elements.OfType<InlineObjectElement>().Single().Element;
        await MarkdownDragAsync(window, (FrameworkElement)picture, Descendants<Image>(picture).Single().TranslatePoint(new Point(14, 12), picture), new Vector(), null);
        await SettleMarkdownAsync(window, editor);
        if (editor.SelectedText != "进度图" || Math.Abs(Width(3) - width) > .1)
            throw new Exception($"Bad reference picture entry: {editor.SelectedText}");
        editor.Select(0, 0);
        editor.CaretOffset = 0;
        await SettleMarkdownAsync(window, editor);
        await WaitForMarkdownAssetsAsync(window, editor);
        var inline = (Border)Row(10).Elements.OfType<InlineObjectElement>().Single().Element;
        var bitmap = Descendants<Image>(inline).Single();
        var imageLeft = bitmap.TranslatePoint(default, inline).X;
        if (inline.Child is not MarkdownPicture content || content.ActualWidth > bitmap.ActualWidth + 1 ||
            Math.Abs(imageLeft - 2) > .5 || Math.Abs(inline.ActualWidth - bitmap.ActualWidth - imageLeft - 4) > .5)
            throw new Exception($"Inline picture left a gap: {inline.ActualWidth} vs {bitmap.ActualWidth}");
        await MarkdownDragAsync(window, inline, new Point(12, 10), new Vector(), null);
        await SettleMarkdownAsync(window, editor);
        if (editor.SelectedText != "同一图片") throw new Exception($"Inline image alt selection: {editor.SelectedText}");
        await WaitForMarkdownAssetsAsync(window, editor);
        var activeImage = Row(10).Elements.OfType<InlineObjectElement>().Single();
        var imageEnd = references.IndexOf(" 后文", StringComparison.Ordinal);
        if (activeImage.DocumentLength != 0 || Row(10).StartOffset + activeImage.RelativeTextOffset != imageEnd ||
            Pictures() != 2 || editor.Text != references)
            throw new Exception($"Missing inline preview after markup: {activeImage.RelativeTextOffset}, {imageEnd}, {Pictures()}");
        Capture(window, Path.Combine(folder, "references-image-edit.png"));
        var labelStart = editor.SelectionStart;
        var labelLength = editor.SelectionLength;
        for (int i = labelStart + labelLength; i <= imageEnd + 1; i++)
            await CheckImageArrow(window, editor, true, i);
        editor.Select(labelStart, labelLength);
        await SettleMarkdownAsync(window, editor);
        await WaitForMarkdownAssetsAsync(window, editor);
        activeImage = Row(10).Elements.OfType<InlineObjectElement>().Single();
        var row = Row(10);
        var visual = row.GetTextLine(activeImage.VisualColumn, false);
        var imageCenter = activeImage.Element.TranslatePoint(new Point(0, activeImage.Element.RenderSize.Height / 2), view).Y;
        var middle = row.GetTextLineVisualYPosition(visual, VisualYPosition.LineTop) - view.VerticalOffset + visual.Baseline - 18 * .38;
        if (Math.Abs(imageCenter - middle) > 1.2) throw new Exception($"Inline image center {imageCenter} vs text {middle}");
        editor.TextArea.PerformTextInput("新图");
        await SettleMarkdownAsync(window, editor);
        await WaitForMarkdownAssetsAsync(window, editor);
        if (editor.Text != references.Replace("同一图片", "新图") || Pictures() != 2 ||
            Descendants<Image>(Row(10).Elements.OfType<InlineObjectElement>().Single().Element).Single() != bitmap ||
            bitmap.ToolTip as string != "新图")
            throw new Exception("Editing inline picture changed its surroundings or removed preview");
        editor.Undo();
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != references) throw new Exception("Inline alt undo changed Markdown");
        editor.Select(imageEnd - 1, 0);
        editor.CaretOffset = imageEnd - 1;
        await SettleMarkdownAsync(window, editor);
        await CheckImageArrow(window, editor, true, imageEnd);
        await CheckImageArrow(window, editor, true, imageEnd + 1);
        await CheckImageArrow(window, editor, false, imageEnd);
        await CheckImageArrow(window, editor, false, imageEnd - 1);
        var longAlt = new string('图', 56);
        var altStart = references.IndexOf("同一图片", StringComparison.Ordinal);
        editor.Document.Insert(altStart, longAlt);
        editor.CaretOffset = altStart + 1;
        await SettleMarkdownAsync(window, editor);
        await WaitForMarkdownAssetsAsync(window, editor);
        var wrappedImage = Row(10);
        if (wrappedImage.TextLines.Count < 2 || Pictures() != 2) throw new Exception("Missing wrapped picture preview");
        var afterImage = imageEnd + longAlt.Length + 2;
        var suffixPoint = At(10, afterImage - wrappedImage.StartOffset + 1);
        await MarkdownDragAsync(window, view, suffixPoint, new Vector(), null);
        await SettleMarkdownAsync(window, editor);
        if (editor.CaretOffset != afterImage || Row(10).Elements.OfType<InlineObjectElement>().Single().DocumentLength == 0)
            throw new Exception($"Click after wrapped preview landed at {editor.CaretOffset} instead of {afterImage}");
        editor.Undo();
        await SettleMarkdownAsync(window, editor);
        var adjacent = "![第二张](ref-sample.png)";
        editor.Document.Insert(imageEnd, adjacent);
        editor.Select(imageEnd - 3, 0);
        editor.CaretOffset = imageEnd - 3;
        await SettleMarkdownAsync(window, editor);
        await WaitForMarkdownAssetsAsync(window, editor);
        if (Pictures() != 3 || Row(10).Elements.OfType<InlineObjectElement>().Count() != 2)
            throw new Exception($"Lost adjacent image, pictures={Pictures()}");
        editor.CaretOffset = imageEnd;
        await SettleMarkdownAsync(window, editor);
        await WaitForMarkdownAssetsAsync(window, editor);
        if (Pictures() != 3) throw new Exception("Adjacent images disappeared at shared boundary");
        editor.Undo();
        await SettleMarkdownAsync(window, editor);
        editor.Document.Insert(imageEnd, "$a+b$");
        editor.CaretOffset = imageEnd - 3;
        await SettleMarkdownAsync(window, editor);
        await WaitForMarkdownAssetsAsync(window, editor);
        if (Pictures() != 2 || !Row(10).Elements.OfType<InlineObjectElement>().Any(e => e.DocumentLength > 0 &&
            Descendants<ChatFormula>(e.Element).Any())) throw new Exception("Formula directly after inline picture disappeared");
        editor.Undo();
        await SettleMarkdownAsync(window, editor);
        editor.Select(0, 0);
        editor.CaretOffset = 0;
        await SettleMarkdownAsync(window, editor);
        var picturePath = references.IndexOf("ref-sample.png", StringComparison.Ordinal);
        editor.Document.Replace(picturePath, "ref-sample.png".Length, "absent.png");
        await SettleMarkdownAsync(window, editor);
        await WaitForMarkdownAssetsAsync(window, editor);
        if (Pictures() != 0) throw new Exception("Stale image after definition update");
        editor.Undo();
        editor.CaretOffset = 0;
        await SettleMarkdownAsync(window, editor);
        await WaitForMarkdownAssetsAsync(window, editor);
        if (Pictures() != 2 || editor.Text != references) throw new Exception("Image reference undo failed");
        var target = references.IndexOf("另 一篇.md", StringComparison.Ordinal);
        editor.Document.Replace(target, "另 一篇.md".Length, "links.md");
        await SettleMarkdownAsync(window, editor);
        async Task CtrlClick(Point location)
        {
            try
            {
                var ctrl = new byte[256];
                ctrl[0x11] = ctrl[0xA2] = 0x80;
                SetKeyboardState(ctrl);
                await MarkdownDragAsync(window, view, location, new Vector(), null);
            }
            finally { SetKeyboardState(keys); }
            await SettleMarkdownAsync(window, editor);
        }
        async Task Follow(int row, int column, string expected)
        {
            var location = At(row, column);
            Console.WriteLine($"Reference at {row}:{column} dpi={VisualTreeHelper.GetDpi(view).PixelsPerInchX} point={location}");
            await CtrlClick(location);
            await WaitUntilAsync(() => editor.CurrentFilePath == expected, "Reference target did not update");
            await SettleMarkdownAsync(window, editor);
        }
        await Follow(3, 6, file);
        await CallAsync(window, "OpenExplorerFileAsync", refs);
        Keyboard.Focus(editor.TextArea);
        editor.Undo();
        editor.CaretOffset = 0;
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != references) throw new Exception("Reference undo lost source");
        // Native messages truncate a fractional device coordinate. Keep
        // the same fraction for the sample one physical pixel to the left.
        await CtrlClick(At(3, 19) - new Vector(1 / VisualTreeHelper.GetDpi(view).DpiScaleX, 0));
        if (editor.CurrentFilePath != refs) throw new Exception("Space before a reference followed the link");
        editor.Select(0, 0);
        editor.CaretOffset = 0;
        await SettleMarkdownAsync(window, editor);
        await Follow(3, 19, other);
        if (editor.Document.GetLineByOffset(editor.CaretOffset).LineNumber != 3)
            throw new Exception("Collapsed reference missed target heading");
        Console.WriteLine("PASS: named links, collapsed references, bare labels, reference image, edited target and undo.");
        var local = Path.Combine(folder, "jump.md");
        var note = "开头\n\n[文内](#摘要) 和脚注[^a] 及公式 $\\eqref{eq:one}$\n\n" +
            "##   摘要在前\n\n# 摘要\n\n`[^a]` 和 `\\eqref{eq:one}`\n\n~~~\n[^a]: 假脚注\n$$\nx=2\\label{eq:one}\n$$\n~~~\n\n[^a]: 说明第一行\n    说明第二行\n\n" +
            string.Concat(Enumerable.Repeat("占位\n\n", 58)) + "$$\nx=1\\label{eq:one}\\tag{7}\n$$\n\n尾部";
        File.WriteAllText(local, note);
        await CallAsync(window, "OpenExplorerFileAsync", local);
        editor.CaretOffset = 0;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        await WaitForMarkdownAssetsAsync(window, editor);
        await CtrlClick(At(3, 3));
        if (editor.TextArea.Caret.Line != 5) throw new Exception("Heading prefix did not select first occurrence");
        var owner = typeof(LatexEditor).GetField("_markdown", BindingFlags.NonPublic | BindingFlags.Instance)!.GetValue(editor)!;
        var field = owner.GetType().GetField("_footnote", BindingFlags.NonPublic | BindingFlags.Instance)!;
        await CtrlClick(At(9, 4));
        if (field.GetValue(owner) != null) throw new Exception("Inline code showed a footnote");
        await CtrlClick(At(9, 16));
        if (view.VerticalOffset > 1) throw new Exception("Inline code triggered an equation jump");
        var rowText = editor.Document.GetText(editor.Document.GetLineByNumber(3));
        var notePosition = At(3, rowText.IndexOf("[^a]", StringComparison.Ordinal) + 3);
        var hwnd = (System.Windows.Interop.HwndSource)PresentationSource.FromVisual(window)!;
        void MoveTo(Point position)
        {
            var device = hwnd.CompositionTarget.TransformToDevice.Transform(view.TranslatePoint(position, (UIElement)hwnd.RootVisual));
            if (!PostMessage(hwnd.Handle, 0x200, 0, CaptionPoint(device))) throw new Exception("Cannot send hover");
        }
        SetCapture(hwnd.Handle);
        try
        {
            MoveTo(notePosition);
            await WaitUntilAsync(() => field.GetValue(owner) is ToolTip { IsOpen: true }, "Hover missed the note");
            MoveTo(At(1, 1));
            await WaitUntilAsync(() => field.GetValue(owner) == null, "Note did not close after moving away");
        }
        finally { ReleaseCapture(); }
        await CtrlClick(notePosition);
        var tip = field.GetValue(owner) as ToolTip;
        if (tip is not { IsOpen: true, Content: TextBlock footnote } || footnote.Text.ReplaceLineEndings("\n") != "说明第一行\n说明第二行")
            throw new Exception("Missing multiline footnote preview");
        tip.UpdateLayout();
        var popupBitmap = new System.Windows.Media.Imaging.RenderTargetBitmap((int)Math.Ceiling(tip.ActualWidth),
            (int)Math.Ceiling(tip.ActualHeight), 96, 96, PixelFormats.Pbgra32);
        popupBitmap.Render(tip);
        var png = new System.Windows.Media.Imaging.PngBitmapEncoder();
        png.Frames.Add(System.Windows.Media.Imaging.BitmapFrame.Create(popupBitmap));
        using (var stream = File.Create(Path.Combine(folder, "note-popup.png"))) png.Save(stream);
        var formula = Descendants<ChatFormula>(view).First(f => f.IsVisible);
        var center = formula.TranslatePoint(new Point(formula.ActualWidth / 2, formula.ActualHeight / 2), view);
        await CtrlClick(center);
        await WaitForMarkdownAssetsAsync(window, editor);
        var targetLine = editor.Document.GetLineByOffset(note.IndexOf("$$\nx=1", StringComparison.Ordinal));
        if (!view.VisualLines.Any(l => l.FirstDocumentLine == targetLine) || tip.IsOpen || editor.Text != note)
            throw new Exception($"Equation reference missed target {targetLine.LineNumber} with offset {view.VerticalOffset}");
        Console.WriteLine("PASS: first matching heading, note popup, equation reference scroll and unchanged Markdown.");
    }

    private static async Task CheckMarkdownPerformanceAsync(MainWindow window, string output)
    {
        var folder = Path.Combine(output, "markdown-performance-fixture");
        Directory.CreateDirectory(folder);
        var main = Path.Combine(folder, "main.tex");
        var markdown = Path.Combine(folder, "notes.md");
        var repetitions = Environment.GetEnvironmentVariable("TEXEED_MARKDOWN_SHORT_FIXTURE") == "1" ? 36 : 72;
        var source = string.Join("\n\n", Enumerable.Repeat(MarkdownDocumentSample, repetitions));
        File.WriteAllText(main, "\\documentclass{article}\n\\begin{document}Example\\end{document}\n");
        File.WriteAllText(markdown, source);
        WriteMarkdownSampleImage(Path.Combine(folder, "sample.png"));
        await CallAsync(window, "OpenAsync", main);
        var editor = (LatexEditor)window.FindName("Editor");
        await SettleMarkdownAsync(window, editor);
        window.Activate();
        FocusManager.SetFocusedElement(window, editor.TextArea);
        Keyboard.Focus(editor.TextArea);
        var indexTimer = (DispatcherTimer)Field(window, "_indexTimer")!;

        async Task WaitForIndexAsync()
        {
            if (!indexTimer.IsEnabled) return;
            await WaitUntilAsync(() => !indexTimer.IsEnabled, "The queued index update did not finish.");
            await SettleMarkdownAsync(window, editor);
        }

        async Task<object> MeasureAsync(Func<Task> action, Func<Task> reset)
        {
            var samples = new List<object>();
            for (var run = 0; run < 9; run++)
            {
                await reset();
                await SettleMarkdownAsync(window, editor);
                await WaitForIndexAsync();
                var before = GC.GetTotalAllocatedBytes(precise: true);
                var watch = Stopwatch.StartNew();
                await action();
                await SettleMarkdownAsync(window, editor);
                var layoutMs = watch.Elapsed.TotalMilliseconds;
                await WaitForMarkdownAssetsAsync(window, editor);
                var assetsMs = watch.Elapsed.TotalMilliseconds;
                await WaitForIndexAsync();
                watch.Stop();
                var allocated = GC.GetTotalAllocatedBytes(precise: true) - before;
                if (run < 2) continue;
                var visualNodes = Descendants<FrameworkElement>(editor);
                samples.Add(new { layoutMs, assetsMs, settledMs = watch.Elapsed.TotalMilliseconds, allocatedBytes = allocated,
                    visibleControls = visualNodes.Count(node => node.IsVisible && !VisibleBounds(node, window).IsEmpty),
                    visibleLines = editor.TextArea.TextView.VisualLines.Count });
            }
            return samples;
        }

        async Task OpenMarkdownAsync()
        {
            Invoke(window, "OpenExplorerFile", markdown);
            await WaitUntilAsync(() => editor.CurrentFilePath == markdown, "Project Markdown tab was not selected.");
        }

        await SettleMarkdownAsync(window, editor);
        var beforeFirstOpen = GC.GetTotalAllocatedBytes(precise: true);
        var firstOpenClock = Stopwatch.StartNew();
        await OpenMarkdownAsync();
        await SettleMarkdownAsync(window, editor);
        var firstOpenLayout = firstOpenClock.Elapsed.TotalMilliseconds;
        await WaitForMarkdownAssetsAsync(window, editor);
        var firstOpenAssets = firstOpenClock.Elapsed.TotalMilliseconds;
        await WaitForIndexAsync();
        firstOpenClock.Stop();
        var firstOpen = new { layoutMs = firstOpenLayout, assetsMs = firstOpenAssets, settledMs = firstOpenClock.Elapsed.TotalMilliseconds,
            allocatedBytes = GC.GetTotalAllocatedBytes(precise: true) - beforeFirstOpen };
        var open = await MeasureAsync(OpenMarkdownAsync, () => { Invoke(window, "OpenExplorerFile", main); return Task.CompletedTask; });

        var bold = editor.Text.IndexOf("粗体文字", StringComparison.Ordinal);
        var caret = await MeasureAsync(() => { editor.CaretOffset = bold + 2; return Task.CompletedTask; },
            () => { editor.CaretOffset = 0; return Task.CompletedTask; });
        var edit = await MeasureAsync(() => { editor.TextArea.PerformTextInput("新"); return Task.CompletedTask; }, () =>
        {
            if (editor.Document.UndoStack.CanUndo) editor.Document.UndoStack.Undo();
            editor.CaretOffset = bold + 2;
            return Task.CompletedTask;
        });
        editor.Document.UndoStack.Undo();
        var scroll = await MeasureAsync(() =>
        {
            for (var step = 1; step <= 6; step++)
            {
                editor.ScrollToVerticalOffset(step * 80);
                window.UpdateLayout();
            }
            return Task.CompletedTask;
        }, () => { editor.ScrollToVerticalOffset(0); return Task.CompletedTask; });
        if (editor.Text != source || editor.VerticalOffset <= 0)
            throw new Exception("Markdown performance fixture modified source or failed to scroll.");

        var tableOffset = source.IndexOf("| 项目 |", StringComparison.Ordinal);
        var tableLine = editor.Document.GetLineByOffset(tableOffset);
        var hasCellEditor = false;
        Task ActivateTableAsync()
        {
            var table = editor.TextArea.TextView.GetOrConstructVisualLine(tableLine).Elements.OfType<InlineObjectElement>().Single().Element;
            var cell = Descendants<Border>(table).FirstOrDefault(border => Equals(border.Tag, (1, 0)));
            hasCellEditor = cell is not null;
            (cell ?? table).RaiseEvent(new MouseButtonEventArgs(Mouse.PrimaryDevice, Environment.TickCount, MouseButton.Left)
                { RoutedEvent = Mouse.PreviewMouseDownEvent });
            (cell ?? table).RaiseEvent(new MouseButtonEventArgs(Mouse.PrimaryDevice, Environment.TickCount, MouseButton.Left)
                { RoutedEvent = Mouse.PreviewMouseUpEvent });
            return Task.CompletedTask;
        }
        Task ExitTableAsync()
        {
            editor.TextArea.Focus();
            editor.CaretOffset = 0;
            editor.ScrollToVerticalOffset(0);
            return Task.CompletedTask;
        }

        var tableFocus = await MeasureAsync(ActivateTableAsync, ExitTableAsync);
        if (hasCellEditor ? Keyboard.FocusedElement is not TextBox { Text: "纸笔" } : editor.CaretOffset != tableOffset)
            throw new Exception("The table activation benchmark did not enter the table editing surface.");

        var cellTextEnd = source.IndexOf("纸笔", tableOffset, StringComparison.Ordinal) + "纸笔".Length;
        void UndoTableTyping()
        {
            if (editor.Document.TextLength == source.Length) return;
            if (hasCellEditor && Keyboard.FocusedElement is TextBox input)
                ApplicationCommands.Undo.Execute(null, input);
            else editor.Undo();
        }
        var tableEdit = await MeasureAsync(() =>
        {
            if (GetFocus() == 0) throw new Exception("The table typing benchmark has no focused HWND.");
            SendUnicodeInput(GetFocus(), 0x0102, '册', 1);
            return Task.CompletedTask;
        }, async () =>
        {
            UndoTableTyping();
            await ExitTableAsync();
            await SettleMarkdownAsync(window, editor);
            await ActivateTableAsync();
            await SettleMarkdownAsync(window, editor);
            if (hasCellEditor && Keyboard.FocusedElement is TextBox input)
                input.Select(input.Text.Length, 0);
            else editor.CaretOffset = cellTextEnd;
        });
        if (editor.Text != source.Insert(cellTextEnd, "册"))
            throw new Exception("The table typing benchmark did not edit the requested cell.");
        UndoTableTyping();
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != source) throw new Exception("The table typing benchmark did not restore its fixture.");

        var version = typeof(MainWindow).Assembly.GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion;
        var dpi = VisualTreeHelper.GetDpi(editor);
        var result = new { version, repetitions, editorWidth = editor.ActualWidth, editorHeight = editor.ActualHeight,
            dpi = dpi.PixelsPerInchX, operatingSystem = Environment.OSVersion.VersionString, runtime = Environment.Version.ToString(),
            documentLength = source.Length, liveLayout = MarkdownLayoutTask is not null, keyboardFocus = editor.TextArea.IsKeyboardFocused,
            firstOpen, hasCellEditor, scenarios = new { open, caret, edit, scroll, tableFocus, tableEdit } };
        File.WriteAllText(Path.Combine(output, "markdown-performance.json"),
            JsonSerializer.Serialize(result, new JsonSerializerOptions { WriteIndented = true }));
        Capture(window, Path.Combine(output, "markdown-performance.png"));
        Console.WriteLine("PASS: Markdown project performance fixture recorded opening, caret movement, typing and scrolling.");
    }
}
