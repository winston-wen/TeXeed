using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Media;
using TeXeed.App.AI;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static async Task CheckTableFormulaSizingAsync(Window host, Func<Task> settle, string output)
    {
        const string formulaSource = @"\left(\frac{x_1+x_2+x_3}{y_1-y_2-y_3}\right)^{m+n}";
        var cache = Directory.CreateDirectory(Path.Combine(AiStorage.Home, "math-svg"));
        using (var resource = typeof(Program).Assembly.GetManifestResourceStream("TeXeed.AppTests.Fixtures.inline-wrap.group.svg")!)
        using (var file = File.Create(Path.Combine(cache.FullName, ChatTexRenderer.CacheFileName(formulaSource, false))))
            resource.CopyTo(file);

        var previousContent = host.Content;
        var previousWidth = host.Width;
        try
        {
            foreach (var (windowWidth, font) in new[] { (480, 18), (820, 18), (540, 58) })
            {
                var view = new MarkdownView { ChatMode = true, FontSize = font, VerticalAlignment = VerticalAlignment.Top,
                    Background = (Brush)host.FindResource("EditorBackground"),
                    Markdown = $"| 阶段 | 操作 | 计算结果 ${formulaSource}$ |\n|---|---|---|\n" +
                        $"| 第一步 | 依次计算各项并将结果记录在最后一列，核对本行的每一次运算。 | ${formulaSource}$ |" };
                host.Width = windowWidth;
                host.Content = view;
                host.UpdateLayout();
                var scroll = Descendants<ScrollViewer>(view).Single(s => s.Content is MarkdownView);
                var inner = (MarkdownView)scroll.Content;
                var formulas = Descendants<ChatFormula>(inner).ToArray();
                await Task.WhenAll(formulas.Select(f => f.RenderTask));
                await settle();
                scroll.ScrollToRightEnd();
                await settle();
                var table = (Table)inner.Document.Blocks.FirstBlock!;
                if (formulas.Length != 2 || formulas.Any(f => f.Asset is null)) throw new Exception("Missing rendered table formulas");
                foreach (var formula in formulas)
                {
                    var inkWidth = formula.Asset!.Bounds.Width * (font / (10 * 72d / 72.27)) + 2;
                    var right = formula.TranslatePoint(new Point(inkWidth, 0), scroll).X;
                    if (table.Columns[2].Width.Value + 1 < inkWidth + 18 || right > scroll.ViewportWidth + 1)
                        throw new Exception($"Last column clips a formula at width {windowWidth}, font {font}: right {right:F2}, viewport {scroll.ViewportWidth:F2}, column {table.Columns[2].Width.Value:F2}, formula {inkWidth:F2}");
                }
                if (windowWidth == 480 && scroll.ScrollableWidth <= 0) throw new Exception("Expected a local horizontal scrollbar for the narrow table");
                if (font == 58 && formulas[0].NaturalWidth <= 360) throw new Exception("Fixture must exercise an indivisible formula wider than the preferred prose column");
                SaveLiteralVisual(view, Path.Combine(output, $"table-formulas-{windowWidth}.png"));
            }
        }
        finally { host.Content = previousContent; host.Width = previousWidth; }
    }
}
