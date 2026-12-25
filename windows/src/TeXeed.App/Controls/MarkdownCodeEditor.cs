using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using ICSharpCode.AvalonEdit;
using ICSharpCode.AvalonEdit.Document;
using ICSharpCode.AvalonEdit.Highlighting;
using ICSharpCode.AvalonEdit.Rendering;

namespace TeXeed.App.Controls;

internal sealed partial class MarkdownCodeEditor : DockPanel
{
    internal TextEditor Body { get; } = new CodeTextEditor();
    private string? _token;
    private string _source = "";
    private bool _syncing;
    private bool _interacted;
    private readonly Action<bool> _undo;
    internal DocumentLine Anchor { get; private set; }

    // Only recycle passive previews. An editor the user entered may still
    // own selection, keyboard state or a pending input operation.
    internal bool CanRecycle => !_interacted && !IsLoaded && !IsMouseCaptureWithin &&
        Body.SelectionLength == 0 && Body.CaretOffset == 0 && Body.HorizontalOffset == 0 &&
        !Body.Document.UndoStack.CanUndo && !Body.Document.UndoStack.CanRedo;

    protected override void OnIsKeyboardFocusWithinChanged(DependencyPropertyChangedEventArgs e)
    {
        if (IsKeyboardFocusWithin) _interacted = true;
        base.OnIsKeyboardFocusWithinChanged(e);
    }

    internal void Rebind(DocumentLine anchor, string source)
    {
        Anchor = anchor;
        _syncing = true;
        try
        {
            Body.Document = new TextDocument(source);
            Sync(source);
        }
        finally { _syncing = false; }
    }

    private sealed class CodeNumbers(TextEditor editor) : EditorLineNumbers(editor)
    {
        protected override void OnRender(DrawingContext context)
        {
            DrawGutter(context);
            if (TextView is not { VisualLinesValid: true } view) return;
            var face = new Typeface(TextBlock.GetFontFamily(this), FontStyles.Normal, TextBlock.GetFontWeight(this), FontStretches.Normal);
            var dpi = VisualTreeHelper.GetDpi(this).PixelsPerDip;
            var size = TextBlock.GetFontSize(this);
            var brush = TextBlock.GetForeground(this);
            // Line numbers use only ten glyphs. Shape each integer directly instead
            // of invoking the paragraph formatter on every row of every repaint.
            Span<ushort> digits = stackalloc ushort[10];
            Span<double> widths = stackalloc double[10];
            if (face.TryGetGlyphTypeface(out var font))
            {
                for (var i = 0; i < 10; i++)
                {
                    if (!font.CharacterToGlyphMap.TryGetValue('0' + i, out var glyph) || glyph == 0)
                    {
                        font = null;
                        break;
                    }
                    digits[i] = glyph;
                    widths[i] = font.AdvanceWidths[glyph] * size;
                }
            }
            foreach (var line in view.VisualLines)
            {
                var index = line.FirstDocumentLine.LineNumber;
                if (index <= 1 || index == view.Document.LineCount) continue;
                var text = (index - 1).ToString(System.Globalization.CultureInfo.InvariantCulture);
                var top = line.VisualTop - view.VerticalOffset;
                if (font == null)
                {
                    var number = new FormattedText(text, System.Globalization.CultureInfo.InvariantCulture,
                        FlowDirection.LeftToRight, face, size, brush, dpi);
                    context.DrawText(number, new Point(ActualWidth - number.Width, top));
                    continue;
                }
                var indices = new ushort[text.Length];
                var advances = new double[text.Length];
                var x = ActualWidth;
                for (var i = 0; i < text.Length; i++)
                {
                    var d = text[i] - '0';
                    indices[i] = digits[d];
                    advances[i] = widths[d];
                    x -= widths[d];
                }
                var origin = new Point(x, top + line.TextLines[0].Baseline);
                context.DrawGlyphRun(brush, new GlyphRun(font, 0, false, size, (float)dpi, indices, origin,
                    advances, null, null, null, null, null, null));
            }
        }
    }

