using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using ICSharpCode.AvalonEdit;
using ICSharpCode.AvalonEdit.Highlighting;

namespace TeXeed.App.Controls;

internal sealed class MarkdownCodeEditor : DockPanel
{
    internal TextEditor Body { get; } = new();
    private readonly TextBlock _language = new()
    {
        Height = 23, FontSize = 14, MinWidth = 70, Margin = new Thickness(14, 4, 16, 8),
        HorizontalAlignment = HorizontalAlignment.Right, TextAlignment = TextAlignment.Right,
        Background = Brushes.Transparent, ToolTip = "代码语言"
    };
    private int _tokenStart;
    private string _token = "";
    private string _source = "";
    private bool _syncing;
    private bool _openFence;
    private int _start, _end;
    private string _newline = "\n";

    internal MarkdownCodeEditor(string source, bool openFence, FontFamily font, FontWeight weight, double size, bool readOnly,
        Func<string, int, int, string, bool> replace, Action<bool> undo, Action<Key> exit)
    {
        Body.Loaded += (_, _) => SizeHorizontalBar(Body);
        static bool SizeHorizontalBar(DependencyObject node)
        {
            if (node is System.Windows.Controls.Primitives.ScrollBar { Orientation: Orientation.Horizontal } bar)
            {
                // AvalonEdit also sets a minimum thickness on its embedded bar.
                bar.MinHeight = bar.Height = 7;
                return true;
            }
            for (int i = 0; i < VisualTreeHelper.GetChildrenCount(node); i++)
                if (SizeHorizontalBar(VisualTreeHelper.GetChild(node, i))) return true;
            return false;
        }
        _language.FontFamily = font;
        _language.FontWeight = weight;
        _language.SetResourceReference(TextBlock.ForegroundProperty, "Muted");
        SetDock(_language, Dock.Bottom);
        Children.Add(_language);
        if (!readOnly)
        {
            _language.Cursor = Cursors.IBeam;
            _language.PreviewMouseLeftButtonDown += (_, e) => e.Handled = true;
            _language.PreviewMouseLeftButtonUp += (_, e) =>
            {
                if (e.RightButton == MouseButtonState.Pressed) return;
                e.Handled = true;
                var input = new TextBox
                {
                    Text = _token, FontFamily = font, FontWeight = weight, FontSize = _language.FontSize,
                    Height = _language.Height, MinWidth = 112, Margin = _language.Margin,
                    Padding = new Thickness(4, 0, 4, 0), HorizontalAlignment = HorizontalAlignment.Right,
                    VerticalContentAlignment = VerticalAlignment.Center, TextAlignment = TextAlignment.Right
                };
                SetDock(input, Dock.Bottom);
                Children.RemoveAt(0);
                Children.Insert(0, input);
                var cancel = false;
                var snapshot = _source;
                void Finish()
                {
                    if (Children[0] != input) return;
                    Children.RemoveAt(0);
                    Children.Insert(0, _language);
                    var value = input.Text.Trim();
                    if (cancel || snapshot != _source || value == _token || !Valid(value)) return;
                    if (replace(snapshot, _tokenStart, _token.Length, value))
                        Sync(snapshot.Remove(_tokenStart, _token.Length).Insert(_tokenStart, value), _openFence);
                }
                bool Valid(string value) => !value.Any(ch => char.IsWhiteSpace(ch) || ch is '\x60' or '~') &&
                    (value.Length > 0 || snapshot[(_tokenStart + _token.Length).._start].Trim().Length == 0);
                input.LostKeyboardFocus += (_, _) => Finish();
                input.PreviewKeyDown += (_, key) =>
                {
                    if (key.Key is not (Key.Enter or Key.Escape)) return;
                    key.Handled = true;
                    cancel = key.Key == Key.Escape;
                    if (!cancel && !Valid(input.Text.Trim()))
                    {
                        input.ToolTip = "请输入单个语言名。有附加参数时请保留语言名。";
                        input.SelectAll();
                        return;
                    }
                    Body.TextArea.Focus();
                    Finish();
                };
                input.Focus();
                input.SelectAll();
            };
        }
        Body.VerticalScrollBarVisibility = ScrollBarVisibility.Disabled;
        Body.ShowLineNumbers = true;
        foreach (var margin in Body.TextArea.LeftMargins.OfType<ICSharpCode.AvalonEdit.Editing.LineNumberMargin>())
            margin.Margin = new Thickness(0, 0, 6, 0);
        Body.FontFamily = font;
        Body.FontWeight = weight;
        Body.FontSize = size;
        Body.IsReadOnly = readOnly;
        Body.Margin = new Thickness(14, 12, 14, 0);
        Body.Padding = new Thickness(0);
        Body.Background = Brushes.Transparent;
        Body.SetResourceReference(TextEditor.ForegroundProperty, "EditorForeground");
        Body.SetResourceReference(TextEditor.LineNumbersForegroundProperty, "Muted");
        Body.HorizontalScrollBarVisibility = ScrollBarVisibility.Auto;
        Body.TextArea.TextView.LineTransformers.Add(new CodeContrast());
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
        Sync(source, openFence);
        Body.PreviewKeyDown += (_, e) =>
        {
            if (e.Key == Key.Escape || Keyboard.Modifiers == ModifierKeys.None && Body.SelectionLength == 0 &&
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
                exit(e.Key);
            }
            else if (Keyboard.Modifiers.HasFlag(ModifierKeys.Control) && e.Key is Key.Z or Key.Y)
            {
                e.Handled = true;
                undo(e.Key == Key.Y || Keyboard.Modifiers.HasFlag(ModifierKeys.Shift));
            }
        };
        Body.TextChanged += (_, _) =>
        {
            if (_syncing) return;
            var prior = _source;
            var next = Body.Text;
            // Keep the closing fence's own line intact across multiline edits.
            if (!_openFence && ClosingStart(prior) == _start && next.Length > 0) next += _newline;
            var previous = prior[_start.._end];
            var prefix = 0;
            while (prefix < Math.Min(previous.Length, next.Length) && previous[prefix] == next[prefix]) prefix++;
            var tail = 0;
            while (tail < Math.Min(previous.Length, next.Length) - prefix && previous[^(tail + 1)] == next[^(tail + 1)]) tail++;
            if (!replace(prior, _start + prefix, previous.Length - prefix - tail, next[prefix..^tail]))
                Sync(prior, _openFence, true);
            else Sync(prior[.._start] + next + prior[_end..], _openFence);
        };
    }

