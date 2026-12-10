using System.Diagnostics;
using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using TeXeed.App;
using TeXeed.App.AI;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static async Task CheckExpandedTurnScrollAsync(MainWindow owner, string output, int turnCount)
    {
        const string sentence = "先读原文再核对每段推导。记录观测到的位置，比较前后两次的结果，并说明这个结论需要哪些条件。";
        var path = Path.Combine(output, "hundred-turns.tex");
        var book = new AiNotebook();
        for (var i = 1; i <= turnCount; i++)
        {
            var paragraph = $"第{i}轮正文。" + string.Concat(Enumerable.Repeat(sentence, 5));
            var body = string.Join("\n\n", Enumerable.Repeat(paragraph[..200], 5));
            book.Turns.Add(new AiTurn($"请说明第{i}轮的推导。", body) { Segments = [new() { Id = $"answer{i}", Kind = "final", Text = body }] });
        }
        using var panel = new AiPanel(new AiConnection(new AiFakeHandler()));
        var window = new Window { Owner = owner, Content = panel, Width = 860, Height = 760, ShowActivated = false, ShowInTaskbar = false };
        window.Show();
        try
        {
            panel.Bind(new AiWorkspaceStore(path, book), book.Active.Id);
            var scroll = (ScrollViewer)panel.FindName("MessagesScroll");
            var views = (Dictionary<string, AiTurnView>)Field(panel, "_turnViews")!;
            await WaitUntilAsync(() => !(bool)Field(panel, "_restoringReading")! && scroll.ScrollableHeight > 0, "Reader failed to open");
            async Task Settle()
            {
                await Task.Delay(800);
                await window.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            }
            scroll.ScrollToHome(); await Settle();
            var results = new List<object>();
            async Task Sweep(string name, int direction)
            {
                var frameTimes = new List<double>();
                var inputTimes = new List<double>();
                var byteCounts = new List<long>();
                var visited = new HashSet<int>();
                var previousFrame = Stopwatch.GetTimestamp();
                void Frame(object? sender, EventArgs e)
                {
                    var now = Stopwatch.GetTimestamp();
                    frameTimes.Add(Stopwatch.GetElapsedTime(previousFrame, now).TotalMilliseconds);
                    previousFrame = now;
                }
                CompositionTarget.Rendering += Frame;
                try
                {
                    for (var i = 0; i < 2400; i++)
                    {
                        var start = Stopwatch.GetTimestamp();
                        var bytes = GC.GetAllocatedBytesForCurrentThread();
                        var hit = scroll.InputHitTest(new Point(scroll.ViewportWidth * .55, scroll.ViewportHeight / 2));
                        var wheel = new MouseWheelEventArgs(Mouse.PrimaryDevice, Environment.TickCount, direction * 360)
                            { RoutedEvent = Mouse.PreviewMouseWheelEvent };
                        if (hit is UIElement u) u.RaiseEvent(wheel);
                        else if (hit is ContentElement c) c.RaiseEvent(wheel);
                        else throw new Exception("No content under wheel");
                        await window.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
                        inputTimes.Add(Stopwatch.GetElapsedTime(start).TotalMilliseconds);
                        byteCounts.Add(GC.GetAllocatedBytesForCurrentThread() - bytes);
                        foreach (var view in views.Values)
                        {
                            if (!view.IsVisible) continue;
                            var top = view.TranslatePoint(new Point(), scroll).Y;
                            if (top < scroll.ViewportHeight && top + view.ActualHeight > 0) visited.Add(view.TurnNumber);
                        }
                        if (direction < 0 ? scroll.VerticalOffset >= scroll.ScrollableHeight - 1 : scroll.VerticalOffset <= 1) break;
                        await Task.Delay(12);
                    }
                }
                finally { CompositionTarget.Rendering -= Frame; }
                if (visited.Count != turnCount || book.Turns.Any(t => t.Collapsed)) throw new Exception($"{name}: crossed {visited.Count} expanded turns");
                await Settle();
                var visible = Descendants<Control>(scroll).Count(c => c.IsVisible && c.ActualHeight > 0 && c.ActualWidth > 0 &&
                    c.TransformToAncestor(scroll).TransformBounds(new Rect(c.RenderSize)).IntersectsWith(new Rect(scroll.RenderSize)));
                results.Add(new { name, visited = visited.Count, inputTimes, byteCounts, frameTimes, visible });
                File.WriteAllText(Path.Combine(output, "scroll.json"), JsonSerializer.Serialize(results));
            }
            await Sweep("first traversal", -1);
            await Sweep("return traversal", 1);
            Capture(window, Path.Combine(output, "expanded-reader.png"));
            Console.WriteLine($"PASS: wheel traversed {turnCount} expanded 1000-character answers in both directions.");
        }
        finally { window.Close(); }
    }
}
