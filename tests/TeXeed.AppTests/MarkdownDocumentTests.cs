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

    private static readonly PropertyInfo? MarkdownLayoutTask = typeof(LatexEditor).GetProperty(
        "MarkdownLayoutTask", BindingFlags.Instance | BindingFlags.NonPublic);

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

    private static void WriteMarkdownSampleImage(string path)
    {
        var visual = new DrawingVisual();
        using (var drawing = visual.RenderOpen())
        {
            drawing.DrawRectangle(Brushes.AliceBlue, null, new Rect(0, 0, 180, 60));
            drawing.DrawRectangle(Brushes.LightSteelBlue, null, new Rect(12, 24, 156, 12));
            drawing.DrawRectangle(Brushes.SteelBlue, null, new Rect(12, 24, 110, 12));
        }
        var target = new RenderTargetBitmap(180, 60, 96, 96, PixelFormats.Pbgra32);
        target.Render(visual);
        var encoder = new PngBitmapEncoder();
        encoder.Frames.Add(BitmapFrame.Create(target));
        using var stream = File.Create(path);
        encoder.Save(stream);
    }

    private static async Task CheckMarkdownDocumentAsync(MainWindow window, string output)
    {
        var folder = Path.Combine(output, "markdown-fixture");
        Directory.CreateDirectory(folder);
        var file = Path.Combine(folder, "阅读笔记.MARKDOWN");
        var original = MarkdownDocumentSample.ReplaceLineEndings("\r\n") + "\r\n";
        var encoding = new UTF8Encoding(encoderShouldEmitUTF8Identifier: true);
        File.WriteAllText(file, original, encoding);
        WriteMarkdownSampleImage(Path.Combine(folder, "sample.png"));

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
            !window.Title.Contains(Path.GetFileName(file), StringComparison.Ordinal))
        {
            Capture(window, Path.Combine(output, "markdown-open-failure.png"));
            throw new Exception($"Standalone Markdown open: keyboard focus={editor.TextArea.IsKeyboardFocused}, " +
                $"focused={Keyboard.FocusedElement?.GetType().Name}, path={editor.CurrentFilePath}, title={window.Title}, " +
                $"source mode={editor.IsMarkdownSourceMode}, preview tab={tabs.Owner(TabWorkspace.PreviewKey)}, " +
                $"matches source={document.Text.ReplaceLineEndings("\r\n") == original}.");
        }

        VisualLine ReadLine(int number) => editor.TextArea.TextView.GetOrConstructVisualLine(document.GetLineByNumber(number));
        double LineWidth(int number) => ReadLine(number).TextLines.Sum(line => line.WidthIncludingTrailingWhitespace);
        Console.WriteLine("Markdown keyboard focus established; checking rendered blocks.");
        var headingHeight = ReadLine(1).Height;
        if (headingHeight <= ReadLine(3).Height + 2)
            throw new Exception("Markdown heading did not render larger than the paragraph.");
        foreach (var block in new[] { "| 项目 |", "$$", "![进度图]" })
        {
            var sourceLine = document.GetLineByOffset(document.Text.IndexOf(block, StringComparison.Ordinal)).LineNumber;
            if (!ReadLine(sourceLine).Elements.OfType<InlineObjectElement>().Any())
                throw new Exception($"No rich Markdown rendering for the block starting with {block}.");
        }
        var tableOffset = document.Text.IndexOf("| 项目 |", StringComparison.Ordinal);
        var tableLine = document.GetLineByOffset(tableOffset).LineNumber;
        var table = ReadLine(tableLine).Elements.OfType<InlineObjectElement>().Single().Element;
        table.RaiseEvent(new MouseButtonEventArgs(Mouse.PrimaryDevice, Environment.TickCount, MouseButton.Left)
            { RoutedEvent = UIElement.PreviewMouseLeftButtonDownEvent });
        await SettleMarkdownAsync(window, editor);
        if (editor.CaretOffset != tableOffset || editor.IsMarkdownSourceMode ||
            ReadLine(tableLine).Elements.OfType<InlineObjectElement>().Any())
            throw new Exception("Clicking a rendered Markdown table did not expose that block for editing.");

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
            if (i == 0)
            {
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
        Console.WriteLine("PASS: standalone Markdown, input in a rendered span, Ctrl+/, undo/redo, themes and lossless save.");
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
        Invoke(window, "OpenExplorerFile", main);
        if (editor.CurrentFilePath != main || editor.Text != texDocument.Text)
            throw new Exception("Switching from Markdown lost the unsaved TeX tab.");
        await CallAsync(window, "HandleShortcutAsync", CreateKey(window, Key.S, Keyboard.PreviewKeyDownEvent), ModifierKeys.Control);
        Console.WriteLine("PASS: Markdown in a TeX project kept the PDF tab and the TeX draft, and saved independently.");
    }

    private static async Task CheckMarkdownPerformanceAsync(MainWindow window, string output)
    {
        var folder = Path.Combine(output, "markdown-performance-fixture");
        Directory.CreateDirectory(folder);
        var main = Path.Combine(folder, "main.tex");
        var markdown = Path.Combine(folder, "notes.md");
        const int repetitions = 72;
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
        var version = typeof(MainWindow).Assembly.GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion;
        var dpi = VisualTreeHelper.GetDpi(editor);
        var result = new { version, repetitions, editorWidth = editor.ActualWidth, editorHeight = editor.ActualHeight,
            dpi = dpi.PixelsPerInchX, operatingSystem = Environment.OSVersion.VersionString, runtime = Environment.Version.ToString(),
            documentLength = source.Length, liveLayout = MarkdownLayoutTask is not null, keyboardFocus = editor.TextArea.IsKeyboardFocused,
            firstOpen, scenarios = new { open, caret, edit, scroll } };
        File.WriteAllText(Path.Combine(output, "markdown-performance.json"),
            JsonSerializer.Serialize(result, new JsonSerializerOptions { WriteIndented = true }));
        Capture(window, Path.Combine(output, "markdown-performance.png"));
        Console.WriteLine("PASS: Markdown project performance fixture recorded opening, caret movement, typing and scrolling.");
    }
}
