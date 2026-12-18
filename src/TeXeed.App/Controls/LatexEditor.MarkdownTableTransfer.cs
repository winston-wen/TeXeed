using System.Windows;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using ICSharpCode.AvalonEdit.Document;

namespace TeXeed.App.Controls;

public sealed partial class LatexEditor
{
    private sealed partial class MarkdownPresentation
    {
        private bool Transferable(RichBlock anchor, string source, out int start, out int end)
        {
            start = end = 0;
            if (!_attached || !Current || _editor.IsReadOnly || anchor.First.IsDeleted ||
                _lines.GetValueOrDefault(anchor.First)?.Rich is not { Decoration.Kind: MarkdownBlockKind.Table } block ||
                block.Source != source) return false;
            start = block.First.Offset;
            end = block.Last.EndOffset;
            // Remove just one adjoining separator. Leaving both separators
            // behind would introduce an editable blank paragraph at the old site.
            if (block.Last.NextLine is { } next && (start == 0 || next.TotalLength > 0))
            {
                end = next.Offset;
                if (next.Length == 0 && (start == 0 || block.First.PreviousLine?.Length == 0))
                    end += next.DelimiterLength;
            }
            else if (block.First.PreviousLine is { } previous)
                start = previous.Length == 0 && previous.PreviousLine != null ? previous.PreviousLine.EndOffset : previous.EndOffset;
            return _editor.CanReplaceRange(start, end - start, true);
        }

        private void CutTable(RichBlock anchor, string source, Func<bool> copy)
        {
            var version = _document.Version;
            if (!Transferable(anchor, source, out var start, out var end) || !copy() ||
                version != _document.Version || !_attached || _editor.IsReadOnly) return;
            ApplyTableChange(start, end - start, new("", 0, 0));
        }

        internal bool TryPasteTable(string text)
        {
            var length = _editor.SelectionLength;
            var start = length == 0 ? _editor.CaretOffset : _editor.SelectionStart;
            var line = _document.GetLineByOffset(start);
            if (!IsProseSelection(line, start, length) ||
                _lines.GetValueOrDefault(line) is { Heading: > 0 } or { QuoteDepth: > 0 } or { ListDepth: > 0 })
                return false;
            // A caret just inside the closing delimiter is still in the inline object.
            if (_lines.GetValueOrDefault(line) is { } info)
            {
                var from = start - info.OffsetDelta;
                foreach (var part in info.Inlines)
                    if (part.RevealStart >= 0 && part.RevealStart < from + length &&
                        part.RevealStart + part.RevealLength > from) return false;
            }
            var value = text.TrimEnd('\r', '\n');
            if (MarkdownTableLayout.Parse(value) is null) return false;
            if (Blank(line))
            {
                start = line.Offset;
                length = line.Length;
                if (!_editor.CanReplaceRange(start, length, true)) return false;
            }
            var nl = TextUtilities.GetNewLineFromDocument(_document, line.LineNumber);
            var insertion = TableInsertion(start, length, value.ReplaceLineEndings(nl), nl);
            ApplyTableChange(start, length, new(insertion.Text, 0, 0), insertion.Prefix);
            return true;
        }

        private (string Text, int Prefix) TableInsertion(int start, int length, string source, string nl)
        {
            // Count existing physical line breaks, including mixed CRLF/LF files.
            var first = _document.GetLineByOffset(start);
            var last = _document.GetLineByOffset(start + length);
            var prefix = start != first.Offset ? nl + nl :
                first.PreviousLine is { Length: > 0 } ? nl : "";
            var suffix = start + length != last.EndOffset ? nl + nl :
                last.NextLine is { Length: > 0 } ? nl : "";
            return (prefix + source + suffix, prefix.Length);
        }

        private Action? _cancelTableMove;
        private void CancelTableMove() => _cancelTableMove?.Invoke();

        private sealed class TableDropLine(UIElement view) : Adorner(view)
        {
            public double Y { get; set; } = double.NaN;
            protected override void OnRender(DrawingContext dc)
            {
                if (double.IsNaN(Y)) return;
                var brush = (Brush)((FrameworkElement)AdornedElement).FindResource("Accent");
                dc.DrawRectangle(brush, null, new Rect(0, Y - 1, ActualWidth, 2));
                dc.DrawEllipse(brush, null, new Point(4, Y), 3, 3);
            }
        }

