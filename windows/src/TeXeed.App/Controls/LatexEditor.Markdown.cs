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
using ICSharpCode.AvalonEdit;
using ICSharpCode.AvalonEdit.Document;
using ICSharpCode.AvalonEdit.Editing;
using ICSharpCode.AvalonEdit.Indentation;
using ICSharpCode.AvalonEdit.Rendering;

namespace TeXeed.App.Controls;

public sealed partial class LatexEditor
{
    internal Action<ContextMenu, MarkdownTableEditor>? AddTableAnnotations { get; set; }
    private AutoScrollController? _markdownAutoScroll;
    private MarkdownPresentation? _markdown;
    private MarkdownPresentation? _retainedMarkdown;
    private DispatcherOperation? _markdownCaretUpdate;
    private bool _deferredMarkdownCaret;
    private bool _pendingMarkdownLocation;
    private (Point Start, ITextSourceVersion Version, bool Double, (int Start, int End)? Word)? _markdownClick;
    private (ITextSourceVersion Version, Point Point, int? Offset)? _markdownWord;
    internal Task MarkdownLayoutTask => _markdown?.LayoutTask ?? Task.CompletedTask;
    internal event EventHandler? MarkdownModeChanged;
    internal event Action<string>? MarkdownLinkRequested;

    // The first press still behaves like a normal click. Save the active edit
    // position before either AvalonEdit or the annotation menu can move it.
    private (TextArea Area, ITextSourceVersion Version, TextViewPosition Position,
        Selection Selection, MouseButton Button)? _beforeMarkdownPan;

    protected override void OnPreviewMouseDown(MouseButtonEventArgs e)
    {
        _markdown?.CancelEditReveal();
        _markdownClick = null;
        if (e.ChangedButton != MouseButton.Left || e.ClickCount == 1) _markdownWord = null;
        if (e.LeftButton != MouseButtonState.Pressed || e.RightButton != MouseButtonState.Pressed)
        {
            _beforeMarkdownPan = null;
            if (e.ChangedButton is MouseButton.Left or MouseButton.Right && IsMarkdownDocument &&
                Keyboard.FocusedElement is TextArea area && IsAncestorOf(area) &&
                area.Document != null && !HasMultipleCarets)
                _beforeMarkdownPan = (area, area.Document.Version, MarkdownPanCaret(area), area.Selection, e.ChangedButton);
        }
        base.OnPreviewMouseDown(e);
    }

    // Asking for the visual column of a distant caret can measure a cold row
    // above the viewport and shift the page before the first pointer move.
    private static TextViewPosition MarkdownPanCaret(TextArea area)
    {
        var caret = area.Caret;
        return area.TextView.VisualLinesValid && area.TextView.GetVisualLine(caret.Line) != null
            ? caret.Position : new TextViewPosition(caret.Line, caret.Column);
    }

    internal void RestoreMarkdownPanPosition(MouseButton secondButton)
    {
        if (_beforeMarkdownPan is not { } saved) return;
        _beforeMarkdownPan = null;
        var area = saved.Area;
        if (saved.Button == secondButton || !area.IsVisible || !IsAncestorOf(area) ||
            area.Document?.Version != saved.Version) return;
        if (!area.IsKeyboardFocused) Keyboard.Focus(area);
        if (MarkdownPanCaret(area) != saved.Position) area.Caret.Position = saved.Position;
        if (area.Selection != saved.Selection) area.Selection = saved.Selection;
    }

    // Resolve both pointer gestures against the same text before newly visible rows change height.
    internal void ScrollMarkdownViewport(ScrollViewer? viewer, double target)
    {
        var scroll = (System.Windows.Controls.Primitives.IScrollInfo)TextArea.TextView;
        if (viewer != null && (!IsLiveMarkdown || viewer != scroll.ScrollOwner))
        {
            viewer.ScrollToVerticalOffset(target);
            return;
        }
        _markdown?.TrackViewportMove(target);
        scroll.SetVerticalOffset(target);
        scroll.ScrollOwner?.InvalidateScrollInfo();
    }

    partial void InitializeMarkdownEditing()
    {
        _mathKeyboard = new MarkdownMathKeyboard(TextArea,
            () => IsMarkdownDocument && !IsReadOnly && !HasMultipleCarets && InMarkdownMath());
        EnableMarkdownImagePaste();
        PreviewDragEnter += MarkdownImageDrag;
        PreviewDragOver += MarkdownImageDrag;
        PreviewDrop += MarkdownImageDrag;
        PreviewDragLeave += (_, _) => HideImageDropCaret();
        Unloaded += (_, _) => { HideImageDropCaret(); _markdown?.CloseFormulaTip(); _beforeMarkdownPan = null; };
        AddHandler(Mouse.PreviewMouseUpEvent, new MouseButtonEventHandler((_, _) => _beforeMarkdownPan = null), true);
        ScrollViewer? attached = null;
        TextArea.TextView.Loaded += (_, _) =>
        {
            for (DependencyObject? node = TextArea.TextView; node != null && node != this; node = VisualTreeHelper.GetParent(node))
            {
                if (node is not ScrollViewer viewer) continue;
                if (attached != viewer)
                {
                    _markdownAutoScroll?.Dispose();
                    _markdownAutoScroll = null;
                    attached = viewer;
                    DragScrollController.Attach(viewer, () => { }, this);
                }
                break;
            }
        };
        // Set up middle scrolling only on demand, before the event reaches the viewer.
        PreviewMouseDown += (_, e) =>
        {
            if (e.ChangedButton != MouseButton.Middle || !IsLiveMarkdown || attached == null ||
                Keyboard.Modifiers != ModifierKeys.None || _markdownAutoScroll != null ||
                e.OriginalSource is not DependencyObject source || !attached.IsAncestorOf(source)) return;
            _markdownAutoScroll = new AutoScrollController(attached, markdown: this);
            // WPF builds the route before tunnelling. Newly registered viewer
            // handlers will only receive subsequent presses.
            _markdownAutoScroll.HandleMouseDown(attached, e);
        };
        // Auto probes the full width before reserving the scrollbar on each
        // remeasure. That invalidates every wrapped line twice. Keep the gutter
        // stable on long documents and let WPF decide near the fit boundary.
        AddHandler(ScrollViewer.ScrollChangedEvent, new ScrollChangedEventHandler((_, e) =>
        {
            if (!IsLiveMarkdown || e.OriginalSource != ((System.Windows.Controls.Primitives.IScrollInfo)TextArea.TextView).ScrollOwner ||
                e.ExtentHeightChange == 0 && e.ViewportHeightChange == 0) return;
            var mode = e.ViewportHeight > 0 && e.ExtentHeight > 2 * e.ViewportHeight
                ? ScrollBarVisibility.Visible : ScrollBarVisibility.Auto;
            if (VerticalScrollBarVisibility != mode) VerticalScrollBarVisibility = mode;
        }));
        // Embedded code and other horizontal scrollers must not consume the
        // document wheel. Preserve fractional detents and consecutive events.
        PreviewMouseWheel += (_, e) =>
        {
            if (!IsLiveMarkdown || e.Handled || Keyboard.Modifiers != ModifierKeys.None || e.Delta == 0) return;
            var view = TextArea.TextView;
            _markdownAutoScroll?.Stop();
            var lines = SystemParameters.WheelScrollLines;
            if (lines == 0 || view.Document is null) return;
            var step = lines < 0 ? view.ActualHeight : lines * view.DefaultLineHeight;
            var scroll = (System.Windows.Controls.Primitives.IScrollInfo)view;
            var target = scroll.VerticalOffset - step * e.Delta / Mouse.MouseWheelDeltaForOneLine;
            ScrollMarkdownViewport(scroll.ScrollOwner, target);
            e.Handled = true;
        };
        PreviewKeyDown += (_, e) =>
        {
            if (!TextArea.IsKeyboardFocused || !IsMarkdownDocument) return;
            if (_markdown != null && Keyboard.Modifiers == ModifierKeys.Control && e.Key is Key.B or Key.I or Key.U)
            {
                e.Handled = true;
                if (!e.IsRepeat) _markdown.ToggleEmphasis(e.Key);
                return;
            }
            if (e.Key == Key.Enter && Keyboard.Modifiers == ModifierKeys.Shift && _markdown?.TrySoftBreak() == true ||
                e.Key == Key.Back && Keyboard.Modifiers == ModifierKeys.None && _markdown?.TryRemoveSoftBreak() == true)
            {
                e.Handled = true;
                return;
            }
            if (e.Key == Key.Enter && Keyboard.Modifiers == ModifierKeys.None &&
                (_markdown?.TryInsertOutsideBlock("") == true || _markdown?.TryInsertFence() == true ||
                 _markdown?.TrySplitInline() == true))
            {
                e.Handled = true;
                return;
            }
            if (e.Key == Key.Enter && Keyboard.Modifiers == ModifierKeys.None &&
                (_markdown?.TryListBlockEnter() == true || _markdown?.TryContinueAfterSoftBreak() == true) ||
                _markdown?.TryListKey(e.Key, Keyboard.Modifiers) == true)
            {
                e.Handled = true;
                return;
            }
            if (Keyboard.Modifiers == ModifierKeys.None &&
                (e.Key == Key.Home && _markdown?.TryQuoteHome() == true ||
                 e.Key == Key.Back && (_markdown?.TryBackspaceQuote() == true || _markdown?.TryRemoveEmptyPair() == true) ||
                 e.Key is Key.Back or Key.Delete && _markdown?.TryJoinParagraph(e.Key) == true ||
                 e.Key == Key.Enter && (_markdown?.TryContinueQuote() == true || TryCompleteMarkdownDisplay())))
            {
                e.Handled = true;
                return;
            }
            if (_markdown is null) return;
            if (e.Key is Key.Left or Key.Right or Key.Back or Key.Delete &&
                _markdown.TryInlineObjectKey(e.Key, Keyboard.Modifiers))
            {
                e.Handled = true;
                return;
            }
            if (e.Key is Key.Delete or Key.Back && Keyboard.Modifiers == ModifierKeys.Control &&
                _markdown.TryJoinParagraph(e.Key, byWord: true))
            {
                e.Handled = true;
                return;
            }
            if ((e.Key is Key.Left or Key.Right &&
                 Keyboard.Modifiers is ModifierKeys.Shift or (ModifierKeys.Control | ModifierKeys.Shift) ||
                 e.Key is Key.Up or Key.Down && Keyboard.Modifiers == ModifierKeys.Shift) &&
                (_markdown.TrySelectIntoTable(e.Key) || _markdown.TrySelectAcrossPicture(e.Key)))
            {
                e.Handled = true;
                return;
            }
            if (e.Key is Key.Left or Key.Right && Keyboard.Modifiers is ModifierKeys.None or ModifierKeys.Shift)
            {
                if (Keyboard.Modifiers == ModifierKeys.None && _markdown.CollapseObjectSelection(e.Key))
                {
                    e.Handled = true;
                    return;
                }
                if (Keyboard.Modifiers == ModifierKeys.Shift && e.Key == Key.Right &&
                    _markdown.ExtendPastPreview())
                {
                    e.Handled = true;
                    return;
                }
                _markdown.SkipImagePreview(e.Key);
            }
            if ((Keyboard.Modifiers == ModifierKeys.None && e.Key is Key.Left or Key.Right or Key.Up or Key.Down ||
                 Keyboard.Modifiers == ModifierKeys.Control && e.Key is Key.Left or Key.Right) &&
                _markdown.TryEnterBlock(e.Key, Keyboard.Modifiers == ModifierKeys.Control))
            {
                e.Handled = true;
                return;
            }
            if (e.Key == Key.K && Keyboard.Modifiers == ModifierKeys.Control && !IsReadOnly)
            {
                e.Handled = true;
                var start = SelectionStart;
                var label = SelectedText;
                if (label.AsSpan().IndexOfAny('\r', '\n') >= 0) return;
                var url = Uri.TryCreate(label, UriKind.Absolute, out var uri) && uri.Scheme is "http" or "https";
                var link = url ? "[](" + label + ")" : "[" + label + "]()";
                if (_markdown.TryInsertOutsideBlock(link, 1)) return;
                Document.Replace(start, label.Length, link);
                TextArea.ClearSelection();
                CaretOffset = start + (url || label.Length == 0 ? 1 : link.Length - 1);
                return;
            }
            if (_markdown.TryInsertTable(e.Key, Keyboard.Modifiers) ||
                (e.Key == Key.Tab && Keyboard.Modifiers == ModifierKeys.None && _markdown.TryInsertMathTab()) ||
                (e.Key == Key.Enter && Keyboard.Modifiers == ModifierKeys.None && _markdown.TrySplitParagraph()))
                e.Handled = true;
        };
        TextArea.TextEntering += (_, e) =>
        {
            if (_markdown == null || e.Handled || e.Text.Length == 0) return;
            if (_markdown.TryInsertOutsideBlock(e.Text) || _markdown.TryProsePair(e.Text)) e.Handled = true;
            else _markdown.BeginFence(e.Text);
        };
        TextChanged += (_, _) =>
        {
            _markdown?.Reparse();
            if (TextArea.IsKeyboardFocused && IsMarkdownDocument) QueueMarkdownCaretUpdate();
        };
        TextArea.SelectionChanged += (_, _) =>
        {
            if (TextArea.IsKeyboardFocused && IsMarkdownDocument) QueueMarkdownCaretUpdate();
        };
        TextArea.TextEntered += (_, _) => _markdown?.TrackPictureInput();
        TextArea.Caret.PositionChanged += (_, _) => QueueMarkdownCaretUpdate();
        TextArea.LostMouseCapture += (_, _) =>
        {
            if (_deferredMarkdownCaret) QueueMarkdownCaretUpdate();
        };
        TextArea.IsKeyboardFocusedChanged += (_, _) => QueueMarkdownCaretUpdate();
        TextArea.GotKeyboardFocus += (_, e) =>
        {
            if (_markdown is null) return;
            if (e.NewFocus is TextBox { Tag: MarkdownTableEditor } or ICSharpCode.AvalonEdit.Editing.TextArea && e.NewFocus != TextArea) TextArea.Caret.Hide();
            else if (ReferenceEquals(e.NewFocus, TextArea)) TextArea.Caret.Show();
        };
        var view = TextArea.TextView;
        static bool Dragged(Point start, Point end) =>
            Math.Abs(end.X - start.X) >= SystemParameters.MinimumHorizontalDragDistance ||
            Math.Abs(end.Y - start.Y) >= SystemParameters.MinimumVerticalDragDistance;
        void SelectWord((int Start, int End) range)
        {
            if (SelectionStart != range.Start || SelectionLength != range.End - range.Start)
                Select(range.Start, range.End - range.Start);
        }
        // Replace AvalonEdit's identifier selection before the first frame of
        // the second press. Keep its capture and word-drag handling intact.
        TextArea.AddHandler(Mouse.MouseDownEvent, new MouseButtonEventHandler((_, e) =>
        {
            if (_markdownClick is { Word: { } range } click && Document.Version == click.Version &&
                TextArea.IsKeyboardFocused && TextArea.IsMouseCaptured) SelectWord(range);
        }), true);
        // AvalonEdit repeats the hit test on release. Resolve hidden markers
        // after that hit, while the line still shows its reading layout.
        TextArea.AddHandler(Mouse.MouseUpEvent, new MouseButtonEventHandler((_, e) =>
        {
            if (_markdownClick is not { } click) return;
            _markdownClick = null;
            if (e.ChangedButton != MouseButton.Left || e.RightButton != MouseButtonState.Released ||
                Keyboard.Modifiers != ModifierKeys.None || !TextArea.IsKeyboardFocused || _markdown == null ||
                IsReadOnly || HasMultipleCarets || Document.Version != click.Version ||
                Dragged(click.Start, e.GetPosition(view))) return;
            if (click.Double)
            {
                if (click.Word is { } range) SelectWord(range);
            }
            else if (SelectionLength == 0)
            {
                _markdownWord = (click.Version, click.Start, _markdown.InlineWordHit(click.Start));
                if (_markdown.InlineClickTarget() is int target) TextArea.Caret.Offset = target;
            }
        }), true);
        TextArea.PreviewMouseMove += (_, e) =>
        {
            if (_markdown == null || IsReadOnly || !TextArea.IsMouseCaptured ||
                e.LeftButton != MouseButtonState.Pressed || e.RightButton != MouseButtonState.Released ||
                Keyboard.Modifiers.HasFlag(ModifierKeys.Alt) || HasMultipleCarets) return;
            var point = e.GetPosition(view);
            if (_markdownClick is { } click)
            {
                if (Dragged(click.Start, point)) _markdownClick = null;
                else if (click.Word != null)
                {
                    e.Handled = true;
                    return;
                }
            }
            int anchor = SelectionStart + (CaretOffset == SelectionStart ? SelectionLength : 0);
            for (var node = VisualTreeHelper.HitTest(view, point)?.VisualHit;
                 node != null && node != view; node = VisualTreeHelper.GetParent(node))
            {
                if (node is not MarkdownTableEditor table) continue;
                if (table.DragFromProse(anchor, e)) e.Handled = true;
                return;
            }
            if (_markdown.DragAcrossTable(anchor, point, e)) e.Handled = true;
        };
        view.MouseHover += (_, e) => _markdown?.PreviewFootnote(e.GetPosition(view));
        view.MouseHoverStopped += (_, _) => _markdown?.CloseFootnote();
        view.ScrollOffsetChanged += (_, _) => _markdown?.CloseFootnote();
        var pressedTask = -1;
        TextArea.PreviewMouseLeftButtonUp += (_, e) =>
        {
            var index = pressedTask;
            pressedTask = -1;
            if (index < 0 || e.RightButton == MouseButtonState.Pressed ||
                _markdown?.TaskAt(e.GetPosition(TextArea.TextView)) != index) return;
            Document.Replace(index, 1, Document.GetCharAt(index) == ' ' ? "x" : " ");
            e.Handled = true;
        };
        TextArea.PreviewMouseLeftButtonDown += (_, e) =>
        {
            // The scroll viewer has now deducted the press that completed a
            // two-button pan. The editor's preview saw the raw click count.
            var first = _markdownWord;
            _markdownWord = null;
            pressedTask = -1;
            if (_markdown != null && Keyboard.Modifiers == ModifierKeys.None && e.RightButton == MouseButtonState.Released)
            {
                var point = e.GetPosition(view);
                _markdown.TrackPointerDown(point.Y);
                pressedTask = _markdown.TaskAt(point);
                if (pressedTask < 0 && !IsReadOnly && !HasMultipleCarets &&
                    (e.ClickCount == 1 || e.ClickCount == 2 && first != null))
                {
                    var range = e.ClickCount == 2 && first is { } word && word.Version == Document.Version
                        ? _markdown.InlineWordRange(word.Point, word.Offset) : null;
                    _markdownClick = (point, Document.Version, e.ClickCount == 2, range);
                }
            }
            if (pressedTask >= 0) e.Handled = true;
            if (Keyboard.Modifiers == ModifierKeys.Control && _markdown?.OpenLink(e.GetPosition(TextArea.TextView)) == true)
                e.Handled = true;
        };
        SizeChanged += (_, e) =>
        {
            if (!e.WidthChanged || !IsLiveMarkdown) return;
            UpdateMarkdownPadding();
            _markdown?.ResizeVisibleBlocks();
        };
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
        if (!IsLiveMarkdown) VerticalScrollBarVisibility = ScrollBarVisibility.Auto;
        ShowLineNumbers = !IsLiveMarkdown;
        if (ShowLineNumbers) EditorLineNumbers.Install(this);
        Options.HighlightCurrentLine = !IsLiveMarkdown;
        UpdateMarkdownPadding();
        ApplyEditorWordWrap(_editorWordWrap || IsLiveMarkdown);
        _mathKeyboard.Refresh();
        MarkdownModeChanged?.Invoke(this, EventArgs.Empty);
    }

