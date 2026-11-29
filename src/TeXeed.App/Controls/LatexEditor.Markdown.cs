using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.TextFormatting;
using System.Windows.Threading;
using ICSharpCode.AvalonEdit.Document;
using ICSharpCode.AvalonEdit.Indentation;
using ICSharpCode.AvalonEdit.Rendering;

namespace TeXeed.App.Controls;

public sealed partial class LatexEditor
{
    private MarkdownPresentation? _markdown;
    private MarkdownPresentation? _retainedMarkdown;
    private DispatcherOperation? _markdownCaretUpdate;
    internal Task MarkdownLayoutTask => _markdown?.LayoutTask ?? Task.CompletedTask;
    internal event EventHandler? MarkdownModeChanged;

    partial void InitializeMarkdownEditing()
    {
        TextChanged += (_, _) => _markdown?.Reparse();
        TextArea.Caret.PositionChanged += (_, _) => QueueMarkdownCaretUpdate();
        TextArea.IsKeyboardFocusedChanged += (_, _) => QueueMarkdownCaretUpdate();
        TextArea.PreviewMouseLeftButtonDown += (_, e) =>
        {
            if (Keyboard.Modifiers == ModifierKeys.Control && _markdown?.OpenLink(e.GetPosition(TextArea.TextView)) == true)
                e.Handled = true;
        };
        SizeChanged += (_, e) => { if (e.WidthChanged && IsLiveMarkdown) UpdateMarkdownPadding(); };
    }

    partial void RefreshMarkdownPresentation()
    {
        StopMarkdownPresentation();
        var markdown = IsMarkdownDocument;
        if (markdown && !IsMarkdownSourceMode)
        {
            _markdown = _retainedMarkdown?.Matches(CurrentFilePath, Document) == true
                ? _retainedMarkdown : new MarkdownPresentation(this);
            _retainedMarkdown = null;
            _markdown.Attach();
        }
        var view = TextArea.TextView;
        var fixedGrid = view.ElementGenerators.OfType<FixedGridGenerator>().FirstOrDefault();
        if (IsLiveMarkdown && fixedGrid is not null) view.ElementGenerators.Remove(fixedGrid);
        else if (!IsLiveMarkdown) InitializeFixedGrid();
        TextArea.IndentationStrategy = markdown ? new DefaultIndentationStrategy() : new LatexIndentationStrategy();
        ShowLineNumbers = !IsLiveMarkdown;
        Options.HighlightCurrentLine = !IsLiveMarkdown;
        UpdateMarkdownPadding();
        ApplyEditorWordWrap(_editorWordWrap || IsLiveMarkdown);
        MarkdownModeChanged?.Invoke(this, EventArgs.Empty);
    }

    partial void StopMarkdownPresentation()
    {
        _markdownCaretUpdate?.Abort();
        _markdownCaretUpdate = null;
        if (_markdown is { } active)
        {
            active.Detach();
            _retainedMarkdown = active;
        }
        if (CurrentFilePath is null) _retainedMarkdown = null;
        _markdown = null;
    }

    private void UpdateMarkdownPadding()
    {
        var margin = Math.Max(20, Math.Floor((ActualWidth - 880) / 2));
        var padding = IsLiveMarkdown ? new Thickness(margin, 22, margin, 0) : new Thickness(12, 14, 0, 0);
        if (Padding != padding) Padding = padding;
    }

    partial void ToggleMarkdownPresentation()
    {
        if (!IsMarkdownDocument || CurrentFilePath is not { } path || !_sessions.TryGetValue(path, out var session)) return;
        var view = TextArea.TextView;
        var anchor = view.VisualLinesValid ? view.VisualLines.FirstOrDefault(line => line.VisualTop + line.Height > view.ScrollOffset.Y) : null;
        var top = anchor?.FirstDocumentLine;
        var inset = anchor is null ? 0 : view.ScrollOffset.Y - anchor.VisualTop;
        session.MarkdownSourceMode = !session.MarkdownSourceMode;
        RefreshMarkdownPresentation();
        if (top is not null)
        {
            UpdateLayout();
            ScrollToVerticalOffset(view.GetVisualTopByDocumentLine(top.LineNumber) + inset);
        }
        TextArea.Focus();
        UpdateMarkdownCaret();
    }

