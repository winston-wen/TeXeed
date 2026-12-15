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
    internal Button Fold { get; } = new() { Focusable = false, Padding = new Thickness(6, 1, 6, 1) };
    private string _source = "";
    private bool _syncing, _folded;
    private int _start, _end;
    private string _newline = "\n";

    internal MarkdownCodeEditor(string source, string? language, FontFamily font, FontWeight weight, double size, bool readOnly,
        Func<string, int, int, string, bool> replace, Action<bool> undo, Action exit)
    {
        SetResourceReference(BackgroundProperty, "PanelBackground");
        var bar = new DockPanel { Margin = new Thickness(8, 2, 4, 2) };
        SetDock(bar, Dock.Top);
        SetDock(Fold, Dock.Right);
        bar.Children.Add(Fold);
        var label = new TextBlock { Text = language, VerticalAlignment = VerticalAlignment.Center };
        label.SetResourceReference(TextBlock.ForegroundProperty, "Muted");
        bar.Children.Add(label);
        Children.Add(bar);
        Body.ShowLineNumbers = true;
        Body.FontFamily = font;
        Body.FontWeight = weight;
        Body.FontSize = size;
        Body.IsReadOnly = readOnly;
        Body.Padding = new Thickness(6, 0, 6, 0);
        Body.Background = Brushes.Transparent;
        Body.SetResourceReference(TextEditor.ForegroundProperty, "EditorForeground");
        Body.SetResourceReference(TextEditor.LineNumbersForegroundProperty, "Muted");
        Body.HorizontalScrollBarVisibility = ScrollBarVisibility.Auto;
        if (!string.IsNullOrEmpty(language))
            Body.SyntaxHighlighting = HighlightingManager.Instance.GetDefinitionByExtension("." + language)
                ?? HighlightingManager.Instance.GetDefinition(language);
        Body.TextArea.TextView.LineTransformers.Add(new CodeContrast());
        Children.Add(Body);
        Sync(source);
        Fold.Click += (_, _) => { _folded = !_folded; Resize(); };
        Body.PreviewKeyDown += (_, e) =>
        {
            if (e.Key == Key.Escape) { e.Handled = true; exit(); }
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
            if (ClosingStart(prior) == _start && next.Length > 0) next += _newline;
            var previous = prior[_start.._end];
            var prefix = 0;
            while (prefix < Math.Min(previous.Length, next.Length) && previous[prefix] == next[prefix]) prefix++;
            var tail = 0;
            while (tail < Math.Min(previous.Length, next.Length) - prefix && previous[^(tail + 1)] == next[^(tail + 1)]) tail++;
            if (!replace(prior, _start + prefix, previous.Length - prefix - tail, next[prefix..^tail]))
                Sync(prior, true);
            else Sync(prior[.._start] + next + prior[_end..]);
            Resize();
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

    internal void Sync(string source, bool force = false)
    {
        if (_source == source && !force) return;
        _source = source;
        _start = source.IndexOf('\n') + 1;
        _newline = _start >= 2 && source[_start - 2] == '\r' ? "\r\n" : "\n";
        _end = ClosingStart(source);
        if (_end > _start && source[_end - 1] == '\n') _end--;
        if (_end > _start && source[_end - 1] == '\r') _end--;
        var text = source[_start.._end];
        if (Body.Text != text)
        {
            var caret = Body.CaretOffset;
            _syncing = true;
            try { Body.Text = text; Body.CaretOffset = Math.Min(caret, text.Length); }
            finally { _syncing = false; }
        }
        Resize();
    }

    private void Resize()
    {
        Fold.Visibility = Body.LineCount > 10 ? Visibility.Visible : Visibility.Collapsed;
        Fold.Content = _folded ? "展开" : "收起到 10 行";
        var scroll = _folded && Body.LineCount > 10;
        Body.VerticalScrollBarVisibility = scroll ? ScrollBarVisibility.Auto : ScrollBarVisibility.Disabled;
        Body.TextArea.TextView.Height = scroll ? 10 * Body.TextArea.TextView.DefaultLineHeight : double.NaN;
    }
}