        private void BeginTableMove(RichBlock anchor, string source, MouseButtonEventArgs down)
        {
            CancelTableMove();
            if (!Transferable(anchor, source, out var start, out var end) ||
                AdornerLayer.GetAdornerLayer(_view) is not { } layer || !_editor.CaptureMouse()) return;
            down.Handled = true;
            var version = _document.Version;
            var origin = down.GetPosition(_view);
            var point = origin;
            var marker = new TableDropLine(_view) { IsHitTestVisible = false };
            var timer = new DispatcherTimer(DispatcherPriority.Input, _view.Dispatcher) { Interval = TimeSpan.FromMilliseconds(20) };
            int[]? boundaries = null;
            int target = -1;
            var cursor = _editor.Cursor;
            _editor.SetCurrentValue(CursorProperty, Cursors.SizeAll);
            _editor.PreviewMouseMove += Move;
            _editor.PreviewMouseLeftButtonUp += Release;
            _editor.LostMouseCapture += Lost;
            _editor.PreviewKeyDown += KeyDown;
            _editor.PreviewMouseRightButtonDown += Abort;
            _document.Changing += Changed;
            timer.Tick += Scroll;
            _cancelTableMove = Cancel;

            void Cancel()
            {
                _cancelTableMove = null;
                timer.Stop();
                timer.Tick -= Scroll;
                _document.Changing -= Changed;
                _editor.PreviewMouseMove -= Move;
                _editor.PreviewMouseLeftButtonUp -= Release;
                _editor.LostMouseCapture -= Lost;
                _editor.PreviewKeyDown -= KeyDown;
                _editor.PreviewMouseRightButtonDown -= Abort;
                if (boundaries != null) layer.Remove(marker);
                _editor.SetCurrentValue(CursorProperty, cursor);
                if (_editor.IsMouseCaptured) _editor.ReleaseMouseCapture();
            }
            void Changed(object? sender, DocumentChangeEventArgs e) => Cancel();
            void Lost(object sender, MouseEventArgs e) => Cancel();
            void Abort(object sender, MouseButtonEventArgs e) { e.Handled = true; Cancel(); }
            void KeyDown(object sender, KeyEventArgs e)
            {
                if (e.Key == Key.Escape) { e.Handled = true; Cancel(); }
            }
            void Move(object sender, MouseEventArgs e)
            {
                e.Handled = true;
                if (e.LeftButton != MouseButtonState.Pressed || _editor.IsReadOnly) { Cancel(); return; }
                point = e.GetPosition(_view);
                if (boundaries == null)
                {
                    if (Math.Abs(point.Y - origin.Y) < SystemParameters.MinimumVerticalDragDistance &&
                        Math.Abs(point.X - origin.X) < SystemParameters.MinimumHorizontalDragDistance) return;
                    // Only top-level block edges are legal, even if a fenced
                    // block, list or multi-line paragraph contains blank lines.
                    var blocks = Markdig.Markdown.Parse(_document.Text, MarkdownDocumentLayout.Pipeline);
                    boundaries = blocks.Where(b => b.Span.Start >= 0 && b.Span.Start < _document.TextLength)
                        .Select(b => _document.GetLineByOffset(b.Span.Start))
                        .Where(l => !Blank(l) && (_lines.GetValueOrDefault(l)?.Rich is not { } rich || rich.First == l))
                        .Select(l => l.Offset).Append(_document.TextLength).Distinct().Order().ToArray();
                    layer.Add(marker);
                }
                Update();
                if (point.Y < 32 || point.Y > _view.ActualHeight - 32) timer.Start();
                else timer.Stop();
            }
            void Scroll(object? sender, EventArgs e)
            {
                var dy = point.Y < 32 ? point.Y - 32 : point.Y - _view.ActualHeight + 32;
                _editor.ScrollToVerticalOffset(_view.ScrollOffset.Y + Math.Clamp(dy, -36, 36));
                Update();
            }
            double Top(int at)
            {
                if (at == _document.TextLength) return _view.DocumentHeight;
                var line = _document.GetLineByOffset(at);
                var y = _view.GetVisualTopByDocumentLine(line.LineNumber);
                if (line.PreviousLine is { Length: 0 } previous)
                    y = (y + _view.GetVisualTopByDocumentLine(previous.LineNumber)) / 2;
                return y;
            }
            void Update()
            {
                target = -1;
                var y = double.NaN;
                if (boundaries != null && point.X >= 0 && point.X <= _view.ActualWidth &&
                    point.Y >= 0 && point.Y <= _view.ActualHeight)
                {
                    var documentY = point.Y + _view.ScrollOffset.Y;
                    int lo = 0, hi = boundaries.Length - 1;
                    while (lo < hi)
                    {
                        int mid = (lo + hi) / 2;
                        if (Top(boundaries[mid]) < documentY) lo = mid + 1;
                        else hi = mid;
                    }
                    if (lo > 0 && documentY - Top(boundaries[lo - 1]) < Top(boundaries[lo]) - documentY) lo--;
                    var at = boundaries[lo];
                    var edge = Top(at) - _view.ScrollOffset.Y;
                    if ((at < start || at > end) && edge >= -1 && edge <= _view.ActualHeight + 1 &&
                        _editor.CanReplaceRange(at, 0, true))
                    {
                        target = at;
                        y = Math.Clamp(edge, 2, Math.Max(2, _view.ActualHeight - 2));
                    }
                }
                if (marker.Y.Equals(y)) return;
                marker.Y = y;
                marker.InvalidateVisual();
            }
            void Release(object sender, MouseButtonEventArgs e)
            {
                e.Handled = true;
                point = e.GetPosition(_view);
                Update();
                Cancel();
                if (target < 0 || version != _document.Version || !Transferable(anchor, source, out _, out _)) return;
                // Keep a file's final newline after the moved table.
                if (target == _document.TextLength && _document.Lines.Last() is { Length: 0, PreviousLine: { } previous })
                    target = previous.EndOffset;
                if (target >= start && target <= end) return;
                var nl = TextUtilities.GetNewLineFromDocument(_document, _document.GetLineByOffset(target).LineNumber);
                var insertion = TableInsertion(target, 0, source, nl);
                _editor.TextArea.Focus();
                _editor.TextArea.ClearSelection();
                ChangeTable(() =>
                {
                    using (_document.RunUpdate())
                    {
                        _document.Remove(start, end - start);
                        if (target > end) target -= end - start;
                        _document.Insert(target, insertion.Text);
                    }
                });
                FocusTableChange(target + insertion.Prefix, new(source, 0, 0));
            }
        }
    }
}
