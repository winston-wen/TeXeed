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
            await CallAsync(window, "OpenAsync", path);
            var editor = (LatexEditor)window.FindName("Editor");
            window.Activate();
            Keyboard.Focus(editor.TextArea);
            editor.CaretOffset = 0;
            await SettleMarkdownAsync(window, editor);
            var doc = editor.Document;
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
}
