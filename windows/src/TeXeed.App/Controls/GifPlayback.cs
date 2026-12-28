using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;

namespace TeXeed.App.Controls;

// WIC exposes GIF patches, not complete animation frames. Decode just the next
// patch into a reusable canvas. The inline image and zoom view share one surface.
internal sealed class GifPlayback
{
    private sealed record Frame(BitmapFrame Source, Int32Rect Area, int Delay, int Disposal, int Background);
    private readonly Frame[] _frames;
    private readonly int _width, _height;
    private readonly int[] _canvas;
    private int[]? _saved;
    private int _index, _repeats;
    private long _deadline;
    private WriteableBitmap _surface = null!;
    private DispatcherTimer? _timer;
    private bool _decoding, _visible, _finished;

    internal static bool IsGif(Uri uri) => uri.AbsolutePath.EndsWith(".gif", StringComparison.OrdinalIgnoreCase);

    internal static Size? LogicalSize(Stream stream)
    {
        Span<byte> header = stackalloc byte[10];
        if (stream.Length < header.Length) return null;
        stream.ReadExactly(header);
        if (!header.StartsWith("GIF87a"u8) && !header.StartsWith("GIF89a"u8)) return null;
        return new Size(header[6] | header[7] << 8, header[8] | header[9] << 8);
    }

    internal static GifPlayback? Decode(byte[] bytes)
    {
        var stream = new MemoryStream(bytes, false);
        if (LogicalSize(stream) is not { } size || size.Width * size.Height > 16_777_216) return null;
        stream.Position = 0;
        var decoder = new GifBitmapDecoder(stream, BitmapCreateOptions.PreservePixelFormat, BitmapCacheOption.None);
        return decoder.Frames.Count > 1 ? new GifPlayback(decoder) : null;
    }

    private GifPlayback(GifBitmapDecoder decoder)
    {
        var meta = decoder.Metadata;
        _width = Convert.ToInt32(meta.GetQuery("/logscrdesc/Width"));
        _height = Convert.ToInt32(meta.GetQuery("/logscrdesc/Height"));
        if (_width <= 0 || _height <= 0)
            throw new InvalidDataException("GIF 画布大小无效或超限。");
        if (meta.GetQuery("/appext/application") is byte[] app &&
            (app.AsSpan().SequenceEqual("NETSCAPE2.0"u8) || app.AsSpan().SequenceEqual("ANIMEXTS1.0"u8)) &&
            meta.GetQuery("/appext/data") is byte[] { Length: >= 4 } data && data[0] == 3 && data[1] == 1)
        {
            _repeats = data[2] | data[3] << 8;
            if (_repeats == 0) _repeats = -1;
        }
        var bg = Convert.ToInt32(meta.GetQuery("/logscrdesc/BackgroundColorIndex"));
        var colors = decoder.Palette?.Colors;
        int background = colors != null && bg < colors.Count ?
            unchecked((int)0xff000000) | colors[bg].R << 16 | colors[bg].G << 8 | colors[bg].B : 0;
        _frames = decoder.Frames.Select(frame =>
        {
            var info = (BitmapMetadata)frame.Metadata;
            var rect = new Int32Rect(Convert.ToInt32(info.GetQuery("/imgdesc/Left")),
                Convert.ToInt32(info.GetQuery("/imgdesc/Top")), frame.PixelWidth, frame.PixelHeight);
            if (rect.X + rect.Width > _width || rect.Y + rect.Height > _height)
                throw new InvalidDataException("GIF 局部帧超出画布。");
            int delay = Convert.ToInt32(info.GetQuery("/grctlext/Delay")) * 10;
            return new Frame(frame, rect, delay <= 10 ? 100 : delay, Convert.ToInt32(info.GetQuery("/grctlext/Disposal")),
                Convert.ToBoolean(info.GetQuery("/grctlext/TransparencyFlag")) ? 0 : background);
        }).ToArray();
        _canvas = new int[_width * _height];
        Compose();
    }

