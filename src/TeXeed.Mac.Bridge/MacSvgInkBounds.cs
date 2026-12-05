using System.Globalization;
using System.Text.RegularExpressions;
using System.Xml.Linq;

namespace TeXeed.App.Controls;

// Measure the same rendered glyph groups as WPF. Only horizontal ink bounds
// are needed: a gap guaranteed to contain no ink can clip one shared SVG.
internal sealed class MacSvgInkBounds
{
    private readonly Dictionary<string, XElement> definitions = new(StringComparer.Ordinal);
    private readonly Dictionary<(XElement Element, double X, double Y), Ink> extents = [];
    private int visits;

    private static readonly Regex TransformPattern = new(@"(matrix|translate|scale|rotate)\s*\(([^)]*)\)",
        RegexOptions.CultureInvariant, TimeSpan.FromSeconds(1));

    private MacSvgInkBounds(XElement root)
    {
        foreach (var node in root.Descendants())
            if (node.Name.LocalName is "path" or "use" && node.Attribute("id") is { } id &&
                !definitions.TryAdd(id.Value, node))
                throw new InvalidDataException("公式含重复的 SVG 字形标识。");
    }

    internal static List<(double Left, double Right)> Read(XElement root)
    {
        var measure = new MacSvgInkBounds(root);
        var glyphs = new List<(double Left, double Right)>();
        measure.Collect(root, glyphs);
        return glyphs;
    }

    private void Collect(XElement element, List<(double Left, double Right)> glyphs)
    {
        if (element.Name.LocalName is "g" or "svg" && ElementTransform(element) == Transform.Identity)
        {
            foreach (var child in DrawingChildren(element)) Collect(child, glyphs);
        }
        else
        {
            var bounds = Bounds(element, Projection.Horizontal, 0);
            if (!bounds.IsEmpty) glyphs.Add((bounds.Left, bounds.Right));
        }
    }

    private Ink Bounds(XElement element, Projection parent, int depth, bool reference = false)
    {
        if (depth > 32 || ++visits > 20_000) throw new InvalidDataException("SVG 字形层次过多。");
        var projection = parent.After(ElementTransform(element));
        var key = (element, projection.X, projection.Y);
        if (reference && extents.TryGetValue(key, out var previous)) return previous.Shift(projection.Offset);

        // Reused glyphs usually differ only in position. Cache their exact curve
        // bounds in the transformed direction before adding each occurrence's offset.
        var direction = projection with { Offset = 0 };
        var ink = Ink.Empty;
        switch (element.Name.LocalName)
        {
            case "svg":
            case "g":
                foreach (var child in DrawingChildren(element)) ink.Include(Bounds(child, direction, depth + 1));
                break;
            case "path":
                ink = PathBounds((string?)element.Attribute("d") ?? "", direction);
                break;
            case "rect":
                var x = Number(element, "x");
                var y = Number(element, "y");
                var width = Number(element, "width");
                var height = Number(element, "height");
                if (width < 0 || height < 0) throw new InvalidDataException("无效的 SVG 矩形。");
                ink.Include(direction.X * x + direction.Y * y);
                ink.Include(direction.X * (x + width) + direction.Y * y);
                ink.Include(direction.X * x + direction.Y * (y + height));
                ink.Include(direction.X * (x + width) + direction.Y * (y + height));
                break;
            case "use":
                var link = (string?)element.Attribute(XName.Get("href", "http://www.w3.org/1999/xlink")) ??
                    (string?)element.Attribute("href");
                if (link is null || !link.StartsWith('#') || !definitions.TryGetValue(link[1..], out var glyph))
                    throw new InvalidDataException("无效的 SVG 字形引用。");
                ink = Bounds(glyph, direction.After(Transform.Translate(Number(element, "x"), Number(element, "y"))),
                    depth + 1, reference: true);
                break;
            default:
                throw new InvalidDataException("无法追踪 SVG 字形。");
        }
        if (reference) extents.Add(key, ink);
        return ink.Shift(projection.Offset);
    }

    private static IEnumerable<XElement> DrawingChildren(XElement group) =>
        group.Elements().Where(child => child.Name.LocalName is not ("defs" or "title" or "desc"));