    private sealed class CodeContrast : ICSharpCode.AvalonEdit.Rendering.DocumentColorizingTransformer
    {
        protected override void ColorizeLine(ICSharpCode.AvalonEdit.Document.DocumentLine line)
        {
            if (!Services.ThemeManager.Current.IsDark) return;
            ChangeLinePart(line.Offset, line.EndOffset, element =>
            {
                var props = element.TextRunProperties;
                if (props.ForegroundBrush is not SolidColorBrush { Color: var color } ||
                    color.R * 3 + color.G * 6 + color.B > 1250) return;
                props.SetForegroundBrush(color.B > color.R && color.B > color.G ? Brushes.LightSkyBlue :
                    color.R > color.G ? Brushes.LightSalmon : color.G > color.B ? Brushes.DarkSeaGreen : Brushes.Gainsboro);
            });
        }
    }

    private static int ClosingStart(string source) => source.LastIndexOf('\n') + 1;

    internal void Sync(string source, bool openFence, bool force = false)
    {
        if (_source == source && _openFence == openFence && !force) return;
        _openFence = openFence;
        _source = source;
        _start = source.IndexOf('\n') + 1;
        _newline = _start >= 2 && source[_start - 2] == '\r' ? "\r\n" : "\n";
        var header = source.AsSpan(0, _start).TrimEnd();
        _tokenStart = 0;
        while (_tokenStart < header.Length && char.IsWhiteSpace(header[_tokenStart])) _tokenStart++;
        var marker = _tokenStart;
        while (_tokenStart < header.Length && header[_tokenStart] == header[marker]) _tokenStart++;
        while (_tokenStart < header.Length && char.IsWhiteSpace(header[_tokenStart])) _tokenStart++;
        var end = _tokenStart;
        while (end < header.Length && !char.IsWhiteSpace(header[end])) end++;
        if (_language.Text.Length == 0 || !header[_tokenStart..end].SequenceEqual(_token))
        {
            _token = source[_tokenStart..end];
            _language.Text = _token.Length == 0 ? "语言" : _token;
            var manager = HighlightingManager.Instance;
            Body.SyntaxHighlighting = _token.Length == 0 ? null : manager.GetDefinitionByExtension("." + _token)
                ?? manager.GetDefinition(_token) ?? manager.HighlightingDefinitions.FirstOrDefault(
                    def => string.Equals(def.Name, _token, StringComparison.OrdinalIgnoreCase));
        }
        _end = source.Length;
        if (!openFence)
        {
            _end = ClosingStart(source);
            if (_end > _start && source[_end - 1] == '\n') _end--;
            if (_end > _start && source[_end - 1] == '\r') _end--;
        }
        var text = source[_start.._end];
        if (Body.Text != text)
        {
            var caret = Body.CaretOffset;
            _syncing = true;
            try { Body.Text = text; Body.CaretOffset = Math.Min(caret, text.Length); }
            finally { _syncing = false; }
        }
    }
}