    partial void StopMarkdownPresentation()
    {
        _mathKeyboard.Restore();
        _mathLines = null;
        _markdownClick = null;
        _markdownWord = null;
        _pendingMarkdownLocation = false;
        _markdownAutoScroll?.Dispose();
        _markdownAutoScroll = null;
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

    private bool TryCompleteMarkdownDisplay(int quotePrefix = 0)
    {
        if (IsReadOnly || SelectionLength != 0 || HasMultipleCarets) return false;
        var offset = CaretOffset;
        var line = Document.GetLineByOffset(offset);
        var column = offset - line.Offset;
        if (column - quotePrefix is < 2 or > 5 || line.Length > column + 2) return false;
        var text = Document.GetText(line);
        var prefix = text[..(column - 2)];
        if (prefix.AsSpan(quotePrefix).IndexOfAnyExcept(' ') >= 0) return false;
        var close = text.Substring(column - 2, 2) switch { "$$" => "$$", @"\[" => @"\]", _ => null };
        if (close == null || line.Length != column && text[column..] != close) return false;

        // A closing $$ looks exactly like an opener. Check the current snapshot,
        // even when the asynchronous reading layout still shows the previous edit.
        var blocks = Markdig.Markdown.Parse(Document.Text, MarkdownDocumentLayout.Pipeline);
        bool CanComplete(Markdig.Syntax.ContainerBlock container)
        {
            foreach (var block in container)
            {
                if (block.Span.Start > line.EndOffset) break;
                if (block.Span.End < line.Offset) continue;
                if (quotePrefix > 0 && block is Markdig.Syntax.ContainerBlock nested &&
                    block is Markdig.Syntax.QuoteBlock or Markdig.Syntax.ListBlock or Markdig.Syntax.ListItemBlock)
                    return CanComplete(nested);
                return block is Markdig.Syntax.ParagraphBlock;
            }
            return true;
        }
        if (!CanComplete(blocks)) return false;
        var newline = TextUtilities.GetNewLineFromDocument(Document, line.LineNumber);
        var next = newline + MarkdownBlockContainer.Continue(prefix);
        Document.Insert(offset, next + next + (line.Length == column ? close : ""));
        CaretOffset = offset + next.Length;
        TextArea.Caret.BringCaretToView();
        return true;
    }

    partial void BeginMarkdownMark(DependencyObject source)
    {
        if (IsLiveMarkdown)
            for (var node = source; node is Visual && node != TextArea.TextView;
                 node = VisualTreeHelper.GetParent(node))
                if (node is MarkdownTableEditor or MarkdownCodeEditor)
                {
                    _markingBlock = (FrameworkElement)node;
                    return;
                }
    }

    partial void InitializeMarkdownMarking()
    {
        // A cross-cell selection consumes PreviewMouseUp. Wait for its
        // endpoint to settle without relying on a bubbling MouseUp.
        AddHandler(Mouse.PreviewMouseUpEvent, new MouseButtonEventHandler((_, e) =>
        {
            if (e.ChangedButton != MouseButton.Left || _markingBlock is not { } block) return;
            _markingBlock = null;
            var version = Document.Version;
            Dispatcher.InvokeAsync(() =>
            {
                if (Document?.Version == version && _aiMarking && block.IsLoaded && IsAncestorOf(block))
                    FinishBlockMark(block);
            }, DispatcherPriority.Input);
        }), true);

        void FinishBlockMark(FrameworkElement block)
        {
            if (block is MarkdownTableEditor table)
            {
                var ranges = table.AnnotationSegments();
                if (ranges.Length == 1 && ranges[0].Length > 0)
                    AiMarked?.Invoke(this, new(ranges[0].StartOffset, ranges[0].Length, false));
            }
            else if (block is MarkdownCodeEditor code && code.Body.SelectionLength > 0)
            {
                var start = MarkdownCodeOffset(code, code.Body.SelectionStart);
                var end = MarkdownCodeOffset(code, code.Body.SelectionStart + code.Body.SelectionLength);
                if (start >= 0 && end > start) AiMarked?.Invoke(this, new(start, end - start, false));
            }
        }
    }

    internal int MarkdownCodeOffset(MarkdownCodeEditor code, int offset) =>
        _markdown?.CodeOffset(code, offset) ?? -1;

    internal void InsertMarkdownTable() => _markdown?.TryInsertTable(Key.T, ModifierKeys.Control);

    private static double MarkdownMargin(double width) => Math.Max(20, Math.Floor((width - 880) / 2));

    private double _measuringMarkdownWidth;

    protected override Size MeasureOverride(Size constraint)
    {
        if (_markdown == null || !double.IsFinite(constraint.Width)) return base.MeasureOverride(constraint);
        // AvalonEdit constructs the new visual lines before SizeChanged. Give
        // embedded images the incoming column width during this measure pass.
        _measuringMarkdownWidth = constraint.Width - 2 * MarkdownMargin(constraint.Width);
        try { return base.MeasureOverride(constraint); }
        finally { _measuringMarkdownWidth = 0; }
    }

    private void UpdateMarkdownPadding()
    {
        var margin = MarkdownMargin(ActualWidth);
        var padding = IsLiveMarkdown ? new Thickness(margin, 22, margin, 0) : new Thickness(12, 14, 0, 0);
        if (Padding != padding) Padding = padding;
    }

    partial void RefreshMarkdownBlockAccess()
    {
        _markdown?.RefreshBlockAccess();
        _mathKeyboard.Refresh();
    }

    partial void ToggleMarkdownPresentation()
    {
        if (IsAiReadOnlyPreview || !IsMarkdownDocument || CurrentFilePath is not { } path || !_sessions.TryGetValue(path, out var session)) return;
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

    // Hidden delimiters and double clicks can both produce provisional columns.
    // Publish only the final location to the status bar and outline.
    partial void DeferMarkdownLocation(ref bool defer)
    {
        // During mouse-up AvalonEdit first restores the whole identifier.
        // Wait until our release handler has committed the final word.
        defer = _pendingMarkdownLocation = _markdownClick is { } click &&
            (click.Word != null || !click.Double && Mouse.LeftButton == MouseButtonState.Pressed &&
                _markdown?.InlineClickTarget() != null);
    }

    private void QueueMarkdownCaretUpdate()
    {
        if (_markdownCaretUpdate is { Status: DispatcherOperationStatus.Pending } || !IsMarkdownDocument) return;
        if (IsMarkdownSourceMode) { _mathKeyboard.Refresh(); return; }
        _markdownCaretUpdate = Dispatcher.BeginInvoke(DispatcherPriority.Normal, new Action(() =>
        {
            _markdownCaretUpdate = null;
            _mathKeyboard.Update();
            // AvalonEdit hit-tests again on release. Revealing delimiters during
            // a click or drag would move the text under the pointer between hits.
            _deferredMarkdownCaret = TextArea.IsMouseCaptured && Mouse.LeftButton == MouseButtonState.Pressed;
            if (_deferredMarkdownCaret) return;
            UpdateMarkdownCaret();
            if (_pendingMarkdownLocation)
            {
                _pendingMarkdownLocation = false;
                NotifyCursorLocation();
            }
        }));
    }

    private void UpdateMarkdownCaret() => _markdown?.MoveCaret(TextArea.IsKeyboardFocused ? CaretOffset : -1);

    private sealed partial class MarkdownPresentation
    {
        private const int BackgroundParseThreshold = 16000;
        private static readonly FontFamily ReadingFont = ChatReadingTypography.Family;
        private Typeface? _sourceFace;
        private Typeface SourceFace
        {
            get
            {
                var family = _editor.FontFamily;
                var weight = _editor.FontWeight;
                if (_sourceFace == null || _sourceFace.FontFamily != family || _sourceFace.Weight != weight)
                {
                    _sourceFace = new Typeface(family, FontStyles.Normal, weight, FontStretches.Normal);
                    _pictureSourceFace = null;
                }
                return _sourceFace;
            }
        }
        private static readonly Typeface ReadingTypeface = ParagraphFace(ReadingFont, FontWeights.Normal, AiChatTypography.FontSize);
        private Typeface? _pictureSourceFace;
        private double _pictureSourceSize;
        private Typeface PictureSourceFace
        {
            get
            {
                var source = SourceFace;
                if (_pictureSourceFace == null || _pictureSourceSize != _editor.FontSize)
                {
                    _pictureSourceSize = _editor.FontSize;
                    _pictureSourceFace = source.FontFamily.Source == null ? source :
                        ParagraphFace(source.FontFamily, source.Weight, _pictureSourceSize);
                }
                return _pictureSourceFace;
            }
        }

        // Preserve the same font fallback order and advances. Set the metrics
        // on this document face only, so taller math and images can still grow.
        private static Typeface ParagraphFace(FontFamily font, FontWeight weight, double size)
        {
            var family = new FontFamily
            {
                Baseline = MarkdownBaseline / size,
                LineSpacing = MarkdownLineHeight / size
            };
            var target = font.BaseUri != null ? font.Source.Replace("./#", font.BaseUri.AbsoluteUri + "#") : font.Source;
            family.FamilyMaps.Add(new FontFamilyMap { Target = target });
            return new Typeface(family, FontStyles.Normal, weight, FontStretches.Normal);
        }
        private static readonly Typeface HeadingTypeface = new(ReadingFont, FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
        private static readonly Typeface CheckBoxTypeface = new("Segoe UI Symbol");
        private readonly LatexEditor _editor;
        private readonly TextView _view;
        private readonly TextDocument _document;
        private readonly string? _path;
        private readonly MarkdownElements _elements;
        private readonly EmojiGenerator _emoji = new();
        private readonly MarkdownLineLayout _lineLayout;
        private DocumentLine? _pendingFenceHeader;
        private DocumentLine? _typedFence;
        private readonly MarkdownTypography _typography;
        private Dictionary<DocumentLine, LineDecoration> _lines = [];
        private Dictionary<DocumentLine, RichBlock>? _upcomingBlocks;
        private HashSet<string>? _preparedLanguages;
        private Dictionary<(DocumentLine First, DocumentLine Last), CollapsedLineSection> _collapsed = [];
        private List<(LineDecoration First, DocumentLine Last, MarkdownInlineDecoration Formula)>? _spanningMath;
        private ITextSourceVersion? _layoutVersion;
        private IReadOnlyDictionary<string, string>? _equationLabels;
        private int _request;
        private int _caret = -1;
        private int _caretColumn;
        private LineDecoration? _caretLine;
        private bool _attached;
        private bool _tableChange;
        private (RichBlock Block, string Source)? _cellUpdate;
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
            _lineLayout = new MarkdownLineLayout(this);
            _typography = new MarkdownTypography(this);
        }

        internal bool Matches(string? path, TextDocument document) =>
            ReferenceEquals(document, _document) && string.Equals(path, _path, StringComparison.OrdinalIgnoreCase);

        internal void Attach()
        {
            _attached = true;
            _view.ElementGenerators.Insert(0, _emoji);
            _view.ElementGenerators.Insert(0, _elements);
            _view.ElementGenerators.Insert(0, _lineLayout);
            _view.BackgroundRenderers.Add(_lineLayout);
            _view.LineTransformers.Add(_typography);
            _view.VisualLinesChanged += AlignInlineObjects;
            _editor.TextArea.SelectionChanged += PictureSelectionChanged;
            _view.ScrollOffsetChanged += PositionCaret;
            _editor.TextArea.Caret.PositionChanged += PositionCaret;
            _editor.TextArea.IsKeyboardFocusedChanged += FocusCaret;
            _caretLayer = _view.Layers.OfType<UIElement>().FirstOrDefault(l => l.GetType().Name == "CaretLayer");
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

        internal void BeginFence(string input)
        {
            if (input.Length == 0 || input[0] is not ('`' or '~') || _editor.SelectionLength != 0) return;
            var line = _document.GetLineByOffset(_editor.CaretOffset);
            var prefixLength = _editor.CaretOffset - line.Offset;
            if (_lines.GetValueOrDefault(line) is { Code: true } or { Rich: not null }) return;
            if (prefixLength > 5 && !IsContainerStart(_document.GetCharAt(line.Offset))) return;
            var prefix = _document.GetText(line.Offset, prefixLength).AsSpan();
            prefix = prefix[MarkdownBlockContainer.PrefixLength(prefix)..];
            if (prefix.Length <= 2 && !prefix.ContainsAnyExcept(input[0]) &&
                input.Length >= 3 - prefix.Length && !input.AsSpan(0, 3 - prefix.Length).ContainsAnyExcept(input[0]) &&
                input.AsSpan().IndexOfAny('\r', '\n') < 0)
                RememberFence(line, input[0]);
        }

        // DocumentLine identities survive edits before the opener and undo of
        // the generated closing rows. Only protect blocks that already existed.
        private Dictionary<DocumentLine, DocumentLine?>? _fenceGuards;

        private void RememberFence(DocumentLine line, char marker)
        {
            _typedFence = line;
            DocumentLine? next = null;
            foreach (var (row, info) in _lines)
            {
                if (info.Rich is not { Decoration.Fenced: true } block || row != block.First ||
                    row.IsDeleted || row.Offset <= line.Offset || next != null && row.Offset >= next.Offset ||
                    !block.Source.AsSpan().TrimStart(' ').StartsWith(marker == '`' ? "```" : "~~~")) continue;
                next = row;
            }
            // Remember a split paragraph even when no later fence exists.
            // Leaving and returning to the opener must still allow completion.
            if (next != null || _editor.CaretOffset < line.EndOffset)
                (_fenceGuards ??= [])[line] = next;
        }

        private readonly record struct FenceDraft(int Offset, int Length, int Limit);

        private static bool IsContainerStart(char c) =>
            c is ' ' or '\t' or '>' or '-' or '+' or '*' or >= '0' and <= '9';

        private static bool IsFenceHeader(ReadOnlySpan<char> text)
        {
            var header = text[MarkdownBlockContainer.PrefixLength(text)..];
            return header.StartsWith("```") || header.StartsWith("~~~");
        }

        // Replacing an entire document can detach a DocumentLine before
        // AvalonEdit marks it as deleted.
        private bool Live(DocumentLine row) => !row.IsDeleted && row.EndOffset <= _document.TextLength &&
            ReferenceEquals(row, _document.GetLineByOffset(row.Offset));

        private FenceDraft[] FenceDrafts()
        {
            List<FenceDraft>? drafts = null;
            if (_fenceGuards != null)
            {
                foreach (var (row, next) in _fenceGuards)
                {
                    if (!Live(row) || next != null && (!Live(next) || row.Offset >= next.Offset) || row.Length < 3 ||
                        !IsFenceHeader(_document.GetText(row)))
                    {
                        _fenceGuards.Remove(row);
                        continue;
                    }
                    (drafts ??= []).Add(new(row.Offset, row.Length, next?.Offset ?? _document.TextLength));
                }
                if (_fenceGuards.Count == 0) _fenceGuards = null;
            }
            if (!_tableChange && _typedFence is { } line && Live(line) && _editor.TextArea.IsKeyboardFocused &&
                _editor.CaretOffset >= line.Offset && _editor.CaretOffset <= line.EndOffset &&
                IsFenceHeader(_document.GetText(line)))
            {
                if (_fenceGuards?.ContainsKey(line) != true)
                    (drafts ??= []).Add(new(line.Offset, line.Length, line.EndOffset));
            }
            else _typedFence = null;
            if (drafts == null) return [];
            if (drafts.Count > 1) drafts.Sort(static (a, b) => a.Offset.CompareTo(b.Offset));
            return drafts.ToArray();
        }

        // Leave manually inserted closers and generated rows to the parser.
        // Only the ambiguous opener is blanked, preserving all source offsets.
        private static string MaskDrafts(string text, FenceDraft[] drafts, int except = -1)
        {
            char[]? masked = null;
            int closedThrough = -1;
            for (int i = 0; i < drafts.Length; i++)
            {
                var draft = drafts[i];
                drafts[i] = default;
                if (draft.Offset <= closedThrough || draft.Offset == except || draft.Offset + draft.Length > text.Length) continue;
                var line = text.AsSpan(draft.Offset, draft.Length);
                var prefix = MarkdownBlockContainer.PrefixLength(line);
                var header = line[prefix..];
                if (header.Length < 3 || header[0] is not ('`' or '~')) continue;
                var count = header.Length - header.TrimStart(header[0]).Length;
                if (count < 3 || header[0] == '`' && header[count..].Contains('`')) continue;
                int end = draft.Offset + draft.Length;
                var between = text.AsSpan(end, Math.Min(text.Length, draft.Limit) - end);
                bool closed = false;
                foreach (var row in between.EnumerateLines())
                {
                    int indent = MarkdownBlockContainer.PrefixLength(row);
                    var candidate = row[indent..];
                    if (indent > prefix + 3 || candidate.Length < count || candidate[0] != header[0] ||
                        row[..indent].Count('>') != line[..prefix].Count('>') ||
                        row[..indent].ContainsAnyExcept(' ', '\t', '>')) continue;
                    var rest = candidate.TrimStart(header[0]);
                    if (candidate.Length - rest.Length >= count && !rest.ContainsAnyExcept(' ', '\t'))
                    {
                        // A typed closing row may itself have looked like an
                        // opener during input. Never mask it a second time.
                        between.Overlaps(row, out int position);
                        closedThrough = end + position;
                        closed = true;
                        break;
                    }
                }
                if (closed) continue;
                drafts[i] = draft;
                (masked ??= text.ToCharArray()).AsSpan(draft.Offset + prefix, header.Length).Fill(' ');
            }
            return masked == null ? text : new string(masked);
        }

        internal void Reparse()
        {
            if (!_attached || !ReferenceEquals(_editor.Document, _document)) return;
            // Replacing the whole text can detach a row without marking it deleted.
            if (_softRow is { } row && (row.IsDeleted || row.Offset > _document.TextLength ||
                _document.GetLineByOffset(row.Offset) != row)) _softRow = null;
            var request = ++_request;
            var version = _document.Version;
            // A local paragraph edit leaves all other blocks and their live
            // DocumentLine anchors intact, including the offscreen previews.
            if (_cellUpdate == null && !_tableChange && _pendingFenceHeader == null && TryUpdateParagraph(version))
                return;
            if (_recentCode != null) Array.Clear(_recentCode);
            if (_recentTables != null) Array.Clear(_recentTables);
            if (_cellUpdate is { } update)
            {
                // Validated cell edits retain physical rows and the table grammar.
                // Other line decorations are positioned relative to their live document lines.
                update.Block.Source = update.Source;
                _layoutVersion = version;
                _editor.UpdateMarkdownCaret();
                _view.Redraw(update.Block.First.Offset, update.Block.Last.EndOffset - update.Block.First.Offset);
                LayoutTask = Task.CompletedTask;
                return;
            }
            var draft = FenceDrafts();
            if (_document.TextLength <= BackgroundParseThreshold || _tableChange)
            {
                var source = _document.Text;
                Apply(MarkdownDocumentLayout.Parse(MaskDrafts(source, draft)), source, version, draft);
                LayoutTask = Task.CompletedTask;
            }
            else
            {
                // Folding offsets belong to one document version. Release them before
                // AvalonEdit can ask for a visual line against a newer document.
                ClearCollapsed();
                CloseFormulaTip();
                LayoutTask = ParseLaterAsync(_document.CreateSnapshot(), version, request, draft);
            }
        }

        // Replacing a single paragraph keeps all other DocumentLine identities
        // and folded ranges valid. Never expose a raw line between two layouts.
        private bool TryUpdateParagraph(ITextSourceVersion version)
        {
            if (_layoutVersion == null || _layoutVersion == version || !LayoutTask.IsCompletedSuccessfully) return false;
            using var changes = _layoutVersion.GetChangesTo(version).GetEnumerator();
            if (!changes.MoveNext()) return false;
            var edit = changes.Current;
            if (changes.MoveNext() || edit.RemovalLength > 4096 || edit.InsertionLength > 4096 ||
                edit.RemovedText.Text.AsSpan().IndexOfAny('\r', '\n') >= 0) return false;
            var line = _document.GetLineByOffset(edit.Offset);
            if (line.Length is 0 or > 4096 ||
                edit.Offset + edit.InsertionLength > line.EndOffset ||
                line.PreviousLine is { Length: > 0 } || line.NextLine is { Length: > 0 }) return false;
            var old = _lines.GetValueOrDefault(line);
            if (old is { Rich: not null } or { Code: true } or { Heading: > 0 } or { ListDepth: > 0 } or { QuoteDepth: > 0 })
                return false;
            var text = _document.GetText(line);
            var prefix = text.AsSpan(0, edit.Offset - line.Offset);
            if (!MarkdownDocumentLayout.StartsProse(prefix))
            {
                // An edit in the opener can remove a list, a fence or a
                // document-wide definition. Check both sides of that edit.
                if (!MarkdownDocumentLayout.StartsProse(text)) return false;
                var tail = text.AsSpan(prefix.Length + edit.InsertionLength);
                if (prefix.IsEmpty && edit.RemovalLength == 0)
                {
                    if (!MarkdownDocumentLayout.StartsProse(tail)) return false;
                }
                else if (!MarkdownDocumentLayout.StartsProse(string.Concat(prefix, edit.RemovedText.Text.AsSpan(), tail)))
                    return false;
            }
            var layout = MarkdownDocumentLayout.ParseParagraph(text, line.Offset, _equationLabels);
            if (layout == null) return false;
            LineDecoration? next = null;
            if (layout.Inlines.Length > 0)
            {
                next = new LineDecoration(line);
                next.SetInlines(layout, 0, layout.Inlines.Length);
                if (old != null) next.ReusePreviews(old);
                _lines[line] = next;
                foreach (var item in layout.Inlines)
                    if (item.Kind == MarkdownInlineKind.Code) _lineLayout.HasGuides = true;
            }
            else _lines.Remove(line);
            _layoutVersion = version;
            if (_caretLine?.Line == line || _caretLine == null && _caret >= line.Offset && _caret <= line.EndOffset)
                _caretLine = next;
            _editor.UpdateMarkdownCaret();
            LayoutTask = Task.CompletedTask;
            return true;
        }

        private async Task ParseLaterAsync(ITextSource snapshot, ITextSourceVersion version, int request, FenceDraft[] draft)
        {
            await _view.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.Background);
            if (!_attached || request != _request) return;
            var (layout, source) = await Task.Run(() =>
            {
                var text = snapshot.Text;
                return (MarkdownDocumentLayout.Parse(MaskDrafts(text, draft)), text);
            });
            if (_attached && request == _request && ReferenceEquals(_editor.Document, _document) && version == _document.Version)
            {
                Apply(layout, source, version, draft);
                _editor._mathLines = null;
                _editor._mathKeyboard.Refresh();
                // The first caret update after switching from source may have
                // preceded the layout that distinguishes prose from code.
                if (_editor.TextArea.IsKeyboardFocused && IsSeparator(_document.GetLineByOffset(_editor.CaretOffset)))
                    _editor.QueueMarkdownCaretUpdate();
            }
        }

        private void Apply(MarkdownDocumentLayout layout, string source, ITextSourceVersion version, FenceDraft[] drafts)
        {
            var lines = new Dictionary<DocumentLine, LineDecoration>(Math.Min(_lines.Count, _document.LineCount));
            LineDecoration At(DocumentLine line)
            {
                if (!lines.TryGetValue(line, out var decoration)) lines[line] = decoration = new LineDecoration(line);
                return decoration;
            }

            _pendingCode = null;
            _pendingTable = null;
            _upcomingBlocks?.Clear();
            _lineLayout.HasGuides = false;
            _pendingFenceHeader = _typedFence != null && _fenceGuards?.ContainsKey(_typedFence) != true
                ? _typedFence : null;
            foreach (var block in layout.Blocks)
            {
                var first = _document.GetLineByOffset(block.Start);
                var last = _document.GetLineByOffset(block.Start + block.Length);
                // Do not consume the following paragraphs while typing a new
                // opener above them. Enter will insert a matching closer first.
                if (block.OpenFence && block.Level > 0 && _layoutVersion != null && !_tableChange && _editor.TextArea.IsKeyboardFocused &&
                    _editor.CaretOffset > first.Offset && _editor.CaretOffset <= first.EndOffset)
                {
                    _pendingFenceHeader = first;
                    At(first).CodeLine = -1;
                    continue;
                }
                if (block is { Kind: MarkdownBlockKind.Code, OpenFence: true })
                {
                    for (var line = first; line != null; line = line.NextLine)
                    {
                        At(line).CodeLine = -1;
                        if (line == last) break;
                    }
                    continue;
                }
                if (block.Kind is MarkdownBlockKind.Table or MarkdownBlockKind.Math or MarkdownBlockKind.Image or MarkdownBlockKind.ThematicBreak || block is { Kind: MarkdownBlockKind.Code, Level: > 0 })
                {
                    // A replacement can cover complete logical lines only. Leading
                    // indentation is part of the block, as is any trailing whitespace.
                    var leading = source.AsSpan(first.Offset, block.Start - first.Offset);
                    if (block is { Kind: MarkdownBlockKind.Image, Level: > 0 })
                        leading = leading[QuotePrefixLength(leading, block.Level)..];
                    if (!leading.Trim().IsEmpty ||
                        !source.AsSpan(block.End, last.EndOffset - block.End).Trim().IsEmpty) continue;
                    var projected = block.Kind == MarkdownBlockKind.Table ? block.Value : block.Container?.Source;
                    var content = projected != null ? projected.AsSpan() : source.AsSpan(block.Start, block.Length);
                    if (block.Container != null) _lineLayout.HasGuides = true;
                    var retained = _lines.GetValueOrDefault(first)?.Rich?.Source;
                    var rich = new RichBlock(first, last, block, retained is not null && content.SequenceEqual(retained)
                        ? retained : projected ?? content.ToString());
                    // Prepare nearby blocks only as their trigger lines enter the view.
                    var smallTable = block.Kind == MarkdownBlockKind.Table && content.Length <= 4096 &&
                        content.Count('|') <= 64 && !content.Contains("![", StringComparison.Ordinal);
                    var lead = smallTable && content.IndexOfAny('$', '\\') < 0 ? 8 : 12;
                    if (first.LineNumber > lead &&
                        (smallTable || block.Kind == MarkdownBlockKind.Image ||
                         block.Kind == MarkdownBlockKind.Code &&
                         (content.Length <= BackgroundParseThreshold ||
                          block.Value is { Length: > 0 and <= 32 } token && _preparedLanguages is not { Count: >= 16 } &&
                          _preparedLanguages?.Contains(token) != true)))
                    {
                        var trigger = _document.GetLineByNumber(first.LineNumber - lead);
                        // Rows collapsed into an earlier block have no visual line.
                        if (smallTable && lines.GetValueOrDefault(trigger)?.Rich is { } covered &&
                            covered.First != trigger && covered.Last.NextLine is { } after && after != first)
                            trigger = after;
                        var queue = _upcomingBlocks ??= [];
                        if (!queue.TryAdd(trigger, rich) && queue[trigger].Last.LineNumber < trigger.LineNumber)
                            queue[trigger] = rich;
                    }
                    // A first visit from below skips the trigger above the
                    // picture. Read its dimensions on the way back, giving
                    // forward preparation priority if the same row is shared.
                    if (block.Kind == MarkdownBlockKind.Image && last.LineNumber + 8 <= _document.LineCount)
                        (_upcomingBlocks ??= []).TryAdd(_document.GetLineByNumber(last.LineNumber + 8), rich);
                    for (var line = first; line is not null; line = line.NextLine)
                    {
                        At(line).Rich = rich;
                        if (line == last) break;
                    }
                    continue;
                }
                if (block.Kind == MarkdownBlockKind.ListItem)
                {
                    var itemLine = At(first);
                    itemLine.ListDepth = (ushort)block.Level;
                    itemLine.PreviousListColumn = block.PreviousListColumn;
                    continue;
                }
                if (block.Kind is not (MarkdownBlockKind.Heading or MarkdownBlockKind.Code or MarkdownBlockKind.Quote)) continue;
                for (var line = first; line is not null; line = line.NextLine)
                {
                    var decoration = At(line);
                    if (block.Kind == MarkdownBlockKind.Heading) decoration.Heading = (byte)block.Level;
                    if (block.Kind == MarkdownBlockKind.Code)
                    {
                        // Nested fences and indented blocks keep their original
                        // container markers. Number the body without numbering either fence.
                        _lineLayout.HasGuides = true;
                        decoration.CodeLine = block.Fenced && (line == first || line == last && !block.OpenFence)
                            ? -1 : line.LineNumber - first.LineNumber + (block.Fenced ? 0 : 1);
                    }
                    if (block.Kind == MarkdownBlockKind.Quote)
                    {
                        decoration.QuoteDepth++;
                        if (block.Level > 0)
                        {
                            decoration.ListedQuotes++;
                            decoration.QuoteListDepth = (ushort)block.Level;
                        }
                        _lineLayout.HasGuides = true;
                        decoration.QuotePrefix = MarkdownDocumentLayout.QuotePrefixLength(
                            source.AsSpan(line.Offset, line.Length), decoration.QuoteDepth, decoration.ListedQuotes > 0);
                    }
                    if (line == last) break;
                }
            }

            var inlines = layout.Inlines;
            _spanningMath?.Clear();
            for (var index = 0; index < inlines.Length;)
            {
                var start = index;
                var line = _document.GetLineByOffset(inlines[start].Start);
                var endOffset = line.EndOffset;
                do
                {
                    if (inlines[index].Kind == MarkdownInlineKind.Code) _lineLayout.HasGuides = true;
                    if (inlines[index] is { Kind: MarkdownInlineKind.Math } math && math.End > endOffset)
                    {
                        var last = _document.GetLineByOffset(math.End);
                        (_spanningMath ??= []).Add((At(line), last, math));
                        // A caret on any physical row must resolve to the same
                        // formula, even if another begins on its closing row.
                        for (var row = line.NextLine; row != null && row.Offset < math.End; row = row.NextLine)
                            At(row).SetInlines(layout, index, 1);
                    }
                    index++;
                } while (index < inlines.Length && inlines[index].Start < endOffset);
                At(line).SetInlines(layout, start, index - start);
            }

            // Reserve source line metrics for the unfinished snippet, stopping
            // at the paragraph boundary. No frame or line numbers until closed.
            foreach (var draft in drafts)
            {
                if (draft.Length == 0) continue;
                var first = _document.GetLineByOffset(draft.Offset);
                At(first).CodeLine = -1;
                for (var row = first.NextLine; row != null && row.Offset < draft.Limit; row = row.NextLine)
                {
                    if (row.Length == 0 || lines.ContainsKey(row)) break;
                    At(row).CodeLine = -1;
                }
            }

            var previous = _lines;
            // Earlier local edits may have shifted each retained paragraph by
            // a different amount. Compare the caret in its own layout snapshot.
            var previousLine = _caretLine;
            var previousColumn = _caretColumn;
            var firstLayout = _layoutVersion is null || _document.TextLength > BackgroundParseThreshold && !_tableChange;
            foreach (var (line, next) in lines)
                if (previous.TryGetValue(line, out var old))
                {
                    next.ReusePreviews(old);
                    // Edits to a separator need not rebuild either visual line.
                    if (next.Rich is { Decoration.Kind: MarkdownBlockKind.Code } code && code.First == line &&
                        code.Preview?.TryGetTarget(out var frame) == true)
                        PadCode(frame, code, lines);
                }
            _lines = lines;
            _equationLabels = layout.EquationLabels;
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
                if (!line.IsDeleted && (!lines.TryGetValue(line, out var next) || !SamePresentation(old, next, previousLine, previousColumn, _caret)))
                    RedrawLine(old, next);
            foreach (var (line, next) in lines)
                if (!previous.ContainsKey(line)) RedrawLine(next);
        }

        private void RestoreCollapsed()
        {
            _caret = _editor.TextArea.IsKeyboardFocused ? _editor.CaretOffset : -1;
            _caretLine = LineAt(_caret);
            _caretColumn = _caretLine == null ? 0 : _caret - _caretLine.Line.Offset;
            RefreshFormulaTip(_caretLine, _caret);
            // A detached or asynchronously reparsed view has already released its
            // folds. Refill its empty map, keeping the capacity from the last layout.
            var previous = _collapsed.Count == 0 ? null : _collapsed;
            if (previous is not null) _collapsed = new(previous.Count);
            foreach (var line in _lines.Values)
            {
                var rich = line.Rich;
                if (rich is null || rich.First != line.Line || rich.First == rich.Last || rich.RevealedAt(_caretLine?.Rich)) continue;
                Fold(rich.First, rich.Last);
            }
            if (_spanningMath != null)
                foreach (var (first, last, formula) in _spanningMath)
                    if (!Reveals(first, formula, _caret)) Fold(first.Line, last);
            if (previous is not null)
                foreach (var section in previous.Values) section.Uncollapse();

            void Fold(DocumentLine first, DocumentLine last)
            {
                var key = (first, last);
                CollapsedLineSection? retained = null;
                if (previous is not null && previous.Remove(key, out retained) && retained.IsCollapsed &&
                    retained.Start == first.NextLine && retained.End == last) _collapsed.Add(key, retained);
                else
                {
                    retained?.Uncollapse();
                    _collapsed.Add(key, _view.CollapseLines(first.NextLine, last));
                }
            }
        }

        private void RedrawLine(LineDecoration line, LineDecoration? replacement = null)
        {
            // A draft can change the height of the two untouched blank rows
            // reserved for its closing fence and the following paragraph gap.
            if ((line.CodeLine == -1 || replacement?.CodeLine == -1) && Live(line.Line) &&
                line.Line.NextLine is { IsDeleted: false, Length: 0 } closer)
            {
                _view.Redraw(closer);
                if (closer.NextLine is { IsDeleted: false, Length: 0 } gap) _view.Redraw(gap);
            }
            var rich = replacement?.Rich ?? line.Rich;
            if (rich is not null && !rich.First.IsDeleted && !rich.Last.IsDeleted)
                _view.Redraw(rich.First.Offset, rich.Last.EndOffset - rich.First.Offset);
            else _view.Redraw(line.Line.Offset, line.Line.Length);
        }

        private static bool SamePresentation(LineDecoration old, LineDecoration next, LineDecoration? previousLine, int previousColumn, int caret)
        {
            if (old.PictureEdge != PictureEdge.None) return false;
            if (old.Heading != next.Heading || old.ListDepth != next.ListDepth || old.PreviousListColumn != next.PreviousListColumn || old.CodeLine != next.CodeLine ||
                old.QuoteDepth != next.QuoteDepth || old.QuotePrefix != next.QuotePrefix ||
                old.ListedQuotes != next.ListedQuotes || old.QuoteListDepth != next.QuoteListDepth) return false;
            if (old.Rich is { } rich)
                return next.Rich is { } current && current.First == rich.First && current.Last == rich.Last &&
                    current.Source == rich.Source && current.Decoration.Value == rich.Decoration.Value && (!rich.RevealOnCaret ||
                        rich.RevealedAt(previousLine?.Rich) == (current.AlwaysShowSource || current.Contains(caret)));
            var oldCaret = old == previousLine ? old.LayoutOffset + previousColumn : -1;
            var oldInlines = old.Inlines;
            var nextInlines = next.Inlines;
            if (next.Rich is not null || oldInlines.Length != nextInlines.Length) return false;
            var delta = next.LayoutOffset - old.LayoutOffset;
            for (var i = 0; i < oldInlines.Length; i++)
            {
                var a = oldInlines[i];
                var b = nextInlines[i];
                if (a.Start + delta != b.Start || a.Length != b.Length || a.Kind != b.Kind || a.Value != b.Value) return false;
                if (a.Kind == MarkdownInlineKind.Code || a.Value == MarkdownDocumentLayout.CodePadding)
                {
                    // Typing on a distant row changes the span length but not
                    // this row's rounded ends or its preview/editing state.
                    if ((a.RevealStart >= old.LayoutOffset) != (b.RevealStart >= next.LayoutOffset) ||
                        (a.RevealStart + a.RevealLength <= old.LayoutEnd) != (b.RevealStart + b.RevealLength <= next.LayoutEnd))
                        return false;
                    var prior = previousLine == null ? -1 : previousLine.LayoutOffset + previousColumn;
                    if (Reveals(old.LayoutOffset, old.LayoutEnd, a, prior) != Reveals(next.LayoutOffset, next.LayoutEnd, b, caret))
                        return false;
                }
                else if (a.IsReplacement &&
                    Reveals(old.LayoutOffset, old.LayoutEnd, a, oldCaret) != Reveals(next.LayoutOffset, next.LayoutEnd, b, caret)) return false;
            }
            return true;
        }

        private LineDecoration? LineAt(int caret) => caret < 0 ? null : _lines.GetValueOrDefault(_document.GetLineByOffset(caret));

        internal bool OpenLink(Point point)
        {
            if (!Current || point.X < 0 || point.X >= _view.ActualWidth ||
                _view.GetPosition(point + _view.ScrollOffset) is not { } position) return false;
            if (PreviewFootnote(point)) return true;
            var line = _document.GetLineByNumber(position.Line);
            if (!_lines.TryGetValue(line, out var info))
                return FollowReference(MarkdownMathNotation.ReferenceKey(_document.GetText(line), position.Column - 1));
            var offset = info.LayoutOffset + position.Column - 1;
            foreach (var style in info.Inlines)
            {
                if (style.Kind == MarkdownInlineKind.Math && offset >= style.Start && offset <= style.End &&
                    MarkdownMathNotation.ReferenceKey(_document.GetText(style.Start + info.OffsetDelta, style.Length)) is { } key)
                {
                    return FollowReference(key);
                }
                if (style.Kind == MarkdownInlineKind.Code && offset >= style.Start && offset <= style.End) return false;
                if (style.Kind != MarkdownInlineKind.Link || offset > style.End) continue;
                if (offset <= style.Start)
                {
                    // A mouse message addresses a whole device pixel. AvalonEdit
                    // may return the hidden bracket or first letter for that pixel.
                    if (offset < style.Start && (style.RevealStart != offset || Reveals(info, style, _caret))) continue;
                    var left = _view.GetVisualPosition(new ICSharpCode.AvalonEdit.TextViewPosition(
                        line.LineNumber, style.Start - info.LayoutOffset + 1), VisualYPosition.LineMiddle) - _view.ScrollOffset;
                    if ((left.X - point.X) * VisualTreeHelper.GetDpi(_view).DpiScaleX >= 1) continue;
                }
                if (string.IsNullOrWhiteSpace(style.Value)) return false;
                if (!Uri.TryCreate(style.Value, UriKind.Absolute, out var uri))
                {
                    _editor.MarkdownLinkRequested?.Invoke(style.Value);
                    return true;
                }
                if (uri.Scheme is not ("https" or "http" or "mailto")) return false;
                try { Process.Start(new ProcessStartInfo(uri.AbsoluteUri) { UseShellExecute = true }); }
                catch (Exception ex) when (ex is Win32Exception or InvalidOperationException) { _editor.ToolTip = "无法打开链接：" + uri.AbsoluteUri; }
                return true;
            }
            return !info.Code && info.Rich == null &&
                FollowReference(MarkdownMathNotation.ReferenceKey(_document.GetText(line), position.Column - 1));
        }

        private bool FollowReference(string? key)
        {
            if (key == null) return false;
            var target = MarkdownMathNotation.FindEquation(_document.Text, key);
            if (target == 0) return false;
            _editor.TextArea.Focus();
            _editor.ScrollToLine(target);
            return true;
        }

        internal void RefreshBlockAccess()
        {
            RefreshFormulaTip(_caretLine, _caret);
            // Cover both mounted and cached controls. Newly materialized blocks
            // also inherit the current access state in RenderRich.
            foreach (var line in _lines.Values)
            {
                if (line.Rich is not { } block || block.First != line.Line ||
                    block.Preview is not { } preview || !preview.TryGetTarget(out var frame)) continue;
                if (frame.Child is MarkdownCodeEditor code) code.Body.IsReadOnly = _editor.IsReadOnly;
                else if ((frame.Child as MarkdownTableEditor ?? (frame.Child as ScrollViewer)?.Content as MarkdownTableEditor) is { } table)
                    table.SetReadOnly(_editor.IsReadOnly);
            }
        }

        internal void MoveCaret(int caret)
        {
            if (!Current) return;
            if (_softRow is { } row && (row.IsDeleted || caret >= 0 && (caret < row.Offset || caret > row.EndOffset)))
            {
                var redraw = !row.IsDeleted && _softDepth > 0 && PendingSoftRow(row);
                _softRow = null;
                if (redraw) _view.Redraw(row);
            }
            if (caret >= 0 && _editor.SelectionLength == 0 && !_editor.HasMultipleCarets)
                caret = SnapParagraphCaret(caret);
            if (_pendingFenceHeader is { IsDeleted: false } header &&
                (caret < header.Offset || caret > header.EndOffset))
            {
                Reparse();
                return;
            }
            var before = _caretLine;
            var after = LineAt(caret);
            var oldCaret = _caret;
            _caretColumn = after == null ? 0 : caret - after.Line.Offset;
            RefreshFormulaTip(after, caret);
            if (oldCaret == caret) return;
            if (before != null && (before.PictureEdge != PictureEdge.None || before == after && before.InlinePreviews != null))
                MovePictureEdge(before, oldCaret, before == after ? caret : -1);
            _caret = caret;
            _caretLine = after;
            var previousBlock = before?.Rich is { RevealOnCaret: true } ? before.Rich : null;
            var currentBlock = after?.Rich is { RevealOnCaret: true } ? after.Rich : null;
            if (previousBlock != currentBlock)
            {
                SetCollapsed(previousBlock, true);
                SetCollapsed(currentBlock, false);
            }
            if (_spanningMath is { Count: > 0 })
            {
                // Both rows may index the same formula. Only the old row
                // can close it and only the destination can open it.
                UpdateFormulaFolds(before, oldCaret, caret, reveal: false);
                UpdateFormulaFolds(after, caret, oldCaret, reveal: true);
            }
            RedrawCaretChange(before, oldCaret, caret);
            if (after != before && (after?.Rich is null || after.Rich != before?.Rich)) RedrawCaretChange(after, oldCaret, caret);
        }

        private void UpdateFormulaFolds(LineDecoration? line, int inside, int outside, bool reveal)
        {
            if (line == null) return;
            foreach (var item in line.Inlines)
            {
                if (item.Kind != MarkdownInlineKind.Math ||
                    item.Start >= line.LayoutOffset && item.End <= line.LayoutEnd) continue;
                if (!Reveals(line, item, inside) || Reveals(line, item, outside)) continue;
                var first = _document.GetLineByOffset(item.Start + line.OffsetDelta);
                var last = _document.GetLineByOffset(item.End + line.OffsetDelta);
                if (reveal)
                {
                    if (_collapsed.Remove((first, last), out var section)) section.Uncollapse();
                }
                else _collapsed.Add((first, last), _view.CollapseLines(first.NextLine, last));
                _view.Redraw(first.Offset, last.EndOffset - first.Offset);
            }
        }

        private void RedrawCaretChange(LineDecoration? line, int oldCaret, int caret)
        {
            if (line is null) return;
            if (line.Rich is { } rich)
            {
                if (rich.RevealOnCaret && !rich.AlwaysShowSource && rich.Contains(oldCaret) != rich.Contains(caret))
                    _view.Redraw(rich.First.Offset, rich.Last.EndOffset - rich.First.Offset);
            }
            else
            {
                int start = line.LayoutEnd, end = line.LayoutOffset;
                foreach (var item in line.Inlines)
                {
                    if ((!item.IsReplacement && item.Kind is not (MarkdownInlineKind.Link or MarkdownInlineKind.Code)) ||
                        Reveals(line, item, oldCaret) == Reveals(line, item, caret)) continue;
                    // Entering a continuation row can expose both distant delimiters.
                    var code = item.Kind == MarkdownInlineKind.Code || item.Value == MarkdownDocumentLayout.CodePadding;
                    start = Math.Min(start, code ? item.RevealStart : line.LayoutOffset);
                    end = Math.Max(end, code ? item.RevealStart + item.RevealLength : line.LayoutEnd);
                }
                if (end > start) _view.Redraw(start + line.OffsetDelta, end - start);
            }
        }

        private void SetCollapsed(RichBlock? block, bool collapse)
        {
            if (block is null || block.First == block.Last || collapse && block.AlwaysShowSource) return;
            var key = (block.First, block.Last);
            if (collapse) _collapsed[key] = _view.CollapseLines(block.First.NextLine, block.Last);
            else if (_collapsed.Remove(key, out var section)) section.Uncollapse();
        }

        private void ClearCollapsed()
        {
            foreach (var section in _collapsed.Values) section.Uncollapse();
            _collapsed.Clear();
        }

        private static bool Reveals(LineDecoration line, MarkdownInlineDecoration item, int caret) =>
            Reveals(line.LayoutOffset, line.LayoutEnd, item, caret < 0 ? -1 : caret - line.OffsetDelta) ||
            item.Kind == MarkdownInlineKind.Image &&
                (line.PictureEdge is not (PictureEdge.None or PictureEdge.JustExited) && caret == item.End + line.OffsetDelta ||
                 line.HasBrokenImage && PictureError(line.InlinePreviews?.GetValueOrDefault(item.Start - line.LayoutOffset)));

        private static bool PictureError(WeakReference<Border>? preview) =>
            preview?.TryGetTarget(out var box) == true && box is MarkdownObjectBorder { PictureError: true };

        private static bool Reveals(int start, int end, MarkdownInlineDecoration item, int caret) =>
            item.Kind == MarkdownInlineKind.Image ? caret > item.Start && caret < item.End :
            item is { Kind: MarkdownInlineKind.Marker, Value: MarkdownDocumentLayout.ListIndent } ? false :
            item.RevealStart >= 0 ? caret >= item.RevealStart && caret <= item.RevealStart + item.RevealLength
                : caret >= start && caret <= end;

        private double VisualSize => AiChatTypography.FontSize;

        private double PreviewWidth => Math.Max(60, _editor.ActualWidth - _editor.Padding.Left - _editor.Padding.Right - 24);

        private void PrepareBlock(RichBlock block)
        {
            if (block.Decoration.Kind == MarkdownBlockKind.Image)
            {
                if (_pictureProbe.IsCompleted && block.PictureSize == null &&
                    MarkdownView.TryResolveImage(block.Decoration.Value, Path.GetDirectoryName(_editor.CurrentFilePath), true, out var uri, out _))
                    _pictureProbe = PreparePictureAsync(block, uri);
                return;
            }
            if (block.Decoration.Kind == MarkdownBlockKind.Table)
            {
                if (block.Preview?.TryGetTarget(out _) != true)
                    _pendingTable ??= new PendingTable(block);
            }
            else
            {
                if (_preparedLanguages is not { Count: >= 16 } && block.Decoration.Value is { Length: > 0 and <= 32 } token &&
                    (_preparedLanguages ??= new(StringComparer.OrdinalIgnoreCase)).Add(token))
                    MarkdownCodeEditor.PrepareLanguage(token, block.Source);
                if (block.Source.Length <= BackgroundParseThreshold && block.Preview?.TryGetTarget(out _) != true)
                {
                    if (MarkdownCodeEditor.NeedsTabLayout(block.Source))
                        MarkdownCodeEditor.PrepareTabLayout(SourceFace, _editor.FontSize);
                    // More than one opening row can enter the look-ahead range
                    // before the first prepared block is actually on screen.
                    ref var slot = ref _pendingCode;
                    int queued = 0;
                    while (slot != null)
                    {
                        queued++;
                        slot = ref slot.Next;
                    }
                    slot = new PendingCode(block);
                    // Twelve source rows hold at most six pairs of delimiters.
                    // Bound the queue even when input outruns the dispatcher.
                    if (queued >= 6) _pendingCode = _pendingCode!.Next;
                }
            }
        }

        private Task _pictureProbe = Task.CompletedTask;

        // Only probe one nearby image at a time. Direct jumps and edits can
        // render immediately without waiting for metadata or reusing stale sizes.
        private async Task PreparePictureAsync(RichBlock block, Uri uri)
        {
            var size = await Task.Run(() => MarkdownPicture.ReadDimensions(uri));
            if (size != null && block.PictureSize == null && _attached && Current && !block.First.IsDeleted &&
                _lines.GetValueOrDefault(block.First)?.Rich == block)
                block.PictureSize = size;
        }

        private sealed class PendingCode(RichBlock block)
        {
            internal readonly RichBlock Block = block;
            internal MarkdownCodeEditor? Editor;
            internal PendingCode? Next;
            internal int Rows;
        }

        private sealed class PendingTable(RichBlock block)
        {
            internal readonly RichBlock Block = block;
            internal FrameworkElement? Frame;
            internal bool Measured;
        }

        private PendingTable? _pendingTable;
        private PendingCode? _pendingCode;
        private DispatcherOperation? _blockMeasure;
        private long _gestureStarted;

        // Do at most one stage after a layout pass. Normal rendering still
        // handles direct jumps and previews that were collected before use.
        private void ScheduleBlockMeasure()
        {
            var started = _gestureStarted;
            _gestureStarted = 0;
            if ((_pendingCode == null && _pendingTable == null) || _blockMeasure != null) return;
            _blockMeasure = _view.Dispatcher.InvokeAsync(MeasureBlockBatch, DispatcherPriority.Background);
            _batchStarted = started;
        }

        private long _batchStarted;

        private bool IsApproaching(RichBlock block)
        {
            if (!_attached || !Current || !_view.IsVisible || !_view.VisualLinesValid ||
                _view.VisualLines.Count == 0 || block.First.IsDeleted ||
                _lines.GetValueOrDefault(block.First)?.Rich != block) return false;
            var distance = block.First.LineNumber - _view.VisualLines[^1].LastDocumentLine.LineNumber;
            return distance is > 0 and <= 12;
        }

        private void MeasureBlockBatch()
        {
            _blockMeasure = null;
            if (_pendingTable != null && !IsApproaching(_pendingTable.Block)) _pendingTable = null;
            ref var slot = ref _pendingCode;
            while (slot is { } item)
            {
                if (!IsApproaching(item.Block)) slot = item.Next;
                else slot = ref item.Next;
            }
            // Avoid adding speculative layout to an already expensive scroll event.
            if (_batchStarted != 0 && Stopwatch.GetElapsedTime(_batchStarted).TotalMilliseconds >= 5) return;
            if (_pendingTable is { } table)
            {
                PrepareTableLayout(table);
                return;
            }
            slot = ref _pendingCode;
            while (slot?.Editor is { } ready && slot.Rows >= Math.Min(ready.Body.Document.LineCount, 32))
                slot = ref slot.Next;
            if (slot is not { } pending) return;
            var block = pending.Block;
            if (pending.Editor == null)
            {
                if (RenderRich(block) is Border { Child: MarkdownCodeEditor code })
                {
                    pending.Editor = code;
                    // Initialize the text view separately from the first batch of code rows.
                    if (_batchStarted == 0 || Stopwatch.GetElapsedTime(_batchStarted).TotalMilliseconds < 5)
                        code.Measure(new Size(code.Width, code.Body.TextArea.TextView.DefaultLineHeight));
                }
                else slot = pending.Next;
                return;
            }
            var editor = pending.Editor;
            var limit = Math.Min(editor.Body.Document.LineCount, 32);
            pending.Rows = Math.Min(limit, pending.Rows == 0 ? 3 : pending.Rows + 7);
            editor.Measure(new Size(editor.Width, pending.Rows * editor.Body.TextArea.TextView.DefaultLineHeight));
        }

        // Share one idle slot with code. Creation, measurement and arrangement
        // each run on a separate viewport change, never on a repeating timer.
        private void PrepareTableLayout(PendingTable pending)
        {
            if (pending.Frame is not { } frame)
            {
                pending.Frame = RenderRich(pending.Block);
                return;
            }
            if (frame.Parent != null || VisualTreeHelper.GetParent(frame) != null || frame.MaxWidth != PreviewWidth)
            {
                _pendingTable = null;
                return;
            }
            if (!pending.Measured)
            {
                // Match the monitor before WPF shapes detached text. Otherwise
                // attaching the table at a different DPI invalidates its layout.
                VisualTreeHelper.SetRootDpi(frame, VisualTreeHelper.GetDpi(_view));
                frame.Measure(new Size(PreviewWidth, double.PositiveInfinity));
                pending.Measured = true;
                return;
            }
            if (frame.IsMeasureValid) frame.Arrange(new Rect(frame.DesiredSize));
            _pendingTable = null;
        }

        // Bound retention to recently visible small blocks. Lookup and
        // validation still use each block's own weak reference.
        private Border?[]? _recentCode, _recentTables;

        private static void Remember(Border?[] recent, Border frame)
        {
            int index = Array.IndexOf(recent, frame);
            if (index == 0) return;
            if (index < 0) index = recent.Length - 1;
            Array.Copy(recent, 0, recent, 1, index);
            recent[0] = frame;
        }

        private void RememberBlock(RichBlock block, Border frame)
        {
            if (block.Source.Length > 4096) return;
            if (block.Decoration.Kind == MarkdownBlockKind.Code && block.Last.LineNumber - block.First.LineNumber < 32)
                Remember(_recentCode ??= new Border?[12], frame);
            else if (block.Decoration.Kind == MarkdownBlockKind.Table && !block.Source.Contains("![", StringComparison.Ordinal) &&
                (frame.Child as MarkdownTableEditor ?? (frame.Child as ScrollViewer)?.Content as MarkdownTableEditor)
                    is { } table && table.RowDefinitions.Count * table.ColumnDefinitions.Count <= 32)
                Remember(_recentTables ??= new Border?[6], frame);
        }

        private Border? RecycleCode(RichBlock block)
        {
            // Keep the most recent half for immediate reversal. In the older
            // half prefer the oldest matching height. Changing the scroll
            // extent on reattachment can invalidate the whole outer view.
            var recent = _recentCode;
            if (recent == null || recent[^1] == null || block.Source.Length > 4096) return null;
            var rows = block.Last.LineNumber - block.First.LineNumber + 1;
            if (rows > 32) return null;
            for (var i = recent.Length - 1; i >= recent.Length / 2; i--)
            {
                if (recent[i] is not { IsLoaded: false, Parent: null, Child: MarkdownCodeEditor code } frame ||
                    code.Body.Document.LineCount != rows || !code.CanRecycle ||
                    VisualTreeHelper.GetParent(frame) != null || code.Anchor.IsDeleted ||
                    _lines.GetValueOrDefault(code.Anchor)?.Rich is not { } prior || prior == block ||
                    prior.Preview?.TryGetTarget(out var old) != true || old != frame ||
                    code.Body.IsReadOnly != _editor.IsReadOnly || code.Body.FontSize != _editor.FontSize ||
                    code.Body.FontFamily != _editor.FontFamily || code.Body.FontWeight != _editor.FontWeight)
                    continue;
                Array.Copy(recent, i + 1, recent, i, recent.Length - i - 1);
                recent[^1] = null;
                prior.Preview = null;
                code.Rebind(block.First, block.Source);
                return frame;
            }
            return null;
        }

        internal int CodeOffset(MarkdownCodeEditor code, int offset)
        {
            if (!Current || code.Anchor.IsDeleted ||
                _lines.GetValueOrDefault(code.Anchor)?.Rich is not { Decoration.Kind: MarkdownBlockKind.Code } live ||
                live.First != code.Anchor || live.Source != code.Body.Text) return -1;
            return live.First.Offset + (live.Decoration.Container?.Physical(offset) ?? offset);
        }

        private bool ReplaceCode(DocumentLine first, string source, int offset, int length, string value)
        {
            if (!_attached || !Current || _editor.IsReadOnly || first.IsDeleted ||
                _lines.GetValueOrDefault(first)?.Rich is not { Decoration.Kind: MarkdownBlockKind.Code } live ||
                live.First != first || live.Source != source) return false;
            if (live.Decoration.Container is { } container)
                (offset, length, value) = container.Map(offset, length, value);
            ChangeTable(() => _document.Replace(first.Offset + offset, length, value));
            return true;
        }

        private void LeaveCode(DocumentLine first, Key key)
        {
            if (!first.IsDeleted && _lines.GetValueOrDefault(first)?.Rich is { } block)
                LeaveBlock(block, key);
        }

        private double BlockIndent(MarkdownBlockDecoration decoration) =>
            decoration.Container is { } container
                ? _lineLayout.QuoteWidth(container.Quotes, container.ListedQuotes)
                    + VisualSize * 2 * container.ListDepth
                : decoration is { Kind: MarkdownBlockKind.Table or MarkdownBlockKind.Math or MarkdownBlockKind.Image, Level: > 0 }
                ? _lineLayout.Width(decoration.Level) : 0;

        internal void ResizeVisibleBlocks()
        {
            // AvalonEdit may have measured the new viewport before ActualWidth
            // changed. With constant padding there is no second layout pass.
            if (!_view.VisualLinesValid || !Current) return;
            var width = PreviewWidth;
            foreach (var line in _view.VisualLines)
            {
                var info = _lines.GetValueOrDefault(line.FirstDocumentLine);
                if (info?.InlinePreviews is { } previews)
                {
                    foreach (var (_, weak) in previews)
                        if (weak.TryGetTarget(out var box) && box.Child is MarkdownPicture && box.IsVisible)
                            SizeInlinePicture(box, info);
                }
                if (info?.Rich is not { } block ||
                    block.First != line.FirstDocumentLine || block.Preview is not { } preview || !preview.TryGetTarget(out var frame) ||
                    !frame.IsVisible || frame.MaxWidth == Math.Max(60, width - BlockIndent(block.Decoration))) continue;
                RenderRich(block);
            }
        }

        private FrameworkElement RenderRich(RichBlock block)
        {
            var decoration = block.Decoration;
            var indent = BlockIndent(decoration);
            var width = Math.Max(60, PreviewWidth - indent);
            // The source line already indents its wrapped preview while editing.
            var previewLeft = indent > 0 && !block.RevealedAt(_caretLine?.Rich) ? indent : 0;
            if (block.Preview?.TryGetTarget(out var preview) == true)
            {
                if (decoration.Kind is MarkdownBlockKind.Math or MarkdownBlockKind.Image && preview.Margin.Left != previewLeft)
                    preview.Margin = new Thickness(previewLeft, 0, 0, 0);
                if (decoration.Kind == MarkdownBlockKind.Image)
                {
                    if (!block.ShowImageSource && preview.Width != width)
                        preview.Width = preview.MaxWidth = width;
                    return preview;
                }
                preview.MaxWidth = width;
                if (preview.Child is MarkdownCodeEditor code)
                {
                    code.Body.IsReadOnly = _editor.IsReadOnly;
                    if (code.Body.FontWeight != _editor.FontWeight) code.Body.FontWeight = _editor.FontWeight;
                    code.Width = width;
                    PadCode(preview, block, _lines);
                    code.Sync(block.Source);
                    return preview;
                }
                if ((preview.Child as MarkdownTableEditor ?? (preview.Child as ScrollViewer)?.Content as MarkdownTableEditor) is { } table)
                {
                    if (table.Source == block.Source || MarkdownTableLayout.Parse(block.Source) is { } model && UpdateTable(table, model))
                    {
                        table.SetReadOnly(_editor.IsReadOnly);
                        table.FitColumns(preview, width);
                        return preview;
                    }
                }
                else
                {
                    if (preview.Child is MarkdownView or Border or ChatFormulaHost or Grid && preview.Child is FrameworkElement sized) sized.Width = width;
                    return preview;
                }
            }
            if (decoration.Kind == MarkdownBlockKind.Code)
            {
                preview = RecycleCode(block);
                if (preview == null)
                {
                    var code = new MarkdownCodeEditor(_view, block.First, block.Source, _editor.FontFamily, _editor.FontWeight,
                        _editor.FontSize, _editor.IsReadOnly, ReplaceCode, UndoTable, LeaveCode);
                    preview = new Border { Child = code, CornerRadius = new CornerRadius(9) };
                    preview.SetResourceReference(Border.BackgroundProperty, "PanelBackground");
                }
                preview.MaxWidth = width;
                ((MarkdownCodeEditor)preview.Child).Width = width;
                PadCode(preview, block, _lines);
                block.Preview = new(preview);
                return preview;
            }
            if (decoration.Kind == MarkdownBlockKind.Table && MarkdownTableLayout.Parse(block.Source) is { } layout)
            {
                var table = new MarkdownTableEditor(layout, width, ReadingFont, VisualSize, SourceFace, _editor.FontSize, Path.GetDirectoryName(_editor.CurrentFilePath),
                    (source, edits, next) => ReplaceTableCells(block, source, edits, next), UndoTable, (key, control) => LeaveBlock(block, key, control),
                    (source, change) => RestructureTable(block, source, change))
                {
                    HostEditor = _editor,
                    AnnotationOffset = (source, offset) =>
                    {
                        if (!_attached || !Current || block.First.IsDeleted ||
                            _lines.GetValueOrDefault(block.First)?.Rich is not { } live || live.Source != source) return -1;
                        return TableOffset(live, offset);
                    },
                    CutWholeTable = (source, copy) => CutTable(block, source, copy),
                    DragWholeTable = (source, e) => BeginTableMove(block, source, e),
                    AdjacentProse = before => SelectTableProse(block, before)
                };
                preview = new Border { MaxWidth = width, Focusable = false, Margin = new Thickness(indent, 0, 0, 0),
                    Padding = new Thickness(0, block.First.PreviousLine is { Length: 0 } ||
                        indent > 0 && block.First.PreviousLine is { } previous &&
                        _lines.GetValueOrDefault(previous)?.QuotePrefix == previous.Length ? 12 : 28, 0, 0) };
                table.SetReadOnly(_editor.IsReadOnly);
                table.FitColumns(preview, width);
                block.Preview = new(preview);
                return preview;
            }
            FrameworkElement content = decoration.Kind switch
            {
                MarkdownBlockKind.Math => DisplayFormula(decoration, width),
                MarkdownBlockKind.ThematicBreak => new Border { Background = Brush("Guide"), Height = 1, Width = width, Margin = new Thickness(0, 8, 0, 8) },
                MarkdownBlockKind.Image => DocumentPicture(block.Source, decoration.Value, block.PictureSize ??= new()),
                _ => new MarkdownView
                {
                    FontFamily = ReadingFont, FontSize = VisualSize, Width = width,
                    Padding = new Thickness(0), Margin = new Thickness(0), LocalImagesOnly = true,
                    IsHitTestVisible = false, Focusable = false,
                    ImageBaseDirectory = Path.GetDirectoryName(_editor.CurrentFilePath), Markdown = block.Source
                }
            };
            preview = decoration.Kind == MarkdownBlockKind.Math && block.First.NextLine is { } body
                ? EditableObject(content, body, decoration.Container?.PrefixAt(1) ?? _lines.GetValueOrDefault(body)?.QuotePrefix ?? 0, width)
                : EditableObject(content, block.First, decoration.Container?.PrefixAt(0) ?? decoration.Start - block.LayoutStart, width);
            if (previewLeft > 0) preview.Margin = new Thickness(previewLeft, 0, 0, 0);
            if (decoration.Kind == MarkdownBlockKind.Image)
            {
                if (!block.ShowImageSource) preview.Width = width;
                content.HorizontalAlignment = HorizontalAlignment.Center;
            }
            block.Preview = new(preview);
            return preview;
        }

        private FrameworkElement DisplayFormula(MarkdownBlockDecoration block, double width)
        {
            var host = new ChatFormulaHost(Formula(block.Value!, true));
            if (block.EquationTag is not { } number) { host.Width = width; return host; }
            var row = new Grid { Width = width };
            row.ColumnDefinitions.Add(new ColumnDefinition());
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var label = new TextBlock
            {
                Text = "(" + number + ")", FontFamily = new FontFamily("Cambria Math, Cambria"),
                FontWeight = FontWeights.Normal, FontSize = VisualSize, Margin = new Thickness(12, 0, 0, 0),
                VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis
            };
            label.SetResourceReference(TextBlock.ForegroundProperty, "EditorForeground");
            label.SetBinding(MaxWidthProperty, new System.Windows.Data.Binding("ActualWidth") { Source = row });
            Grid.SetColumn(label, 1);
            row.Children.Add(host);
            row.Children.Add(label);
            return row;
        }

        private static bool UpdateTable(MarkdownTableEditor table, MarkdownTableLayout layout)
        {
            if (!table.CanReuse(layout)) return false;
            table.UpdateLayoutSource(layout);
            return true;
        }

        // Leaving a block can put the outer caret on a file edge or between
        // two embedded blocks. Keep any new prose outside both blocks.
        internal bool TryInsertOutsideBlock(string text, int? caretInText = null)
        {
            var offset = _editor.CaretOffset;
            if (_listExit != null && TryWriteAfterList(offset, text, caretInText)) return true;
            var interior = offset != 0 && offset != _document.TextLength;
            if (interior && _document.GetCharAt(offset - 1) is not ('\r' or '\n') &&
                _document.GetCharAt(offset) is not ('\r' or '\n')) return false;
            if (!Current || _editor.IsReadOnly || _editor.HasMultipleCarets || _editor.SelectionLength != 0 ||
                !_editor.TextArea.IsKeyboardFocused || !_editor.CanReplaceRange(offset, 0, true)) return false;
            var line = _document.GetLineByOffset(offset);
            if (_lines.GetValueOrDefault(line)?.Rich is not { RevealOnCaret: false } block)
                return InsertBesideFence(line, text, caretInText);
            var before = offset == block.First.Offset;
            if (!before && offset != block.Last.EndOffset) return false;
            var newline = TextUtilities.GetNewLineFromDocument(_document, line.LineNumber);
            var value = text.ReplaceLineEndings(newline);
            // Count line breaks already present on the pasted edge.
            var separator = newline + newline;
            if (before ? value.EndsWith(separator, StringComparison.Ordinal) : value.StartsWith(separator, StringComparison.Ordinal))
                separator = "";
            else if (before ? value.EndsWith(newline, StringComparison.Ordinal) : value.StartsWith(newline, StringComparison.Ordinal))
                separator = newline;
            _document.Insert(offset, before ? value + separator : separator + value);
            _editor.CaretOffset = offset + (before ? 0 : separator.Length) + (caretInText ?? value.Length);
            if (!before && Current && !block.First.IsDeleted)
            {
                // Retire the virtual row before measuring the actual paragraph.
                _view.GetOrConstructVisualLine(block.First);
                _view.MakeVisible(_editor.TextArea.Caret.CalculateCaretRectangle());
            }
            else _editor.TextArea.Caret.BringCaretToView();
            return true;
        }

        internal bool TrySplitParagraph()
        {
            if (_editor.IsReadOnly || _editor.HasMultipleCarets) return false;
            var length = _editor.SelectionLength;
            var offset = length == 0 ? _editor.CaretOffset : _editor.SelectionStart;
            var line = _document.GetLineByOffset(offset);
            var info = _lines.GetValueOrDefault(line);
            if (line.Length == 0 || info is { Code: true } or { Rich: not null } or { QuoteDepth: > 0 })
                return false;
            // Replacing a selection can remove entire inline objects. Only
            // pairing typed punctuation requires an uninterrupted prose run.
            if (length != 0 && (!Current || offset + length > line.EndOffset ||
                info is { ListDepth: > 0 } or { Heading: > 0 } || _editor.TextArea.Selection is RectangleSelection ||
                offset < ProseStart(line) || !_editor.CanReplaceRange(offset, length, true))) return false;
            var text = _document.GetText(line);
            if (string.IsNullOrWhiteSpace(text) || text.StartsWith("    ", StringComparison.Ordinal) ||
                System.Text.RegularExpressions.Regex.IsMatch(text, @"^\s*(?:>|[-+*]\s|\d+[.)]\s|~~~|\x60\x60\x60)")) return false;
            if (info != null && Current)
            {
                var from = offset - info.OffsetDelta;
                foreach (var span in info.Inlines)
                {
                    if (span.Start > from) break;
                    if (span.End >= from + length && span.Kind is MarkdownInlineKind.Bold or MarkdownInlineKind.Italic
                        or MarkdownInlineKind.Strike or MarkdownInlineKind.Underline)
                        return SplitInlineSpan(info, span, from, from + length, 0);
                }
            }
            var newline = TextUtilities.GetNewLineFromDocument(_document, line.LineNumber);
            // A run already bounded by two separators needs just one extra
            // source line to create one more editable paragraph.
            var atEnd = offset + length == line.EndOffset && line.NextLine is { NextLine: { } second } first &&
                Blank(first) && Blank(second);
            var atStart = offset == line.Offset && line.PreviousLine is { PreviousLine: { } prior } last &&
                Blank(last) && Blank(prior);
            _document.Replace(offset, length, atEnd || atStart ? newline : newline + newline);
            if (length != 0) _editor.TextArea.ClearSelection();
            _editor.CaretOffset = atEnd ? line.NextLine!.NextLine!.Offset :
                offset + (atStart ? 1 : 2) * newline.Length;
            _editor.TextArea.Caret.BringCaretToView();
            return true;
        }

        private void PadCode(Border frame, RichBlock block, Dictionary<DocumentLine, LineDecoration> lines)
        {
            static bool IsCode(DocumentLine? row, Dictionary<DocumentLine, LineDecoration> map) =>
                row != null && map.GetValueOrDefault(row)?.Rich?.Decoration.Kind == MarkdownBlockKind.Code;

            // Share one blank separator between both frames. With no blank row,
            // leave a narrow gap below the closing delimiter without moving it.
            var prior = block.First.PreviousLine;
            var next = block.Last.NextLine;
            bool Separator(DocumentLine row) => row.Length == 0 ||
                block.Decoration.Container is { Quotes: > 0 } && lines.GetValueOrDefault(row)?.QuotePrefix == row.Length;
            var top = prior == null || !Separator(prior) ? 0 : IsCode(prior.PreviousLine, lines) ? 4 : 7;
            var bottom = next == null || !Separator(next) ? 0 : IsCode(next.NextLine, lines) ? 4 : 7;
            var gap = bottom > 0 ? 0 : IsCode(next, lines) ? 4 : 2;
            var margin = new Thickness(BlockIndent(block.Decoration), -top, 0, gap - bottom);
            if (frame.Margin == margin) return;
            frame.Margin = margin;
            frame.Padding = new Thickness(0, top, 0, bottom);
            if (frame.Child is MarkdownCodeEditor editor) editor.Margin = new Thickness(0, 0, 0, -gap);
        }

        internal bool TryInsertFence()
        {
            if (_editor.IsReadOnly || _editor.SelectionLength != 0 || _editor.HasMultipleCarets) return false;
            var offset = _editor.CaretOffset;
            var line = _document.GetLineByOffset(offset);
            // A newly typed opener may sit directly before an existing paragraph.
            // Split only a draft here, never an arbitrary line in a loaded file.
            bool split = offset != line.EndOffset;
            bool draft = line == _typedFence || _fenceGuards?.ContainsKey(line) == true;
            if (line.Length < 3 || (split && !draft)) return false;
            var first = _document.GetCharAt(line.Offset);
            if (first is not ('`' or '~') && !IsContainerStart(first)) return false;
            var header = _document.GetText(line.Offset, offset - line.Offset);
            var marker = line.Offset + MarkdownBlockContainer.PrefixLength(header);
            if (offset - marker < 3 || _document.GetCharAt(marker) is not ('`' or '~')) return false;
            // Validate the current keystroke, including its container context. For a
            // new opener the later blocks cannot supply its closing delimiter.
            var source = draft ? _document.GetText(0, offset) : _document.Text;
            if (_fenceGuards != null) source = MaskDrafts(source, FenceDrafts(), line.Offset);
            var blocks = Markdig.Markdown.Parse(source, MarkdownDocumentLayout.Pipeline);
            Markdig.Syntax.FencedCodeBlock? Find(Markdig.Syntax.ContainerBlock parent)
            {
                foreach (var child in parent)
                {
                    if (child.Span.Start > marker) break;
                    if (child.Span.End < marker) continue;
                    if (child is Markdig.Syntax.FencedCodeBlock f && f.Span.Start == marker) return f;
                    if (child is Markdig.Syntax.ContainerBlock nested && Find(nested) is { } match) return match;
                }
                return null;
            }
            var fence = Find(blocks);
            if (fence is not { ClosingFencedCharCount: 0, OpeningFencedCharCount: >= 3 }) return false;
            var newline = TextUtilities.GetNewLineFromDocument(_document, line.LineNumber);
            var indent = MarkdownBlockContainer.Continue(header.AsSpan(0, marker - line.Offset));
            var continuation = fence.Parent is Markdig.Syntax.MarkdownDocument ? "" : indent;
            var suffix = newline + continuation + newline + indent + new string(fence.FencedChar, fence.OpeningFencedCharCount);
            if (split) suffix += newline + continuation;
            ChangeTable(() => _document.Insert(offset, suffix));
            FocusInsertedBlock(line.Offset, preview =>
            {
                if (preview?.Child is MarkdownCodeEditor code)
                {
                    code.Body.CaretOffset = code.Body.Document.GetLineByNumber(2).Offset;
                    code.Body.TextArea.Focus();
                }
            });
            return true;
        }

        internal bool TryListBlockEnter()
        {
            if (!Current || _editor.IsReadOnly || _editor.SelectionLength != 0 || _editor.HasMultipleCarets) return false;
            var offset = _editor.CaretOffset;
            var line = _document.GetLineByOffset(offset);
            var info = _lines.GetValueOrDefault(line);
            if (info?.Rich is { Decoration.Kind: MarkdownBlockKind.Math, Decoration.Container: { } container } math &&
                (line != math.Last || offset < line.EndOffset))
            {
                var insert = TextUtilities.GetNewLineFromDocument(_document, line.LineNumber) + container.Continuation;
                _document.Insert(offset, insert);
                _editor.CaretOffset = offset + insert.Length;
                return true;
            }
            if (info is not { ListDepth: > 0, Rich: null, Code: false }) return false;
            var text = _document.GetText(line);
            var length = MarkdownBlockContainer.PrefixLength(text);
            if (length == 0) return false;
            return _editor.TryCompleteMarkdownDisplay(length) ||
                text.AsSpan(length).StartsWith("|") && TryInsertTable(Key.Enter, ModifierKeys.None);
        }

        internal bool TryInsertTable(Key key, ModifierKeys modifiers)
        {
            var dialog = key == Key.T && modifiers == ModifierKeys.Control;
            if (!dialog && (key != Key.Enter || modifiers != ModifierKeys.None)) return false;
            if (!Current || _editor.IsReadOnly || _editor.SelectionLength != 0) return false;
            var offset = _editor.CaretOffset;
            var line = _document.GetLineByOffset(offset);
            var info = _lines.GetValueOrDefault(line);
            if (info is { Code: true } or { Rich: not null }) return false;
            var newline = TextUtilities.GetNewLineFromDocument(_document, line.LineNumber);
            var prefixLength = info is { ListDepth: > 0 }
                ? MarkdownBlockContainer.PrefixLength(_document.GetText(line)) : info?.QuotePrefix ?? 0;
            if (!dialog)
            {
                if (offset != line.EndOffset || line.Length - prefixLength < 3 ||
                    _document.GetCharAt(line.Offset + prefixLength) != '|') return false;
                var header = _document.GetText(line.Offset + prefixLength, line.Length - prefixLength);
                if (!header.EndsWith('|')) return false;
                var count = 0;
                var escaped = false;
                foreach (var ch in header)
                {
                    if (ch == '|' && !escaped) count++;
                    escaped = ch == '\\' && !escaped;
                }
                if (--count < 1) return false;
                var blank = MarkdownTableLayout.EmptyTable(2, count, newline);
                var markdown = header + blank[blank.IndexOf(newline, StringComparison.Ordinal)..];
                if (MarkdownTableLayout.Parse(markdown) is not { } layout || layout.Columns.Count != count ||
                    layout.Rows[0].SourceCellCount != count) return false;
                if (prefixLength > 0)
                {
                    var marker = _document.GetText(line.Offset, prefixLength);
                    markdown = marker + markdown.Replace(newline, newline + MarkdownBlockContainer.Continue(marker));
                }
                ApplyTableChange(line.Offset, line.Length, new(markdown, 1, 0));
                return true;
            }
            var version = _document.Version;
            if (TableSizeWindow.Choose(_editor) is { } size && _attached && _document.Version == version)
            {
                var prefix = offset == line.Offset ? "" : newline + newline;
                var suffix = offset == line.EndOffset ? "" : newline + newline;
                var table = MarkdownTableLayout.EmptyTable(size.Rows, size.Columns, newline);
                if (prefixLength > 0 && offset >= line.Offset + prefixLength)
                {
                    var marker = MarkdownBlockContainer.Continue(_document.GetText(line.Offset, prefixLength));
                    var separator = newline + marker.TrimEnd() + newline;
                    prefix = offset == line.Offset + prefixLength ? "" : separator + marker;
                    if (suffix.Length > 0) suffix = separator + marker;
                    table = table.Replace(newline, newline + marker);
                }
                ApplyTableChange(offset, 0, new(prefix + table + suffix, 0, 0), prefix.Length);
            }
            return true;
        }

        // The native selection also paints the inline table's bounding box.
        // Paint only the two prose fragments here. Cells own their highlights.
        private sealed class TableProseHighlight(Brush tint) : IBackgroundRenderer
        {
            public KnownLayer Layer => KnownLayer.Selection;
            internal readonly TextSegment First = new(), Last = new();

            public void Draw(TextView view, DrawingContext context)
            {
                if (!view.VisualLinesValid) return;
                Paint(First);
                Paint(Last);
                void Paint(TextSegment part)
                {
                    if (part.Length == 0) return;
                    foreach (var rect in BackgroundGeometryBuilder.GetRectsForSegment(view, part, false))
                        context.DrawRoundedRectangle(tint, null, rect, 2, 2);
                }
            }
        }

        private DocumentLine? TableNeighbor(DocumentLine line, bool back)
        {
            var next = AdjacentLine(line, back);
            if (next is { Length: > 0 } && _lines.GetValueOrDefault(next) is { QuoteDepth: > 0 } info &&
                info.QuotePrefix == next.Length)
                return back ? next.PreviousLine : next.NextLine;
            return next;
        }

        private int ProseStart(DocumentLine line)
        {
            var info = _lines.GetValueOrDefault(line);
            if (info is { ListDepth: > 0 })
                foreach (var item in info.Inlines)
                    if (item.Start == info.LayoutOffset + info.QuotePrefix && item.Kind is MarkdownInlineKind.Marker or MarkdownInlineKind.Task)
                        return line.Offset + info.QuotePrefix + item.Length;
            return line.Offset + (info?.QuotePrefix ?? 0);
        }

        private MarkdownTableEditor.ProseSelection? SelectTableProse(RichBlock anchor, bool before)
        {
            if (!_attached || !Current || anchor.First.IsDeleted ||
                _lines.GetValueOrDefault(anchor.First)?.Rich is not { } block) return null;
            var line = TableNeighbor(before ? block.First : block.Last, before);
            if (line == null || !Ordinary(line)) return null;
            // The two sides can belong to different lists or quote levels.
            // Never include the prose marker in a selection that starts inside the table.
            var version = _document.Version;
            var start = ProseStart(line);
            var nested = block.Decoration.Level > 0 || start != line.Offset;
            var text = _document.GetText(start, line.EndOffset - start);
            if (text.Length == 0) return null;
            var edge = before ? line.EndOffset : start;
            var area = _editor.TextArea;
            ICSharpCode.AvalonEdit.Editing.Selection? owned = null;
            bool Valid() => _attached && Current && _document.Version == version;

            MarkdownTableEditor.ProseSelection? selection = null;
            bool Ordinary(DocumentLine? candidate) => candidate is { Length: > 0 } &&
                _lines.GetValueOrDefault(candidate) is not ({ Rich: not null } or { Code: true });

            void MoveToLine(DocumentLine target)
            {
                line = target;
                selection!.Start = start = line.Offset;
                selection.Text = text = _document.GetText(line);
            }

            DocumentLine? Reach(int number)
            {
                if (nested && number != line.LineNumber) return null;
                var candidate = line;
                bool up = number < line.LineNumber;
                while (candidate.LineNumber != number)
                {
                    var next = TableNeighbor(candidate, up);
                    if (next == null || !Ordinary(next) ||
                        (up ? next.LineNumber < number : next.LineNumber > number)) return null;
                    candidate = next;
                }
                return candidate;
            }

            bool Seek(int position)
            {
                if (!Valid() || (before ? position > edge : position < edge)) return false;
                if ((uint)(position - start) <= text.Length) return true;
                if (nested || Reach(_document.GetLineByOffset(position).LineNumber) is not { } target) return false;
                MoveToLine(target);
                return true;
            }

            int? Hit(MouseEventArgs e)
            {
                if (!Valid() || _view.GetPosition(e.GetPosition(_view) + _view.ScrollOffset) is not { } pos)
                    return null;
                var target = Reach(pos.Line);
                if (target == null)
                {
                    // Do not jump back into a cell while crossing paragraph whitespace.
                    if (_document.GetLineByNumber(pos.Line).Length != 0) return null;
                    return pos.Line < line.LineNumber ? 0 : text.Length;
                }
                if (!selection!.FromProse && target != line) MoveToLine(target);
                return Math.Clamp(target.Offset + pos.Column - 1, nested ? start : target.Offset, target.EndOffset) - start;
            }

            var background = area.SelectionBrush;
            var foreground = area.SelectionForeground;
            var tint = Brush("TextSelectionBackground");
            var ink = Brush("TextSelectionForeground");
            TableProseHighlight? spanning = null;
            void StopSpanning()
            {
                if (spanning == null) return;
                _view.BackgroundRenderers.Remove(spanning);
                spanning = null;
                if (ReferenceEquals(area.SelectionBrush, Brushes.Transparent)) area.SelectionBrush = tint;
            }

            void Highlight(int offset)
            {
                if (!Valid()) return;
                StopSpanning();
                var end = start + offset;
                // The first keyboard step crosses only the separator. Do not
                // invalidate the text layer until a prose glyph is selected.
                if (end == edge && owned == null) return;
                if (owned == null)
                {
                    area.SelectionBrush = tint;
                    area.SelectionForeground = ink;
                }
                area.Caret.Offset = end;
                area.Selection = ICSharpCode.AvalonEdit.Editing.Selection.Create(area, edge, end);
                owned = area.Selection;
                area.Caret.BringCaretToView();
            }

            void Clear()
            {
                StopSpanning();
                if (ReferenceEquals(area.Selection, owned)) area.ClearSelection();
                if (ReferenceEquals(area.SelectionBrush, tint)) area.SelectionBrush = background;
                if (ReferenceEquals(area.SelectionForeground, ink)) area.SelectionForeground = foreground;
            }

            void Collapse(int offset)
            {
                if (!Valid()) return;
                area.Focus();
                _editor.Select(start + offset, 0);
                area.Caret.BringCaretToView();
            }

            string ContinueParagraph(int from, string value)
            {
                if (!value.AsSpan().ContainsAny('\r', '\n')) return value;
                var first = _document.GetLineByOffset(from);
                var length = ProseStart(first) - first.Offset;
                if (length == 0 && !nested) return value;
                var prefix = length == 0 ? "" : MarkdownBlockContainer.Continue(_document.GetText(first.Offset, length));
                return value.ReplaceLineEndings(TextUtilities.GetNewLineFromDocument(_document, first.LineNumber) + prefix);
            }

            void Replace(int offset, TableChange change, string inserted)
            {
                if (!Valid() || _editor.IsReadOnly) return;
                int tableStart = block.First.Offset;
                int from = before ? start + offset : edge;
                inserted = ContinueParagraph(from, inserted);
                int count = Math.Abs(start + offset - edge);
                // When a whole paragraph disappears, keep just one separator
                // between the surviving blocks and leave extra blank lines alone.
                if (!nested && inserted.Length == 0 && before && offset == 0 &&
                    (line.PreviousLine == null || line.PreviousLine.Length == 0))
                {
                    var separator = block.First.PreviousLine;
                    if (separator is { Length: 0 } && separator.PreviousLine?.EndOffset == edge)
                        count = tableStart - from;
                }
                if (!nested && !before && offset == text.Length && line.NextLine is { Length: 0, NextLine: not null } gap)
                    count = gap.NextLine.Offset - from;
                var tableLength = block.Last.EndOffset - tableStart;
                var revised = change.Markdown == block.Source ? null :
                    block.Decoration.Level > 0 && change.Markdown.Length > 0 ? RestoreTablePrefixes(block, change.Markdown) : change.Markdown;
                area.Focus();
                area.ClearSelection();
                // Apply both parts from the end of the document, preserving
                // the separators and every cell outside the selected range.
                ChangeTable(() =>
                {
                    using var update = _document.RunUpdate();
                    if (before && revised != null)
                        _document.Replace(tableStart, tableLength, revised);
                    if (count > 0 || inserted.Length > 0) _document.Replace(from, count, inserted);
                    if (!before && revised != null)
                        _document.Replace(tableStart, tableLength, revised);
                });
                if (before) _editor.CaretOffset = from + inserted.Length;
                else FocusTableChange(tableStart, change);
            }

            void Retract(int offset, int endpoint, bool finish)
            {
                if (!Valid()) return;
                if (finish) area.Focus();
                else if (owned == null)
                {
                    area.SelectionBrush = tint;
                    area.SelectionForeground = ink;
                }
                if (!finish && (before ? start + endpoint > edge : start + endpoint < edge))
                {
                    int moving = start + endpoint;
                    var other = TableNeighbor(before ? block.Last : block.First, !before)!;
                    if (spanning == null)
                    {
                        spanning = new TableProseHighlight(tint);
                        area.SelectionBrush = Brushes.Transparent;
                        _view.BackgroundRenderers.Add(spanning);
                    }
                    spanning.First.StartOffset = Math.Min(start + offset, edge);
                    spanning.First.Length = Math.Abs(start + offset - edge);
                    spanning.Last.StartOffset = before ? ProseStart(other) : moving;
                    spanning.Last.Length = before ? moving - ProseStart(other) : other.EndOffset - moving;
                    _view.InvalidateLayer(KnownLayer.Selection);
                }
                else StopSpanning();
                area.Caret.Offset = start + endpoint;
                area.Selection = ICSharpCode.AvalonEdit.Editing.Selection.Create(area, start + offset, start + endpoint);
                if (!finish) owned = area.Selection;
                area.Caret.BringCaretToView();
            }

            void ReplaceAcross(int from, int to, string value)
            {
                if (!Valid() || _editor.IsReadOnly) return;
                area.Focus();
                area.ClearSelection();
                value = ContinueParagraph(from, value);
                _document.Replace(from, to - from, value);
                _editor.Select(from + value.Length, 0);
                area.Caret.BringCaretToView();
            }

            (double X, int? Offset) Vertical(MarkdownTableEditor table, MarkdownTableEditor.ProseSelection prose,
                double? tableX, bool up, bool entering)
            {
                if (!Valid()) return (0, null);
                var visual = _view.GetOrConstructVisualLine(line);
                int last = visual.TextLines.Count - 1;
                if (tableX == null)
                {
                    // A horizontal step or a mouse drag establishes a new preferred X.
                    var position = new ICSharpCode.AvalonEdit.TextViewPosition(_document.GetLocation(prose.Position));
                    var point = _view.GetVisualPosition(position, VisualYPosition.LineMiddle) - _view.ScrollOffset;
                    tableX = _view.TranslatePoint(point, table).X;
                    var current = visual.GetTextLine(visual.GetVisualColumn(prose.Position - line.Offset), false);
                    prose.Row = visual.TextLines.IndexOf(current);
                }
                int row = entering ? before ? last : 0 : prose.Row + (up ? -1 : 1);
                if (row < 0 || row > last)
                {
                    var next = TableNeighbor(line, up);
                    if (nested || next == null || !Ordinary(next)) return (tableX.Value, null);
                    MoveToLine(next);
                    visual = _view.GetOrConstructVisualLine(next);
                    row = up ? visual.TextLines.Count - 1 : 0;
                }
                prose.Row = row;
                double x = table.TranslatePoint(new Point(tableX.Value, 0), _view).X + _view.ScrollOffset.X;
                int column = visual.GetVisualColumn(visual.TextLines[row], x, false);
                return (tableX.Value, Math.Clamp(visual.GetRelativeOffset(column) + line.Offset - start, 0, text.Length));
            }

            return selection = new(text, before, Hit, Highlight, Clear, Collapse, Replace, start, Retract,
                ReplaceAcross, Vertical, _document.GetText, Seek) { Nested = nested };
        }

        private void RestructureTable(RichBlock anchor, string source, TableChange change)
        {
            if (!_attached || !Current || _editor.IsReadOnly || anchor.First.IsDeleted ||
                _lines.GetValueOrDefault(anchor.First)?.Rich is not { } block || block.Source != source) return;
            int length = block.Decoration.Level == 0 ? source.Length : block.Last.EndOffset - block.First.Offset;
            if (block.Decoration.Level > 0 && change.Markdown.Length > 0)
                change = change with { Markdown = RestoreTablePrefixes(block, change.Markdown) };
            ApplyTableChange(block.First.Offset, length, change);
        }

        private int TablePrefix(RichBlock block, DocumentLine row) =>
            block.Decoration.Container?.PrefixAt(row.LineNumber - block.First.LineNumber) ?? _lines[row].QuotePrefix;

        private string RestoreTablePrefixes(RichBlock block, string body)
        {
            var result = new System.Text.StringBuilder();
            var row = block.First;
            for (int i = 0; i < body.Length;)
            {
                var prefix = TablePrefix(block, row);
                result.Append(_document.GetText(row.Offset, prefix));
                var end = body.IndexOf('\n', i);
                int next = end < 0 ? body.Length : end + 1;
                result.Append(body, i, next - i);
                i = next;
                if (row != block.Last) row = row.NextLine!;
            }
            return result.ToString();
        }

        private void ApplyTableChange(int start, int length, TableChange change, int prefix = 0)
        {
            _editor.TextArea.Focus();
            _editor.TextArea.ClearSelection();
            ChangeTable(() => _document.Replace(start, length, change.Markdown));
            FocusTableChange(start + prefix, change);
        }

        private void FocusTableChange(int start, TableChange change)
        {
            if (change.Markdown.Length == 0) { _editor.CaretOffset = start; return; }
            FocusInsertedBlock(start, preview =>
            {
                var table = preview?.Child as MarkdownTableEditor ?? (preview?.Child as ScrollViewer)?.Content as MarkdownTableEditor;
                table?.FocusCell(change.Row, change.Column, change.Caret, change.SelectionLength);
            });
        }

        private void FocusInsertedBlock(int start, Action<Border?> focus)
        {
            _editor.CaretOffset = start;
            var version = _document.Version;
            _view.Dispatcher.InvokeAsync(() =>
            {
                if (!_attached || !Current || _document.Version != version || !_editor.TextArea.IsKeyboardFocused ||
                    _editor.CaretOffset != start) return;
                var line = _document.GetLineByOffset(start);
                var visual = _view.GetOrConstructVisualLine(line);
                var preview = visual.Elements.OfType<InlineObjectElement>().FirstOrDefault()?.Element as Border;
                focus(preview);
            }, DispatcherPriority.Loaded);
        }

        private int TableOffset(RichBlock block, int offset)
        {
            if (block.Decoration.Level <= 0) return block.First.Offset + block.Decoration.Start - block.LayoutStart + offset;
            var preceding = block.Source.AsSpan(0, offset);
            var row = _document.GetLineByNumber(block.First.LineNumber + preceding.Count('\n'));
            return row.Offset + TablePrefix(block, row) + offset - preceding.LastIndexOf('\n') - 1;
        }

        private bool ReplaceTableCells(RichBlock anchor, string source, ReadOnlySpan<MarkdownTableEdit> edits, string next)
        {
            if (!_attached || !Current || _editor.IsReadOnly ||
                _lines.GetValueOrDefault(anchor.First)?.Rich is not { } block || block.Last != anchor.Last ||
                block.Source != source) return false;
            if (next == source) return true;
            _cellUpdate = (block, next);
            try
            {
                // Keep each physical DocumentLine alive for the active table.
                // Replacing its separators would invalidate the cached last row.
                using var update = edits.Length > 1 ? _document.RunUpdate() : null;
                for (int i = edits.Length - 1; i >= 0; i--)
                {
                    var edit = edits[i];
                    var offset = TableOffset(block, edit.Start);
                    _document.Replace(offset, edit.Length, edit.Text);
                }
            }
            finally { _cellUpdate = null; }
            return true;
        }

        private void UndoTable(bool redo)
        {
            if (!_attached || _editor.IsReadOnly) return;
            var history = _document.UndoStack;
            if (redo ? history.CanRedo : history.CanUndo)
                ChangeTable(redo ? history.Redo : history.Undo);
        }

        private void ChangeTable(Action change)
        {
            _tableChange = true;
            try { change(); }
            finally { _tableChange = false; }
        }

        private DocumentLine? AdjacentLine(DocumentLine line, bool backwards)
        {
            var next = backwards ? line.PreviousLine : line.NextLine;
            while (next != null && IsSeparator(next))
                next = backwards ? next.PreviousLine : next.NextLine;
            return next;
        }

        private bool SkipFormulaWord(int start, int offset, string? source)
        {
            if (_document.GetCharAt(start) == '\\') return true;
            var column = offset - start - MathOpeningLength(start);
            if (column < 0 || string.IsNullOrEmpty(source)) return false;
            // Dollar math has an initial word stop inside the opening marker.
            // From the body, Typora skips spaced expressions. With no literal
            // spaces the skip extends through the leading operator spacing.
            if (source.AsSpan().ContainsAny(" \t\r\n")) return true;
            return source.Length / 2 > column + 1 &&
                ChatInlineBreaks.SpacedOperators(source) > column + 1;
        }

        // A wrapped formula has several visual objects but one source range.
        private bool InlineMathBody(int position, out int left, out int right)
        {
            left = right = 0;
            if (!Current || LineAt(position) is not { } line) return false;
            var offset = position - line.OffsetDelta;
            foreach (var item in line.Inlines)
            {
                if (item.Kind != MarkdownInlineKind.Math || offset < item.Start || offset >= item.End) continue;
                var start = item.Start + line.OffsetDelta;
                var delimiter = MathOpeningLength(start);
                left = start + delimiter;
                right = start + item.Length - delimiter;
                return right > left;
            }
            return false;
        }

        // Collapse the selected body without stepping into a delimiter.
        internal bool CollapseObjectSelection(Key key)
        {
            if (_editor.SelectionLength == 0 || _editor.HasMultipleCarets || !Current) return false;
            var start = _editor.SelectionStart;
            var end = start + _editor.SelectionLength;
            if (start > 0 && _document.GetCharAt(start - 1) is '$' or '(' or '[' &&
                InlineMathBody(start, out var left, out var right) && left == start && right == end)
            {
                _editor.Select(key == Key.Left ? start : end, 0);
                _editor.TextArea.Caret.BringCaretToView();
                return true;
            }
            if (start < 2 || end >= _document.TextLength || _document.GetCharAt(start - 2) != '!' ||
                _document.GetCharAt(start - 1) != '[' || _document.GetCharAt(end) != ']') return false;
            var info = LineAt(start);
            if (info == null) return false;
            if (info.Rich?.Decoration.Kind != MarkdownBlockKind.Image)
            {
                var found = false;
                foreach (var item in info.Inlines)
                    if (item.Kind == MarkdownInlineKind.Image && item.Start + info.OffsetDelta == start - 2)
                    {
                        found = true;
                        break;
                    }
                if (!found) return false;
            }
            _editor.Select(key == Key.Left ? start : end, 0);
            _editor.TextArea.Caret.BringCaretToView();
            return true;
        }

        internal bool ExtendPastPreview()
        {
            if (!Current || _editor.HasMultipleCarets ||
                _caretLine?.Rich is not { Decoration.Kind: MarkdownBlockKind.Image or MarkdownBlockKind.Math } block ||
                _editor.CaretOffset != block.Last.EndOffset) return false;
            // Shift selects literal source, including exactly one line terminator.
            if (block.Last.NextLine is { } next)
            {
                var area = _editor.TextArea;
                var anchor = area.Selection.IsEmpty ? _editor.CaretOffset :
                    _document.GetOffset(area.Selection.StartPosition.Location);
                area.Selection = ICSharpCode.AvalonEdit.Editing.Selection.Create(area, anchor, next.Offset);
                area.Caret.Offset = next.Offset;
                area.Caret.BringCaretToView();
            }
            return true;
        }

        // Both sides of an editing preview have the same document offset. Start
        // native navigation on its far side so one arrow still moves one character.
        internal void SkipImagePreview(Key key)
        {
            if ((_caretLine?.InlinePreviews == null && _caretLine?.Rich?.ShowImageSource != true) ||
                !Current || !_view.VisualLinesValid) return;
            var line = _view.GetVisualLine(_caretLine.Line.LineNumber);
            if (line == null) return;
            foreach (var element in line.Elements)
            {
                if (element is not InlineObjectElement { DocumentLength: 0 } ||
                    line.StartOffset + element.RelativeTextOffset != _editor.CaretOffset) continue;
                _editor.TextArea.Caret.VisualColumn = element.VisualColumn + (key == Key.Right ? element.VisualLength : 0);
                return;
            }
        }

        internal bool DragAcrossTable(int anchor, Point point, MouseEventArgs e)
        {
            // Coalesced mouse moves can skip every cell between paragraphs.
            if (!Current || !_view.VisualLinesValid) return false;
            var line = _document.GetLineByOffset(anchor);
            if (_view.GetVisualLine(line.LineNumber) is not { } visual) return false;
            double y = point.Y + _view.ScrollOffset.Y;
            bool back = y < visual.VisualTop;
            if (!back && y < visual.VisualTop + visual.Height) return false;
            if (TableNeighbor(line, back) is not { } adjacent ||
                _lines.GetValueOrDefault(adjacent)?.Rich is not { Decoration.Kind: MarkdownBlockKind.Table } block ||
                TableNeighbor(back ? block.First : block.Last, back) is not { } other ||
                _view.GetVisualLine(other.LineNumber) is not { } end ||
                y < end.VisualTop || y >= end.VisualTop + end.Height ||
                _view.GetVisualLine(block.First.LineNumber) is not { } tableLine) return false;
            return MountedTable(tableLine)?.DragFromProse(anchor, e) == true;
        }

        private static MarkdownTableEditor? MountedTable(VisualLine visual)
        {
            var preview = visual.Elements.OfType<InlineObjectElement>().FirstOrDefault()?.Element as Border;
            return preview?.Child as MarkdownTableEditor ?? (preview?.Child as ScrollViewer)?.Content as MarkdownTableEditor;
        }

        internal bool TrySelectIntoTable(Key key)
        {
            bool back = key is Key.Left or Key.Up;
            bool vertical = key is Key.Up or Key.Down;
            if (!Current || _editor.IsReadOnly || _editor.HasMultipleCarets) return false;
            int offset = _editor.CaretOffset;
            var line = _document.GetLineByOffset(offset);
            if (!vertical && offset != (back ? ProseStart(line) : line.EndOffset) ||
                TableNeighbor(line, back) is not { } adjacent ||
                _lines.GetValueOrDefault(adjacent)?.Rich is not { Decoration.Kind: MarkdownBlockKind.Table } target)
                return false;
            int anchor = _editor.SelectionStart + (offset == _editor.SelectionStart ? _editor.SelectionLength : 0);
            var caret = _editor.TextArea.Caret;
            if (vertical)
            {
                var source = _view.GetOrConstructVisualLine(line);
                if (source.GetTextLine(caret.VisualColumn, caret.Position.IsAtEndOfLine) !=
                    source.TextLines[back ? 0 : source.TextLines.Count - 1]) return false;
            }
            var visual = _view.GetOrConstructVisualLine(target.First);
            if (MountedTable(visual) is not { } table) return false;
            if (!vertical) return table.SelectFromProse(!back, anchor);
            var point = _view.GetVisualPosition(caret.Position, VisualYPosition.LineMiddle) - _view.ScrollOffset;
            return table.SelectFromProse(!back, anchor, _view.TranslatePoint(point, table).X, offset);
        }

        internal bool TryEnterBlock(Key key, bool byWord)
        {
            if (!Current || _editor.SelectionLength != 0 || _editor.HasMultipleCarets) return false;
            var offset = _editor.CaretOffset;
            var line = _document.GetLineByOffset(offset);
            var back = key is Key.Left or Key.Up;
            var block = _lines.GetValueOrDefault(line)?.Rich;
            if (!byWord && !_editor.IsReadOnly && block is { RevealOnCaret: false } && offset == (back ? block.Last.EndOffset : block.First.Offset))
                return EnterBlock(block, back);
            if (key == Key.Left && offset != line.Offset || key == Key.Right && offset != line.EndOffset) return false;
            var adjacent = AdjacentLine(line, back);
            if (adjacent == null) return false;
            var neighbor = _lines.GetValueOrDefault(adjacent)?.Rich;
            var embedded = neighbor is { RevealOnCaret: false };
            if (embedded && _editor.IsReadOnly) return false;
            var crossedGap = adjacent != (back ? line.PreviousLine : line.NextLine);
            if (!crossedGap && !embedded && (ReferenceEquals(block, neighbor) ||
                (block?.Decoration.Kind is not (MarkdownBlockKind.Image or MarkdownBlockKind.Math) &&
                 neighbor?.Decoration.Kind is not (MarkdownBlockKind.Image or MarkdownBlockKind.Math)))) return false;

            var caret = _editor.TextArea.Caret;
            var destination = back ? adjacent.EndOffset : adjacent.Offset;
            if (key is Key.Up or Key.Down)
            {
                var visual = _view.GetOrConstructVisualLine(line);
                var last = visual.TextLines.Count - 1;
                if (last > 0 && visual.Elements[^1] is PreviewRow) last--;
                if (visual.GetTextLine(caret.VisualColumn, caret.Position.IsAtEndOfLine) !=
                    visual.TextLines[back ? 0 : last]) return false;
                if (!embedded && neighbor == null)
                {
                    var x = _view.GetVisualPosition(caret.Position, VisualYPosition.LineMiddle).X;
                    var other = _view.GetOrConstructVisualLine(adjacent);
                    var column = other.GetVisualColumn(other.TextLines[back ? other.TextLines.Count - 1 : 0], x, false);
                    destination = other.StartOffset + other.GetRelativeOffset(column);
                }
            }
            if (!_editor.IsReadOnly && neighbor != null && PlainPicture(neighbor) && PictureProse(line) &&
                SelectPictureLabel(neighbor.First, neighbor.Source))
                return true;
            if (byWord) return false;
            if (embedded) return EnterBlock(neighbor!, back);

            // Leave only the interior of a blank run available for editing.
            _editor.CaretOffset = destination;
            caret.BringCaretToView();
            return true;
        }

        private bool EnterBlock(RichBlock target, bool back)
        {
            var visual = _view.GetOrConstructVisualLine(target.First);
            var preview = visual.Elements.OfType<InlineObjectElement>().FirstOrDefault()?.Element as Border;
            if (preview?.Child is MarkdownCodeEditor code)
            {
                code.Body.Select(back ? code.Body.Document.TextLength : 0, 0);
                code.Body.CaretOffset = back ? code.Body.Document.TextLength : 0;
                code.Body.TextArea.Focus();
                code.Body.TextArea.Caret.BringCaretToView();
                return true;
            }
            var table = preview?.Child as MarkdownTableEditor ?? (preview?.Child as ScrollViewer)?.Content as MarkdownTableEditor;
            return table?.EnterFromEdge(back) == true;
        }

        private void LeaveBlock(RichBlock anchor, Key key, bool control = false)
        {
            if (!_attached || anchor.First.IsDeleted) return;
            var block = _lines.GetValueOrDefault(anchor.First)?.Rich ?? anchor;
            if (block.Last.IsDeleted) return;
            if (control && key is Key.Home or Key.End)
            {
                if (key == Key.End && _lines.GetValueOrDefault(_document.Lines[^1])?.Rich is { RevealOnCaret: false } last &&
                    EnterBlock(last, true)) return;
                _editor.TextArea.Focus();
                _editor.TextArea.ClearSelection();
                _editor.CaretOffset = key == Key.Home ? 0 : _document.TextLength;
                _editor.TextArea.Caret.BringCaretToView();
                return;
            }
            var back = key is Key.Left or Key.Up;
            var arrow = key is Key.Left or Key.Right or Key.Up or Key.Down;
            var next = AdjacentLine(back ? block.First : block.Last, back);
            if (control && next == null && key != Key.Up && EnterBlock(block, !back)) return;
            if (arrow && next != null && _lines.GetValueOrDefault(next)?.Rich is { RevealOnCaret: false } adjacent &&
                EnterBlock(adjacent, back)) return;
            var destination = back ? next?.EndOffset ?? block.First.Offset : next?.Offset ?? block.Last.EndOffset;
            if (control && next != null)
            {
                if (key == Key.Down) destination = next.EndOffset;
                // Leaving the first cell upward is a visual line movement.
                if (key == Key.Up && Keyboard.FocusedElement is TextBox input &&
                    input.GetRectFromCharacterIndex(input.CaretIndex) is { IsEmpty: false } rect)
                {
                    var x = input.TranslatePoint(rect.TopLeft, _view).X + _view.ScrollOffset.X;
                    var visual = _view.GetOrConstructVisualLine(next);
                    var column = visual.GetVisualColumn(visual.TextLines[^1], x, false);
                    destination = visual.StartOffset + visual.GetRelativeOffset(column);
                }
            }
            _editor.TextArea.Focus();
            _editor.TextArea.ClearSelection();
            _editor.CaretOffset = destination;
            if (!back && next == null)
                _view.MakeVisible(_editor.TextArea.Caret.CalculateCaretRectangle());
            else
                _editor.TextArea.Caret.BringCaretToView();
        }

        private Border RenderInline(LineDecoration line, MarkdownInlineDecoration item)
        {
            var column = item.Start - line.LayoutOffset;
            if (line.InlinePreviews?.GetValueOrDefault(column)?.TryGetTarget(out var preview) == true)
            {
                if (item.Kind == MarkdownInlineKind.Image)
                {
                    SizeInlinePicture(preview, line);
                    if (preview.Child is MarkdownPicture picture)
                        picture.UpdateAlt(PictureAlt(_document.GetText(line.Line.Offset + column, item.Length)));
                }
                return preview;
            }
            var content = item.Kind == MarkdownInlineKind.Math
                ? (FrameworkElement)Formula(item.Value ?? "", false)
                : DocumentPicture(_document.GetText(line.Line.Offset + column, item.Length), item.Value);
            var openingLength = item.Kind == MarkdownInlineKind.Math
                ? MathOpeningLength(line.Line.Offset + column) : 0;
            preview = EditableObject(content, line.Line, column + openingLength);
            if (item.Kind == MarkdownInlineKind.Image)
            {
                // The two sides of neighbouring images add up to one 6 DIP gap.
                preview.Padding = new Thickness(2, 0, 4, 0);
                SizeInlinePicture(preview, line);
            }
            (line.InlinePreviews ??= [])[column] = new(preview);
            if (content is ChatFormula formula)
                _ = SplitFormulaAsync(formula, preview, line.Line, column, openingLength, item.Length, line.QuoteDepth);
            return preview;
        }

        private void SizeInlinePicture(Border preview, LineDecoration line)
        {
            // An inline image can wrap to the next row. Limit it by the whole
            // continuation row so preceding words never shrink the picture.
            var indent = _lineLayout.QuoteWidth(line.QuoteDepth, line.ListedQuotes)
                + Math.Max(line.ListDepth, line.QuoteListDepth) * VisualSize * 2;
            // Allow for AvalonEdit's end-of-line caret and a trailing space.
            const double lineEnd = 8;
            var column = _editor._measuringMarkdownWidth > 0 ? _editor._measuringMarkdownWidth :
                _editor.ActualWidth - _editor.Padding.Left - _editor.Padding.Right;
            var width = Math.Max(1, column - indent - lineEnd);
            if (preview.MaxWidth != width) preview.MaxWidth = width;
        }

        private int MathOpeningLength(int start) =>
            _document.GetCharAt(start) == '$' && _document.GetCharAt(start + 1) != '$' ? 1 : 2;

        private sealed record FormulaPiece(Border Box, int Length);

        private async Task SplitFormulaAsync(ChatFormula formula, Border preview, DocumentLine line, int column, int opening,
            int length, int quoteDepth)
        {
            var original = formula.Source.Length != length - 2 * opening
                ? _document.GetText(line.Offset + column + opening, length - 2 * opening) : formula.Source;
            var pending = !formula.RenderTask.IsCompleted;
            await formula.RenderTask;
            if (formula.Asset is not { InlineSlices.Count: > 1 } asset || line.IsDeleted) return;
            // A quote prefix is not a TeX relation. Mask it only for locating
            // breakpoints, preserving the exact document length of each slice.
            if (quoteDepth > 0 && original.AsSpan().ContainsAny('\r', '\n'))
                original = string.Create(original.Length, (original, quoteDepth), static (span, state) =>
                {
                    state.original.CopyTo(span);
                    while (span.IndexOfAny('\r', '\n') is var next && next >= 0)
                    {
                        span = span[(next + 1)..];
                        span[..QuotePrefixLength(span, state.quoteDepth)].Fill(' ');
                    }
                });
            var breaks = ChatInlineBreaks.Positions(original);
            if (original != formula.Source && breaks.Length != ChatInlineBreaks.Positions(formula.Source).Length) return;
            var pieces = new FormulaPiece[asset.InlineSlices.Count];
            var start = 0;
            for (var i = 0; i < pieces.Length; i++)
            {
                var cut = asset.InlineSlices[i].EndBreakIndex;
                if (cut >= breaks.Length) return;
                var end = cut < 0 ? length : opening + breaks[cut];
                var part = i == 0 ? formula : Formula(formula.Source, false, asset);
                var box = i == 0 ? preview : EditableObject(part, line, column + opening);
                pieces[i] = new(box, end - start);
                start = end;
            }
            preview.Tag = pieces;
            for (var i = 0; i < pieces.Length; i++) ((ChatFormula)pieces[i].Box.Child).SetInlineSlice(i);
            if (pending && _attached && Current && _lines.GetValueOrDefault(line)?.InlinePreviews?
                .GetValueOrDefault(column)?.TryGetTarget(out var active) == true && active == preview)
                _view.Redraw(line.Offset, line.Length);
        }

        private static string PictureAlt(string source)
        {
            var text = source.TrimStart();
            var end = ImageAltEnd(text);
            return end >= 2 ? System.Net.WebUtility.HtmlDecode(text[2..end]) : "";
        }

        private FrameworkElement DocumentPicture(string source, string? target, MarkdownPicture.Dimensions? dimensions = null)
        {
            // Use the parsed destination for direct and reference images alike.
            // The inline object measures the actual bitmap, not a paragraph-wide viewer.
            var alt = PictureAlt(source);
            if (!MarkdownView.TryResolveImage(target, Path.GetDirectoryName(_editor.CurrentFilePath), true, out var uri, out _))
                return new TextBlock { Text = "[图片] " + alt, Foreground = Brush("Muted"), TextWrapping = TextWrapping.Wrap };
            return new MarkdownPicture(uri, alt, _onAssetResize ??= AnchorAssetResize, dimensions) { IsHitTestVisible = false };
        }

        private DocumentLine? _gestureLine;
        private double _gestureTop, _gestureTarget;
        private ITextSourceVersion? _gestureVersion;
        private double _gestureOrigin;
        private int _gesturePasses;

        // The first click reveals source. Its brackets can move underneath a
        // stationary pointer before the second click selects a word.
        internal int? InlineWordHit(Point point)
        {
            if (!Current || !_view.VisualLinesValid || LineAt(_editor.CaretOffset) is not { } line ||
                line.Inlines.Length == 0 || _view.GetPositionFloor(point + _view.ScrollOffset) is not { } pos ||
                pos.Line != line.Line.LineNumber || pos.Column > line.Line.Length) return null;
            var hit = line.LayoutOffset + pos.Column - 1;
            foreach (var item in line.Inlines)
                if (item.Kind == MarkdownInlineKind.Hidden && item.Start == item.RevealStart &&
                    hit >= item.End && hit < item.Start + item.RevealLength && !Reveals(line, item, _caret) &&
                    (line.Heading == 0 || _document.GetCharAt(item.Start + line.OffsetDelta) != '#'))
                    return hit + line.OffsetDelta;
            return null;
        }

        internal (int Start, int End)? InlineWordRange(Point point, int? original)
        {
            if (!Current) return null;
            // Plain text has no markers to reveal. Defer its hit test until
            // the second press so ordinary clicks need no extra layout.
            int hit;
            if (original is int offset) hit = offset;
            else
            {
                if (!_view.VisualLinesValid || _view.GetPositionFloor(point + _view.ScrollOffset) is not { } pos) return null;
                var row = _document.GetLineByNumber(pos.Line);
                if (pos.Column > row.Length) return null;
                hit = row.Offset + pos.Column - 1;
            }
            var line = LineAt(hit);
            if (line is { Code: true } or { Rich: not null } || !char.IsLetterOrDigit(_document.GetCharAt(hit))) return null;
            var start = TextUtilities.GetNextCaretPosition(_document, hit + 1, LogicalDirection.Backward, CaretPositioningMode.WordBorderOrSymbol);
            var end = TextUtilities.GetNextCaretPosition(_document, hit, LogicalDirection.Forward, CaretPositioningMode.WordBorderOrSymbol);
            // Underscore markers can themselves be word characters.
            if (line != null)
            {
                foreach (var item in line.Inlines)
                {
                    if (item.Kind != MarkdownInlineKind.Hidden) continue;
                    if (item.End + line.OffsetDelta <= hit) start = Math.Max(start, item.End + line.OffsetDelta);
                    if (item.Start + line.OffsetDelta > hit) end = Math.Min(end, item.Start + line.OffsetDelta);
                }
            }
            if (start < 0 || start > hit || end <= hit) return null;
            // AvalonEdit treats consecutive Han characters and adjoining
            // Latin letters as one identifier. Segment within the markup.
            var run = _document.GetText(start, end - start);
            if (run.AsSpan().ContainsAnyInRange('\u3400', '\u9fff') &&
                MarkdownWordBreaks.At(run, hit - start) is { } word)
            {
                end = start + word.End;
                start += word.Start;
            }
            else if (original == null) return null;
            return (start, end);
        }

        internal int? InlineClickTarget()
        {
            var caret = _editor.TextArea.Caret;
            if (!Current || !_view.VisualLinesValid || _view.GetVisualLine(caret.Line) is not { } line) return null;
            var start = line.FirstDocumentLine.Offset;
            var column = caret.Offset - start;
            var target = column;
            // Nested spans may share an edge. Stop at a neighbour with the
            // opposite delimiter so typing between two links stays between them.
            var elements = line.Elements;
            for (int i = 0; i < elements.Count; i++)
            {
                var element = elements[i];
                if (element.RelativeTextOffset > column) break;
                if (element is not HiddenMarker marker) continue;
                if (marker.Opening == true && marker.RelativeTextOffset + marker.DocumentLength == column)
                {
                    target = marker.RelativeTextOffset;
                    while (--i >= 0 && elements[i] is HiddenMarker { Opening: true } outer)
                        target = outer.RelativeTextOffset;
                    break;
                }
                if (marker.Opening == false && marker.RelativeTextOffset == column)
                {
                    target += marker.DocumentLength;
                    while (++i < elements.Count && elements[i] is HiddenMarker { Opening: false } outer)
                        target += outer.DocumentLength;
                    break;
                }
            }
            return target == column ? null : start + target;
        }

        // The first newly visible line can undergo several measure passes as
        // its formula loads. Anchor the previously visible text across them.
        internal void TrackPointerDown(double y)
        {
            // Moving an offscreen caret can remeasure its former paragraph above the pointer.
            if (!Current || !_view.VisualLinesValid || _view.VisualLines.Count == 0 ||
                _editor.TextArea.Caret.Line >= _view.VisualLines[0].FirstDocumentLine.LineNumber) return;
            TrackViewportMove(_view.VerticalOffset, y);
        }

        internal void TrackViewportMove(double target, double? pointerY = null)
        {
            _editCaret = null;
            _gestureStarted = pointerY == null ? Stopwatch.GetTimestamp() : 0;
            if (target <= 0 || !Current)
            {
                ClearViewportAnchor();
                return;
            }
            // A single frame may include fractional ticks and a partial reversal.
            // Keep the original text reference and add only the new input distance,
            // even if a prior correction already changed the absolute offset.
            if (_gestureLine != null && pointerY == null && _gestureTarget == _view.VerticalOffset &&
                _gestureVersion == _document.Version)
            {
                _gestureOrigin += target - _gestureTarget;
                _gestureTarget = target;
                _gesturePasses = 0;
                return;
            }
            ClearViewportAnchor();
            if (!_view.VisualLinesValid || _view.VisualLines.Count == 0) return;
            var lines = _view.VisualLines;
            // The top row can itself be replaced when the preceding block
            // comes into view. Follow the paragraph that will occupy the
            // center after the gesture, before any formula changes its height.
            var middle = target + (pointerY ?? _view.ActualHeight / 2);
            var anchor = lines[0];
            for (int i = 1; i < lines.Count && lines[i].VisualTop <= middle; i++)
                anchor = lines[i];
            AnchorViewportLine(anchor, target);
        }

        private void AnchorViewportLine(VisualLine anchor, double target)
        {
            _gestureOrigin = _gestureTarget = target;
            _gesturePasses = 0;
            _gestureLine = anchor.FirstDocumentLine;
            _gestureTop = anchor.VisualTop;
            _gestureVersion = _document.Version;
            // Resolve newly measured heights before WPF presents the first frame.
            // A dispatcher callback at Input priority can run one frame too late.
            _view.LayoutUpdated += AdjustViewportMove;
        }

        private void ClearViewportAnchor()
        {
            if (_gestureLine == null) return;
            _view.LayoutUpdated -= AdjustViewportMove;
            _gestureLine = null;
        }

        private void AdjustViewportMove(object? sender, EventArgs e)
        {
            var line = _gestureLine;
            ClearViewportAnchor();
            if (line == null || line.IsDeleted || !_attached || _document.Version != _gestureVersion ||
                !_view.VisualLinesValid || _view.VerticalOffset != _gestureTarget) return;
            var target = _gestureOrigin + (_view.GetVisualTopByDocumentLine(line.LineNumber) - _gestureTop);
            if (Math.Abs(target - _gestureTarget) < .01) return;
            var scroll = (System.Windows.Controls.Primitives.IScrollInfo)_view;
            scroll.SetVerticalOffset(target);
            scroll.ScrollOwner?.InvalidateScrollInfo();
            // A correction can bring another unmeasured line into the viewport.
            // Recheck against the original gesture, never compound corrections.
            if (++_gesturePasses < 3)
            {
                _gestureTarget = target;
                _gestureLine = line;
                _view.LayoutUpdated += AdjustViewportMove;
            }
        }

        private UIElement? _caretLayer;
        private readonly MatrixTransform _caretTransform = new();

        // AvalonEdit sizes the native caret from the source font. Transform only
        // the painted layer, keeping IME, selection and blinking under its control.
        private void FocusCaret(object sender, DependencyPropertyChangedEventArgs e) => PositionCaret(sender, EventArgs.Empty);

        private void PositionCaret(object? sender, EventArgs e)
        {
            _formulaEdit?.Tip?.InvalidateVisual();
            var area = _editor.TextArea;
            if (_caretLayer == null || !_view.VisualLinesValid || !area.IsKeyboardFocused || !Current) return;
            var caret = area.Caret;
            var line = _view.GetVisualLine(caret.Line);
            var outside = line is { Elements.Count: > 0 } ? line.Elements[^1] as OutsideRow : null;
            if (line == null || (line.FirstDocumentLine.LineNumber != caret.Line && outside == null) || area.OverstrikeMode)
            {
                if (!_caretTransform.Matrix.IsIdentity) _caretTransform.Matrix = Matrix.Identity;
                return;
            }
            // At a shared offset choose the outside row for embedded editors,
            // but keep the caret in source when a live preview follows it.
            var position = caret.Position;
            if (outside != null && caret.Offset == _document.TextLength &&
                (position.VisualColumn != outside.VisualColumn || position.IsAtEndOfLine))
            {
                position.VisualColumn = outside.VisualColumn;
                position.IsAtEndOfLine = false;
                caret.Position = position;
            }
            if (line.Elements.Count > 0 && line.Elements[^1] is PreviewRow preview &&
                position.VisualColumn >= preview.VisualColumn &&
                (!position.IsAtEndOfLine || position.VisualColumn != preview.VisualColumn))
            {
                position.VisualColumn = preview.VisualColumn;
                position.IsAtEndOfLine = true;
                caret.Position = position;
            }
            var col = Math.Clamp(caret.VisualColumn, 0, line.VisualLength);
            var row = line.GetTextLine(col, caret.Position.IsAtEndOfLine);
            var nativeTop = line.GetTextLineVisualYPosition(row, VisualYPosition.TextTop);
            var nativeHeight = line.GetTextLineVisualYPosition(row, VisualYPosition.TextBottom) - nativeTop;
            if (nativeHeight <= 0) return;
            var em = VisualSize;
            foreach (var element in line.Elements)
            {
                em = element.TextRunProperties.FontRenderingEmSize;
                if (element.VisualColumn + element.VisualLength > col) break;
            }
            var top = line.GetTextLineVisualYPosition(row, VisualYPosition.LineTop) + row.Baseline - em * .88;
            var scale = em / nativeHeight;
            var dy = top - _view.VerticalOffset - (nativeTop - _view.VerticalOffset) * scale;
            var matrix = new Matrix(1, 0, 0, scale, 0, dy);
            if (_caretTransform.Matrix != matrix) _caretTransform.Matrix = matrix;
            if (_caretLayer.RenderTransform != _caretTransform) _caretLayer.RenderTransform = _caretTransform;
        }

        private (ITextSourceVersion Version, int Offset, bool PictureOnly)? _editCaret;
        private bool _checkingCaret;

        internal void CancelEditReveal() => _editCaret = null;

        private void RevealEditCaret()
        {
            _editor.TextArea.Caret.BringCaretToView();
            if (!Current) _editCaret = (_document.Version, _editor.CaretOffset, false);
        }

        internal void TrackPictureInput()
        {
            // A keystroke immediately after joining can supersede the pending
            // layout before the image is known to belong to the edited line.
            if (!Current) _editCaret = (_document.Version, _editor.CaretOffset, true);
        }

        // VisualLinesChanged fires inside measurement. Moving the viewport
        // there can leave the text and the caret in different coordinate frames.
        private void FinishEditCaret(object? sender, EventArgs e)
        {
            _view.LayoutUpdated -= FinishEditCaret;
            _checkingCaret = false;
            if (_editCaret is not { } pending || !_view.VisualLinesValid || !Current) return;
            _editCaret = null;
            var area = _editor.TextArea;
            if (pending.Version != _document.Version || pending.Offset != _editor.CaretOffset ||
                !area.IsKeyboardFocused || _editor.SelectionLength != 0 ||
                _view.GetVisualLine(area.Caret.Line) is not { } line) return;
            if (pending.PictureOnly)
            {
                var found = false;
                foreach (var element in line.Elements)
                {
                    if (element is not InlineObjectElement { Element: MarkdownObjectBorder { Child: MarkdownPicture picture } box }) continue;
                    found = true;
                    // The placeholder does not have the final baseline.
                    if (picture.Child is not Image && !box.PictureError)
                        _editCaret = pending;
                }
                if (!found) return;
            }
            var rect = area.Caret.CalculateCaretRectangle();
            if (pending.PictureOnly)
            {
                // Keep a wrapped image beside the insertion point readable.
                // For an image taller than the viewport, reveal just the caret.
                var row = line.GetTextLine(Math.Clamp(area.Caret.VisualColumn, 0, line.VisualLength),
                    area.Caret.Position.IsAtEndOfLine);
                if (row.Height + 6 <= _view.ActualHeight)
                {
                    rect.Y = line.GetTextLineVisualYPosition(row, VisualYPosition.LineTop);
                    rect.Height = row.Height;
                }
            }
            rect.Inflate(0, 3);
            if (rect.Bottom > _view.VerticalOffset + _view.ActualHeight || rect.Top < _view.VerticalOffset)
                _view.MakeVisible(rect);
        }

        // AvalonEdit measures the embedded baseline but arranges the control
        // at the row top. Match the baseline of the actual wrapped row.
        private void AlignInlineObjects(object? sender, EventArgs e)
        {
            if (!_view.VisualLinesValid || !Current) return;
            if (_editCaret != null && !_checkingCaret)
            {
                _checkingCaret = true;
                _view.LayoutUpdated += FinishEditCaret;
            }
            ScheduleBlockMeasure();
            PositionCaret(sender, e);
            var lines = _view.VisualLines;
            _visiblePictures = false;
            for (var i = 0; i < lines.Count; i++)
            {
                var line = lines[i];
                var info = _lines.GetValueOrDefault(line.FirstDocumentLine);
                if (info?.InlinePreviews is null && info?.Rich?.ShowImageSource != true) continue;
                var elements = line.Elements;
                for (var j = 0; j < elements.Count; j++)
                {
                    if (elements[j] is not InlineObjectElement { Element: MarkdownObjectBorder box } item ||
                        box.Child is not (ChatFormula or MarkdownPicture)) continue;
                    if (box.Child is MarkdownPicture picture)
                    {
                        _visiblePictures = true;
                        ShadePicture(picture, line.StartOffset + item.RelativeTextOffset, item.DocumentLength);
                    }
                    // Small optical lift for TeX against the CJK reading face.
                    var y = line.GetTextLine(item.VisualColumn, false).Baseline - TextBlock.GetBaselineOffset(box) - (box.Child is ChatFormula ? .75 : 0);
                    if (!double.IsFinite(y)) continue;
                    if (box.RenderTransform is TranslateTransform shift)
                    {
                        if (shift.Y != y) shift.Y = y;
                    }
                    else if (y != 0) box.RenderTransform = new TranslateTransform(0, y);
                }
            }
        }

        private sealed class MarkdownObjectBorder : Border
        {
            internal bool PictureError { get; set; }
            internal int SourceColumn { get; set; }

            // The side margins of a centered image belong to the document.
            protected override HitTestResult? HitTestCore(PointHitTestParameters hit)
            {
                if (Child is FrameworkElement { HorizontalAlignment: HorizontalAlignment.Center } child &&
                    child is MarkdownPicture or TextBlock &&
                    !new Rect(child.TranslatePoint(new Point(), this), child.RenderSize).Contains(hit.HitPoint))
                    return null;
                return base.HitTestCore(hit);
            }

            protected override Size MeasureOverride(Size constraint)
            {
                var size = base.MeasureOverride(constraint);
                if (Child is ChatFormula formula) TextBlock.SetBaselineOffset(this, TextBlock.GetBaselineOffset(formula));
                else if (Child is MarkdownPicture && double.IsNaN(Width))
                    TextBlock.SetBaselineOffset(this, Math.Min(size.Height, size.Height / 2 + AiChatTypography.FontSize * .38));
                return size;
            }
        }

        private Border EditableObject(UIElement content, DocumentLine line, int column, double maxWidth = double.PositiveInfinity)
        {
            var box = new MarkdownObjectBorder
            {
                Child = content, Background = Brushes.Transparent, MaxWidth = maxWidth, SourceColumn = column,
                Cursor = Cursors.IBeam, Focusable = false, ClipToBounds = true
            };
            Point? press = null;
            if (content is MarkdownPicture picture)
            {
                // Keep the original source in the text view so the first click,
                // drag and keyboard edit all address the literal Markdown.
                var block = _lines.GetValueOrDefault(line)?.Rich;
                if ((block?.ShowImageSource == true || block == null && line == _caretLine?.Line) &&
                    picture.Child is TextBlock loading) FormatImageStatus(loading, "正在读取");
                if (SvgPicture.IsSvg(picture.SourceUri)) box.ToolTip = "Ctrl+单击放大 SVG";
                else if (GifPlayback.IsGif(picture.SourceUri)) box.ToolTip = "Ctrl+单击放大 GIF";
                picture.LoadFinished = () => FinishPicture(line, box.SourceColumn, box);
            }
            box.PreviewMouseLeftButtonDown += (_, e) =>
            {
                if (line.IsDeleted || (Keyboard.Modifiers & ModifierKeys.Shift) != 0 || e.RightButton == MouseButtonState.Pressed) return;
                for (var node = e.OriginalSource as DependencyObject; node is Visual && node != box; node = VisualTreeHelper.GetParent(node))
                    if (node is System.Windows.Controls.Primitives.ScrollBar) return;
                press = e.GetPosition(box);
                e.Handled = true;
            };
            box.PreviewMouseLeftButtonUp += (_, e) =>
            {
                if (press is not { } start) return;
                press = null;
                if (line.IsDeleted || !_attached || e.RightButton == MouseButtonState.Pressed ||
                    (e.GetPosition(box) - start).Length > SystemParameters.MinimumHorizontalDragDistance) return;
                if (Keyboard.Modifiers == ModifierKeys.Control && content is MarkdownPicture { Child: Image image } media &&
                    (media.Svg != null || GifPlayback.IsGif(media.SourceUri)))
                {
                    e.Handled = true;
                    ImagePreview.Open(image);
                    return;
                }
                _editor.TextArea.Focus();
                _editor.TextArea.ClearSelection();
                _editor.CaretOffset = line.Offset + Math.Min(line.Length, box.SourceColumn);
                if (content is ChatFormula && InlineMathBody(_editor.CaretOffset, out var left, out var right))
                {
                    var area = _editor.TextArea;
                    area.Caret.Offset = left;
                    area.Selection = ICSharpCode.AvalonEdit.Editing.Selection.Create(area, right, left);
                }
                else if (content is MarkdownPicture or TextBlock)
                {
                    SelectPictureLabel(line, _document.GetText(line), box.SourceColumn);
                }
                _editor.UpdateMarkdownCaret();
                e.Handled = true;
            };
            return box;
        }

        private void FinishPicture(DocumentLine line, int column, MarkdownObjectBorder box)
        {
            if (box.Child is not MarkdownPicture picture || line.IsDeleted ||
                _lines.GetValueOrDefault(line) is not { } info) return;
            var failed = picture.Child is TextBlock;
            if (!failed && info.Rich?.ShowImageSource != true) return;
            var current = info.Rich?.Preview ?? info.InlinePreviews?.GetValueOrDefault(column);
            if (current?.TryGetTarget(out var mounted) != true || mounted != box) return;
            if (picture.Child is TextBlock error)
            {
                box.PictureError = true;
                box.Width = double.NaN;
                box.Margin = default;
                box.IsHitTestVisible = false;
                FormatImageStatus(error, "无法读取");
            }
            if (info.Rich != null)
            {
                if (info.Rich.ShowImageSource == failed) return;
                info.Rich.ShowImageSource = failed;
                if (!failed) box.RenderTransform = Transform.Identity;
            }
            else info.HasBrokenImage = true;
            if (!_attached || !Current) return;
            if (info.Rich is { } rich && rich != _caretLine?.Rich) SetCollapsed(rich, !failed);
            RedrawLine(info);
        }

        private static void FormatImageStatus(TextBlock label, string text)
        {
            label.Text = text;
            label.FontFamily = ReadingFont;
            label.FontSize = 12;
            label.Margin = new Thickness(7, 0, 4, 0);
            label.SetResourceReference(TextBlock.ForegroundProperty, "Muted");
        }

        private static int ImageAltEnd(ReadOnlySpan<char> source)
        {
            var depth = 1;
            for (var i = 2; i < source.Length; i++)
            {
                if (source[i] == '\\') i++;
                else if (source[i] == '[') depth++;
                else if (source[i] == ']' && --depth == 0) return i;
            }
            return -1;
        }

        // TeX returns a batch one asset at a time. Share one short wait so
        // adjacent inlines resize together, without delaying cache hits.
        private Func<Task>? _joinBatch;
        private Task? _formulaBatch;
        private Task JoinFormulaBatch() => _formulaBatch is { IsCompleted: false } batch
            ? batch : _formulaBatch = Task.Delay(12);

        private Action? _onAssetResize;
        private void AnchorAssetResize()
        {
            // Images and formulas can finish between wheel events. Share
            // the first visible text anchor without replacing a wheel or drag.
            if (_gestureLine != null || !_attached || !Current || !_view.IsVisible ||
                _view.VerticalOffset <= 0 || !_view.VisualLinesValid) return;
            // A paragraph may gain a wrapped line at its bottom. Preserve the
            // nearest line start rather than the start of a long enclosing block.
            var lines = _view.VisualLines;
            if (lines.Count == 0) return;
            var readingY = _view.VerticalOffset + _view.ActualHeight * .4;
            var anchor = lines[0];
            for (int i = 1; i < lines.Count; i++)
            {
                if (Math.Abs(lines[i].VisualTop - readingY) >= Math.Abs(anchor.VisualTop - readingY)) break;
                anchor = lines[i];
            }
            AnchorViewportLine(anchor, _view.VerticalOffset);
        }

        private ChatFormula Formula(string source, bool display, ChatSvg? asset = null)
        {
            var formula = new ChatFormula(source, display, _onAssetResize ??= AnchorAssetResize, asset: asset,
                joinBatch: display || asset != null ? null : _joinBatch ??= JoinFormulaBatch, document: true);
            if (display) formula.HorizontalAlignment = HorizontalAlignment.Center;
            TextElement.SetFontSize(formula, VisualSize);
            formula.SetResourceReference(TextElement.ForegroundProperty, "EditorForeground");
            return formula;
        }

        internal void Detach()
        {
            CloseFormulaTip();
            CloseFootnote();
            _recentCode = _recentTables = null;
            CancelTableMove();
            _attached = false;
            _editCaret = null;
            _request++;
            // Keep at most the most recently used Markdown layout and its visible
            // media while another tab is selected. Document versions gate reuse.
            _parkedPreviews = _view.VisualLinesValid ? _view.VisualLines.SelectMany(line => line.Elements)
                .OfType<InlineObjectElement>().Select(item => item.Element).ToArray() : [];
            ClearCollapsed();
            _view.ElementGenerators.Remove(_elements);
            _view.ElementGenerators.Remove(_emoji);
            _view.ElementGenerators.Remove(_lineLayout);
            _view.BackgroundRenderers.Remove(_lineLayout);
            _view.LineTransformers.Remove(_typography);
            ClearViewportAnchor();
            _pendingCode = null;
            _pendingTable = null;
            _blockMeasure?.Abort();
            _blockMeasure = null;
            _view.VisualLinesChanged -= AlignInlineObjects;
            _editor.TextArea.SelectionChanged -= PictureSelectionChanged;
            if (_checkingCaret) _view.LayoutUpdated -= FinishEditCaret;
            _checkingCaret = false;
            _view.ScrollOffsetChanged -= PositionCaret;
            _editor.TextArea.Caret.PositionChanged -= PositionCaret;
            _editor.TextArea.IsKeyboardFocusedChanged -= FocusCaret;
            if (_caretLayer?.RenderTransform == _caretTransform) _caretLayer.ClearValue(UIElement.RenderTransformProperty);
            _caretLayer = null;
        }

        private sealed class LineDecoration(DocumentLine line)
        {
            internal DocumentLine Line { get; } = line;
            internal int LayoutOffset { get; } = line.Offset;
            internal int LayoutEnd { get; } = line.EndOffset;
            internal int OffsetDelta => Line.Offset - LayoutOffset;
            internal byte Heading { get; set; }
            internal byte ListedQuotes { get; set; }
            internal ushort QuoteListDepth { get; set; }
            internal int QuoteDepth { get; set; }
            internal int QuotePrefix { get; set; }
            internal ushort ListDepth { get; set; }
            // Zero starts a list, positive values locate the previous item's
            // content, and -1 marks a continuation paragraph without a bullet.
            internal int PreviousListColumn { get; set; }
            internal int CodeLine { get; set; }
            internal bool Code => CodeLine != 0;
            internal bool HasBrokenImage { get; set; }
            internal PictureEdge PictureEdge { get; set; }
            internal RichBlock? Rich { get; set; }
            private MarkdownDocumentLayout.InlineRange _range;
            internal ReadOnlySpan<MarkdownInlineDecoration> Inlines => _range.Items;
            internal Dictionary<int, WeakReference<Border>>? InlinePreviews { get; set; }

            internal void SetInlines(MarkdownDocumentLayout layout, int start, int count)
            {
                var range = layout.Range(start, count);
                _range = Inlines.IsEmpty ? range : range.WithLeading(Inlines[0]);
            }

            internal void ReusePreviews(LineDecoration old)
            {
                // A replacement path is still being typed. Keep the status on
                // the source row until decoding succeeds, even between attempts.
                if (old.Rich is { ShowImageSource: true } && Rich is { Decoration.Kind: MarkdownBlockKind.Image })
                    Rich.ShowImageSource = true;
                // Retain a mounted inline object while AvalonEdit rebuilds its text
                // run after an image or formula changes size. Offscreen objects can
                // be collected with the visual line.
                if (old.Rich is { } rich && Rich is { } current && rich.First == current.First &&
                    (rich.Last == current.Last || current.Decoration.Kind == MarkdownBlockKind.Code) &&
                    rich.Decoration.Kind == current.Decoration.Kind && CanReuse(rich, current))
                {
                    current.Preview = rich.Preview;
                    current.PictureSize = rich.PictureSize;
                    if (current.Decoration.Kind == MarkdownBlockKind.Image && rich.Source != current.Source &&
                        current.Preview?.TryGetTarget(out var frame) == true && frame.Child is MarkdownPicture picture)
                        picture.UpdateAlt(PictureAlt(current.Source));
                }
                static bool CanReuse(RichBlock oldBlock, RichBlock next)
                {
                    if (next.Decoration.Container?.Continuation != oldBlock.Decoration.Container?.Continuation ||
                        next.Decoration.Container?.ListDepth != oldBlock.Decoration.Container?.ListDepth) return false;
                    if (next.Decoration.Kind == MarkdownBlockKind.Table) return oldBlock.Decoration.Level == next.Decoration.Level;
                    if (next.Decoration.Kind == MarkdownBlockKind.Code) return true;
                    if (oldBlock.Decoration.Value != next.Decoration.Value) return false;
                    // The click handler captures the image column after any quote markers.
                    if (next.Decoration.Kind == MarkdownBlockKind.Image &&
                        oldBlock.Decoration.Start - oldBlock.LayoutStart != next.Decoration.Start - next.LayoutStart) return false;
                    return oldBlock.Source == next.Source ||
                        next.Decoration.Kind == MarkdownBlockKind.Image && LoadedImage(oldBlock.Preview);
                }

                static bool LoadedImage(WeakReference<Border>? box) =>
                    box?.TryGetTarget(out var preview) == true && preview.Child is MarkdownPicture { Child: Image };

                if (old.InlinePreviews is not { } previews) return;
                // Inserting text before a single loaded image moves its source
                // column. Preserve the decoded pixels and update the hit target.
                if (Line == old.Line && Inlines is [{ Kind: MarkdownInlineKind.Image } moved] &&
                    old.Inlines is [{ Kind: MarkdownInlineKind.Image } prior] && moved.Value == prior.Value &&
                    moved.Start - LayoutOffset != prior.Start - old.LayoutOffset &&
                    previews.TryGetValue(prior.Start - old.LayoutOffset, out var saved) &&
                    saved.TryGetTarget(out var existing) &&
                    existing is MarkdownObjectBorder { Child: MarkdownPicture { Child: Image } } box)
                {
                    box.SourceColumn = moved.Start - LayoutOffset;
                    (InlinePreviews ??= [])[box.SourceColumn] = saved;
                    return;
                }
                foreach (var item in Inlines)
                {
                    if (item.Kind is not (MarkdownInlineKind.Math or MarkdownInlineKind.Image)) continue;
                    var column = item.Start - LayoutOffset;
                    if (!previews.TryGetValue(column, out var retained)) continue;
                    foreach (var candidate in old.Inlines)
                    {
                        if (candidate.Start - old.LayoutOffset != column || candidate.Kind != item.Kind ||
                            candidate.Value != item.Value) continue;
                        if (item.Kind == MarkdownInlineKind.Image)
                        {
                            if (PictureError(retained)) HasBrokenImage = true;
                            else if (!LoadedImage(retained)) continue;
                        }
                        else if (candidate.Length != item.Length) continue;
                        (InlinePreviews ??= [])[column] = retained;
                        break;
                    }
                }
            }
        }

        private sealed class RichBlock(DocumentLine first, DocumentLine last, MarkdownBlockDecoration decoration, string source)
        {
            internal DocumentLine First { get; } = first;
            internal DocumentLine Last { get; } = last;
            internal MarkdownBlockDecoration Decoration { get; } = decoration;
            internal string Source { get; set; } = source;
            internal int LayoutStart { get; } = first.Offset;
            internal WeakReference<Border>? Preview { get; set; }
            internal MarkdownPicture.Dimensions? PictureSize { get; set; }
            internal bool RevealOnCaret => Decoration.Kind is not (MarkdownBlockKind.Table or MarkdownBlockKind.Code);
            internal bool ShowImageSource { get; set; }
            // Keep the body editable as math, even when it is an empty line.
            internal bool BlankMath => Decoration.Kind == MarkdownBlockKind.Math && string.IsNullOrWhiteSpace(Decoration.Value);
            internal bool AlwaysShowSource => ShowImageSource || BlankMath;
            internal bool RevealedAt(RichBlock? caretBlock) => AlwaysShowSource || RevealOnCaret && ReferenceEquals(this, caretBlock);
            internal bool Contains(int offset) => offset >= First.Offset && offset <= Last.EndOffset;
        }

        private sealed class MarkdownElements(MarkdownPresentation owner) : VisualLineElementGenerator
        {
            private LineDecoration? _line;
            private MarkdownInlineDecoration? _item;
            private int _inlineIndex, _delta;
            private RichBlock? _rich;
            private FormulaPiece[]? _pieces;
            private int _next;
            private int _offset;

            public override void StartGeneration(ITextRunConstructionContext context)
            {
                base.StartGeneration(context);
                _pieces = null;
                var first = context.VisualLine.FirstDocumentLine;
                var current = owner.Current;
                _line = current ? owner._lines.GetValueOrDefault(first) : null;
                _inlineIndex = 0;
                _delta = _line?.OffsetDelta ?? 0;
                _rich = _line?.Rich is { } block && block.First == _line.Line && !block.RevealedAt(owner._caretLine?.Rich) ? block : null;
                if (owner._upcomingBlocks is not { Count: > 0 } queue || !current) return;
                if (queue.Remove(first, out var upcoming)) owner.PrepareBlock(upcoming);
                // Only the first line of a mounted block is generated. Several
                // distinct triggers can fall in its last twelve source rows.
                if (_rich == null || _rich.Last == first || queue.Count == 0) return;
                int last = _rich.Last.LineNumber;
                var row = owner._document.GetLineByNumber(Math.Max(first.LineNumber + 1, last - 11));
                for (; row != null; row = row.NextLine)
                {
                    if (queue.TryGetValue(row, out upcoming) && upcoming.Decoration.Kind == MarkdownBlockKind.Code)
                    {
                        queue.Remove(row);
                        owner.PrepareBlock(upcoming);
                    }
                    if (row == _rich.Last) break;
                }
            }

            private bool NeedsCodeWrapping(MarkdownInlineDecoration code)
            {
                // Avoid shaping short code as individual glyphs when the entire
                // prefix fits even at full-width advances. Objects, tabs and
                // headings can exceed that estimate and always use the grid.
                var line = _line!;
                // A row consisting solely of code has no prose glyph to
                // establish the 27 DIP baseline grid.
                if (code.RevealStart <= line.LayoutOffset && code.RevealStart + code.RevealLength >= line.LayoutEnd)
                    return true;
                var length = code.End - line.LayoutOffset;
                var available = owner._view.ActualWidth;
                var prefix = length - code.Length;
                var advance = Math.Max(owner.VisualSize, owner._editor.FontSize);
                if (line.Heading != 0 || prefix * advance + code.Length * owner._editor.GridCellWidth >= available)
                    return true;
                foreach (var item in line.Inlines)
                {
                    // A picture anywhere on the row can stretch a normal text background.
                    if (item.Kind == MarkdownInlineKind.Image ||
                        item.Start < code.Start && item.Kind is MarkdownInlineKind.Math or MarkdownInlineKind.Marker) return true;
                }
                if (owner._document.IndexOf('\t', line.Line.Offset, length) >= 0) return true;
                // Emoji need the same sprite renderer even on a wide line.
                // Ordinary ASCII can fit at half width in the editor font.
                var fitsFullWidth = length * advance < available;
                if (!fitsFullWidth && prefix * advance + code.Length * owner._editor.FontSize * .7 >= available) return true;
                for (int i = code.Start + _delta, end = i + code.Length; i < end; i++)
                {
                    var value = owner._document.GetCharAt(i);
                    if (fitsFullWidth ? FixedGridUnicode.EmojiMarker(value) : value > 127) return true;
                }
                return false;
            }

            public override int GetFirstInterestedOffset(int startOffset)
            {
                var first = CurrentContext.VisualLine.FirstDocumentLine;
                // An editable blank paragraph needs the same baseline before
                // and after typing. Embedded blocks reserve their own edge rows.
                if (first.Length == 0 && startOffset == first.Offset && owner.Current &&
                    first.PreviousLine is { } previous &&
                    (owner._listExit is { AtEnd: true } exit && exit.Row == first && first.NextLine == null ||
                    first.NextLine is { } next && _line is not ({ Rich: not null } or { Code: true }) &&
                    owner._lines.GetValueOrDefault(previous) is not ({ Rich: not null } or { Code: true }) &&
                    // The first empty line may become the closing fence.
                    // Keep its following gap at the code frame's edge height.
                    !(previous.Length == 0 && previous.PreviousLine is { } body &&
                      owner._lines.GetValueOrDefault(body)?.CodeLine == -1) &&
                    owner._lines.GetValueOrDefault(next) is not ({ Rich: not null } or { Code: true }))) return startOffset;
                if (_pieces != null && _offset == startOffset) return startOffset;
                // A formula may have consumed entire source rows. Continue
                // scanning its last row for code, links and further formulas.
                if (_line != null && startOffset > _line.Line.EndOffset && _rich == null)
                {
                    _line = owner.LineAt(startOffset);
                    _delta = _line?.OffsetDelta ?? 0;
                    _inlineIndex = 0;
                }
                if (_rich is { } rich && rich.First.Offset == startOffset) return startOffset;
                if (_rich is { RevealOnCaret: false } && startOffset == owner._document.TextLength) return startOffset;
                if (_line is null) return -1;
                // A zero-length object at the end keeps the live preview below
                // the editable source without adding a document character.
                if (_line.Rich is { Decoration.Kind: MarkdownBlockKind.Image or MarkdownBlockKind.Math } block &&
                    !block.BlankMath && block.Last == _line.Line && block.RevealedAt(owner._caretLine?.Rich))
                    return startOffset <= block.Last.EndOffset ? block.Last.EndOffset : -1;
                // AvalonEdit asks each generator for the next offset in source order.
                // Another generator can win, so keep the candidate until we pass it.
                var items = _line.Inlines;
                for (; _inlineIndex < items.Length; _inlineIndex++)
                {
                    ref readonly var item = ref items[_inlineIndex];
                    var position = item.Start + _delta;
                    if (position < startOffset) continue;
                    var code = item.Kind == MarkdownInlineKind.Code;
                    if (!item.IsReplacement && !code) continue;
                    if (!code && Reveals(_line, item, owner._caret)) continue;
                    _item = item;
                    return position;
                }
                return -1;
            }

            public override VisualLineElement? ConstructElement(int offset)
            {
                if (CurrentContext.VisualLine.FirstDocumentLine is { Length: 0 } empty)
                    return new OutsideRow(empty.NextLine == null ? 24 + MarkdownLineHeight :
                        owner.IsSeparator(empty) ? 24 : MarkdownLineHeight);
                if (_rich is { } rich && offset == rich.First.Offset)
                {
                    var element = owner.RenderRich(rich);
                    if (element is Border frame) owner.RememberBlock(rich, frame);
                    return new InlineObjectElement(rich.Last.EndOffset - offset, element);
                }
                if (_rich is { RevealOnCaret: false } && offset == owner._document.TextLength)
                    return new OutsideRow();
                if (_line?.Rich is { Decoration.Kind: MarkdownBlockKind.Image or MarkdownBlockKind.Math } block && offset == block.Last.EndOffset)
                {
                    var preview = owner.RenderRich(block);
                    return block.ShowImageSource
                        ? new InlineObjectElement(0, preview) : new PreviewRow(preview, owner._view.ActualWidth);
                }
                if (_item is { Kind: MarkdownInlineKind.Math } math)
                {
                    if (_pieces == null)
                    {
                        var box = owner.RenderInline(_line!, math);
                        if (box.Tag is not FormulaPiece[] pieces) return new InlineObjectElement(math.Length, box);
                        _pieces = pieces;
                        _next = 0;
                    }
                    var piece = _pieces[_next++];
                    if (_next == _pieces.Length) _pieces = null;
                    _offset = offset + piece.Length;
                    return new InlineObjectElement(piece.Length, piece.Box);
                }
                return _item switch
                {
                    { Kind: MarkdownInlineKind.Code } code => new InlineCodeText(owner._editor, CurrentContext.VisualLine,
                        code.Length, NeedsCodeWrapping(code), Reveals(_line!, code, owner._caret),
                        code.RevealStart >= _line!.LayoutOffset, code.RevealStart + code.RevealLength <= _line.LayoutEnd),
                    { Kind: MarkdownInlineKind.Hidden } item => new HiddenMarker(item.Length,
                        item.Value == MarkdownDocumentLayout.CodePadding,
                        item.RevealLength <= item.Length || _line!.Heading > 0 && owner._document.GetCharAt(offset) == '#'
                            ? null : item.Start == item.RevealStart),
                    { Kind: MarkdownInlineKind.Marker or MarkdownInlineKind.Task } item
                        when _line is { ListDepth: > 0 } && item.Start == _line.LayoutOffset + _line.QuotePrefix =>
                        new ListMarker(item.Length, item.Value!, _line.ListDepth * owner.VisualSize * 2, owner.VisualSize),
                    { Kind: MarkdownInlineKind.Marker } item => new FormattedTextElement(item.Value ?? "", item.Length),
                    { Kind: MarkdownInlineKind.Task } item => new TaskMarker(item.Value ?? "", item.Length),
                    { Kind: MarkdownInlineKind.Image } item => new InlineObjectElement(item.Length, owner.RenderInline(_line!, item)),
                    _ => null
                };
            }
        }

        // Keep one editable AvalonEdit span and its UTF-16 offsets. Only the
        // formatter gets grapheme-sized runs, so identifiers can fill a partial row.
        private sealed class InlineCodeText(LatexEditor editor, VisualLine line, int length, bool grid, bool editing,
            bool first, bool last) : VisualLineText(line, length)
        {
            private string? _text;
            private static readonly string[] Ascii = Enumerable.Range(32, 95).Select(i => ((char)i).ToString()).ToArray();

            // Glyph bounds are stable for the lifetime of this formatted line.
            // Reuse them when only the outer viewport offset changes.
            private Rect _first;
            private List<Rect>? _continuations;

            internal void DrawBackground(DrawingContext drawing, Brush fill, Vector scroll)
            {
                var visual = ParentVisualLine;
                if (_first.Width == 0)
                {
                    var column = 0;
                    double y = 0;
                    var rows = visual.TextLines;
                    var em = TextRunProperties.FontRenderingEmSize;
                    // Code-only rows have a shorter ascent than mixed prose.
                    double Center(TextLine line) => line.Baseline - Math.Min(em * (grid ? .46 : .42), line.Height * .285);
                    for (int i = 0; i < rows.Count; i++)
                    {
                        var row = rows[i];
                        int start = Math.Max(VisualColumn, column);
                        int end = Math.Min(VisualColumn + VisualLength, column + row.Length);
                        if (end > start)
                        {
                            var left = row.GetDistanceFromCharacterHit(new CharacterHit(start, 0));
                            var right = row.GetDistanceFromCharacterHit(new CharacterHit(end - 1, 1));
                            // Keep a two-DIP gap centered between adjacent rows,
                            // even when only one of them contains Chinese prose.
                            var center = Center(row);
                            var half = em * (2.0 / 3);
                            var top = center - half;
                            var bottom = center + half;
                            if (i > 0)
                                top = Math.Max(top, (center + Center(rows[i - 1]) - rows[i - 1].Height) / 2 + 1);
                            if (i + 1 < rows.Count)
                                bottom = Math.Min(bottom, (center + row.Height + Center(rows[i + 1])) / 2 - 1);
                            if (first && start == VisualColumn && start > column)
                                left = editing ? left - em * .22 : row.GetDistanceFromCharacterHit(new CharacterHit(start - 1, 0));
                            if (last && end == VisualColumn + VisualLength && end < column + row.Length)
                                right = editing ? right + em * .22 : row.GetDistanceFromCharacterHit(new CharacterHit(end, 1));
                            var rect = new Rect(Math.Min(left, right), y + top, Math.Abs(right - left), bottom - top);
                            if (_first.Width == 0) _first = rect;
                            else (_continuations ??= []).Add(rect);
                        }
                        column += row.Length;
                        if (column >= VisualColumn + VisualLength) break;
                        y += row.Height;
                    }
                }
                // A round end marks a delimiter. At a soft wrap, keep both
                // sides of the break square, including every intermediate row.
                Paint(_first, first, last && _continuations == null);
                if (_continuations == null) return;
                for (var i = 0; i < _continuations.Count; i++)
                    Paint(_continuations[i], false, last && i == _continuations.Count - 1);

                void Paint(Rect bounds, bool roundLeft, bool roundRight)
                {
                    bounds.Offset(-scroll.X, visual.VisualTop - scroll.Y);
                    if (!roundLeft && !roundRight)
                    {
                        drawing.DrawRectangle(fill, null, bounds);
                        return;
                    }
                    var radius = Math.Min(4.5, bounds.Width / 2);
                    drawing.DrawRoundedRectangle(fill, null, bounds, radius, radius);
                    if (roundLeft && roundRight) return;
                    var x = roundLeft ? bounds.Right - radius : bounds.Left;
                    drawing.DrawRectangle(fill, null, new Rect(x, bounds.Top, radius, bounds.Height));
                }
            }

            protected override VisualLineText CreateInstance(int length) =>
                new InlineCodeText(editor, ParentVisualLine, length, grid, editing, first, last);

            public override TextRun CreateTextRun(int startVisualColumn, ITextRunConstructionContext context)
            {
                if (!grid)
                {
                    TextRunProperties.SetBaselineAlignment(BaselineAlignment.Center);
                    return base.CreateTextRun(startVisualColumn, context);
                }
                _text ??= ParentVisualLine.Document.GetText(ParentVisualLine.StartOffset + RelativeTextOffset, DocumentLength);
                var index = startVisualColumn - VisualColumn;
                var count = System.Globalization.StringInfo.GetNextTextElementLength(_text, index);
                var ascii = count == 1 && _text[index] is >= ' ' and <= '~';
                var glyph = ascii ? Ascii[_text[index] - ' '] : _text.Substring(index, count);
                var cells = ascii ? 1 : FixedGridUnicode.CellCount(glyph, index, editor.Options.IndentationSize);
                return new FixedGridRun(editor, glyph, cells, editor.GridCellWidth, TextRunProperties, context.TextView, inlineCode: true);
            }
        }

        // The file ends at the block's closing delimiter. Reserve the next
        // baseline without inserting a newline or moving any existing row.
        private sealed class OutsideRow(double height = 0) : VisualLineElement(1, 0)
        {
            private static readonly (double Height, double Baseline) Metrics = MeasureText();

            private static (double, double) MeasureText()
            {
                var sample = new FormattedText("字", System.Globalization.CultureInfo.CurrentCulture,
                    FlowDirection.LeftToRight, ReadingTypeface, AiChatTypography.FontSize, Brushes.Black, 1);
                return (sample.Height, sample.Baseline);
            }

            public override int GetVisualColumn(int relativeTextOffset) => VisualColumn;
            // An empty paragraph has one document position. The trailing
            // edge of its height placeholder must not add a second stop.
            public override bool HandlesLineBorders => height > 0;
            public override int GetNextCaretPosition(int visualColumn, LogicalDirection direction, CaretPositioningMode mode)
            {
                if (height == 0) return base.GetNextCaretPosition(visualColumn, direction, mode);
                var before = direction == LogicalDirection.Forward
                    ? visualColumn < VisualColumn : visualColumn > VisualColumn;
                return before ? VisualColumn : -1;
            }

            public override TextRun CreateTextRun(int startVisualColumn, ITextRunConstructionContext context)
            {
                TextRunProperties.SetTypeface(ReadingTypeface);
                TextRunProperties.SetFontRenderingEmSize(AiChatTypography.FontSize);
                return new OutsideRun(TextRunProperties, context.TextView, height);
            }

            private sealed class OutsideRun(TextRunProperties properties, TextView view, double height) : TextEmbeddedObject
            {
                public override LineBreakCondition BreakBefore => LineBreakCondition.BreakAlways;
                public override LineBreakCondition BreakAfter => LineBreakCondition.BreakRestrained;
                public override bool HasFixedSize => true;
                public override CharacterBufferReference CharacterBufferReference => new();
                public override int Length => 1;
                public override TextRunProperties Properties => properties;
                public override TextEmbeddedObjectMetrics Format(double remainingParagraphWidth)
                {
                    if (height > 0) return new(0, height, height - (MarkdownLineHeight - MarkdownBaseline));
                    var gap = view.DefaultLineHeight;
                    return new(Math.Max(1, view.ActualWidth - 1), gap + Metrics.Height, gap + Metrics.Baseline);
                }
                public override Rect ComputeBoundingBox(bool rightToLeft, bool sideways) => Rect.Empty;
                public override void Draw(DrawingContext drawingContext, Point origin, bool rightToLeft, bool sideways) { }
            }
        }

        private sealed class PreviewRow(UIElement element, double width) : InlineObjectElement(0, element)
        {
            public override TextRun CreateTextRun(int startVisualColumn, ITextRunConstructionContext context) =>
                new PreviewRun(TextRunProperties, Element, width);

            private sealed class PreviewRun(TextRunProperties properties, UIElement content, double width) : InlineObjectRun(1, properties, content)
            {
                public override LineBreakCondition BreakBefore => LineBreakCondition.BreakAlways;
                public override TextEmbeddedObjectMetrics Format(double remainingParagraphWidth)
                {
                    var metrics = base.Format(remainingParagraphWidth);
                    return new(Math.Max(metrics.Width, width - 1), metrics.Height, metrics.Baseline);
                }
            }
        }

        private sealed class HiddenMarker(int length, bool codePadding, bool? opening) : VisualLineElement(1, length)
        {
            internal bool? Opening => opening;

            public override TextRun CreateTextRun(int startVisualColumn, ITextRunConstructionContext context) =>
                codePadding && RelativeTextOffset > 0 && RelativeTextOffset + DocumentLength < context.VisualLine.FirstDocumentLine.Length
                    ? new PaddingRun(TextRunProperties, opening == true) :
                codePadding ? new TextCharacters(MarkdownDocumentLayout.CodePadding, TextRunProperties) :
                // The outer markers supply the reading font metrics on rows
                // made entirely of code. Interior markers need no glyph shaping.
                RelativeTextOffset == 0 || RelativeTextOffset + DocumentLength == context.VisualLine.FirstDocumentLine.Length
                    ? new TextCharacters("\u2060", TextRunProperties)
                    : new TextHidden(1);
        }

        private sealed class PaddingRun(TextRunProperties props, bool opening) : TextEmbeddedObject
        {
            public override LineBreakCondition BreakBefore => opening ? LineBreakCondition.BreakPossible : LineBreakCondition.BreakRestrained;
            public override LineBreakCondition BreakAfter => opening ? LineBreakCondition.BreakRestrained : LineBreakCondition.BreakPossible;
            public override bool HasFixedSize => true;
            public override CharacterBufferReference CharacterBufferReference => new();
            public override int Length => 1;
            public override TextRunProperties Properties => props;
            public override TextEmbeddedObjectMetrics Format(double remainingParagraphWidth) => new(4.25, 0, 0);
            public override Rect ComputeBoundingBox(bool rightToLeft, bool sideways) => Rect.Empty;
            public override void Draw(DrawingContext drawingContext, Point origin, bool rightToLeft, bool sideways) { }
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
                if (info?.Rich is { } rich && !rich.RevealedAt(owner._caretLine?.Rich)) return;
                var size = owner.VisualSize;
                var heading = info?.Heading ?? 0;
                var factor = heading switch { 1 => 1.85, 2 => 1.48, 3 => 1.23, 4 => 1.10, _ => 1d };
                var code = info?.Code == true || info?.Rich is not null;
                var typeface = info?.Rich?.ShowImageSource == true ? owner.PictureSourceFace : code
                    ? owner.SourceFace
                    : (heading > 0 ? HeadingTypeface : ReadingTypeface);
                ApplyLineFont(line, typeface, code ? owner._editor.FontSize : size * factor);
                if (info is null || info.Inlines.IsEmpty) return;
                var delta = info.OffsetDelta;
                foreach (var style in info.Inlines)
                {
                    if (style.IsReplacement) continue;
                    var start = style.Start + delta;
                    if (style.Kind is MarkdownInlineKind.Link or MarkdownInlineKind.Code && style.RevealStart >= 0 && Reveals(info, style, owner._caret))
                    {
                        var left = style.RevealStart + delta;
                        ChangeLinePart(left < line.Offset ? start : left, Math.Min(line.EndOffset, left + style.RevealLength), element =>
                        {
                            element.TextRunProperties.SetTypeface(owner.SourceFace);
                            element.TextRunProperties.SetFontRenderingEmSize(owner._editor.FontSize);
                        });
                    }
                    ChangeLinePart(start, start + style.Length, element => ApplyStyle(element, style.Kind));
                }
                foreach (var marker in info.Inlines)
                    if (marker.IsReplacement && Reveals(info, marker, owner._caret))
                    {
                        var start = marker.Start + delta;
                        var end = start + marker.Length;
                        if (marker.Kind == MarkdownInlineKind.Math) ColorizeMath(line, start, end);
                        else if (marker.Kind == MarkdownInlineKind.Image && PictureError(info.InlinePreviews?.GetValueOrDefault(marker.Start - info.LayoutOffset)))
                            ApplyRangeFont(start, end, owner.PictureSourceFace, owner._editor.FontSize);
                        else ChangeLinePart(start, end, element => element.TextRunProperties.SetForegroundBrush(Brush("Muted")));
                    }
            }

            private void ApplyLineFont(DocumentLine line, Typeface face, double size)
            {
                if (line.Length == 0) return;
                // A plain paragraph already spans exactly one text element.
                if (CurrentElements.Count == 1 && CurrentElements[0] is VisualLineText text &&
                    text.RelativeTextOffset == 0 && text.DocumentLength == line.Length)
                {
                    text.TextRunProperties.SetTypeface(face);
                    text.TextRunProperties.SetFontRenderingEmSize(size);
                    return;
                }
                ApplyRangeFont(line.Offset, line.EndOffset, face, size);
            }

            private void ApplyRangeFont(int start, int end, Typeface face, double size) =>
                ChangeLinePart(start, end, element =>
                {
                    element.TextRunProperties.SetTypeface(face);
                    element.TextRunProperties.SetFontRenderingEmSize(size);
                });

            private void ColorizeMath(DocumentLine line, int start, int end)
            {
                var opening = owner.MathOpeningLength(start);
                var left = Math.Max(line.Offset, start);
                var right = Math.Min(line.EndOffset, end);
                ChangeLinePart(left, right, element =>
                {
                    element.TextRunProperties.SetTypeface(owner.SourceFace);
                    element.TextRunProperties.SetFontRenderingEmSize(owner._editor.FontSize);
                    element.TextRunProperties.SetForegroundBrush(Brush("Muted"));
                });
                left = Math.Max(left, start + opening);
                right = Math.Min(right, end - opening);
                if (left < right)
                    ChangeLinePart(left, right,
                        element => element.TextRunProperties.SetForegroundBrush(Brush("SyntaxMath")));
            }

            private void ApplyStyle(VisualLineElement element, MarkdownInlineKind kind)
            {
                var props = element.TextRunProperties;
                var typeface = props.Typeface;
                switch (kind)
                {
                    case MarkdownInlineKind.Bold:
                        props.SetTypeface(new Typeface(typeface.FontFamily, typeface.Style, FontWeights.Bold, typeface.Stretch)); break;
                    case MarkdownInlineKind.Italic:
                        props.SetTypeface(new Typeface(typeface.FontFamily, FontStyles.Italic, typeface.Weight, typeface.Stretch)); break;
                    case MarkdownInlineKind.Underline:
                        props.SetTextDecorations(TextDecorations.Underline); break;
                    case MarkdownInlineKind.Strike:
                        props.SetTextDecorations(TextDecorations.Strikethrough); break;
                    case MarkdownInlineKind.Code:
                        props.SetTypeface(owner.SourceFace);
                        props.SetFontRenderingEmSize(owner._editor.FontSize);
                        break;
                    case MarkdownInlineKind.Link:
                        if (element is InlineObjectElement { Element: Border { Child: MarkdownPicture } }) break;
                        props.SetForegroundBrush(Brush("Accent")); props.SetTextDecorations(TextDecorations.Underline); break;
                }
            }
        }
    }
}