    private void Compose()
    {
        var frame = _frames[_index];
        if (_index == 0) Array.Fill(_canvas, frame.Background);
        else
        {
            var previous = _frames[_index - 1];
            var area = previous.Area;
            if (previous.Disposal == 2)
                for (int y = 0; y < area.Height; y++)
                    Array.Fill(_canvas, previous.Background, (area.Y + y) * _width + area.X, area.Width);
            else if (previous.Disposal == 3) _saved!.CopyTo(_canvas, 0);
        }
        if (frame.Disposal == 3) _canvas.CopyTo(_saved ??= new int[_canvas.Length], 0);
        var rect = frame.Area;
        var source = new FormatConvertedBitmap(frame.Source, PixelFormats.Pbgra32, null, 0);
        if (frame.Background != 0 || _index == 0)
        {
            // An opaque patch can decode directly into the target rows.
            source.CopyPixels(Int32Rect.Empty, _canvas, _width * 4, rect.Y * _width + rect.X);
            return;
        }
        var patch = System.Buffers.ArrayPool<int>.Shared.Rent(rect.Width * rect.Height);
        try
        {
            source.CopyPixels(patch, rect.Width * 4, 0);
            for (int y = 0, i = 0; y < rect.Height; y++)
            {
                int dest = (rect.Y + y) * _width + rect.X;
                for (int x = 0; x < rect.Width; x++, i++)
                    if ((patch[i] >>> 24) != 0) _canvas[dest + x] = patch[i];
            }
        }
        finally { System.Buffers.ArrayPool<int>.Shared.Return(patch); }
    }

    internal BitmapSource Attach(MarkdownPicture picture)
    {
        _surface = new WriteableBitmap(_width, _height, 96, 96, PixelFormats.Pbgra32, null);
        Publish();
        if (_frames.Length > 1)
        {
            _timer = new DispatcherTimer(DispatcherPriority.Background);
            _timer.Tick += Advance;
            picture.IsVisibleChanged += (_, _) => Update(picture);
            picture.Loaded += (_, _) => Update(picture);
            picture.Unloaded += (_, _) => { _visible = false; _timer.Stop(); };
            Update(picture);
        }
        return _surface;
    }

    private void Publish()
    {
        // A disposal can also change pixels outside the current patch.
        var dirty = _index == 0 || _frames[_index - 1].Disposal is 2 or 3
            ? new Int32Rect(0, 0, _width, _height) : _frames[_index].Area;
        _surface.WritePixels(dirty, _canvas, _width * 4, dirty.X, dirty.Y);
    }

    private void Update(MarkdownPicture picture)
    {
        _visible = picture.IsLoaded && picture.IsVisible;
        if (!_visible) _timer!.Stop();
        else if (!_decoding && !_finished)
        {
            _deadline = Environment.TickCount64;
            Schedule();
        }
    }

    private void Schedule()
    {
        // Account for decoding and DispatcherTimer rounding without bursting
        // through missed frames after a long UI stall.
        long now = Environment.TickCount64;
        int delay = _frames[_index].Delay;
        _deadline = Math.Max(_deadline + delay, now + delay / 2);
        _timer!.Interval = TimeSpan.FromMilliseconds(_deadline - now);
        _timer.Start();
    }

    private async void Advance(object? sender, EventArgs e)
    {
        _timer!.Stop();
        if (!_visible || _decoding || _finished) return;
        if (++_index == _frames.Length)
        {
            if (_repeats == 0) { _finished = true; return; }
            if (_repeats > 0) _repeats--;
            _index = 0;
        }
        _decoding = true;
        try
        {
            await Task.Run(Compose);
            Publish();
            if (_visible) Schedule();
        }
        catch (Exception ex) when (ex is IOException or ArgumentException or InvalidOperationException or
            FormatException or NotSupportedException or System.Runtime.InteropServices.COMException)
        {
            // Keep the last successfully displayed frame when a later patch is corrupt.
            _finished = true;
        }
        finally { _decoding = false; }
    }
}