    private readonly TextView _viewport;
    private DispatcherOperation? _reveal;
    private double _inputOffset;

    // The full-height editor has no vertical scroll range of its own. Reveal
    // the actual caret line after a key edit, never the entire embedded block.
    private void RevealAfterInput()
    {
        if (_reveal != null || !Body.TextArea.IsKeyboardFocused || !IsVisible) return;
        _inputOffset = _viewport.VerticalOffset;
        _reveal = Dispatcher.InvokeAsync(RevealLine, DispatcherPriority.Loaded);
    }

    private void RevealLine()
    {
        _reveal = null;
        var area = Body.TextArea;
        if (!area.IsKeyboardFocused || !IsVisible || !_viewport.IsAncestorOf(this) ||
            _inputOffset != _viewport.VerticalOffset || !area.TextView.VisualLinesValid) return;
        var view = area.TextView;
        var line = view.GetVisualLine(area.Caret.Line);
        if (line == null) return;
        // Direct replacements (pairing and newline) bypass AvalonEdit's
        // normal horizontal caret reveal. Show the indentation on a new row.
        var horizontal = (IScrollInfo)view;
        if (horizontal.ExtentWidth > horizontal.ViewportWidth && horizontal.ViewportWidth > 0)
        {
            var x = view.GetVisualPosition(area.Caret.Position, VisualYPosition.LineMiddle).X;
            var right = horizontal.ViewportWidth - 3;
            var left = horizontal.HorizontalOffset;
            if (x < left || x > left + right)
            {
                horizontal.SetHorizontalOffset(x < left ? Math.Max(0, x - right / 4) : x - right);
                horizontal.ScrollOwner?.InvalidateScrollInfo();
            }
        }
        var top = view.TranslatePoint(new Point(0, line.VisualTop - view.VerticalOffset), _viewport).Y;
        var bottom = top + line.Height;
        var delta = top < 0 ? top : Math.Max(0, bottom - _viewport.ActualHeight);
        if (Math.Abs(delta) < .01) return;
        var scroll = (IScrollInfo)_viewport;
        scroll.SetVerticalOffset(_inputOffset + delta);
        scroll.ScrollOwner?.InvalidateScrollInfo();
    }

