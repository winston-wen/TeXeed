using System.Text;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;

namespace TeXeed.App.Controls;

public sealed partial class LatexEditor
{
    private sealed partial class MarkdownPresentation
    {
        private ToolTip? _footnote;

        internal void CloseFootnote()
        {
            if (_footnote is null) return;
            _footnote.IsOpen = false;
            _footnote = null;
        }

        internal bool PreviewFootnote(Point point)
        {
            CloseFootnote();
            if (!Current || point.X < 0 || point.Y < 0 || _view.GetPosition(point + _view.ScrollOffset) is not { } position) return false;
            var line = _document.GetLineByNumber(position.Line);
            var info = _lines.GetValueOrDefault(line);
            if (info is { Code: true } or { Rich: not null }) return false;
            var text = _document.GetText(line);
            var column = Math.Clamp(position.Column - 1, 0, text.Length);
            var left = text.AsSpan(0, Math.Min(text.Length, column + 2)).LastIndexOf("[^");
            if (left < 0 || left > 0 && text[left - 1] == '\\') return false;
            var right = text.IndexOf(']', left + 2);
            if (right < left + 3 || right + 1 < column || right + 1 < text.Length && text[right + 1] == ':') return false;
            if (info != null)
                foreach (var item in info.Inlines)
                    if (item.Kind is MarkdownInlineKind.Code or MarkdownInlineKind.Math &&
                        item.Start <= info.LayoutOffset + left && info.LayoutOffset + left < item.End) return false;
            var key = text[left..(right + 1)] + ":";
            foreach (var row in _document.Lines)
            {
                if (row.Length < key.Length || _document.GetCharAt(row.Offset) is not ('[' or ' ') ||
                    _lines.GetValueOrDefault(row) is { Code: true } or { Rich: not null }) continue;
                var candidate = _document.GetText(row).AsSpan().TrimStart(' ');
                if (!candidate.StartsWith(key, StringComparison.OrdinalIgnoreCase)) continue;
                var body = new StringBuilder(candidate[key.Length..].Trim().ToString());
                for (var next = row.NextLine; next != null; next = next.NextLine)
                {
                    var continuation = _document.GetText(next);
                    if (continuation.Length == 0) continue;
                    if (!continuation.StartsWith("    ", StringComparison.Ordinal) && !continuation.StartsWith('\t')) break;
                    body.AppendLine().Append(continuation.TrimStart());
                }
                if (body.Length == 0) return false;
                _footnote = new ToolTip
                {
                    PlacementTarget = _view, Placement = PlacementMode.RelativePoint,
                    HorizontalOffset = point.X, VerticalOffset = point.Y + 20, IsHitTestVisible = false,
                    Padding = new Thickness(12, 8, 12, 8),
                    Content = new TextBlock { Text = body.ToString(), FontFamily = ReadingFont,
                        FontSize = VisualSize, TextWrapping = TextWrapping.Wrap, MaxWidth = Math.Clamp(_view.ActualWidth - 32, 180, 520) }
                };
                _footnote.IsOpen = true;
                return true;
            }
            return false;
        }
    }
}
