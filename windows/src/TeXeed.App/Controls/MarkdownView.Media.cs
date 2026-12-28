using System.Globalization;
using System.IO;
using System.Net.Http;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using TeXeed.App.AI;
using Markdig.Syntax.Inlines;
using Inline = System.Windows.Documents.Inline;
using MdTable = Markdig.Extensions.Tables.Table;

namespace TeXeed.App.Controls;

public sealed partial class MarkdownView
{
    internal void RenderTableCell(string source, TextAlignment alignment, Typeface codeFace, double codeSize)
    {
        // Parse in a single-cell context so block syntax inside a table remains text.
        var markdown = "| " + source + " |\n| --- |";
        var document = NewDocument();
        ClearRichState();
        _math = new ChatMath { InlineOnly = true };
        var blocks = ChatMarkdown.Parse(_math.Prepare(markdown, Pipeline), Pipeline, out _restoringSpacedEmphasis);
        var cell = blocks.OfType<MdTable>().FirstOrDefault()?
            .OfType<Markdig.Extensions.Tables.TableRow>().FirstOrDefault()?
            .OfType<Markdig.Extensions.Tables.TableCell>().FirstOrDefault();
        _renderDocumentCell = true;
        _renderCellUnderlines = source.Contains("<u>", StringComparison.Ordinal);
        _renderCellBreaks = source.Contains("<br", StringComparison.OrdinalIgnoreCase);
        try { if (cell is not null) AddBlocks(document.Blocks, cell, 0); }
        finally { _renderCellBreaks = _renderDocumentCell = _renderCellUnderlines = false; }
        if (document.Blocks.Count == 0) document.Blocks.Add(new Paragraph(new Run(source)));
        foreach (var block in document.Blocks)
        {
            block.TextAlignment = alignment;
            block.Margin = new Thickness(0);
        }
        foreach (var surface in _inlineCodeSurfaces)
        {
            surface.Span.FontFamily = codeFace.FontFamily;
            surface.Span.FontWeight = codeFace.Weight;
            surface.Span.FontSize = codeSize;
            var code = surface.Content.Text;
            var paragraph = surface.Span.Parent as Paragraph;
            var standalone = paragraph?.Inlines.Count == 1;
            if (standalone && surface.Content.Parent == surface.Span)
            {
                // Pad the entire paragraph so wrapped lines start at the same x.
                var inlines = surface.Span.Inlines;
                if (inlines.FirstInline?.Tag == CodePaddingMarker) inlines.Remove(inlines.FirstInline);
                if (inlines.LastInline?.Tag == CodePaddingMarker) inlines.Remove(inlines.LastInline);
                paragraph!.Margin = new Thickness(CodePadding, 0, CodePadding, 0);
            }
            surface.Content.Text = WrapCellCode(code, standalone);
        }
        _math.ReleaseOriginalSource();
        Document = document;
    }

    // Only this non-interactive preview receives break opportunities. Editing,
    // copying and saving use the original Markdown from the table model.
    internal static string WrapCellCode(string code, bool standalone)
    {
        // Standalone identifiers without separators already wrap at the cell edge.
        if (code.Length < 2 || (standalone && code.All(c => char.IsAsciiLetterOrDigit(c) || c is '_' or '[' or ']')))
            return code;
        var result = new System.Text.StringBuilder(code.Length * 2);
        for (var i = 0; i < code.Length;)
        {
            if (i != 0) result.Append('\u200b');
            var length = StringInfo.GetNextTextElementLength(code, i);
            result.Append(code, i, length);
            i += length;
        }
        return result.ToString();
    }

    private bool _renderCellBreaks, _renderDocumentCell, _renderCellUnderlines;

    private static readonly FontFamily ReturnSignFont = new("Segoe UI Symbol");

    private void AddCellLiteral(InlineCollection target, string text, bool escaped)
    {
        var start = 0;
        foreach (Match match in MarkdownTableBreaks.Tag().Matches(text))
        {
            if (escaped && match.Index == 0) continue;
            if (match.Index > start) AddFormText(target, text[start..match.Index]);
            // Keep the return sign with the preceding character in a narrow column.
            var marker = new Run("\u202f↵")
            {
                FontFamily = ReturnSignFont,
                FontSize = FontSize * .88,
                FontWeight = FontWeights.Normal,
                FontStyle = FontStyles.Normal
            };
            marker.SetResourceReference(TextElement.ForegroundProperty, "Muted");
            target.Add(marker);
            target.Add(new LineBreak());
            start = match.Index + match.Length;
        }
        if (start < text.Length) AddFormText(target, text[start..]);
    }