    private void QueueMarkdownCaretUpdate()
    {
        if (!IsLiveMarkdown || _markdownCaretUpdate is { Status: DispatcherOperationStatus.Pending }) return;
        _markdownCaretUpdate = Dispatcher.BeginInvoke(DispatcherPriority.Normal, new Action(() =>
        {
            _markdownCaretUpdate = null;
            UpdateMarkdownCaret();
        }));
    }

    private void UpdateMarkdownCaret() => _markdown?.MoveCaret(TextArea.IsKeyboardFocused ? CaretOffset : -1);

    private sealed class MarkdownPresentation
    {
        private const int BackgroundParseThreshold = 16000;
        private static readonly FontFamily ReadingFont = new("Segoe UI, Microsoft YaHei UI");
        private static readonly FontFamily CodeFont = new("Cascadia Mono, Consolas, Microsoft YaHei UI");
        private static readonly Typeface CheckBoxTypeface = new("Segoe UI Symbol");
        private readonly LatexEditor _editor;
        private readonly TextView _view;
        private readonly TextDocument _document;
        private readonly string? _path;
        private readonly MarkdownElements _elements;
        private readonly MarkdownTypography _typography;
        private Dictionary<DocumentLine, LineDecoration> _lines = [];
        private Dictionary<(DocumentLine First, DocumentLine Last), CollapsedLineSection> _collapsed = [];
        private ITextSourceVersion? _layoutVersion;
        private int _request;
        private int _caret = -1;
        private LineDecoration? _caretLine;
        private bool _attached;
        private UIElement[] _parkedPreviews = [];
        internal Task LayoutTask { get; private set; } = Task.CompletedTask;
        private bool Current => _layoutVersion is not null && _layoutVersion == _document.Version;

        internal MarkdownPresentation(LatexEditor editor)
        {
            _editor = editor;
            _view = editor.TextArea.TextView;
            _document = editor.Document;
            _path = editor.CurrentFilePath;
            _elements = new MarkdownElements(this);
            _typography = new MarkdownTypography(this);
        }

        internal bool Matches(string? path, TextDocument document) =>
            ReferenceEquals(document, _document) && string.Equals(path, _path, StringComparison.OrdinalIgnoreCase);

        internal void Attach()
        {
            _attached = true;
            _view.ElementGenerators.Insert(0, _elements);
            _view.LineTransformers.Add(_typography);
            if (Current)
            {
                RestoreCollapsed();
                LayoutTask = Task.CompletedTask;
            }
            else Reparse();
            if (_parkedPreviews.Length == 0) return;
            var previews = _parkedPreviews;
            _parkedPreviews = [];
            _view.Dispatcher.BeginInvoke(DispatcherPriority.Loaded, new Action(() => GC.KeepAlive(previews)));
        }

        internal void Reparse()
        {
            if (!_attached || !ReferenceEquals(_editor.Document, _document)) return;
            var request = ++_request;
            var version = _document.Version;
            if (_document.TextLength <= BackgroundParseThreshold)
            {
                Apply(MarkdownDocumentLayout.Parse(_document.Text), version);
                LayoutTask = Task.CompletedTask;
            }
            else
            {
                // Folding offsets belong to one document version. Release them before
                // AvalonEdit can ask for a visual line against a newer document.
                ClearCollapsed();
                LayoutTask = ParseLaterAsync(_document.CreateSnapshot(), version, request);
            }
        }

        private async Task ParseLaterAsync(ITextSource snapshot, ITextSourceVersion version, int request)
        {
            await _view.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.Background);
            if (!_attached || request != _request) return;
            var layout = await Task.Run(() => MarkdownDocumentLayout.Parse(snapshot.Text));
            if (_attached && request == _request && ReferenceEquals(_editor.Document, _document) && version == _document.Version)
                Apply(layout, version);
        }

