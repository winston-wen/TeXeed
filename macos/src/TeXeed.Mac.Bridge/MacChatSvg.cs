using System.Globalization;
using System.Text.RegularExpressions;
using System.Xml;
using System.Xml.Linq;

namespace TeXeed.App.Controls;

// dvisvgm emits local glyph outlines. The native image decoder receives only
// that subset, with no external resources or executable SVG features.
internal readonly record struct SvgBounds(double Width, double Height);
internal readonly record struct SvgSlice(double Left, double Width);

internal sealed record ChatSvg(string Svg, SvgBounds Bounds, double Baseline, bool HasBreakMetrics,
    string? CjkFont, IReadOnlyList<SvgSlice> InlineSlices)
{
    private static readonly XNamespace SvgNamespace = "http://www.w3.org/2000/svg";
    private static readonly XNamespace Xlink = "http://www.w3.org/1999/xlink";
    private static readonly HashSet<string> Attributes =
    [
        "id", "d", "x", "y", "width", "height", "viewBox", "version", "transform",
        "data-texeed-width", "data-texeed-height", "data-texeed-depth", "data-texeed-breaks", "data-texeed-cjk-font"
    ];

    internal static ChatSvg Read(string path)
    {
        using var reader = XmlReader.Create(path, new XmlReaderSettings
        {
            DtdProcessing = DtdProcessing.Prohibit, XmlResolver = null, MaxCharactersInDocument = 4_000_000
        });
        return Read(XDocument.Load(reader).Root ?? throw new InvalidDataException("SVG 为空。"), path);
    }

    internal static ChatSvg Read(XElement input, string path)
    {
        if (input.Name != SvgNamespace + "svg") throw new InvalidDataException("公式图形缺少 SVG 根节点。");
        var root = new XElement(input);
        var count = 0;
        foreach (var element in root.DescendantsAndSelf())
        {
            if (++count > 20_000 || element.Ancestors().Take(33).Count() >= 33 || element.Name.Namespace != SvgNamespace ||
                element.Name.LocalName is not ("svg" or "g" or "defs" or "path" or "rect" or "use" or "title" or "desc"))
                throw new InvalidDataException("不支持此公式图形的结构。");
            foreach (var attribute in element.Attributes())
            {
                if (attribute.IsNamespaceDeclaration) continue;
                if (attribute.Name.LocalName == "href" && (attribute.Name.Namespace == Xlink || attribute.Name.Namespace == XNamespace.None))
                {
                    if (element.Name.LocalName != "use" || attribute.Value.Length is < 2 or > 200 ||
                        attribute.Value[0] != '#' || !attribute.Value.Skip(1).All(c => char.IsAsciiLetterOrDigit(c) || c is '-' or '_' or '.'))
                        throw new InvalidDataException("公式图形包含无效字形引用。");
                }
                else if (attribute.Name.Namespace != XNamespace.None || !Attributes.Contains(attribute.Name.LocalName))
                    throw new InvalidDataException("不支持的公式图形属性。");
            }
        }
        var box = ((string?)root.Attribute("viewBox") ?? "").Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries)
            .Select(Parse).ToArray();
        if (box.Length != 4 || box[2] <= 0 || box[3] <= 0) throw new InvalidDataException("SVG 尺寸无效。");
        const double ptToBp = 72d / 72.27;
        var x = Math.Min(0, box[0]);
        var y = Math.Min(0, box[1]);
        var baseline = Parse((string?)root.Attribute("data-texeed-height") ?? "0") * ptToBp - y;
        var depth = Parse((string?)root.Attribute("data-texeed-depth") ?? "0") * ptToBp;
        var width = Math.Max(Parse((string?)root.Attribute("data-texeed-width") ?? "0") * ptToBp, box[0] + box[2]) - x;
        var height = Math.Max(baseline + depth, box[1] + box[3] - y);
        if (!(width > 0 && width <= 50_000 && height > 0 && height <= 10_000 && baseline >= 0 && baseline <= height))
            throw new InvalidDataException("公式尺寸超出范围。");
        var breaks = (string?)root.Attribute("data-texeed-breaks");
        var slices = width >= ChatInlineBreaks.MinimumWidthBp && !string.IsNullOrWhiteSpace(breaks)
            ? InlineSlicesFor(root, breaks, x, width) : [];
        root.SetAttributeValue("viewBox", FormattableString.Invariant($"{x:R} {y:R} {width:R} {height:R}"));
        root.SetAttributeValue("width", width.ToString("R", CultureInfo.InvariantCulture));
        root.SetAttributeValue("height", height.ToString("R", CultureInfo.InvariantCulture));
        return new(root.ToString(SaveOptions.DisableFormatting), new(width, height), baseline,
            breaks is not null, (string?)root.Attribute("data-texeed-cjk-font"), slices);
    }

    private static SvgSlice[] InlineSlicesFor(XElement root, string breaks, double left, double width)
    {
        try
        {
            var positions = breaks.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries).Select(Parse);
            var edges = ChatInlineBreaks.SafeEdges(left, left + width, positions, MacSvgInkBounds.Read(root));
            return Enumerable.Range(1, edges.Count - 1)
                .Select(i => new SvgSlice(edges[i - 1] - left, edges[i] - edges[i - 1])).ToArray();
        }
        catch (Exception error) when (error is InvalidDataException or RegexMatchTimeoutException)
        {
            // Keep the SVG readable as a whole if this dvisvgm shape cannot be measured safely.
            return [];
        }
    }

    private static double Parse(string value) =>
        double.TryParse(value, NumberStyles.Float, CultureInfo.InvariantCulture, out var result) && double.IsFinite(result)
            ? result : throw new InvalidDataException("图形数值无效。");
}