    private sealed record TableViewport(BlockUIContainer Block, MarkdownView View, ScrollViewer Scroll, Table Table, double[] Columns, int SourceStart, int SourceEnd)
    {
        internal bool WaitingForMath;
        private string? _text;
        internal string Text => _text ??= View.CopySource(View.Document.ContentStart, View.Document.ContentEnd);
    }
    private readonly List<TableViewport> _tableViews = [];
    private readonly List<MarkdownPicture> _pictures = [];
    private MarkdownView? _tableOwner;
    private MarkdownView? _selectionView;
    private bool _hasRelativeImages;
    internal Task MediaTask => Task.WhenAll(_pictures.Select(p => p.LoadTask).Concat(_tableViews.Select(t => t.View.MediaTask)));

    // Retain the live document for selection, focus traversal, anchors and
    // horizontal offsets. Only omit painting outside the reading viewport.
    internal TableTextHost? TableHost { get; private set; }
    public override void OnApplyTemplate()
    {
        TableHost?.Park(false);
        base.OnApplyTemplate();
        TableHost = GetTemplateChild("TableHost") as TableTextHost;
        if (_tableOwner != null) _tableOwner._tableFrame = null;
    }
    private ChatScrollViewer? _tableScroll;
    private (double Y, double Height, double Width, double Viewport, int Version)? _tableFrame;
    private void AttachTableViewport()
    {
        if (_tableScroll != null || !IsLoaded || _tableViews.Count == 0) return;
        for (var node = VisualTreeHelper.GetParent(this); node != null; node = VisualTreeHelper.GetParent(node))
            if (node is ChatScrollViewer scroll)
            {
                _tableScroll = scroll;
                LayoutUpdated += TrackTableViewport;
                break;
            }
    }
    private void DetachTableViewport()
    {
        if (_tableScroll == null) return;
        LayoutUpdated -= TrackTableViewport;
        _tableScroll = null;
        _tableFrame = null;
        foreach (var table in _tableViews)
            table.View.TableHost?.Park(false);
    }
    private void TrackTableViewport(object? sender, EventArgs e)
    {
        if (_tableScroll is not { } scroll || !IsVisible || !IsArrangeValid || !scroll.IsAncestorOf(this)) return;
        var origin = TranslatePoint(new Point(), scroll).Y;
        var frame = (origin, ActualHeight, ActualWidth, scroll.ActualHeight, LayoutVersion);
        if (_tableFrame == frame) return;
        _tableFrame = frame;
        const double overscan = 96;
        foreach (var table in _tableViews)
        {
            var child = table.Scroll;
            if (!child.IsArrangeValid || !IsAncestorOf(child)) continue;
            var y = origin + child.TranslatePoint(new Point(), this).Y;
            var visible = y < scroll.ActualHeight + overscan && y + child.ActualHeight > -overscan;
            if (table.View.TableHost is { } host)
                host.Park(!visible && !table.WaitingForMath && !table.View.IsKeyboardFocusWithin &&
                    table.View.Selection.IsEmpty && table.View._branchLinkBlocks.Count == 0);
        }
    }

