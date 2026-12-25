using System.Runtime.InteropServices;
using System.Security.Cryptography;

namespace TeXeed.Mac.Bridge;

internal static class PdfCropBands
{
    internal readonly record struct Band(double Top, double Bottom);
    internal sealed record Page(double Width, double Height, IReadOnlyList<Band> Bands);
    private const double Padding = 6;
    private const double MinimumGap = 36;

    internal static async Task<IReadOnlyList<Page?>> ReadAsync(string path, string revision, CancellationToken cancellation)
    {
        if (!OperatingSystem.IsMacOS()) return [];
        var data = await File.ReadAllBytesAsync(path, cancellation);
        if (!string.Equals(Convert.ToHexString(SHA256.HashData(data)), revision, StringComparison.OrdinalIgnoreCase))
            return [];
        cancellation.ThrowIfCancellationRequested();

        // Each bridge request has its own process, so PDFium is used on one thread.
        FPDF_InitLibrary();
        var memory = GCHandle.Alloc(data, GCHandleType.Pinned);
        try
        {
            var document = FPDF_LoadMemDocument64(memory.AddrOfPinnedObject(), (nuint)data.Length, IntPtr.Zero);
            if (document == IntPtr.Zero) return [];
            try
            {
                var count = FPDF_GetPageCount(document);
                if (count is < 1 or > 10000) return [];
                var pages = new Page?[count];
                for (var index = 0; index < count; index++)
                {
                    cancellation.ThrowIfCancellationRequested();
                    var page = FPDF_LoadPage(document, index);
                    if (page == IntPtr.Zero) continue;
                    try { pages[index] = Detect(page, cancellation); }
                    finally { FPDF_ClosePage(page); }
                }
                return pages;
            }
            finally { FPDF_CloseDocument(document); }
        }
        finally { memory.Free(); FPDF_DestroyLibrary(); }
    }

    private static Page? Detect(IntPtr page, CancellationToken cancellation)
    {
        var width = FPDF_GetPageWidth(page);
        var height = FPDF_GetPageHeight(page);
        if (!double.IsFinite(width) || !double.IsFinite(height) || width <= 0 || height <= 0) return null;
        const int budget = 1_000_000;
        var scale = Math.Min(1, Math.Min(3200 / Math.Max(width, height), Math.Sqrt(budget / (width * height))));
        var pixelWidth = Math.Max(1, (int)Math.Floor(width * scale));
        var pixelHeight = Math.Max(1, (int)Math.Floor(height * scale));
        var bitmap = FPDFBitmap_Create(pixelWidth, pixelHeight, 1);
        if (bitmap == IntPtr.Zero) return null;
        var occupied = new bool[pixelHeight];
        try
        {
            FPDFBitmap_FillRect(bitmap, 0, 0, pixelWidth, pixelHeight, 0xFFFFFFFF);
            FPDF_RenderPageBitmap(bitmap, page, 0, 0, pixelWidth, pixelHeight, 0, 3);
            var buffer = FPDFBitmap_GetBuffer(bitmap);
            var stride = FPDFBitmap_GetStride(bitmap);
            var row = new byte[pixelWidth * 4];
            for (var y = 0; y < pixelHeight; y++)
            {
                cancellation.ThrowIfCancellationRequested();
                Marshal.Copy(buffer + y * stride, row, 0, row.Length);
                for (var x = 0; x < row.Length; x += 4)
                {
                    if (row[x] >= 250 && row[x + 1] >= 250 && row[x + 2] >= 250) continue;
                    occupied[y] = true;
                    break;
                }
            }
        }
        finally { FPDFBitmap_Destroy(bitmap); }

        var first = Array.IndexOf(occupied, true);
        if (first < 0) return new(width, height, [new(0, height)]);
        var final = Array.LastIndexOf(occupied, true);
        var pointsPerRow = height / pixelHeight;
        ProtectGraphics(page, occupied, first, final, pointsPerRow, cancellation);
        var bands = new List<Band>();
        var start = first;
        var last = first;
        for (var row = first + 1; row <= final; row++)
        {
            if (!occupied[row]) continue;
            if ((row - last - 1) * pointsPerRow > MinimumGap)
            {
                bands.Add(Padded(start, last, pointsPerRow, height));
                start = row;
            }
            last = row;
        }
        bands.Add(Padded(start, last, pointsPerRow, height));
        return new(width, height, bands);
    }