        private void Apply(MarkdownDocumentLayout layout, ITextSourceVersion version)
        {
            var lines = new Dictionary<DocumentLine, LineDecoration>();
            LineDecoration At(DocumentLine line)
            {
                if (!lines.TryGetValue(line, out var decoration)) lines[line] = decoration = new LineDecoration(line);
                return decoration;
            }

            foreach (var block in layout.Blocks)
            {
                var first = _document.GetLineByOffset(block.Start);
                var last = _document.GetLineByOffset(block.Start + block.Length);
                if (block.Kind is MarkdownBlockKind.Table or MarkdownBlockKind.Math or MarkdownBlockKind.Image or MarkdownBlockKind.ThematicBreak)
                {
                    // A replacement can cover complete logical lines only. Leading
                    // indentation is part of the block, as is any trailing whitespace.
                    if (_document.GetText(first.Offset, block.Start - first.Offset).Any(c => !char.IsWhiteSpace(c)) ||
                        _document.GetText(block.Start + block.Length, last.EndOffset - block.Start - block.Length).Any(c => !char.IsWhiteSpace(c))) continue;
                    var rich = new RichBlock(first, last, block, _document.GetText(block.Start, block.Length));
                    for (var line = first; line is not null; line = line.NextLine)
                    {
                        At(line).Rich = rich;
                        if (line == last) break;
                    }
                    continue;
                }
                if (block.Kind is not (MarkdownBlockKind.Heading or MarkdownBlockKind.Code)) continue;
                for (var line = first; line is not null; line = line.NextLine)
                {
                    var decoration = At(line);
                    if (block.Kind == MarkdownBlockKind.Heading) decoration.Heading = block.Level;
                    if (block.Kind == MarkdownBlockKind.Code) decoration.Code = true;
                    if (line == last) break;
                }
            }

            foreach (var inline in layout.Inlines)
            {
                var last = _document.GetLineByOffset(inline.Start + inline.Length);
                for (var line = _document.GetLineByOffset(inline.Start); line is not null; line = line.NextLine)
                {
                    var start = Math.Max(inline.Start, line.Offset);
                    var end = Math.Min(inline.Start + inline.Length, line.EndOffset);
                    if (start < end)
                    {
                        var decoration = At(line);
                        if (IsReplacement(inline.Kind) && start == inline.Start && end == inline.Start + inline.Length)
                            decoration.Elements.Add(inline);
                        else if (!IsReplacement(inline.Kind))
                            decoration.Styles.Add(inline with { Start = start, Length = end - start });
                    }
                    if (line == last) break;
                }
            }

            var previous = _lines;
            var previousCaret = _caret;
            var firstLayout = _layoutVersion is null || _document.TextLength > BackgroundParseThreshold;
            foreach (var (line, next) in lines)
                if (previous.TryGetValue(line, out var old))
                    next.ReusePreviews(old);
            _lines = lines;
            _layoutVersion = version;
            RestoreCollapsed();
            if (firstLayout)
            {
                _view.Redraw();
                return;
            }
            // AvalonEdit already invalidates the changed text. Keep the other visual
            // lines and their decoded images/formulas if the source mapping only moved.
            foreach (var (line, old) in previous)
                if (!line.IsDeleted && (!lines.TryGetValue(line, out var next) || !SamePresentation(old, next, previousCaret, _caret)))
                    RedrawLine(old, next);
            foreach (var (line, next) in lines)
                if (!previous.ContainsKey(line)) RedrawLine(next);
        }

        private void RestoreCollapsed()
        {
            _caret = _editor.TextArea.IsKeyboardFocused ? _editor.CaretOffset : -1;
            _caretLine = LineAt(_caret);
            var collapsed = new Dictionary<(DocumentLine, DocumentLine), CollapsedLineSection>();
            foreach (var line in _lines.Values)
            {
                var rich = line.Rich;
                if (rich is null || rich.First != line.Line || rich.First == rich.Last || rich == _caretLine?.Rich) continue;
                var key = (rich.First, rich.Last);
                if (_collapsed.Remove(key, out var retained) && retained.IsCollapsed &&
                    retained.Start == rich.First.NextLine && retained.End == rich.Last) collapsed.Add(key, retained);
                else
                {
                    retained?.Uncollapse();
                    collapsed.Add(key, _view.CollapseLines(rich.First.NextLine, rich.Last));
                }
            }
            ClearCollapsed();
            _collapsed = collapsed;
        }

