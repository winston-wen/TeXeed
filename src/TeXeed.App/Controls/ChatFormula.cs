using System.Globalization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Media;

namespace TeXeed.App.Controls;

/// <summary>Embeds LaTeX-generated SVG paths without rasterization.</summary>
internal sealed class ChatFormula : FrameworkElement
{
    private ChatSvg? _svg;
    private readonly bool _display;
    private readonly Action? _layoutChanged;
    private int _slice = -1;
    internal string Source { get; }
    internal string? Error { get; private set; }
    internal string? SvgPath => _svg?.Path;
    internal ChatSvg? Asset => _svg;
    internal void SetInlineSlice(int slice) { _slice = slice; InvalidateMeasure(); InvalidateVisual(); }
    internal ChatFormula PreviewCopy() => new(Source, _display, asset: _svg);
    internal Task RenderTask { get; }
    static ChatFormula()
    {
        TextElement.ForegroundProperty.OverrideMetadata(typeof(ChatFormula),
            new FrameworkPropertyMetadata(Brushes.Black, FrameworkPropertyMetadataOptions.Inherits | FrameworkPropertyMetadataOptions.AffectsRender));
        TextElement.FontSizeProperty.OverrideMetadata(typeof(ChatFormula),
            new FrameworkPropertyMetadata(15d, FrameworkPropertyMetadataOptions.Inherits | FrameworkPropertyMetadataOptions.AffectsMeasure | FrameworkPropertyMetadataOptions.AffectsRender));
    }
    internal ChatFormula(string source, bool display, Action? layoutChanged = null, ChatSvg? asset = null, Func<Task>? joinBatch = null, bool document = false)
    {
        Source = source; _display = display; _layoutChanged = layoutChanged;
        ToolTip = "LaTeX 排版中…\n" + source;
        System.Windows.Automation.AutomationProperties.SetName(this, source);
        _svg = asset;
        if (asset is not null) { ToolTip = Source; RenderTask = Task.CompletedTask; }
        else RenderTask = LoadAsync(joinBatch, document);
    }
    private async Task LoadAsync(Func<Task>? joinBatch, bool document)
    {
        try
        {
            var render = ChatTexRenderer.RenderAsync(Source, _display);
            if (document) render = ChatSvg.ForDocument(render);
            var pending = !render.IsCompleted;
            var asset = await render;
            if (pending && joinBatch != null) await joinBatch();
            _svg = asset;
            ToolTip = Source;
        }
        catch (Exception ex) when (ex is not OutOfMemoryException)
        {
            Error = ex.Message;
            ToolTip = Error + "\n" + Source;
        }
        // A document cache hit has not participated in layout yet. Only an
        // already visible placeholder needs its reading position preserved.
        if (!document || IsLoaded) _layoutChanged?.Invoke();
        InvalidateMeasure(); InvalidateVisual();
    }
    private double FontSize => (double)GetValue(TextElement.FontSizeProperty);
    private double Em => FontSize * (_display ? 1.15 : 1);
    private double Scale => Em / (10 * 72d / 72.27);
    private double SvgWidth(ChatSvg svg) => _slice < 0 ? Math.Max(1, svg.Bounds.Width * Scale) + 2
        : svg.InlineSlices[_slice].Width * Scale + (_slice == 0 ? 1 : 0) + (_slice == svg.InlineSlices.Count - 1 ? 1 : 0);
    internal double NaturalWidth => _svg is { } svg ? SvgWidth(svg) : Math.Max(1, Fallback().Width) + 2;
    private FormattedText Fallback() => new(Error is null ? "⋯" : (_display ? "$$\n" + Source + "\n$$" : "$" + Source + "$"), CultureInfo.CurrentUICulture, FlowDirection.LeftToRight,
        new Typeface("Consolas"), FontSize, (Brush)GetValue(TextElement.ForegroundProperty), VisualTreeHelper.GetDpi(this).PixelsPerDip);
    // WPF's default drawing hit test walks every glyph outline in the SVG. Pointer
    // movement must cost O(1), independently of a formula's path complexity.
    protected override HitTestResult? HitTestCore(PointHitTestParameters hit) =>
        new Rect(RenderSize).Contains(hit.HitPoint) ? new PointHitTestResult(this, hit.HitPoint) : null;
    protected override Size MeasureOverride(Size availableSize)
    {
        if (_svg is { } svg)
        {
            // Align the TeX box baseline with the text line, including the drawing's one-DIP inset.
            var baseline = svg.Baseline * Scale + 1;
            TextBlock.SetBaselineOffset(this, baseline);
            return new(SvgWidth(svg), Math.Max(Math.Max(1, svg.Bounds.Height * Scale) + 2, baseline + 1));
        }
        var text = Fallback();
        TextBlock.SetBaselineOffset(this, text.Baseline + 1);
        return new(Math.Max(1, text.Width) + 2, text.Height + 2);
    }
    protected override void OnRender(DrawingContext drawing)
    {
        if (_svg is not { } svg) { if (Error is not null) drawing.DrawRectangle((Brush?)TryFindResource("PanelBackground") ?? Brushes.Transparent, null, new Rect(RenderSize)); drawing.DrawText(Fallback(), new Point(1, 1)); return; }
        var slice = _slice < 0 ? null : svg.InlineSlices[_slice];
        var inset = _slice <= 0 ? 1 : 0;
        drawing.PushTransform(new TranslateTransform(inset - (slice?.Left ?? svg.Bounds.X) * Scale, 1 - svg.Bounds.Y * Scale));
        drawing.PushTransform(new ScaleTransform(Scale, Scale));
        drawing.DrawGeometry((Brush)GetValue(TextElement.ForegroundProperty), null, slice?.Geometry ?? svg.Geometry);
        drawing.Pop(); drawing.Pop();
    }
}