    private void ClearMedia()
    {
        foreach (var picture in _pictures) picture.Cancel();
        DetachTableViewport();
        _pictures.Clear(); _tableViews.Clear(); _selectionView = null; _hasRelativeImages = false;
    }
    private double MediaWidth => Math.Max(80, (double.IsFinite(_measuredWidth) ? _measuredWidth : 400) - Padding.Left - Padding.Right - 2 * AiChatTypography.RichTextInset);
    private void SizeMedia()
    {
        foreach (var table in _tableViews)
            SizeTable(table);
        foreach (var picture in _pictures) picture.Width = MediaWidth;
    }
    private void SizeTable(TableViewport table)
    {
        table.Scroll.Width = MediaWidth;
        var minimumWidth = table.Columns.Sum();
        var width = Math.Max(MediaWidth, minimumWidth); table.View.Width = width + 2 * AiChatTypography.RichTextInset;
        for (var i = 0; i < table.Columns.Length; i++)
            table.Table.Columns[i].Width = new GridLength(table.Columns[i] * width / minimumWidth);
        foreach (var (field, column) in table.View._formCellColumns)
            field.StretchToWidth(Math.Max(field.Field.MinWidth, table.Table.Columns[column].Width.Value - 18));
    }
    // TextRange.Text omits embedded TeX boxes. A column can wrap prose and split formulas,
    // but it must always fit its widest indivisible formula piece plus the cell padding.
    private Dictionary<TableCell, List<Inline>>? TableFormulaInlines()
    {
        if (_clipboardMath.Count == 0) return null;
        Dictionary<TableCell, List<Inline>> result = [];
        foreach (var inline in _clipboardMath.Keys)
            for (var parent = inline.Parent as TextElement; parent is not null; parent = parent.Parent as TextElement)
                if (parent is TableCell cell)
                {
                    if (!result.TryGetValue(cell, out var formulas)) result[cell] = formulas = [];
                    formulas.Add(inline);
                    break;
                }
        return result;
    }

    internal Task<double> MinimumFormulaColumnWidthAsync() => _clipboardMath.Count == 0
        ? Task.FromResult(0d) : MinimumFormulaColumnWidthAsync(_clipboardMath.Keys);

    internal static async Task<double> MinimumFormulaColumnWidthAsync(IEnumerable<Inline> formulas)
    {
        var pending = new List<Task>();
        var width = TableCellWidth(formulas, 0, pending, minimumOnly: true);
        if (pending.Count == 0) return width;
        await Task.WhenAll(pending);
        return TableCellWidth(formulas, 0, null, minimumOnly: true);
    }

    private static double TableCellWidth(IEnumerable<Inline>? formulas, double textWidth, List<Task>? pendingMath, bool minimumOnly = false)
    {
        double widestPiece = 0;
        void Include(Inline inline)
        {
            if (inline is not InlineUIContainer { Child: ChatFormula formula }) return;
            if (!formula.RenderTask.IsCompleted) { pendingMath?.Add(formula.RenderTask); return; }
            var width = formula.NaturalWidth;
            textWidth += width;
            widestPiece = Math.Max(widestPiece, width);
        }
        if (formulas is not null)
            foreach (var inline in formulas)
            {
                if (inline is Span group)
                    foreach (var piece in group.Inlines) Include(piece);
                else Include(inline);
            }
        if (minimumOnly) return Math.Ceiling(widestPiece) + 20;
        return Math.Max(Math.Clamp(textWidth + 18, 80, 360), widestPiece + 18);
    }

    private async Task ResizeTableAfterMathAsync(TableViewport table, List<(List<Inline> Formulas, int Column, double TextWidth)> cells, List<Task> pendingMath)
    {
        table.WaitingForMath = true;
        await Task.WhenAll(pendingMath);
        if (!_tableViews.Contains(table)) return;
        table.WaitingForMath = false;
        _tableFrame = null;
        var changed = false;
        foreach (var (formulas, column, textWidth) in cells)
        {
            var width = TableCellWidth(formulas, textWidth, null);
            if (width <= table.Columns[column]) continue;
            table.Columns[column] = width;
            changed = true;
        }
        if (!changed) return;
        NotifyAsyncLayoutChanging();
        SizeTable(table);
        LayoutVersion++;
    }

