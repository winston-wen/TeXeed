using System.IO;
using System.Windows.Controls;
using System.Windows.Input;
using TeXeed.App;
using TeXeed.App.Controls;

internal static partial class Program
{
    // Only run against isolated copies. Real reading material stays outside the repository.
    private static async Task CheckMarkdownSamplesAsync(MainWindow window, string output, string directory)
    {
        var index = 0;
        foreach (var path in Directory.EnumerateFiles(directory, "*.md"))
        {
            index++;
            var bytes = File.ReadAllBytes(path);
            var allocated = GC.GetTotalAllocatedBytes(true);
            await CallAsync(window, "OpenAsync", path);
            var editor = (LatexEditor)window.FindName("Editor");
            window.Activate();
            Keyboard.Focus(editor.TextArea);
            editor.CaretOffset = 0;
            await SettleMarkdownAsync(window, editor);
            var doc = editor.Document;
            await CheckSampleWheelAsync(window, editor, Path.Combine(output, $"wheel-{index}.csv"));
            var layout = MarkdownDocumentLayout.Parse(doc.Text);
            var math = layout.Inlines.ToArray().Where(i => i.Kind == MarkdownInlineKind.Math).Select(i => (i.Value!, false))
                .Concat(layout.Blocks.Where(i => i.Kind == MarkdownBlockKind.Math).Select(i => (i.Value!, true))).Distinct().ToList();
            var all = math.Select(m => new ChatFormula(m.Item1, m.Item2)).ToArray();
            await Task.WhenAll(all.Select(f => f.RenderTask)).WaitAsync(TimeSpan.FromSeconds(80));
            Console.WriteLine($"Sample {index}: {math.Count} unique formulas, {all.Count(f => f.Error != null)} errors.");
            foreach (var f in all.Where(f => f.Error != null).Take(12))
                Console.WriteLine($"Error: {f.Source[..Math.Min(f.Source.Length, 64)]} => {f.Error![..Math.Min(f.Error!.Length, 100)]}");
            if (all.Any(f => f.Error != null)) throw new Exception("Sample formulas failed to render");
            await WaitForMarkdownAssetsAsync(window, editor);
            var coldBytes = GC.GetTotalAllocatedBytes(true) - allocated;
            int VisibleCount() => Descendants<System.Windows.FrameworkElement>(editor)
                .Count(e => e.IsVisible && !VisibleBounds(e, window).IsEmpty);
            Console.WriteLine($"Sample {index} cold bytes={coldBytes} visible={VisibleCount()}");
            if (Environment.GetEnvironmentVariable("TEXEED_MARKDOWN_REPEAT_WHEEL") == "1")
            {
                allocated = GC.GetTotalAllocatedBytes(true);
                await CheckSampleWheelAsync(window, editor, Path.Combine(output, $"warm-{index}.csv"));
                await WaitForMarkdownAssetsAsync(window, editor);
                var warmBytes = GC.GetTotalAllocatedBytes(true) - allocated;
                Console.WriteLine($"Sample {index} warm bytes={warmBytes} visible={VisibleCount()}");
            }
            Capture(window, Path.Combine(output, $"sample-{index}.png"));
            foreach (var image in layout.Blocks.Where(i => i.Kind == MarkdownBlockKind.Image))
            {
                var ln = doc.GetLineByOffset(image.Start).LineNumber;
                editor.ScrollToLine(ln);
                await SettleMarkdownAsync(window, editor);
                await WaitForMarkdownAssetsAsync(window, editor);
                Capture(window, Path.Combine(output, $"sample-{index}-{ln}.png"));
                if (!Descendants<MarkdownPicture>(editor).Any(p => p.Child is Image { Source: not null }))
                    throw new Exception($"Missing image at line {ln}");
            }
            if (!File.ReadAllBytes(path).SequenceEqual(bytes) || editor.Text.ReplaceLineEndings() != File.ReadAllText(path).ReplaceLineEndings())
                throw new Exception("Reading changed source");
        }
        if (index == 0) throw new Exception("Empty sample folder");
    }