        private void RedrawLine(LineDecoration line, LineDecoration? replacement = null)
        {
            var rich = replacement?.Rich ?? line.Rich;
            if (rich is not null && !rich.First.IsDeleted && !rich.Last.IsDeleted)
                _view.Redraw(rich.First.Offset, rich.Last.EndOffset - rich.First.Offset);
            else _view.Redraw(line.Line.Offset, line.Line.Length);
        }

        private static bool SamePresentation(LineDecoration old, LineDecoration next, int oldCaret, int caret)
        {
            if (old.Heading != next.Heading || old.Code != next.Code) return false;
            if (old.Rich is { } rich)
                return next.Rich is { } current && current.First == rich.First && current.Last == rich.Last &&
                    current.Source == rich.Source && (oldCaret >= rich.LayoutStart && oldCaret <= rich.LayoutEnd) == current.Contains(caret);
            if (next.Rich is not null || old.Elements.Count != next.Elements.Count || old.Styles.Count != next.Styles.Count) return false;
            var delta = next.LayoutOffset - old.LayoutOffset;
            for (var i = 0; i < old.Elements.Count; i++)
            {
                var a = old.Elements[i];
                var b = next.Elements[i];
                if (!Matches(a, b, delta) ||
                    Reveals(old.LayoutOffset, old.LayoutEnd, a, oldCaret) != Reveals(next.LayoutOffset, next.LayoutEnd, b, caret)) return false;
            }
            for (var i = 0; i < old.Styles.Count; i++)
                if (!Matches(old.Styles[i], next.Styles[i], delta)) return false;
            return true;

            static bool Matches(MarkdownInlineDecoration a, MarkdownInlineDecoration b, int delta) =>
                a.Start + delta == b.Start && a.Length == b.Length && a.Kind == b.Kind && a.Value == b.Value;
        }

        private LineDecoration? LineAt(int caret) => caret < 0 ? null : _lines.GetValueOrDefault(_document.GetLineByOffset(caret));

        internal bool OpenLink(Point point)
        {
            if (!Current || point.X < 0 || point.X >= _view.ActualWidth ||
                _view.GetPosition(point + _view.ScrollOffset) is not { } position) return false;
            var line = _document.GetLineByNumber(position.Line);
            var offset = line.Offset + position.Column - 1;
            var link = _lines.GetValueOrDefault(line)?.Styles.FirstOrDefault(style =>
                style.Kind == MarkdownInlineKind.Link && offset >= style.Start && offset <= style.End);
            if (!Uri.TryCreate(link?.Value, UriKind.Absolute, out var uri) || uri.Scheme is not ("https" or "http" or "mailto")) return false;
            try { Process.Start(new ProcessStartInfo(uri.AbsoluteUri) { UseShellExecute = true }); }
            catch (Exception ex) when (ex is Win32Exception or InvalidOperationException) { _editor.ToolTip = "无法打开链接：" + uri.AbsoluteUri; }
            return true;
        }

        internal void MoveCaret(int caret)
        {
            if (!Current) return;
            var before = _caretLine;
            var after = LineAt(caret);
            var oldCaret = _caret;
            if (oldCaret == caret) return;
            _caret = caret;
            _caretLine = after;
            if (before?.Rich != after?.Rich)
            {
                SetCollapsed(before?.Rich, true);
                SetCollapsed(after?.Rich, false);
            }
            RedrawCaretChange(before, oldCaret, caret);
            if (after != before && (after?.Rich is null || after.Rich != before?.Rich)) RedrawCaretChange(after, oldCaret, caret);
        }

        private void RedrawCaretChange(LineDecoration? line, int oldCaret, int caret)
        {
            if (line is null) return;
            if (line.Rich is { } rich)
            {
                if (rich.Contains(oldCaret) != rich.Contains(caret))
                    _view.Redraw(rich.First.Offset, rich.Last.EndOffset - rich.First.Offset);
            }
            else if (line.Elements.Any(item => Reveals(line.Line, item, oldCaret) != Reveals(line.Line, item, caret)))
                _view.Redraw(line.Line.Offset, line.Line.Length);
        }