    private void AddScrollableTable(BlockCollection target, MdTable source, int depth)
    {
        var view = new MarkdownView { Padding = new Thickness(0), Margin = new Thickness(-AiChatTypography.RichTextInset, 0, -AiChatTypography.RichTextInset, 0), FontFamily = FontFamily, FontSize = FontSize,
            ImageBaseDirectory = ImageBaseDirectory, SourceLink = SourceLink, LocalLink = LocalLink, FormulaAsset = FormulaAsset, _math = _math, _tableOwner = this, _revisionRanges = _revisionRanges,
            LocalImagesOnly = LocalImagesOnly, _restoringSpacedEmphasis = this._restoringSpacedEmphasis };
        view.SetBinding(ContextMenuProperty, new System.Windows.Data.Binding(nameof(ContextMenu)) { Source = this });
        var document = view.NewDocument(); view.AddBlock(document.Blocks, source, depth);
        var table = (Table)document.Blocks.FirstBlock!; table.Margin = new Thickness(0);
        var widths = new double[table.RowGroups[0].Rows.Max(r => r.Cells.Count)];
        var formulaCells = view.TableFormulaInlines();
        List<Task> pendingMath = [];
        List<(List<Inline> Formulas, int Column, double TextWidth)> pendingCells = [];
        var widthsByText = new Dictionary<(string, FontWeight), double>();
        foreach (var row in table.RowGroups[0].Rows)
            for (var i = 0; i < row.Cells.Count; i++)
            {
                var cell = row.Cells[i];
                var formulas = formulaCells?.GetValueOrDefault(cell);
                var cellText = cell.Blocks.FirstBlock is Paragraph { NextBlock: null, Inlines.FirstInline: Run { NextInline: null } run }
                    ? run.Text : new TextRange(cell.ContentStart, cell.ContentEnd).Text;
                var text = formulas is null ? cellText.Trim() : cellText.TrimEnd('\r', '\n', '\t');
                var key = (text, cell.FontWeight);
                if (!widthsByText.TryGetValue(key, out var measured))
                    widthsByText[key] = measured = new FormattedText(text, CultureInfo.CurrentCulture, FlowDirection.LeftToRight,
                        new Typeface(FontFamily, FontStyles.Normal, cell.FontWeight, FontStretches.Normal), FontSize, Brushes.Black, 1).WidthIncludingTrailingWhitespace;
                if (_forms is not null && view._formControls.Count > 0)
                {
                    var candidateFields = new List<FormFeedbackHost>();
                    for (var pointer = cell.ContentStart; pointer is not null && pointer.CompareTo(cell.ContentEnd) < 0; pointer = pointer.GetNextContextPosition(LogicalDirection.Forward))
                    {
                        if (pointer.GetPointerContext(LogicalDirection.Forward) != TextPointerContext.ElementStart || pointer.GetAdjacentElement(LogicalDirection.Forward) is not InlineUIContainer { Child: FormFeedbackHost field } || !view._formControls.Contains(field.Field)) continue;
                        field.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
                        measured += field.DesiredSize.Width;
                        if (view._formCellCandidates.ContainsKey(field)) candidateFields.Add(field);
                    }
                    if (candidateFields.Count == 1 && view.CopySource(cell.ContentStart, cell.ContentEnd).Trim() == view._formCellCandidates[candidateFields[0]])
                        view._formCellColumns[candidateFields[0]] = i;
                }
                var pendingBefore = pendingMath.Count;
                var width = TableCellWidth(formulas, measured, pendingMath);
                widths[i] = Math.Max(widths[i], width);
                if (pendingMath.Count != pendingBefore) pendingCells.Add((formulas!, i, measured));
            }
        foreach (var width in widths) table.Columns.Add(new TableColumn { Width = new GridLength(width) });
        if (view._formControls.Count == 0 && view._pictures.Count == 0)
            view.SetResourceReference(TemplateProperty, "ConversationTableTemplate");
        view.Document = document;
        var scroll = new ScrollViewer { Content = view, HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
            VerticalScrollBarVisibility = ScrollBarVisibility.Disabled, CanContentScroll = false, Width = MediaWidth };
        var block = new BlockUIContainer(scroll) { Margin = new Thickness(0, 6, 0, 16) };
        var viewport = new TableViewport(block, view, scroll, table, widths, source.Span.Start, source.Span.End);
        _tableViews.Add(viewport); SizeTable(viewport);
        if (_tableViews.Count == 1) AttachTableViewport();
        scroll.SizeChanged += (_, _) => _tableFrame = null;
        if (pendingMath.Count != 0) _ = ResizeTableAfterMathAsync(viewport, pendingCells, pendingMath);
        view.PreviewMouseLeftButtonDown += view.RestartTableSelection;
        scroll.PreviewMouseRightButtonUp += (_, e) =>
        {
            if (!view.Selection.IsEmpty || e.OriginalSource is ChatFormula { Tag: InlineUIContainer }) return;
            _selectionView = view;
            view.Selection.Select(view.Document.ContentStart, view.Document.ContentEnd);
        };
        foreach (var (key, formula) in view._equations) _equations.TryAdd(key, formula);
        foreach (var (key, formula) in view._bookmarkFormulas) _bookmarkFormulas.TryAdd(key, formula);
        foreach (var (key, heading) in view._bookmarkHeadings) _bookmarkHeadings.TryAdd(key, heading);
        scroll.ScrollChanged += (_, e) => { if (e.HorizontalChange != 0) LayoutVersion++; };
        target.Add(block);
    }
    private void RestartTableSelection(object sender, MouseButtonEventArgs e)
    {
        // Restart selection before RichTextBox can turn a sweep of selected cells into an OLE drag.
        if (Selection.IsEmpty || e.ClickCount != 1 || Keyboard.Modifiers != ModifierKeys.None ||
            e.OriginalSource is not (TextElement or ChatFormula)) return;
        var hit = GetPositionFromPoint(e.GetPosition(this), true);
        if (hit is not null && Selection.Contains(hit)) Selection.Select(hit, hit);
    }