    private static async Task CheckSampleWheelAsync(MainWindow window, LatexEditor editor, string report)
    {
        var view = editor.TextArea.TextView;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        await WaitForMarkdownAssetsAsync(window, editor);
        var step = System.Windows.SystemParameters.WheelScrollLines * view.DefaultLineHeight;
        if (step <= 0 || step >= editor.ViewportHeight) throw new Exception("Sample probe requires line wheel scrolling");
        var rows = new List<string> { "direction,step,startMs,layoutMs,bytes,offset,delta,line,moved,extent,layouts,gcPauseMs,gen2Collections" };
        var clock = System.Diagnostics.Stopwatch.StartNew();
        var errors = 0;
        var layouts = 0;
        void CountLayout(object? sender, EventArgs args) => layouts++;
        view.VisualLinesChanged += CountLayout;
        foreach (var direction in new[] { 1, -1 })
        {
            for (var n = 0; ; n++)
            {
                if (n >= 10000) throw new Exception("Sample wheel did not reach the edge");
                if (!view.VisualLinesValid) window.UpdateLayout();
                var prior = view.VisualLines.ToDictionary(l => l.FirstDocumentLine.LineNumber, l => l.VisualTop - view.VerticalOffset);
                var offset = view.VerticalOffset;
                layouts = 0;
                var pause = GC.GetTotalPauseDuration();
                var gen2 = GC.CollectionCount(2);
                var start = clock.Elapsed.TotalMilliseconds;
                var allocated = GC.GetAllocatedBytesForCurrentThread();
                var wheel = new MouseWheelEventArgs(Mouse.PrimaryDevice, Environment.TickCount, -120 * direction)
                    { RoutedEvent = Mouse.PreviewMouseWheelEvent };
                view.RaiseEvent(wheel);
                if (!wheel.Handled) throw new Exception("Sample wheel not handled");
                // Include preparation posted at Background during this wheel's layout.
                await window.Dispatcher.InvokeAsync(() => { }, System.Windows.Threading.DispatcherPriority.Background);
                window.UpdateLayout();
                await window.Dispatcher.InvokeAsync(() => { }, System.Windows.Threading.DispatcherPriority.ContextIdle);
                window.UpdateLayout();
                var ms = clock.Elapsed.TotalMilliseconds - start;
                var bytes = GC.GetAllocatedBytesForCurrentThread() - allocated;
                var line = view.VisualLines.Where(l => prior.ContainsKey(l.FirstDocumentLine.LineNumber))
                    .MinBy(l => Math.Abs(l.VisualTop - view.VerticalOffset - editor.ViewportHeight * .4));
                var number = line?.FirstDocumentLine.LineNumber ?? -1;
                var moved = line == null ? double.NaN : prior[number] - line.VisualTop + view.VerticalOffset;
                rows.Add(FormattableString.Invariant($"{direction},{n},{start:F2},{ms:F2},{bytes},{view.VerticalOffset:F2},{view.VerticalOffset-offset:F2},{number},{moved:F2},{editor.ExtentHeight:F2},{layouts},{(GC.GetTotalPauseDuration()-pause).TotalMilliseconds:F2},{GC.CollectionCount(2)-gen2}"));
                var edge = direction > 0 ? view.VerticalOffset + editor.ViewportHeight >= editor.ExtentHeight - .1 : view.VerticalOffset <= .1;
                if (line == null || (!edge && Math.Abs(moved * direction - step) > 1)) errors++;
                if (edge) break;
                if (ms < 15) await Task.Delay(Math.Max(1, 15 - (int)ms));
            }
            await Task.Delay(400);
        }
        view.VisualLinesChanged -= CountLayout;
        File.WriteAllLines(report, rows);
        Console.WriteLine($"Sample wheel events={rows.Count - 1}, movement errors={errors}");
        if (errors > 0) throw new Exception($"Sample wheel movement mismatch, see {report}");
    }
}