        private void SetCollapsed(RichBlock? block, bool collapse)
        {
            if (block is null || block.First == block.Last) return;
            var key = (block.First, block.Last);
            if (collapse) _collapsed[key] = _view.CollapseLines(block.First.NextLine, block.Last);
            else if (_collapsed.Remove(key, out var section)) section.Uncollapse();
        }

        private void ClearCollapsed()
        {
            foreach (var section in _collapsed.Values) section.Uncollapse();
            _collapsed.Clear();
        }

        private static bool IsReplacement(MarkdownInlineKind kind) => kind is MarkdownInlineKind.Hidden or MarkdownInlineKind.Marker or MarkdownInlineKind.Task or
            MarkdownInlineKind.Math or MarkdownInlineKind.Image;

        private static bool Reveals(DocumentLine line, MarkdownInlineDecoration item, int caret) => Reveals(line.Offset, line.EndOffset, item, caret);

        private static bool Reveals(int start, int end, MarkdownInlineDecoration item, int caret) =>
            item.RevealStart >= 0 ? caret >= item.RevealStart && caret <= item.RevealStart + item.RevealLength
                : caret >= start && caret <= end;

        private double VisualSize => Math.Max(12, _editor.FontSize + 1);

        private double PreviewWidth => Math.Max(60, _editor.ActualWidth - _editor.Padding.Left - _editor.Padding.Right - 24);

        private FrameworkElement RenderRich(RichBlock block)
        {
            var decoration = block.Decoration;
            var width = PreviewWidth;
            if (block.Preview?.TryGetTarget(out var preview) == true)
            {
                preview.MaxWidth = width;
                if (preview.Child is MarkdownView or Border && preview.Child is FrameworkElement sized) sized.Width = width;
                return preview;
            }
            FrameworkElement content = decoration.Kind switch
            {
                MarkdownBlockKind.Math => Formula(decoration.Value ?? "", true),
                MarkdownBlockKind.ThematicBreak => new Border { Background = Brush("Guide"), Height = 1, Width = width, Margin = new Thickness(0, 8, 0, 8) },
                _ => DocumentPreview(block.Source, width)
            };
            preview = EditableObject(content, block.First, decoration.Start - block.LayoutStart, width);
            block.Preview = new(preview);
            return preview;
        }

        private FrameworkElement RenderInline(LineDecoration line, MarkdownInlineDecoration item)
        {
            var column = item.Start - line.LayoutOffset;
            if (line.InlinePreviews?.GetValueOrDefault(column)?.TryGetTarget(out var preview) == true)
            {
                if (preview.Child is MarkdownView image) image.Width = Math.Min(320, PreviewWidth);
                return preview;
            }
            var content = item.Kind == MarkdownInlineKind.Math
                ? (FrameworkElement)Formula(item.Value ?? "", false)
                : DocumentPreview(_document.GetText(item.Start, item.Length), Math.Min(320, PreviewWidth));
            preview = EditableObject(content, line.Line, column);
            (line.InlinePreviews ??= [])[column] = new(preview);
            return preview;
        }

        private MarkdownView DocumentPreview(string markdown, double width) => new()
        {
            FontFamily = ReadingFont, FontSize = VisualSize, Width = width,
            Padding = new Thickness(0), Margin = new Thickness(0), LocalImagesOnly = true,
            IsHitTestVisible = false, Focusable = false,
            ImageBaseDirectory = Path.GetDirectoryName(_editor.CurrentFilePath), Markdown = markdown
        };

        private Border EditableObject(UIElement content, DocumentLine line, int column, double maxWidth = double.PositiveInfinity)
        {
            var box = new Border
            {
                Child = content, Background = Brushes.Transparent, MaxWidth = maxWidth,
                Cursor = Cursors.IBeam, Focusable = false, ClipToBounds = true
            };
            box.PreviewMouseLeftButtonDown += (_, e) =>
            {
                if (line.IsDeleted || (Keyboard.Modifiers & ModifierKeys.Shift) != 0) return;
                _editor.TextArea.Focus();
                _editor.TextArea.ClearSelection();
                _editor.CaretOffset = line.Offset + Math.Min(line.Length, column);
                _editor.UpdateMarkdownCaret();
                e.Handled = true;
            };
            return box;
        }

