using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using TeXeed.App;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static async Task CheckGifPreviewAsync(MainWindow window, string output)
    {
        var folder = Directory.CreateDirectory(Path.Combine(output, "figures")).FullName;
        var path = Path.Combine(folder, "sample.gif");
        var original = Environment.GetEnvironmentVariable("TEXEED_TEST_GIF");
        if (original != null) File.Copy(original, path, true);
        else
        {
            // Red pair, blue right pixel (restore previous), blue left pixel, repeat.
            File.WriteAllBytes(path, Convert.FromHexString(
                "47494638396102000100800000FF00000000FF21FF0B4E45545343415045322E300301000000" +
                "21F90404140000002C0000000002000100000202040A00" +
                "21F9040C140000002C01000000010001000002024C0100" +
                "21F90404140000002C00000000010001000002024C01003B"));
        }
        if (original != null)
        {
            var host = new Window { Owner = window, Width = 900, Height = 580, ShowInTaskbar = false };
            var samples = new List<string> { "ms,bytes,visible" };
            try
            {
                host.Show();
                for (int i = 0; i < 9; i++)
                {
                    host.Content = null;
                    await host.Dispatcher.InvokeAsync(() => { }, System.Windows.Threading.DispatcherPriority.ApplicationIdle);
                    var bytes = GC.GetTotalAllocatedBytes(true);
                    var timer = Stopwatch.StartNew();
                    var media = new MarkdownPicture(new Uri(path), "动画", () => { });
                    host.Content = media;
                    await host.Dispatcher.InvokeAsync(() => { }, System.Windows.Threading.DispatcherPriority.ApplicationIdle);
                    await media.LoadTask;
                    await host.Dispatcher.InvokeAsync(() => { }, System.Windows.Threading.DispatcherPriority.ApplicationIdle);
                    timer.Stop();
                    var allocated = GC.GetTotalAllocatedBytes(true) - bytes;
                    if (media.Child is not Image) throw new Exception("Missing GIF in benchmark");
                    if (i >= 2) samples.Add(FormattableString.Invariant($"{timer.Elapsed.TotalMilliseconds:F3},{allocated},{Descendants<FrameworkElement>(host).Count(x => x.IsVisible)}"));
                }
                File.WriteAllLines(Path.Combine(output, "gif.csv"), samples);
            }
            finally { host.Close(); }
        }
        var file = Path.Combine(output, "animation.md");
        const string text = "正文\n\n![动画](figures/sample.gif)\n\n图后正文。";
        File.WriteAllText(file, text);
        var editor = await OpenMarkdownFixtureAsync(window, file, text);
        await WaitForMarkdownAssetsAsync(window, editor);
        var inline = Descendants<MarkdownPicture>(editor).Single();
        if (original != null)
        {
            var border = (FrameworkElement)inline.Parent;
            await MarkdownDragAsync(window, border, inline.TranslatePoint(new Point(inline.ActualWidth / 2, inline.ActualHeight / 2), border), new Vector(), null);
            if (editor.SelectedText != "动画") throw new Exception("Image label not selected");
        }
        else editor.CaretOffset = text.IndexOf("sample", StringComparison.Ordinal);
        await SettleMarkdownAsync(window, editor);
        await WaitForMarkdownAssetsAsync(window, editor);
        var picture = Descendants<MarkdownPicture>(editor).Single();
        if (picture.Child is not Image { Source: BitmapSource bitmap } image || !image.IsVisible)
            throw new Exception($"GIF missing: {(picture.Child as TextBlock)?.Text}");
        var size = image.RenderSize;
        var pixels = new byte[bitmap.PixelWidth * bitmap.PixelHeight * 4];
        int Read()
        {
            BitmapSource frame = (BitmapSource)image.Source;
            if (frame.Format != PixelFormats.Pbgra32) frame = new FormatConvertedBitmap(frame, PixelFormats.Pbgra32, null, 0);
            frame.CopyPixels(pixels, bitmap.PixelWidth * 4, 0);
            if (original == null) return (pixels[0] > 128 ? 2 : 0) + (pixels[4] > 128 ? 1 : 0);
            var hash = new HashCode(); hash.AddBytes(pixels); return hash.ToHashCode();
        }
        var start = Stopwatch.StartNew();
        int previous = Read();
        var states = new List<int> { previous };
        if (original != null) Capture(window, Path.Combine(output, "first.png"));
        while (start.Elapsed.TotalSeconds < (original == null ? 4 : 40))
        {
            await Task.Delay(25);
            int value = Read();
            if (previous == value) continue;
            Console.WriteLine($"GIF {start.ElapsedMilliseconds} ms, pixel signature {value}");
            if (size != image.RenderSize || editor.Text != text) throw new Exception("GIF changed geometry or Markdown");
            states.Add(value);
            previous = value;
            if (original != null && states.Count == 2) Capture(window, Path.Combine(output, "second.png"));
            if (original == null ? states.Count >= 4 : states.Count >= 8 && value == states[0]) break;
        }
        if (original == null ? states.Count < 4 || !states.Take(3).Order().SequenceEqual(new[] { 0, 1, 2 }) || states[0] != states[3] : states.Count < 8 || states[^1] != states[0])
            throw new Exception($"GIF frame sequence failed: {string.Join(",", states)}");
        async Task VerifyZoom()
        {
            for (int i = 0; i < 60; i++)
            {
                await Task.Delay(50);
                if (window.OwnedWindows.OfType<ImagePreview>().FirstOrDefault() is not { } preview) continue;
                try
                {
                    preview.SetScale(1.5);
                    var enlarged = Descendants<Image>(preview).Single();
                    if (enlarged.Source != image.Source) throw new Exception("Preview detached the animated bitmap");
                    int current = Read();
                    for (int j = 0; j < 120 && Read() == current; j++) await Task.Delay(50);
                    if (Read() == current) throw new Exception("Zoomed GIF stopped");
                    return;
                }
                finally { preview.Close(); }
            }
            throw new Exception("GIF preview did not open");
        }
        var zoom = VerifyZoom();
        if (original == null) ImagePreview.Open(image);
        else
        {
            var hit = picture.TranslatePoint(new Point(picture.ActualWidth / 2, picture.ActualHeight / 2), window);
            var origin = window.InputHitTest(hit) as UIElement ?? throw new Exception("GIF has no clickable surface");
            var keys = new byte[256];
            if (!GetKeyboardState(keys)) throw new Exception("Cannot read test keyboard state");
            try
            {
                var control = (byte[])keys.Clone();
                control[0x11] = control[0xa2] = 0x80;
                SetKeyboardState(control);
                foreach (var route in new[] { UIElement.PreviewMouseDownEvent, UIElement.PreviewMouseUpEvent })
                    origin.RaiseEvent(new MouseButtonEventArgs(Mouse.PrimaryDevice, Environment.TickCount, MouseButton.Left) { RoutedEvent = route });
            }
            finally { SetKeyboardState(keys); }
        }
        await zoom;
        if (editor.Text != text || File.ReadAllText(file) != text) throw new Exception("GIF changed the document");
        Console.WriteLine($"PASS: animated Markdown image {bitmap.PixelWidth}x{bitmap.PixelHeight}, {states.Count} observed states");
    }
}
