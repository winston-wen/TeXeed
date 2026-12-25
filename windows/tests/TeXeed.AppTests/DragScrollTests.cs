using System.Diagnostics;
using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Threading;
using TeXeed.App.AI;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static async Task CheckDualButtonDragAsync(Window owner, string output, bool supported)
    {
        static void Check(bool value, string message) { if (!value) throw new InvalidOperationException(message); }
        var preview = new PdfPreview();
        using var panel = new AiPanel(new AiConnection(new AiFakeHandler()));
        var host = new Window { Owner = owner, Width = 980, Height = 700, Topmost = true, Content = preview };
        host.Show();
        var source = (HwndSource)PresentationSource.FromVisual(host)!;
        var keys = new byte[256];
        Check(GetKeyboardState(keys), "Could not read the private desktop mouse state");

        async Task Settle()
        {
            await host.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            host.UpdateLayout();
        }

        async Task MouseMessage(FrameworkElement viewer, uint message, int buttons, Point position)
        {
            var state = (byte[])keys.Clone();
            state[1] = (byte)((buttons & 1) == 0 ? 0 : 0x80);
            state[2] = (byte)((buttons & 2) == 0 ? 0 : 0x80);
            SetKeyboardState(state);
            var local = viewer.TranslatePoint(position, (UIElement)source.RootVisual);
            var device = source.CompositionTarget.TransformToDevice.Transform(local);
            Check(PostMessage(source.Handle, message, buttons, CaptionPoint(device)), "Could not post a mouse message");
            await Settle();
        }

        var samples = new List<object>();
        async Task Exercise(ScrollViewer outer, ScrollViewer horizontal, Func<Point> startPoint, Func<Point> mark,
            Func<Task> reset, string label, bool rightFirst)
        {
            await reset();
            await Settle();
            var start = startPoint();
            var point = mark();
            SetCapture(source.Handle);
            await MouseMessage(outer, 0x0200, 0, start);
            var bytes = GC.GetAllocatedBytesForCurrentThread();
            var timer = Stopwatch.StartNew();
            await MouseMessage(outer, rightFirst ? 0x0204u : 0x0201u, rightFirst ? 2 : 1, start);
            await MouseMessage(outer, rightFirst ? 0x0201u : 0x0204u, 3, start);
            if (supported)
                Check(outer.IsMouseCaptured && QueryCursorFor(outer) == DragCursors.Grabbing,
                    $"{label}: second button did not capture and show the closed hand");
            var x = horizontal.HorizontalOffset;
            var y = outer.VerticalOffset;
            var moved = start - new Vector(64, 40);
            await MouseMessage(outer, 0x0200, 3, moved);
            var during = mark();
            var firstX = horizontal.HorizontalOffset;
            var firstY = outer.VerticalOffset;
            var reversed = moved + new Vector(26, 18);
            await MouseMessage(outer, 0x0200, 3, reversed);
            var lastX = horizontal.HorizontalOffset;
            var lastY = outer.VerticalOffset;
            var reversedMark = mark();
            timer.Stop();
            var allocated = GC.GetAllocatedBytesForCurrentThread() - bytes;
            var immediateMs = timer.Elapsed.TotalMilliseconds;
            if (supported)
            {
                Check(Math.Abs(firstX - x - 64) < 2 && Math.Abs(firstY - y - 40) < 2,
                    $"{label}: diagonal drag offsets {firstX - x:F2}, {firstY - y:F2}; starting horizontal offset {x:F2}");
                Check(Math.Abs(during.X - point.X + 64) < 2 && Math.Abs(during.Y - point.Y + 40) < 2,
                    $"{label}: visible content did not follow the diagonal drag {during - point}");
                Check(Math.Abs(reversedMark.X - during.X - 26) < 2 && Math.Abs(reversedMark.Y - during.Y - 18) < 2,
                    $"{label}: visible content did not follow the reversal {reversedMark - during}");
            }
            timer.Start();
            await MouseMessage(outer, rightFirst ? 0x0205u : 0x0202u, rightFirst ? 1 : 2, reversed);
            if (supported) Check(QueryCursorFor(outer) != DragCursors.Grabbing, $"{label}: cursor persisted after the first release");
            await MouseMessage(outer, 0x0200, rightFirst ? 1 : 2, reversed - new Vector(25, 12));
            await MouseMessage(outer, rightFirst ? 0x0202u : 0x0205u, 0, reversed);
            // Include the PDF preview's 100 ms render delay and the reader's queued layout work.
            await Task.Delay(140);
            await Settle();
            timer.Stop();
            var views = Descendants<MarkdownView>(panel).ToArray();
            if (supported)
            {
                Check(!outer.IsMouseCaptured && QueryCursorFor(outer) != DragCursors.Grabbing,
                    $"{label}: release did not restore the cursor and capture");
                Check(lastX == horizontal.HorizontalOffset && lastY == outer.VerticalOffset,
                    $"{label}: content moved after releasing one button");
                Check(!preview.ContextMenu.IsOpen && views.All(v => v.ContextMenu?.IsOpen != true),
                    $"{label}: chord opened a context menu");
            }
            var visible = Descendants<Control>(outer).Count(c => c.IsVisible && !VisibleBounds(c, host).IsEmpty);
            samples.Add(new { label, rightFirst, immediateMs, elapsedMs = timer.Elapsed.TotalMilliseconds, allocatedBytes = allocated,
                settledBytes = GC.GetAllocatedBytesForCurrentThread() - bytes,
                visibleControls = visible, horizontalMove = firstX - x, verticalMove = firstY - y });
            // An older build can open its ordinary menu when the first button is released.
            if (preview.ContextMenu.IsOpen) preview.ContextMenu.IsOpen = false;
            foreach (var view in views)
                if (view.ContextMenu is { IsOpen: true } menu) menu.IsOpen = false;
            if (GetCapture() == source.Handle) ReleaseCapture();
        }

        try
        {
            var pdf = Path.Combine(output, "drag-preview.pdf");
            WriteThemePdf(pdf);
            preview.SetCropOptions(false, false);
            await preview.LoadAsync(pdf);
            preview.SetZoom(2.3);
            await Settle();
            var previewScroll = Descendants<PreviewScrollViewer>(preview).Single();
            var pages = (Canvas)previewScroll.Content;
            async Task PlacePdf()
            {
                previewScroll.ScrollToHorizontalOffset(previewScroll.ScrollableWidth / 2);
                previewScroll.ScrollToVerticalOffset(pages.Margin.Top + 120);
                await Settle();
            }
            await PlacePdf();
            Check(previewScroll.ScrollableWidth > 100 && previewScroll.ScrollableHeight > 100, "Expected both PDF drag axes");
            for (var i = 0; i < 7; i++)
                await Exercise(previewScroll, previewScroll, () => new Point(350, 250),
                    () => pages.TranslatePoint(new Point(350, 250), previewScroll), PlacePdf, "PDF", i % 2 != 0);
            if (supported)
            {
                Check(!preview.ContextMenu.IsOpen, "PDF chord opened the context menu");
                Capture(host, Path.Combine(output, "drag-preview.png"));
            }

            host.Content = panel;
            await panel.SetProjectAsync(Path.Combine(output, "drag-scroll.tex"));
            var book = (AiNotebook)Field(panel, "_book")!;
            for (var i = 0; i < 22; i++) book.Turns.Add(new AiTurn($"第 {i + 1} 轮", "用于定位的上下文。"));
            var columns = Enumerable.Range(0, 13).ToArray();
            var wide = "| " + string.Join(" | ", columns.Select(i => $"宽表字段 {i}")) + " |\n| " +
                string.Join(" | ", columns.Select(_ => "---")) + " |\n| " +
                string.Join(" | ", columns.Select(i => $"本列的实际文字 {i} 及辅助说明")) + " |";
            var turn = new AiTurn("两个表格", "| 短表 |\n| --- |\n| 简短 |\n\n" + wide + "\n\n" +
                string.Join("\n\n", Enumerable.Repeat("用于观察纵向拖动的后文。", 30)));
            book.Turns.Add(turn);
            Invoke(panel, "RefreshTranscript");
            await Settle();
            var outer = (ScrollViewer)panel.FindName("MessagesScroll");
            outer.ScrollToEnd(); await Settle();
            var turnView = ((Dictionary<string, AiTurnView>)Field(panel, "_turnViews")!)[turn.Id];
            var answer = turnView.Answers.Single();
            await answer.RenderTask; await Settle();
            var tables = Descendants<ScrollViewer>(answer).Where(s => s.Content is MarkdownView).ToArray();
            Check(tables.Length == 2, "Expected one narrow and one wide Markdown table");
            var table = tables[1];
            var view = (MarkdownView)table.Content;
            async Task PlaceTable()
            {
                view.Selection.Select(view.Document.ContentStart, view.Document.ContentStart);
                outer.ScrollToVerticalOffset(outer.VerticalOffset + table.TranslatePoint(new Point(), outer).Y - 230);
                table.ScrollToHorizontalOffset(100);
                await Settle();
            }
            await PlaceTable();
            Check(table.ScrollableWidth > 250 && table.ComputedHorizontalScrollBarVisibility == Visibility.Visible &&
                  tables[0].ComputedHorizontalScrollBarVisibility == Visibility.Collapsed,
                  "Expected a horizontal scrollbar only on the overflowing AI table");
            var bar = Descendants<ScrollBar>(table).Single(b => b.Orientation == Orientation.Horizontal && b.IsVisible);
            Check(bar.IsHitTestVisible && bar.Maximum > 250, "Wide table scrollbar is not interactive");
            var cell = ((Table)view.Document.Blocks.FirstBlock!).RowGroups[0].Rows[1].Cells[1];
            Point CellLocation() => view.TranslatePoint(cell.ContentStart.GetCharacterRect(LogicalDirection.Forward).TopLeft, outer);
            for (var i = 0; i < 7; i++)
            {
                // The old right-first input enters WPF's modal drag of the selected table text.
                if (!supported && i % 2 != 0) continue;
                await Exercise(outer, table, () => table.TranslatePoint(new Point(260, 28), outer), CellLocation, PlaceTable, "AI table", i % 2 != 0);
            }
            if (supported)
            {
                await Settle();
                bar.ApplyTemplate();
                var thumb = ((Track)bar.Template.FindName("PART_Track", bar)).Thumb;
                var grip = thumb.TranslatePoint(new Point(thumb.ActualWidth / 2, thumb.ActualHeight / 2), outer);
                var prior = table.HorizontalOffset;
                SetCapture(source.Handle);
                await MouseMessage(outer, 0x0200, 0, grip);
                await MouseMessage(outer, 0x0201, 1, grip);
                await MouseMessage(outer, 0x0200, 1, grip + new Vector(50, 0));
                await MouseMessage(outer, 0x0202, 0, grip + new Vector(50, 0));
                Check(table.HorizontalOffset > prior + 50, "Dragging the existing horizontal scrollbar did not move the wide table");
                Capture(host, Path.Combine(output, "drag-table.png"));
                SaveCursor(DragCursors.Grabbing, Path.Combine(output, "drag-cursor.png"));

                var target = table.TranslatePoint(new Point(260, 28), outer);
                SetCapture(source.Handle);
                await MouseMessage(outer, 0x0200, 0, target);
                await MouseMessage(outer, 0x0204, 2, target);
                await MouseMessage(outer, 0x0205, 0, target);
                Check(view.ContextMenu is { IsOpen: true } && answer.SelectedReferenceTableMarkdown()?.Contains("宽表字段 12") == true,
                    "A regular right-click must open the table menu with the whole table selected");
                view.ContextMenu.IsOpen = false;
                await CheckArrayTableSelectionAsync(panel, host, MouseMessage, Settle, source.Handle);
                await CheckTableFormulaSizingAsync(host, Settle, output);
            }
            File.WriteAllText(Path.Combine(output, "drag-scroll.json"), JsonSerializer.Serialize(samples, new JsonSerializerOptions { WriteIndented = true }));
            Console.WriteLine(supported ? "PASS: PDF and AI table drag axes, visible motion, both button orders, release and overflowing table scrollbar" : "Measured the earlier build with the same pointer input and viewport fixtures");
        }
        finally
        {
            SetKeyboardState(keys);
            Mouse.Capture(null);
            if (GetCapture() == source.Handle) ReleaseCapture();
            host.Close();
        }
    }
}
