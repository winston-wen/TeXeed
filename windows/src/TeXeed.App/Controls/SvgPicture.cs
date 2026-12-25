using System.IO;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Cimbalino.Resvg;

namespace TeXeed.App.Controls;

// Parse a snapshot, never a path with a resource directory. Embedded SVG images
// stay self-contained and a later zoom cannot mix two versions of a file.
internal sealed class SvgPicture
{
    internal const int ByteLimit = 8 * 1024 * 1024;
    private readonly byte[] _source;
    internal Size Size { get; }
    internal BitmapSource Preview { get; }
    internal static bool IsSvg(Uri uri) => uri.AbsolutePath.EndsWith(".svg", StringComparison.OrdinalIgnoreCase);

    private static byte[] Read(string path)
    {
        using var stream = File.Open(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        if (stream.Length > ByteLimit) throw new InvalidDataException("SVG 文件超过 8 MiB。");
        var data = new byte[(int)stream.Length];
        stream.ReadExactly(data);
        return data;
    }

    internal static SvgPicture Load(string path) => new(Read(path));
    internal static Size Measure(string path)
    {
        using var doc = ResvgDocument.Load(Read(path));
        return Dimensions(doc);
    }

    private static Size Dimensions(ResvgDocument doc)
    {
        var size = new Size(doc.Width, doc.Height);
        if (!(size.Width > 0 && size.Height > 0) || size.Width > 1000000 || size.Height > 1000000)
            throw new InvalidDataException("SVG 尺寸无效。");
        return size;
    }

    internal SvgPicture(byte[] data)
    {
        if (data.Length > ByteLimit) throw new InvalidDataException("SVG 文件超过 8 MiB。");
        _source = data;
        using var doc = ResvgDocument.Load(data);
        Size = Dimensions(doc);
        Preview = Render(doc, 2);
    }

    internal BitmapSource Render(double scale)
    {
        using var doc = ResvgDocument.Load(_source);
        return Render(doc, scale);
    }

    private BitmapSource Render(ResvgDocument doc, double scale)
    {
        scale = Math.Min(scale, Math.Min(8192 / Math.Max(Size.Width, Size.Height),
            Math.Sqrt(8_000_000 / (Size.Width * Size.Height))));
        var width = Math.Max(1, (int)Math.Ceiling(Size.Width * scale));
        var height = Math.Max(1, (int)Math.Ceiling(Size.Height * scale));
        var pixels = doc.Render(width, height, transform: doc.GetFitTransform(width, height));
        var bitmap = BitmapSource.Create(width, height, 96 * width / Size.Width, 96 * height / Size.Height,
            PixelFormats.Pbgra32, null, pixels.Pixels, pixels.Stride);
        bitmap.Freeze();
        return bitmap;
    }
}
