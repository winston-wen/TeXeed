using TeXeed.App.Controls;

namespace TeXeed.Mac.Bridge;

internal static partial class Program
{
    private sealed record MacMathSpec(string Source, bool Display);
    private sealed record MacMathResult(string Source, bool Display, string? Asset, double Width, double Height,
        double Baseline, IReadOnlyList<SvgSlice> Slices, string? Error);

    private static async Task<object> RenderAiMathAsync(MacMathSpec[] formulas, CancellationToken ct)
    {
        if (formulas.Length > 24 || formulas.Any(item => item?.Source is null) ||
            formulas.Sum(item => (long)item.Source.Length) > 65_536)
            throw new ArgumentException("本批公式超过排版上限。");
        ChatMathAssetRenderer.InvocationCancellation = ct;
        return await Task.WhenAll(formulas.Select(async formula =>
        {
            try
            {
                var asset = await ChatMathAssetRenderer.RenderAsync(formula.Source, formula.Display);
                return new MacMathResult(formula.Source, formula.Display, asset.Svg, asset.Bounds.Width, asset.Bounds.Height,
                    asset.Baseline, asset.InlineSlices, null);
            }
            catch (Exception error) when (error is ChatMathAssetRenderer.TexSyntaxException or InvalidOperationException or IOException or UnauthorizedAccessException)
            {
                ct.ThrowIfCancellationRequested();
                return new MacMathResult(formula.Source, formula.Display, null, 0, 0, 0, [], error.Message);
            }
        }));
    }
}
