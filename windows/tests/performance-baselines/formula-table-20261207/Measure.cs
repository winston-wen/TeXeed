using System.Diagnostics;
using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using TeXeed.App.Controls;
using TeXeed.App.Services;

internal static partial class Program
{
    private const string Table = """
        | 时刻 | 操作 | 系数数组 $(c_0,c_1,c_2,c_3)$ |
        |---|---|---|
        | 第一组记录 | 比较输入 3 和 $i=2$ 的位置，沿着同一行读取下一项，并核对初始值 $-1$ | $(-1,0,0,0)$ |
        | 第二组记录甲 | 对照 $c_0$ 的结果，将 $-1$ 记录在 $c_3$ 一栏 | $(-1,0,0,-1)$ |
        | 第二组记录乙 | 对照上一行的数值，将 $+1$ 记录在 $c_0$ 一栏 | $(1,0,0,-1)$ |
        """;

    private static IEnumerable<T> Children<T>(DependencyObject root) where T : DependencyObject
    {
        for (var i = 0; i < VisualTreeHelper.GetChildrenCount(root); i++)
        {
            var child = VisualTreeHelper.GetChild(root, i);
            if (child is T found) yield return found;
            foreach (var item in Children<T>(child)) yield return item;
        }
    }

    [STAThread]
    private static int Main(string[] args)
    {
        var output = Directory.CreateDirectory(args[^1]).FullName;
        if (args[0] != "--measure-native")
        {
            RunOnInputDesktopAsync("formula column", "--measure-native", output).GetAwaiter().GetResult();
            return 0;
        }
        Environment.SetEnvironmentVariable("TEXEED_HOME", Path.Combine(output, "profile"));
        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        app.Resources.MergedDictionaries.Add(new ResourceDictionary { Source = new Uri("/TeXeed;component/Theme.xaml", UriKind.Relative) });
        ThemeManager.Apply("ristretto");
        var host = new Window { Title = "Table fixture", Width = 840, Height = 460, ShowActivated = false };
        var rows = new List<object>();
        host.Loaded += async (_, _) =>
        {
            try
            {
                foreach (var width in new[] { 820, 480 })
                {
                    host.Width = width;
                    for (int iteration = 0; iteration < 9; iteration++)
                    {
                        host.Content = null;
                        await host.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
                        var start = Stopwatch.GetTimestamp();
                        var allocated = GC.GetAllocatedBytesForCurrentThread();
                        var view = new MarkdownView
                        {
                            ChatMode = true,
                            Markdown = Table,
                            VerticalAlignment = VerticalAlignment.Top,
                            Background = (Brush)app.FindResource("EditorBackground")
                        };
                        host.Content = view;
                        host.UpdateLayout();
                        var formulas = Children<ChatFormula>(view).ToArray();
                        await Task.WhenAll(formulas.Select(f => f.RenderTask));
                        await host.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
                        host.UpdateLayout();
                        var elapsed = Stopwatch.GetElapsedTime(start).TotalMilliseconds;
                        var bytes = GC.GetAllocatedBytesForCurrentThread() - allocated;
                        var table = Children<ScrollViewer>(view).Single(s => s.Content is MarkdownView);
                        table.ScrollToRightEnd();
                        await host.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
                        host.UpdateLayout();
                        var header = formulas.First(f => f.Source.Contains("c_0,c_1"));
                        if (header.Asset is null) throw new Exception(header.Error ?? "No formula asset");
                        var position = header.TranslatePoint(new Point(), table);
                        var fontSize = (double)header.GetValue(TextElement.FontSizeProperty);
                        var inkSize = header.Asset.Bounds.Width * (fontSize / (10 * 72d / 72.27)) + 2;
                        if (iteration > 1)
                            rows.Add(new
                            {
                                width,
                                iteration,
                                ms = elapsed,
                                bytes,
                                controls = Children<Control>(view).Count(c => c.IsVisible),
                                headerW = header.ActualWidth,
                                inkSize,
                                rightOfInk = position.X + inkSize,
                                viewport = table.ViewportWidth,
                                scrollLimit = table.ScrollableWidth
                            });
                        if (iteration == 8)
                        {
                            var bmp = new RenderTargetBitmap((int)Math.Ceiling(view.ActualWidth), (int)Math.Ceiling(view.ActualHeight), 96, 96, PixelFormats.Pbgra32);
                            bmp.Render(view);
                            var enc = new PngBitmapEncoder(); enc.Frames.Add(BitmapFrame.Create(bmp));
                            using var file = File.Create(Path.Combine(output, $"table-{width}.png")); enc.Save(file);
                        }
                    }
                }
                File.WriteAllText(Path.Combine(output, "metrics.json"), JsonSerializer.Serialize(rows, new JsonSerializerOptions { WriteIndented = true }));
                app.Shutdown(0);
            }
            catch (Exception ex) { File.WriteAllText(Path.Combine(output, "error.txt"), ex.ToString()); app.Shutdown(1); }
        };
        return app.Run(host);
    }
}