    internal MarkdownCodeEditor(TextView viewport, DocumentLine anchor, string source, FontFamily font, FontWeight weight, double size, bool readOnly,
        Func<DocumentLine, string, int, int, string, bool> replace, Action<bool> undo, Action<DocumentLine, Key> exit)
    {
        Anchor = anchor;
        _viewport = viewport;
        _undo = undo;
        Body.TextArea.TextEntering += CurrencyInput.OnEntering;
        new EditSequence().Attach(Body, () => _viewport.Document.UndoStack);
        Body.Loaded += (_, _) => SizeHorizontalBar(Body);
        static bool SizeHorizontalBar(DependencyObject node)
        {
            if (node is System.Windows.Controls.Primitives.ScrollBar { Orientation: Orientation.Horizontal } bar)
            {
                bar.MinHeight = bar.Height = 7;
                // Share the last line with the closing delimiter without reserving a row.
                bar.Margin = new Thickness(96, -14, 0, 0);
                return true;
            }
            for (int i = 0; i < VisualTreeHelper.GetChildrenCount(node); i++)
                if (SizeHorizontalBar(VisualTreeHelper.GetChild(node, i))) return true;
            return false;
        }
        Body.VerticalScrollBarVisibility = ScrollBarVisibility.Disabled;
        Body.ShowLineNumbers = true;
        var margins = Body.TextArea.LeftMargins;
        Body.TextArea.IsKeyboardFocusedChanged += EditorLineNumbers.Refresh;
        var numbers = new CodeNumbers(Body) { Margin = new Thickness(0, 0, 6, 0) };
        numbers.SetResourceReference(TextBlock.ForegroundProperty, "Muted");
        margins[margins.IndexOf(margins.OfType<ICSharpCode.AvalonEdit.Editing.LineNumberMargin>().Single())] = numbers;
        Body.FontFamily = font;
        Body.FontWeight = weight;
        Body.FontSize = size;
        Body.IsReadOnly = readOnly;
        Body.Margin = new Thickness(14, 0, 14, 0);
        Body.Padding = new Thickness(0);
        Body.Background = Brushes.Transparent;
        Body.SetResourceReference(TextEditor.ForegroundProperty, "EditorForeground");
        Body.SetResourceReference(TextEditor.LineNumbersForegroundProperty, "Muted");
        Body.HorizontalScrollBarVisibility = ScrollBarVisibility.Auto;
        // Focusing the embedded editor asks WPF to reveal the whole scroller.
        // On tall blocks this jumps to the far edge before the first drag delta.
        // Keep targeted caret/selection requests and horizontal scrolling intact.
        RequestBringIntoView += (_, e) =>
        {
            if (e.TargetObject is ScrollViewer && e.TargetRect.IsEmpty) e.Handled = true;
        };
        // A rapid sequence of pans can be interpreted as a double click by
        // the inner editor before the second button starts the outer pan.
        var area = Body.TextArea;
        ICSharpCode.AvalonEdit.Editing.Selection? selection = null;
        ICSharpCode.AvalonEdit.Document.ITextSourceVersion? version = null;
        AddHandler(Mouse.PreviewMouseDownEvent, new MouseButtonEventHandler((_, e) =>
        {
            _reveal?.Abort();
            _reveal = null;
            if (e.ChangedButton == MouseButton.Left && e.RightButton == MouseButtonState.Released)
            {
                selection = area.Selection;
                version = Body.Document.Version;
            }
            else if (e.Handled && e.ChangedButton == MouseButton.Right && e.LeftButton == MouseButtonState.Pressed &&
                selection != null && version == Body.Document.Version)
            {
                area.Selection = selection;
                selection = null;
                version = null;
            }
        }), true);
        AddHandler(Mouse.PreviewMouseUpEvent, new MouseButtonEventHandler((_, _) => { selection = null; version = null; }), true);
        Children.Add(Body);
        Sync(source);
        Body.PreviewKeyDown += (_, e) =>
        {
            if (e.Key is Key.Home or Key.End or Key.Left or Key.Right or Key.Up or Key.Down or Key.PageUp or Key.PageDown ||
                !Body.IsReadOnly && (e.Key is Key.Enter or Key.Tab or Key.Back or Key.Delete ||
                    Keyboard.Modifiers == ModifierKeys.Control && e.Key is Key.V or Key.X))
                RevealAfterInput();
            if (e.Key == Key.Enter && Keyboard.Modifiers == ModifierKeys.None && InsertCodeLine())
                e.Handled = true;
            else if (e.Key == Key.Back && Keyboard.Modifiers == ModifierKeys.None && RemoveEmptyPair())
                e.Handled = true;
            else if (Keyboard.Modifiers == ModifierKeys.Control && e.Key == Key.A)
            {
                e.Handled = true;
                SelectContent();
            }
            else if (e.Key == Key.Escape || Keyboard.Modifiers == ModifierKeys.None && Body.SelectionLength == 0 &&
                (e.Key switch
                {
                    Key.Left => Body.CaretOffset == 0,
                    Key.Right => Body.CaretOffset == Body.Document.TextLength,
                    Key.Up => area.Caret.Line == 1,
                    Key.Down => area.Caret.Line == Body.Document.LineCount,
                    _ => false
                }))
            {
                e.Handled = true;
                exit(Anchor, e.Key);
            }
            else if (Keyboard.Modifiers.HasFlag(ModifierKeys.Control) && e.Key is Key.Z or Key.Y)
            {
                e.Handled = true;
                _undo(e.Key == Key.Y || Keyboard.Modifiers.HasFlag(ModifierKeys.Shift));
            }
        };
        Body.TextChanged += (_, _) =>
        {
            if (_syncing) return;
            var prior = _source;
            var next = Body.Text;
            var previous = prior;
            var prefix = 0;
            while (prefix < Math.Min(previous.Length, next.Length) && previous[prefix] == next[prefix]) prefix++;
            var tail = 0;
            while (tail < Math.Min(previous.Length, next.Length) - prefix && previous[^(tail + 1)] == next[^(tail + 1)]) tail++;
            if (!replace(Anchor, prior, prefix, previous.Length - prefix - tail, next[prefix..^tail]))
                Sync(prior, true);
            else Sync(next);
        };
    }