    private static Ink PathBounds(string source, Projection projection)
    {
        var reader = new SvgNumbers(source);
        var ink = Ink.Empty;
        var current = new Point(0, 0);
        var start = current;
        var control = current;
        var curve = '\0';
        var command = '\0';
        while (!reader.AtEnd)
        {
            if (reader.TryCommand(out var next)) command = next;
            var relative = char.IsAsciiLetterLower(command);
            var operation = char.ToUpperInvariant(command);
            if (operation is 'M')
            {
                current = ReadPoint(ref reader, relative ? current : default);
                start = current;
                command = relative ? 'l' : 'L';
                curve = '\0';
                continue;
            }
            var origin = relative ? current : default;
            var end = operation switch
            {
                'H' => new Point(reader.Number() + origin.X, current.Y),
                'V' => new Point(current.X, reader.Number() + origin.Y),
                'Z' => start,
                'L' => ReadPoint(ref reader, origin),
                'S' or 'C' or 'Q' or 'T' => default,
                _ => throw new InvalidDataException("公式 SVG 路径使用了无法测量的命令。")
            };
            if (operation is 'C' or 'S')
            {
                var first = operation == 'C' ? ReadPoint(ref reader, origin) :
                    curve == 'C' ? current + (current - control) : current;
                control = ReadPoint(ref reader, origin);
                end = ReadPoint(ref reader, origin);
                ink.IncludeCubic(projection.At(current), projection.At(first), projection.At(control), projection.At(end));
                curve = 'C';
            }
            else if (operation is 'Q' or 'T')
            {
                control = operation == 'Q' ? ReadPoint(ref reader, origin) :
                    curve == 'Q' ? current + (current - control) : current;
                end = ReadPoint(ref reader, origin);
                ink.IncludeQuadratic(projection.At(current), projection.At(control), projection.At(end));
                curve = 'Q';
            }
            else
            {
                ink.Include(projection.At(current));
                ink.Include(projection.At(end));
                curve = '\0';
                if (operation == 'Z') command = '\0';
            }
            current = end;
        }
        return ink;
    }

    private static Point ReadPoint(ref SvgNumbers reader, Point origin) =>
        new(origin.X + reader.Number(), origin.Y + reader.Number());

    private static Transform ElementTransform(XElement element)
    {
        if (element.Attribute("transform") is not { } attribute) return Transform.Identity;
        var source = attribute.Value;
        var result = Transform.Identity;
        var end = 0;
        foreach (Match match in TransformPattern.Matches(source))
        {
            if (!source.AsSpan(end, match.Index - end).Trim().IsEmpty) throw new InvalidDataException("无效的 SVG 变换。");
            var reader = new SvgNumbers(match.Groups[2].Value);
            var numbers = new List<double>(6);
            while (!reader.AtEnd)
            {
                if (numbers.Count == 6) throw new InvalidDataException("无效的 SVG 变换参数。");
                numbers.Add(reader.Number());
            }
            var next = (match.Groups[1].Value, numbers.Count) switch
            {
                ("matrix", 6) => new Transform(numbers[0], numbers[1], numbers[2], numbers[3], numbers[4], numbers[5]),
                ("translate", 1 or 2) => Transform.Translate(numbers[0], numbers.Count == 2 ? numbers[1] : 0),
                ("scale", 1 or 2) => new Transform(numbers[0], 0, 0, numbers[^1], 0, 0),
                ("rotate", 1 or 3) => Transform.Rotate(numbers[0], numbers.Count == 3 ? numbers[1] : 0,
                    numbers.Count == 3 ? numbers[2] : 0),
                _ => throw new InvalidDataException("不支持的 SVG 变换。")
            };
            result = result * next;
            end = match.Index + match.Length;
        }
        if (!source.AsSpan(end).Trim().IsEmpty) throw new InvalidDataException("无效的 SVG 变换。");
        return result;
    }

    private static double Number(XElement element, string attribute)
    {
        if (element.Attribute(attribute) is not { } value) return 0;
        var reader = new SvgNumbers(value.Value);
        var number = reader.Number();
        return reader.AtEnd ? number : throw new InvalidDataException("无效的 SVG 坐标。");
    }

    private readonly record struct Point(double X, double Y)
    {
        public static Point operator +(Point a, Point b) => new(a.X + b.X, a.Y + b.Y);
        public static Point operator -(Point a, Point b) => new(a.X - b.X, a.Y - b.Y);
    }

    private readonly record struct Projection(double X, double Y, double Offset)
    {
        internal static readonly Projection Horizontal = new(1, 0, 0);
        internal double At(Point point) => X * point.X + Y * point.Y + Offset;
        internal Projection After(Transform m) =>
            new(X * m.A + Y * m.B, X * m.C + Y * m.D, X * m.E + Y * m.F + Offset);
    }

