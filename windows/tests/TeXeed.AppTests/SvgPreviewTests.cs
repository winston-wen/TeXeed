using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media.Imaging;
using System.Windows.Input;
using System.Windows.Threading;
using TeXeed.App;
using TeXeed.App.Controls;
using TeXeed.App.Services;

internal static partial class Program
{
    private static async Task CheckSvgPreviewAsync(MainWindow window, string output)
    {
        var directory = Directory.CreateDirectory(Path.Combine(output, "figures")).FullName;
        var path = Path.Combine(directory, "merkle-tree.svg");
        if (!File.Exists(path))
            File.WriteAllText(path, """
                <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1060 482">
                  <rect width="1060" height="482" fill="white"/>
                  <rect x="40" y="55" width="120" height="90" fill="#08756d"/>
                  <path d="M160 100H840" stroke="#bf6318" stroke-width="4" stroke-dasharray="6 5"/>
                  <text x="160" y="260" font-size="32">示例：A<tspan dy="6" font-size="20">1</tspan></text>
                </svg>
                """);
        var file = Path.Combine(output, "svg.md");
        const string text = "图示\n\n![节点与路径](figures/merkle-tree.svg)\n\n图后正文。";
        File.WriteAllText(file, text);
        var editor = await OpenMarkdownFixtureAsync(window, file, text);
        foreach (var theme in new[] { "ristretto", "github-light-default" })
        {
            ThemeManager.Apply(theme);
            await SettleMarkdownAsync(window, editor);
            await WaitForMarkdownAssetsAsync(window, editor);
            var picture = Descendants<MarkdownPicture>(editor).Single();
            if (picture.Child is not Image { Source: BitmapSource source } || picture.Svg == null ||
                Math.Abs(source.Width - 1060) > 1 || Math.Abs(source.Height - 482) > 1 || editor.Text != text)
                throw new Exception($"SVG inline preview failed: {(picture.Child as TextBlock)?.Text}");
            Capture(window, Path.Combine(output, "svg-" + theme + ".png"));
        }
        var label = editor.CurrentFilePath;
        async Task CheckDialog(Window owner)
        {
            for (int i=0; i<100; i++)
            {
                await Task.Delay(50);
                if (owner.OwnedWindows.OfType<ImagePreview>().FirstOrDefault() is not { } preview) continue;
                try
                {
                    await preview.Dispatcher.InvokeAsync(() => {}, DispatcherPriority.ApplicationIdle);
                    Capture(preview, Path.Combine(output, "svg-fit.png"));
                    preview.SetScale(3);
                    var image = Descendants<Image>(preview).Single();
                    for (int j=0; j<50 && ((BitmapSource)image.Source).PixelWidth < 3180; j++) await Task.Delay(50);
                    if (image.Width != 3180 || ((BitmapSource)image.Source).PixelWidth < 3180)
                        throw new Exception("Zoom did not render SVG at the new resolution");
                    return;
                }
                finally { preview.Close(); }
            }
            throw new Exception("SVG preview dialog did not open");
        }
        var target = Descendants<MarkdownPicture>(editor).Single();
        var hit = target.TranslatePoint(new Point(target.ActualWidth / 2, target.ActualHeight / 2), window);
        var origin = window.InputHitTest(hit) as UIElement ?? throw new Exception("SVG has no clickable surface");
        var keys = new byte[256];
        if (!GetKeyboardState(keys)) throw new Exception("Cannot read test keyboard state");
        try
        {
            var control = (byte[])keys.Clone();
            control[0x11] = control[0xa2] = 0x80;
            SetKeyboardState(control);
            if (Keyboard.Modifiers != ModifierKeys.Control) throw new Exception($"Expected Ctrl, got {Keyboard.Modifiers}");
            var enlarged = CheckDialog(window);
            foreach (var route in new[] {UIElement.PreviewMouseDownEvent, UIElement.PreviewMouseUpEvent})
                origin.RaiseEvent(new MouseButtonEventArgs(Mouse.PrimaryDevice, Environment.TickCount, MouseButton.Left) { RoutedEvent = route });
            await enlarged;
            Console.WriteLine("PASS Markdown Ctrl+click SVG");
        }
        finally { SetKeyboardState(keys); }
        var dialog = CheckDialog(window);
        await CallAsync(window, "OpenExplorerFileAsync", path);
        await dialog;
        if (editor.CurrentFilePath != label || editor.Text != text) throw new Exception("Preview displaced the original file");
        ThemeManager.Apply("ristretto");
        var bad = Path.Combine(directory, "broken.svg");
        File.WriteAllText(bad, "<svg");
        var answer = new MarkdownView { ChatMode = true, ImageBaseDirectory = output, Markdown = text + "\n\n![损坏](figures/broken.svg)" };
        var host = new Window { Owner = window, Content = answer, Width = 760, Height = 630, ShowInTaskbar = false };
        try
        {
            host.Show(); host.UpdateLayout();
            await answer.MediaTask; host.UpdateLayout();
            var pictures = Descendants<MarkdownPicture>(answer).ToArray();
            if (pictures.Length != 2 || pictures[0].Child is not Image || pictures[1].Child is not TextBlock)
                throw new Exception("AI answer SVG or invalid fallback failed");
            Capture(host, Path.Combine(output, "svg-answer.png"));
            var figure = (Image)pictures[0].Child;
            var top = figure.TranslatePoint(new Point(), answer).Y;
            var following = pictures[1].TranslatePoint(new Point(), answer).Y;
            if (top < 0 || figure.ActualHeight < 200 || top + figure.ActualHeight > following)
                throw new Exception($"AI image clipped or overlapping: top={top}, height={figure.ActualHeight}, next={following}");
            var popup = CheckDialog(host);
            figure.RaiseEvent(new MouseButtonEventArgs(Mouse.PrimaryDevice, Environment.TickCount, MouseButton.Left)
                { RoutedEvent = UIElement.PreviewMouseUpEvent });
            await popup;
        }
        finally { host.Close(); }
        Console.WriteLine("PASS SVG Markdown in both themes, file preview and zoom, AI answer, broken file and unchanged source");
    }
}