    private static IHighlightingDefinition? ResolveLanguage(string token)
    {
        if (token.Length == 0) return null;
        switch (token.ToLowerInvariant())
        {
            case "csharp": token = "cs"; break;
            case "python3": token = "py"; break;
            case "asm" or "nasm": return CodeGrammar.Assembly.Value;
            case "rs" or "rust": return CodeGrammar.Rust.Value;
            case "sh" or "bash" or "shell" or "zsh": return CodeGrammar.Shell.Value;
            case "go" or "golang": return CodeGrammar.Go.Value;
            case "ts" or "tsx" or "typescript": return CodeGrammar.TypeScript.Value;
        }
        var manager = HighlightingManager.Instance;
        return manager.GetDefinitionByExtension("." + token) ?? manager.GetDefinition(token)
            ?? manager.HighlightingDefinitions.FirstOrDefault(
                def => string.Equals(def.Name, token, StringComparison.OrdinalIgnoreCase));
    }

    private static int _tabLayoutQueued;

    internal static bool NeedsTabLayout(string source) =>
        Volatile.Read(ref _tabLayoutQueued) == 0 && source.Contains('\t');

    // WPF's first tab incurs a font-specific shaping cost. Use the source
    // face without retaining the editor or passing document text to the worker.
    internal static void PrepareTabLayout(Typeface face, double size)
    {
        if (Interlocked.Exchange(ref _tabLayoutQueued, 1) != 0) return;
        _ = Task.Run(() =>
        {
            try
            {
                var sample = new FormattedText("x\tx", System.Globalization.CultureInfo.InvariantCulture,
                    FlowDirection.LeftToRight, face, size, Brushes.Black, 1);
                _ = sample.Width;
            }
            catch (Exception ex) when (ex is not OutOfMemoryException)
            {
                System.Diagnostics.Debug.WriteLine(ex);
            }
        });
    }

    // The first match loads the grammar and initializes its regular expressions.
    // Work on an isolated, bounded prefix. The editor always highlights live text.
    internal static void PrepareLanguage(string token, string source)
    {
        var prefix = source[..Math.Min(128, source.Length)];
        _ = Task.Run(() =>
        {
            try
            {
                if (ResolveLanguage(token) is not { } language) return;
                var sample = new ICSharpCode.AvalonEdit.Document.TextDocument(prefix);
                using var highlighter = new DocumentHighlighter(sample, language);
                for (var i = 1; i <= sample.LineCount; i++) highlighter.HighlightLine(i);
            }
            catch (Exception ex)
            {
                System.Diagnostics.Debug.WriteLine(ex);
            }
        });
    }

    internal void Sync(string source, bool force = false)
    {
        if (_source == source && !force) return;
        // Load an existing fence without replaying an edit or adding undo history.
        var initial = _token == null;
        if (initial) Body.Document = new ICSharpCode.AvalonEdit.Document.TextDocument(source);
        _source = source;
        var header = source.AsSpan(0, Math.Max(0, source.IndexOf('\n'))).Trim();
        if (!header.IsEmpty) header = header.TrimStart(header[0]).TrimStart();
        var end = 0;
        while (end < header.Length && !char.IsWhiteSpace(header[end])) end++;
        if (_token is null || !header[..end].SequenceEqual(_token))
        {
            _menu = null;
            _refreshMenu = null;
            _token = header[..end].ToString();
            var language = ResolveLanguage(_token);
            if (language != Body.SyntaxHighlighting) Body.SyntaxHighlighting = language;
        }
        if (!initial && Body.Text != source)
        {
            var caret = Body.CaretOffset;
            _syncing = true;
            try { Body.Text = source; Body.CaretOffset = Math.Min(caret, source.Length); }
            finally { _syncing = false; }
        }
    }
}