        private ChatFormula Formula(string source, bool display)
        {
            var formula = new ChatFormula(source, display);
            TextElement.SetFontSize(formula, VisualSize);
            formula.SetResourceReference(TextElement.ForegroundProperty, "EditorForeground");
            return formula;
        }

        internal void Detach()
        {
            _attached = false;
            _request++;
            // Keep at most the most recently used Markdown layout and its visible
            // media while another tab is selected. Document versions gate reuse.
            _parkedPreviews = _view.VisualLinesValid ? _view.VisualLines.SelectMany(line => line.Elements)
                .OfType<InlineObjectElement>().Select(item => item.Element).ToArray() : [];
            ClearCollapsed();
            _view.ElementGenerators.Remove(_elements);
            _view.LineTransformers.Remove(_typography);
        }

        private sealed class LineDecoration(DocumentLine line)
        {
            internal DocumentLine Line { get; } = line;
            internal int LayoutOffset { get; } = line.Offset;
            internal int LayoutEnd { get; } = line.EndOffset;
            internal int Heading { get; set; }
            internal bool Code { get; set; }
            internal RichBlock? Rich { get; set; }
            internal List<MarkdownInlineDecoration> Elements { get; } = [];
            internal List<MarkdownInlineDecoration> Styles { get; } = [];
            internal Dictionary<int, WeakReference<Border>>? InlinePreviews { get; set; }

            internal void ReusePreviews(LineDecoration old)
            {
                // Retain a mounted inline object while AvalonEdit rebuilds its text
                // run after an image or formula changes size. Offscreen objects can
                // be collected with the visual line.
                if (old.Rich is { } rich && Rich is { } current && rich.First == current.First && rich.Last == current.Last &&
                    rich.Source == current.Source)
                    current.Preview = rich.Preview;
                if (old.InlinePreviews is not { } previews) return;
                foreach (var item in Elements)
                {
                    var column = item.Start - LayoutOffset;
                    if (item.Kind is not (MarkdownInlineKind.Math or MarkdownInlineKind.Image) ||
                        !previews.TryGetValue(column, out var retained) ||
                        !old.Elements.Any(candidate => candidate.Start - old.LayoutOffset == column && candidate.Kind == item.Kind
                            && candidate.Length == item.Length && candidate.Value == item.Value)) continue;
                    if (item.Kind == MarkdownInlineKind.Image) continue;
                    (InlinePreviews ??= [])[column] = retained;
                }
            }
        }

        private sealed record RichBlock(DocumentLine First, DocumentLine Last, MarkdownBlockDecoration Decoration, string Source)
        {
            internal int LayoutStart { get; } = First.Offset;
            internal int LayoutEnd { get; } = Last.EndOffset;
            internal WeakReference<Border>? Preview { get; set; }
            internal bool Contains(int offset) => offset >= First.Offset && offset <= Last.EndOffset;
        }

        private sealed class MarkdownElements(MarkdownPresentation owner) : VisualLineElementGenerator
        {
            private LineDecoration? _line;
            private MarkdownInlineDecoration? _item;
            private RichBlock? _rich;

            public override void StartGeneration(ITextRunConstructionContext context)
            {
                base.StartGeneration(context);
                _line = owner.Current ? owner._lines.GetValueOrDefault(context.VisualLine.FirstDocumentLine) : null;
                _rich = _line?.Rich is { } block && block.First == _line.Line && block != owner._caretLine?.Rich ? block : null;
            }

            public override int GetFirstInterestedOffset(int startOffset)
            {
                if (_rich is { } rich && rich.First.Offset == startOffset) return startOffset;
                if (_line is null) return -1;
                foreach (var item in _line.Elements)
                {
                    if (item.Start < startOffset || Reveals(_line.Line, item, owner._caret)) continue;
                    _item = item;
                    return item.Start;
                }
                return -1;
            }