    private static Band Padded(int start, int end, double pointsPerRow, double pageHeight) =>
        new(Math.Max(0, start * pointsPerRow - Padding), Math.Min(pageHeight, (end + 1) * pointsPerRow + Padding));

    private static void ProtectGraphics(IntPtr page, bool[] occupied, int first, int final,
        double pointsPerRow, CancellationToken cancellation)
    {
        // A single vector path, form, image or shading can intentionally contain a large empty region.
        const int extent = 1_000_000;
        var count = FPDFPage_CountObjects(page);
        for (var index = 0; index < count; index++)
        {
            cancellation.ThrowIfCancellationRequested();
            var item = FPDFPage_GetObject(page, index);
            if (FPDFPageObj_GetType(item) is < 2 or > 5
                || FPDFPageObj_GetBounds(item, out var left, out var bottom, out var right, out var top) == 0
                || !float.IsFinite(left + bottom + right + top)) continue;
            // PDF page transforms rotate in quarter turns, so opposite corners give both extrema.
            if (FPDF_PageToDevice(page, 0, 0, extent, extent, 0, left, top, out var x1, out var y1) == 0
                || FPDF_PageToDevice(page, 0, 0, extent, extent, 0, right, bottom, out var x2, out var y2) == 0
                || Math.Max(x1, x2) <= 0 || Math.Min(x1, x2) >= extent) continue;
            var topRow = Math.Clamp(Math.Min(y1, y2), 0, extent) * (double)occupied.Length / extent;
            var bottomRow = Math.Clamp(Math.Max(y1, y2), 0, extent) * (double)occupied.Length / extent;
            if ((bottomRow - topRow) * pointsPerRow <= MinimumGap) continue;
            for (var row = Math.Max(first, (int)Math.Floor(topRow)); row <= Math.Min(final, (int)Math.Ceiling(bottomRow)); row++)
                occupied[row] = true;
        }
    }

    private const string Library = "pdfium";
    [DllImport(Library)] private static extern void FPDF_InitLibrary();
    [DllImport(Library)] private static extern void FPDF_DestroyLibrary();
    [DllImport(Library)] private static extern IntPtr FPDF_LoadMemDocument64(IntPtr data, nuint length, IntPtr password);
    [DllImport(Library)] private static extern void FPDF_CloseDocument(IntPtr document);
    [DllImport(Library)] private static extern int FPDF_GetPageCount(IntPtr document);
    [DllImport(Library)] private static extern IntPtr FPDF_LoadPage(IntPtr document, int index);
    [DllImport(Library)] private static extern void FPDF_ClosePage(IntPtr page);
    [DllImport(Library)] private static extern double FPDF_GetPageWidth(IntPtr page);
    [DllImport(Library)] private static extern double FPDF_GetPageHeight(IntPtr page);
    [DllImport(Library)] private static extern IntPtr FPDFBitmap_Create(int width, int height, int alpha);
    [DllImport(Library)] private static extern void FPDFBitmap_Destroy(IntPtr bitmap);
    [DllImport(Library)] private static extern int FPDFBitmap_FillRect(IntPtr bitmap, int x, int y, int width, int height, uint color);
    [DllImport(Library)] private static extern IntPtr FPDFBitmap_GetBuffer(IntPtr bitmap);
    [DllImport(Library)] private static extern int FPDFBitmap_GetStride(IntPtr bitmap);
    [DllImport(Library)] private static extern void FPDF_RenderPageBitmap(IntPtr bitmap, IntPtr page, int x, int y, int width, int height, int rotation, int flags);
    [DllImport(Library)] private static extern int FPDFPage_CountObjects(IntPtr page);
    [DllImport(Library)] private static extern IntPtr FPDFPage_GetObject(IntPtr page, int index);
    [DllImport(Library)] private static extern int FPDFPageObj_GetType(IntPtr item);
    [DllImport(Library)] private static extern int FPDFPageObj_GetBounds(IntPtr item, out float left, out float bottom, out float right, out float top);
    [DllImport(Library)] private static extern int FPDF_PageToDevice(IntPtr page, int x, int y, int width, int height, int rotation,
        double pageX, double pageY, out int deviceX, out int deviceY);
}