    private TableViewport? EmbeddedTable(TextPointer pointer) =>
        pointer.GetPointerContext(LogicalDirection.Forward) == TextPointerContext.ElementStart
            && pointer.GetAdjacentElement(LogicalDirection.Forward) is BlockUIContainer block
            ? _tableViews.FirstOrDefault(t => ReferenceEquals(t.Block, block)) : null;

    private MarkdownView SelectionView() => _selectionView ?? this;
    internal (int Offset, int Length, string Quote, int TextOffset) GetAnnotationSelection()
    {
        var view = SelectionView();
        var (start, end) = FormulaSelection(view.Selection.Start, view.Selection.End);
        if (view.Selection.IsEmpty && start.Paragraph is { } paragraph) { start = paragraph.ContentStart; end = paragraph.ContentEnd; }
        var textOffset = view.CopySourceLength(view.Document.ContentStart, start);
        var offset = view.Document.ContentStart.GetOffsetToPosition(start);
        if (!ReferenceEquals(view, this))
        {
            var block = _tableViews.Single(t => ReferenceEquals(t.View, view)).Block;
            textOffset += CopySource(Document.ContentStart, block.ElementStart).Length;
            offset = Document.ContentStart.GetOffsetToPosition(block.ElementStart);
        }
        return (offset, start.GetOffsetToPosition(end), view.CopySource(start, end).Trim(), textOffset);
    }
    internal Point? AnnotationPoint(string id, AiAnswerAnchor anchor)
    {
        var pointer = AnnotationPointer(id, anchor);
        if (pointer is null || !pointer.HasValidLayout) return null;
        var point = pointer.GetCharacterRect(LogicalDirection.Forward).TopRight;
        foreach (var table in _tableViews)
            if (pointer.IsInSameDocument(table.View.Document.ContentStart)) return table.View.TranslatePoint(point, this);
        return point;
    }
    private bool TryImageUri(string? source, out Uri uri)
    {
        var resolved = TryResolveImage(source, ImageBaseDirectory, LocalImagesOnly, out uri, out var relative);
        _hasRelativeImages |= relative;
        return resolved;
    }
    internal static bool TryResolveImage(string? source, string? directory, bool localOnly, out Uri uri, out bool relative)
    {
        relative = false;
        uri = null!;
        if (string.IsNullOrWhiteSpace(source)) return false;
        if (Uri.TryCreate(source, UriKind.Absolute, out var absolute))
        {
            if (absolute.Scheme is not ("file" or "http" or "https") || localOnly && (!absolute.IsFile || absolute.IsUnc)) return false;
            uri = absolute; return true;
        }
        relative = true;
        if (string.IsNullOrWhiteSpace(directory)) return false;
        try
        {
            uri = new Uri(Path.GetFullPath(Path.Combine(directory, Uri.UnescapeDataString(source))));
            return !localOnly || uri.IsFile && !uri.IsUnc;
        }
        catch (Exception ex) when (ex is ArgumentException or NotSupportedException) { return false; }
    }
    private System.Windows.Documents.Inline ImageInline(Uri uri, string alt)
    {
        var picture = new MarkdownPicture(uri, alt, () => { NotifyAsyncLayoutChanging(); LayoutVersion++; _annotationPointers.Clear(); }) { Width = MediaWidth };
        _pictures.Add(picture);
        var inline = new InlineUIContainer(picture) { Tag = "[图片] " + alt };
        picture.PreviewMouseRightButtonDown += (_, _) => SelectBookmarkObject(inline);
        return inline;
    }
    private void SelectBookmarkObject(TextElement inline)
    {
        if (_tableOwner is not null) _tableOwner._selectionView = this;
        else _selectionView = null;
        Selection.Select(inline.ElementStart, inline.ElementEnd);
    }
    private string ImageAltText(ContainerInline source)
    {
        string Text(Markdig.Syntax.Inlines.Inline inline) => inline switch
        {
            LiteralInline literal => Regex.Replace(literal.Content.ToString(), Regex.Escape(_math.Prefix) + @"\d+END", match =>
            {
                var token = _math.Tokens[match.Value];
                if (token.Reference is not { } reference) return "$" + token.Source + "$";
                var number = _math.Labels.GetValueOrDefault(reference, reference + " ?");
                return token.Parenthesize ? $"({number})" : number;
            }),
            CodeInline code => code.Content,
            AutolinkInline link => link.Url,
            ContainerInline container => string.Concat(container.Select(Text)),
            _ => ""
        };
        return string.Concat(source.Select(Text));
    }
}