            public override VisualLineElement? ConstructElement(int offset)
            {
                if (_rich is { } rich && offset == rich.First.Offset)
                    return new InlineObjectElement(rich.Last.EndOffset - offset, owner.RenderRich(rich));
                return _item switch
                {
                    { Kind: MarkdownInlineKind.Hidden } item => new HiddenMarker(item.Length),
                    { Kind: MarkdownInlineKind.Marker } item => new FormattedTextElement(item.Value ?? "", item.Length),
                    { Kind: MarkdownInlineKind.Task } item => new TaskMarker(item.Value ?? "", item.Length),
                    { Kind: MarkdownInlineKind.Math or MarkdownInlineKind.Image } item => new InlineObjectElement(item.Length, owner.RenderInline(_line!, item)),
                    _ => null
                };
            }
        }

        private sealed class HiddenMarker(int length) : VisualLineElement(1, length)
        {
            public override TextRun CreateTextRun(int startVisualColumn, ITextRunConstructionContext context) =>
                new TextCharacters("\u2060", TextRunProperties);
        }

        private sealed class TaskMarker(string text, int length) : FormattedTextElement(text, length)
        {
            public override TextRun CreateTextRun(int startVisualColumn, ITextRunConstructionContext context)
            {
                TextRunProperties.SetTypeface(CheckBoxTypeface);
                return base.CreateTextRun(startVisualColumn, context);
            }
        }

        private sealed class MarkdownTypography(MarkdownPresentation owner) : DocumentColorizingTransformer
        {
            protected override void ColorizeLine(DocumentLine line)
            {
                var info = owner.Current ? owner._lines.GetValueOrDefault(line) : null;
                if (info?.Rich is { } rich && rich != owner._caretLine?.Rich) return;
                var size = owner.VisualSize;
                var heading = info?.Heading ?? 0;
                var factor = heading switch { 1 => 1.85, 2 => 1.48, 3 => 1.23, 4 => 1.10, _ => 1d };
                var code = info?.Code == true || info?.Rich is not null;
                ChangeLinePart(line.Offset, line.EndOffset, element =>
                {
                    element.TextRunProperties.SetTypeface(new Typeface(code ? CodeFont : ReadingFont, FontStyles.Normal,
                        heading > 0 ? FontWeights.SemiBold : FontWeights.Normal, FontStretches.Normal));
                    element.TextRunProperties.SetFontRenderingEmSize(size * factor);
                });
                if (info is null) return;
                foreach (var style in info.Styles)
                    ChangeLinePart(style.Start, style.Start + style.Length, element => ApplyStyle(element.TextRunProperties, style.Kind));
                foreach (var marker in info.Elements)
                    if (Reveals(line, marker, owner._caret))
                        ChangeLinePart(marker.Start, marker.Start + marker.Length, element => element.TextRunProperties.SetForegroundBrush(Brush("Muted")));
            }

            private static void ApplyStyle(VisualLineElementTextRunProperties props, MarkdownInlineKind kind)
            {
                var typeface = props.Typeface;
                switch (kind)
                {
                    case MarkdownInlineKind.Bold:
                        props.SetTypeface(new Typeface(typeface.FontFamily, typeface.Style, FontWeights.Bold, typeface.Stretch)); break;
                    case MarkdownInlineKind.Italic:
                        props.SetTypeface(new Typeface(typeface.FontFamily, FontStyles.Italic, typeface.Weight, typeface.Stretch)); break;
                    case MarkdownInlineKind.Strike:
                        props.SetTextDecorations(TextDecorations.Strikethrough); break;
                    case MarkdownInlineKind.Code:
                        props.SetTypeface(new Typeface(CodeFont, typeface.Style, typeface.Weight, typeface.Stretch));
                        props.SetBackgroundBrush(Brush("PanelBackground")); break;
                    case MarkdownInlineKind.Link:
                        props.SetForegroundBrush(Brush("Accent")); props.SetTextDecorations(TextDecorations.Underline); break;
                }
            }
        }
    }
}
