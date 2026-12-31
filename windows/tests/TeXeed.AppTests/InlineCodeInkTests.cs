using TeXeed.App.Controls;
using TeXeed.App;
using System.IO;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using TeXeed.App.Services;

internal static partial class Program
{
    private static async Task CheckInlineCodeInkAsync(MainWindow window, string output)
    {
        var file = Path.Combine(output, "ink.md");
        const string example = "第一组是`000000000101 = 5`，那么公开";
        var source = "开头\n\n" + example + "\n\n正文`example(x)`后文\n\n第一组是`" +
            string.Concat(Enumerable.Repeat("000000000101 = 5(x)", 12)) + "`，那么公开";
        File.WriteAllText(file, source);
        await CallAsync(window, "OpenAsync", file);
        var editor = (LatexEditor)window.FindName("LeftEditor");
        editor.CaretOffset = 0;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        var view = editor.TextArea.TextView;
        CaptureOutline(view, Path.Combine(output, "default.png"));
        var size = editor.FontSize;
        editor.FontSize = 16;
        await SettleMarkdownAsync(window, editor);
        CaptureOutline(view, Path.Combine(output, "ink.png"));
        var bitmap = new BitmapImage();
        bitmap.BeginInit();
        bitmap.CacheOption = BitmapCacheOption.OnLoad;
        bitmap.UriSource = new Uri(Path.GetFullPath(Path.Combine(output, "ink.png")));
        bitmap.EndInit();
        var image = new FormatConvertedBitmap(bitmap, PixelFormats.Bgra32, null, 0);
        var pixels = new byte[image.PixelWidth * image.PixelHeight * 4];
        image.CopyPixels(pixels, image.PixelWidth * 4, 0);
        var dark = ThemeManager.Current.IsDark;
        // Compare the same digits on a shaped row and on the first grid row at 2x.
        double Center(int x, int y)
        {
            int first = int.MaxValue, last = -1;
            for (var row = y; row < y + 48; row++)
                for (var col = x; col < x + 118; col++)
                {
                    var offset = (row * image.PixelWidth + col) * 4;
                    if (pixels[offset + 3] <= 160 || (dark ? pixels[offset + 2] <= 150 : pixels[offset + 2] >= 110)) continue;
                    first = Math.Min(first, row);
                    last = row;
                    break;
                }
            if (first > last) throw new Exception("No visible ink in Markdown sample");
            return (first + last) / 2d;
        }
        var sarasa = Fonts.SystemFontFamilies.Any(f => f.Source == "Sarasa Mono SC");
        foreach (var number in new[] { 3, 7 })
        {
            var line = view.GetOrConstructVisualLine(editor.Document.GetLineByNumber(number));
            if ((line.TextLines.Count == 1) != (number == 3)) throw new Exception("Expected one short and one wrapped span");
            int top = (int)Math.Round((line.VisualTop - view.VerticalOffset) * 2) + 3;
            double delta = Center(155, top) - Center(0, top);
            Console.WriteLine($"Inline ink row {number}: {delta:F1}px, Sarasa={sarasa}");
            if (sarasa && ChatReadingTypography.HasHiragino && Math.Abs(delta) > 1)
                throw new Exception("Markdown inline code drifted from adjacent prose");
        }
        editor.CaretOffset = source.LastIndexOf("000", StringComparison.Ordinal) + 1;
        await SettleMarkdownAsync(window, editor);
        CaptureOutline(view, Path.Combine(output, "active.png"));
        editor.Select(editor.CaretOffset, 8);
        await SettleMarkdownAsync(window, editor);
        CaptureOutline(view, Path.Combine(output, "selected.png"));
        editor.FontSize = size;
        await CheckInlineCodeFrameAsync(window, editor, output);
        await CallAsync(window, "SaveCurrentDocumentAsync");
    }
}
