using System.Diagnostics;
using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using TeXeed.App;
using TeXeed.App.AI;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static async Task CheckTableWheelAsync(MainWindow window, string output)
    {
        static string Group(int index, bool table) =>
            $"记录第 {index + 1} 组结果，观察下列数据。\n\n" +
            (table ? "|时间|距离|速度|备注|\n|---|---|---|---|\n" : "") +
            string.Join(table ? "\n" : "\n\n", Enumerable.Range(1, 8).Select(j =>
                table ? $"|第 {j} 秒|{j * 3} 米|3 米每秒|保持匀速|" : $"第 {j} 秒，{j * 3} 米，3 米每秒，保持匀速。"));

        var ai = (AiPanel)Field(window, "_aiPanel")!;
        var book = (AiNotebook)Field(ai, "_book")!;
        Invoke(window, "OpenAiTab");
        var samples = new List<object>();
        foreach (var count in new[] { 0, 4, 32 })
        {
            book.Turns.Clear(); book.Entries.Clear();
            var text = string.Join("\n\n", Enumerable.Range(0, 32).Select(i => Group(i, i < count)));
            var build = Stopwatch.GetTimestamp();
            book.Turns.Add(new("分析记录", text) { Segments = [new() { Id = "answer", Kind = "final", Text = text }] });
            Invoke(ai, "RefreshTranscript"); window.UpdateLayout(); await Task.Delay(150);
            var scroll = (ScrollViewer)ai.FindName("MessagesScroll");
            scroll.ScrollToTop(); window.UpdateLayout();
            var view = AnnotationVisuals<MarkdownView>(ai).First(v => v.Markdown == text);
            await view.RenderTask;
            scroll.ScrollToVerticalOffset(250); window.UpdateLayout();
            async Task Idle() => await window.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            await Idle();
            var open = Stopwatch.GetElapsedTime(build).TotalMilliseconds;
            var frames = new List<double>();
            // Force a complete software redraw separately from wheel processing and deferred layout.
            var bitmap = new System.Windows.Media.Imaging.RenderTargetBitmap((int)scroll.ActualWidth, (int)scroll.ActualHeight, 96, 96, PixelFormats.Pbgra32);
            var times = new List<double>(); var bytes = new List<long>(); var layout = new List<double>();
            var controls = AnnotationVisuals<Control>(view).ToArray();
            var realized = controls.Length;
            var visible = controls.Count(c => c.IsVisible && c.TransformToAncestor(scroll)
                .TransformBounds(new Rect(c.RenderSize)).IntersectsWith(new Rect(scroll.RenderSize)));
            var tables = AnnotationVisuals<ScrollViewer>(view).Where(s => s.Content is MarkdownView).ToArray();
            if (tables.Length != count) throw new Exception("Incorrect table count");
            void CheckPaint()
            {
                foreach (var table in tables)
                {
                    var top = table.TranslatePoint(new Point(), scroll).Y;
                    if (top < scroll.ActualHeight && top + table.ActualHeight > 0 && ((MarkdownView)table.Content).TableHost?.Parked == true)
                        throw new Exception("Visible table was not painted");
                }
            }
            for (int k = 0; k < 45; k++)
            {
                var previous = scroll.VerticalOffset;
                var y = view.TranslatePoint(new Point(), scroll).Y;
                var start = GC.GetAllocatedBytesForCurrentThread();
                var stamp = Stopwatch.GetTimestamp();
                var origin = scroll.InputHitTest(new Point(100, 120)) as UIElement ?? view;
                origin.RaiseEvent(new MouseWheelEventArgs(Mouse.PrimaryDevice, Environment.TickCount, k < 32 ? -120 : 120)
                { RoutedEvent = UIElement.PreviewMouseWheelEvent });
                window.UpdateLayout();
                var sync = Stopwatch.GetElapsedTime(stamp).TotalMilliseconds;
                await Idle();
                var ms = Stopwatch.GetElapsedTime(stamp).TotalMilliseconds;
                var alloc = GC.GetAllocatedBytesForCurrentThread() - start;
                stamp = Stopwatch.GetTimestamp();
                bitmap.Render(scroll);
                if (k >= 5) frames.Add(Stopwatch.GetElapsedTime(stamp).TotalMilliseconds);
                CheckPaint();
                var move = scroll.VerticalOffset - previous;
                if (move * (k < 32 ? 1 : -1) <= 0 || Math.Abs(y - view.TranslatePoint(new Point(), scroll).Y - move) > 1)
                    throw new Exception($"Wheel {k} moved {move} at {previous} in {count} tables.");
                if (k >= 5) { times.Add(ms); bytes.Add(alloc); layout.Add(sync); }
            }
            if (count == 32)
            {
                if (tables.Count(s => ((MarkdownView)s.Content).TableHost?.Parked != true) > 10) throw new Exception("Offscreen tables kept painting");
                Capture(window, Path.Combine(output, "table-wheel.png"));
                var last = (MarkdownView)tables.MaxBy(s => s.TranslatePoint(new Point(), scroll).Y)!.Content;
                var cell = ((Table)last.Document.Blocks.FirstBlock!).RowGroups[0].Rows[1].Cells[0];
                var pointer = ((Paragraph)cell.Blocks.FirstBlock!).ContentStart;
                if (view.BookmarkPoint(pointer) is not { } location || location.Y < view.ActualHeight / 2)
                    throw new Exception("Offscreen table lost its bookmark position");
                scroll.ScrollToBottom(); await Idle(); CheckPaint();
                scroll.ScrollToTop(); await Idle(); CheckPaint();
                window.Width -= 100; await Idle(); CheckPaint();
                window.Width += 100; await Idle(); CheckPaint();
                var copy = view.CopySource(view.Document.ContentStart, view.Document.ContentEnd);
                if (!copy.Contains("第 32 组结果") || copy.Split("保持匀速").Length != 32 * 8 + 1)
                    throw new Exception("Lost offscreen content");
            }
            Console.WriteLine($"{count} tables: median {times.Order().ElementAt(20):F2} ms, p95 {times.Order().ElementAt(37):F2}, sync {layout.Order().ElementAt(20):F2}, {bytes.Order().ElementAt(20)} B, {realized} controls, draw {frames.Order().ElementAt(20):F2}, open {open:F2}");
            samples.Add(new { count, times, bytes, layout, realized, visible, frames, open });
            File.WriteAllText(Path.Combine(output, "tables.json"), JsonSerializer.Serialize(samples));
        }
        // Crossing uncached turns also exercises the idle neighbor prefetch.
        foreach (var count in new[] { 0, 4 })
        {
            book.Turns.Clear();
            for (int i = 0; i < 20; i++)
            {
                var text = string.Join("\n\n", Enumerable.Range(0, 4).Select(n => Group(i, n < count)));
                book.Turns.Add(new("第" + i + "轮", text) { Segments = [new() { Id = "answer", Kind = "final", Text = text }] });
            }
            Invoke(ai, "RefreshTranscript"); window.UpdateLayout(); await Task.Delay(200);
            var scroll = (ScrollViewer)ai.FindName("MessagesScroll");
            scroll.ScrollToTop(); window.UpdateLayout(); await Task.Delay(250);
            var times = new List<double>(); var bytes = new List<long>();
            for (int i = 0; i < 150; i++)
            {
                var start = GC.GetAllocatedBytesForCurrentThread();
                var stamp = Stopwatch.GetTimestamp();
                scroll.RaiseEvent(new MouseWheelEventArgs(Mouse.PrimaryDevice, Environment.TickCount, -240) { RoutedEvent = UIElement.PreviewMouseWheelEvent });
                await window.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
                times.Add(Stopwatch.GetElapsedTime(stamp).TotalMilliseconds);
                bytes.Add(GC.GetAllocatedBytesForCurrentThread() - start);
            }
            if (scroll.VerticalOffset <= 0) throw new Exception("Cold wheel did not move");
            Console.WriteLine($"cold {count}: {times.Sum():F1}ms, {times.Count(x => x > 16)} stalls, peak {times.Max():F1}, {bytes.Sum()} bytes, offset {scroll.VerticalOffset}");
            samples.Add(new { cold = count, times, bytes });
            File.WriteAllText(Path.Combine(output, "tables.json"), JsonSerializer.Serialize(samples));
        }
    }
}
