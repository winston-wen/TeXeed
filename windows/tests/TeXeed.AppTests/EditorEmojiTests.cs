using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using TeXeed.App;
using TeXeed.App.Controls;
using TeXeed.Core;

internal static partial class Program
{
    private static async Task CheckEditorEmojiAsync(MainWindow window, string output)
    {
        static void RequireColor(FrameworkElement view, string name)
        {
            var root = (FrameworkElement)Window.GetWindow(view)!.Content;
            var target = new RenderTargetBitmap((int)Math.Ceiling(root.ActualWidth), (int)Math.Ceiling(root.ActualHeight), 96, 96, PixelFormats.Pbgra32);
            target.Render(root);
            var origin = view.TranslatePoint(new Point(), root);
            var image = new CroppedBitmap(target, new Int32Rect((int)origin.X, (int)origin.Y, (int)view.ActualWidth, (int)view.ActualHeight));
            var pixels = new byte[image.PixelWidth * image.PixelHeight * 4];
            image.CopyPixels(pixels, image.PixelWidth * 4, 0);
            var yellow = 0;
            for (int i = 0; i < pixels.Length; i += 4)
                if (pixels[i + 2] > 210 && pixels[i + 1] > 155 && pixels[i] < 105) yellow++;
            Console.WriteLine($"{name} bulb pixels {yellow}");
            if (yellow < 5) throw new Exception("No yellow bulb in " + name);
        }

        const string sample = "💡 signer_id 指明 👩🏽‍💻 🇨🇳 ❤️ 1️⃣";
        const string source = "# 示例 💡\n\n💡 `signer_id` 指明 👩🏽‍💻 🇨🇳 ❤️ 1️⃣\n\n~~~js\n// " + sample + "\n~~~\n\n| 备注 | 示例 |\n|---|---|\n| " + sample + " | `💡 👩🏽‍💻` |";
        var path = Path.Combine(output, "sample.md");
        File.WriteAllText(path, source);
        await CallAsync(window, "OpenAsync", path);
        var md = (LatexEditor)window.FindName("Editor");
        await SettleMarkdownAsync(window, md);
        using var panel = new AiPanel { Height = 225 };
        var composer = (TextBox)panel.FindName("Composer");
        composer.Text = sample;
        var revision = new RevisionLineEditor(new(sample, []), null);
        var tex = new LatexEditor { Height = 60, FontSize = 18 };
        tex.ShowFile(new ProjectFile(Path.Combine(output, "paper.tex"), "paper.tex", ProjectFileKind.Tex, sample), sample);
        var input = new TextBox { Text = sample, FontSize = 18, Height = 40 };
        var stack = new StackPanel { Children = { tex, revision, input, panel } };
        var host = new Window { Content = stack, Width = 680, Height = 430, ShowActivated = false, ShowInTaskbar = false,
            WindowStartupLocation = WindowStartupLocation.Manual, Left = -3400, Top = -3000, Background = md.Background };
        host.Show();
        try
        {
            await Task.Delay(400);
            await SettleMarkdownAsync(window, md);
            async Task Measure(string label, Action redraw, FrameworkElement root)
            {
                for (int i = 0; i < 6; i++)
                {
                    long before = GC.GetAllocatedBytesForCurrentThread();
                    var start = System.Diagnostics.Stopwatch.GetTimestamp();
                    redraw();
                    root.UpdateLayout();
                    await root.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
                    var elapsed = System.Diagnostics.Stopwatch.GetElapsedTime(start).TotalMilliseconds;
                    var bytes = GC.GetAllocatedBytesForCurrentThread() - before;
                    Console.WriteLine($"{label},{i},{elapsed:F3},{bytes},{Descendants<Control>(root).Count(c => c.IsVisible)}");
                }
            }
            await Measure("markdown", md.TextArea.TextView.Redraw, md);
            await Measure("input", () => { input.AppendText("x"); input.Select(sample.Length, 1); input.SelectedText = ""; }, input);
            Capture(window, Path.Combine(output, "live.png"));
            Capture(host, Path.Combine(output, "inputs.png"));
            RequireColor(md, "Markdown live");
            var prose = md.TextArea.TextView.VisualLines.Single(line => line.FirstDocumentLine.LineNumber == 3);
            if (prose.Elements.Count(element => element.GetType().DeclaringType == typeof(EmojiGenerator)) != 5)
                throw new Exception("Markdown prose should have exactly five emoji graphemes");
            RequireColor(tex, "TeX");
            RequireColor(revision, "revision");
            RequireColor(input, "input");
            RequireColor(composer, "AI composer");
            input.AcceptsReturn = true;
            input.TextWrapping = TextWrapping.Wrap;
            await Measure("append", () => input.AppendText("字"), input);
            RequireColor(input, "after typing");
            // The wrapped prefix depends on installed fonts. Start a fresh final
            // row so the bulb cannot land on a clipped penultimate line.
            input.Text = string.Concat(Enumerable.Repeat("测试换行 ", 120)) + "\r\n" + sample;
            input.UpdateLayout();
            input.ScrollToEnd();
            await input.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            var bulb = input.GetRectFromCharacterIndex(input.Text.Length - sample.Length);
            if (input.VerticalOffset <= 0 || bulb.IsEmpty || bulb.Top < 0 || bulb.Bottom > input.ActualHeight)
                throw new Exception($"Expected fully visible bulb after scrolling, got {bulb}");
            RequireColor(input, "scrolled");
            input.ScrollToHome();
            await input.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            if (Descendants<TextBoxEmoji>(input).Single().VisibleCount != 0)
                throw new Exception("Stale emoji after scroll");
            input.ScrollToEnd();
            await input.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            RequireColor(input, "scroll back");
            input.Text = "plain";
            await input.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            input.Text = sample;
            await input.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            RequireColor(input, "restored");
            RequireColor(Descendants<MarkdownCodeEditor>(md).Single().Body, "code");
            var table = Descendants<MarkdownTableEditor>(md).Single();
            RequireColor(table, "preview cell");
            RequireColor(Descendants<FrameworkElement>(table).Single(c => c.GetType().Name == "CodeEmoji"), "cell code");
            var cells = (System.Collections.IList)Field(table, "_cells")!;
            Invoke(table, "Activate", cells[2]!, null!, 0);
            await SettleMarkdownAsync(window, md);
            Capture(window, Path.Combine(output, "cell.png"));
            RequireColor(Descendants<TextBox>(table).Single(), "cell");
            var start = source.IndexOf("👩🏽‍💻", StringComparison.Ordinal);
            md.Select(start, "👩🏽‍💻".Length);
            if (md.SelectedText != "👩🏽‍💻") throw new Exception("Markdown selection split a grapheme");
            md.SelectedText = "test";
            md.Undo();
            await SettleMarkdownAsync(window, md);
            md.ToggleMarkdownSourceMode();
            await SettleMarkdownAsync(window, md);
            Capture(window, Path.Combine(output, "source.png"));
            RequireColor(md, "Markdown source");
            if (md.Text != source || tex.Text != sample || revision.Text != sample || input.Text != sample || composer.Text != sample)
                throw new Exception("Editor emoji changed underlying text");
        }
        finally { host.Close(); }
    }
}