internal sealed class MarkdownPicture : Border
{
    internal Uri SourceUri => _uri;
    internal SvgPicture? Svg { get; private set; }
    private static readonly HttpClient Client = new();
    private readonly Uri _uri;
    private string _alt;
    private readonly Action _changed;

    internal void UpdateAlt(string alt)
    {
        if (alt == _alt) return;
        _alt = alt;
        if (Child is not Image image) return;
        image.ToolTip = alt;
        ImagePreview.Enable(image, alt);
    }

    private CancellationTokenSource? _loading;
    private bool _loaded;
    internal Action? LoadFinished { get; set; }
    internal Task LoadTask { get; private set; } = Task.CompletedTask;
    // Keep only intrinsic dimensions with the document when the offscreen
    // image and its decoded pixels have been collected.
    internal sealed class Dimensions { internal Size Intrinsic { get; set; } }
    // Read the first frame's logical size only. The visible image still
    // decodes from the current file and replaces the estimate on load.
    internal static Dimensions? ReadDimensions(Uri uri)
    {
        if (!uri.IsFile || uri.IsUnc) return null;
        try
        {
            if (SvgPicture.IsSvg(uri)) return new Dimensions { Intrinsic = SvgPicture.Measure(uri.LocalPath) };
            using var stream = File.Open(uri.LocalPath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            if (GifPlayback.IsGif(uri) && GifPlayback.LogicalSize(stream) is { } size)
                return new Dimensions { Intrinsic = size };
            stream.Position = 0;
            var frame = BitmapFrame.Create(stream, BitmapCreateOptions.DelayCreation, BitmapCacheOption.None);
            return new Dimensions { Intrinsic = new Size(frame.Width, frame.Height) };
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or NotSupportedException or
            InvalidDataException or Cimbalino.Resvg.ResvgException or FormatException or ArgumentException or InvalidOperationException or System.Runtime.InteropServices.COMException)
        {
            return null;
        }
    }

    private readonly Dimensions? _dimensions;
    internal MarkdownPicture(Uri uri, string alt, Action changed, Dimensions? dimensions = null)
    {
        _uri = uri; _alt = alt; _changed = changed;
        _dimensions = dimensions;
        if (dimensions?.Intrinsic.Width is not > 0) Child = Placeholder("正在读取图片");
        Loaded += async (_, _) =>
        {
            if (_loading is not null) await LoadTask;
            if (IsLoaded && !_loaded && _loading is null) await (LoadTask = LoadAsync());
        };
        Unloaded += (_, _) => Cancel();
    }
    protected override Size MeasureOverride(Size constraint)
    {
        if (Child != null || _dimensions == null) return base.MeasureOverride(constraint);
        var size = _dimensions.Intrinsic;
        var scale = Math.Min(1, Math.Min(constraint.Width / size.Width, constraint.Height / size.Height));
        return new Size(size.Width * scale, size.Height * scale);
    }

    private TextBlock Placeholder(string status) => new() { Text = $"[图片] {_alt} · {status}", TextWrapping = TextWrapping.Wrap, ToolTip = _uri.ToString() };
    internal void Cancel() => _loading?.Cancel();
    private async Task<SvgPicture> LoadRemoteSvgAsync(CancellationToken token)
    {
        using var response = await Client.GetAsync(_uri, HttpCompletionOption.ResponseHeadersRead, token);
        response.EnsureSuccessStatusCode();
        await response.Content.LoadIntoBufferAsync(SvgPicture.ByteLimit, token);
        var bytes = await response.Content.ReadAsByteArrayAsync(token);
        return await Task.Run(() => new SvgPicture(bytes), token);
    }

    private async Task LoadAsync()
    {
        using var cancellation = new CancellationTokenSource(); _loading = cancellation;
        try
        {
            BitmapSource bitmap;
            if (SvgPicture.IsSvg(_uri))
            {
                var svg = _uri.IsFile
                    ? await Task.Run(() => SvgPicture.Load(_uri.LocalPath), cancellation.Token)
                    : await LoadRemoteSvgAsync(cancellation.Token);
                Svg = svg;
                bitmap = svg.Preview;
            }
            else if (GifPlayback.IsGif(_uri))
            {
                var bytes = _uri.IsFile
                    ? await File.ReadAllBytesAsync(_uri.LocalPath, cancellation.Token)
                    : await Client.GetByteArrayAsync(_uri, cancellation.Token);
                var animation = await Task.Run(() => GifPlayback.Decode(bytes), cancellation.Token);
                if (cancellation.IsCancellationRequested) return;
                bitmap = animation?.Attach(this) ?? await Task.Run(() => ImagePreview.LoadBitmap(new MemoryStream(bytes, false)), cancellation.Token);
            }
            else if (_uri.IsFile)
            {
                // The decoder reads the seekable file directly and closes it after
                // OnLoad. Avoid keeping a second copy of large images in memory.
                var path = _uri.LocalPath;
                var standalonePng = _dimensions != null && path.EndsWith(".png", StringComparison.OrdinalIgnoreCase);
                bitmap = await Task.Run<BitmapSource>(() =>
                {
                    if (!standalonePng) return ImagePreview.LoadBitmap(File.OpenRead(path));
                    using var stream = File.OpenRead(path);
                    var frame = BitmapFrame.Create(stream, BitmapCreateOptions.None, BitmapCacheOption.OnLoad);
                    frame.Freeze();
                    return frame;
                }, cancellation.Token);
            }
            else
            {
                var bytes = await Client.GetByteArrayAsync(_uri, cancellation.Token);
                bitmap = await Task.Run(() => ImagePreview.LoadBitmap(new MemoryStream(bytes)), cancellation.Token);
            }
            if (cancellation.IsCancellationRequested) return;
            var image = new Image { Source = bitmap, Stretch = Stretch.Uniform, StretchDirection = StretchDirection.DownOnly,
                HorizontalAlignment = HorizontalAlignment.Left, ToolTip = _alt };
            if (_dimensions != null) _dimensions.Intrinsic = new Size(bitmap.Width, bitmap.Height);
            ImagePreview.Enable(image, _alt);
            Child = image; _loaded = true;
        }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested) { }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or HttpRequestException or OperationCanceledException or InvalidDataException or Cimbalino.Resvg.ResvgException or NotSupportedException or FormatException or ArgumentException or System.Runtime.InteropServices.COMException)
        {
            if (cancellation.IsCancellationRequested) return;
            if (LoadFinished == null || Child is not TextBlock) Child = Placeholder("无法读取此图片格式或地址");
            _loaded = true;
        }
        finally { _loading = null; }
        if (!_loaded) return;
        LoadFinished?.Invoke();
        _changed();
    }
}