    private readonly record struct Transform(double A, double B, double C, double D, double E, double F)
    {
        internal static readonly Transform Identity = new(1, 0, 0, 1, 0, 0);
        internal static Transform Translate(double x, double y) => new(1, 0, 0, 1, x, y);
        internal static Transform Rotate(double degrees, double x, double y)
        {
            var (sine, cosine) = Math.SinCos(degrees * Math.PI / 180);
            return Translate(x, y) * new Transform(cosine, sine, -sine, cosine, 0, 0) * Translate(-x, -y);
        }
        public static Transform operator *(Transform a, Transform b) =>
            new(a.A * b.A + a.C * b.B, a.B * b.A + a.D * b.B,
                a.A * b.C + a.C * b.D, a.B * b.C + a.D * b.D,
                a.A * b.E + a.C * b.F + a.E, a.B * b.E + a.D * b.F + a.F);
    }

    private record struct Ink(double Left, double Right)
    {
        internal static readonly Ink Empty = new(double.PositiveInfinity, double.NegativeInfinity);
        internal readonly bool IsEmpty => Left > Right;
        internal readonly Ink Shift(double offset) => new(Left + offset, Right + offset);
        internal void Include(Ink other)
        {
            if (other.IsEmpty) return;
            Include(other.Left);
            Include(other.Right);
        }
        internal void Include(double coordinate)
        {
            if (!double.IsFinite(coordinate)) throw new InvalidDataException("公式 SVG 坐标超出范围。");
            Left = Math.Min(Left, coordinate);
            Right = Math.Max(Right, coordinate);
        }
        internal void IncludeQuadratic(double start, double control, double end)
        {
            Include(start);
            Include(end);
            if (control >= Left && control <= Right) return;
            var t = (start - control) / (start - 2 * control + end);
            if (t > 0 && t < 1) Include((1 - t) * (1 - t) * start + 2 * (1 - t) * t * control + t * t * end);
        }
        internal void IncludeCubic(double start, double first, double second, double end)
        {
            Include(start);
            Include(end);
            // A Bézier curve stays inside the convex hull of its control points.
            if (first >= Left && first <= Right && second >= Left && second <= Right) return;
            var a = end - 3 * second + 3 * first - start;
            var b = 2 * (second - 2 * first + start);
            var c = first - start;
            if (Math.Abs(a) < 1e-12)
            {
                IncludeAt(-c / b, start, first, second, end);
                return;
            }
            var discriminant = b * b - 4 * a * c;
            if (discriminant < 0) return;
            var root = Math.Sqrt(discriminant);
            IncludeAt((-b - root) / (2 * a), start, first, second, end);
            IncludeAt((-b + root) / (2 * a), start, first, second, end);
        }
        private void IncludeAt(double t, double start, double first, double second, double end)
        {
            if (!(t > 0 && t < 1)) return;
            var s = 1 - t;
            Include(s * s * s * start + 3 * s * s * t * first + 3 * s * t * t * second + t * t * t * end);
        }
    }

    private ref struct SvgNumbers
    {
        private readonly ReadOnlySpan<char> source;
        private int cursor;
        internal SvgNumbers(ReadOnlySpan<char> source) { this.source = source; }
        internal bool AtEnd { get { SkipSeparators(); return cursor >= source.Length; } }
        internal bool TryCommand(out char command)
        {
            command = '\0';
            if (AtEnd || !char.IsAsciiLetter(source[cursor])) return false;
            command = source[cursor++];
            return true;
        }
        internal double Number()
        {
            SkipSeparators();
            var start = cursor;
            SkipSign();
            SkipDigits();
            if (cursor < source.Length && source[cursor] == '.') { cursor++; SkipDigits(); }
            if (cursor < source.Length && source[cursor] is 'e' or 'E') { cursor++; SkipSign(); SkipDigits(); }
            return double.TryParse(source[start..cursor], NumberStyles.Float, CultureInfo.InvariantCulture, out var number)
                && double.IsFinite(number) ? number : throw new InvalidDataException("无效的 SVG 路径坐标。");
        }
        private void SkipSign()
        {
            if (cursor < source.Length && source[cursor] is '+' or '-') cursor++;
        }
        private void SkipDigits()
        {
            while (cursor < source.Length && char.IsAsciiDigit(source[cursor])) cursor++;
        }
        private void SkipSeparators()
        {
            while (cursor < source.Length && (char.IsWhiteSpace(source[cursor]) || source[cursor] == ',')) cursor++;
        }
    }
}
