using System.Globalization;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.TextFormatting;
using ICSharpCode.AvalonEdit.Document;
using ICSharpCode.AvalonEdit.Rendering;

namespace TeXeed.App.Controls;

public sealed partial class LatexEditor
{
    private sealed partial class MarkdownPresentation
    {
        private static readonly Regex ItemPrefix = new(
            @"^(?<indent> *)(?<marker>[-+*]|[0-9]{1,9}[.)])(?:[ \t]+|$)(?:\[(?<check>[ xX])\](?:[ \t]+|$))?",
            RegexOptions.CultureInvariant);

        private static string NextItemPrefix(string text, Match match)
        {
            var marker = match.Groups["marker"].Value;
            var task = marker.Length == 1 && match.Groups["check"].Success;
            return text[..match.Groups["indent"].Length] + (marker.Length > 1 ? NextNumber(marker) : marker) +
                (task ? " [ ] " : " ");
        }

        // At EOF an empty item leaves just the existing final line break.
        // Materialize its paragraph separator on the first input. Track the
        // parent prefix for a multiline paste in a quote or nested list.
        private sealed class ListExitHistory(MarkdownPresentation owner, int offset, string prefix, bool atEnd)
            : IUndoableOperation
        {
            private readonly WeakReference<MarkdownPresentation> _owner = new(owner);
            public void Undo()
            {
                if (_owner.TryGetTarget(out var target)) target._listExit = null;
            }
            public void Redo()
            {
                if (!_owner.TryGetTarget(out var target) || !target._attached) return;
                target._listExit = atEnd || prefix.Length > 0
                    ? (target._document.GetLineByOffset(offset), prefix, atEnd) : null;
                // The inserted text can include a separator after the caret.
                target._editor.CaretOffset = offset;
            }
        }

        private (DocumentLine Row, string Prefix, bool AtEnd)? _listExit;
        private (int Request, int Offset)? _listCaret;

        private void RevealListCaret()
        {
            _editor.TextArea.Caret.BringCaretToView();
            if (!Current) _listCaret = (_request, _editor.CaretOffset);
        }

        // Long documents first reveal the unformatted row. Only correct a
        // clipped caret after reflow, never follow a later reading gesture.
        private void FinishListCaret()
        {
            if (_listCaret is not { } pending) return;
            _listCaret = null;
            if (pending.Request != _request || pending.Offset != _editor.CaretOffset ||
                !_editor.TextArea.IsKeyboardFocused || _editor.SelectionLength != 0 ||
                _view.GetVisualLine(_editor.TextArea.Caret.Line) == null) return;
            var rect = _editor.TextArea.Caret.CalculateCaretRectangle();
            rect.Inflate(0, 3);
            if (rect.Bottom > _view.VerticalOffset + _view.ActualHeight || rect.Top < _view.VerticalOffset)
                _view.MakeVisible(rect);
        }

        private int ListExitIndent(DocumentLine row)
        {
            if (_listExit is not { } exit || row != exit.Row || exit.Prefix.Length == 0 ||
                exit.Prefix.Contains('>') || (exit.AtEnd ? row.Length != 0 || row.NextLine != null :
                    row.Length != exit.Prefix.Length || _document.GetText(row) != exit.Prefix)) return 0;
            var item = exit.AtEnd ? row.PreviousLine : row.PreviousLine?.PreviousLine;
            return item != null && _lines.TryGetValue(item, out var prior)
                ? Math.Max(prior.QuoteListDepth, prior.ListDepth - 1) : 0;
        }

        private bool TryWriteAfterList(int offset, string text, int? caretInText)
        {
            if (_listExit is not { } exit || exit.Row.IsDeleted || exit.Row.EndOffset != offset ||
                _document.GetLineByOffset(offset) != exit.Row || _editor.IsReadOnly || _editor.HasMultipleCarets ||
                _editor.SelectionLength != 0 || !_editor.TextArea.IsKeyboardFocused ||
                !_editor.CanReplaceRange(offset, 0, true)) return false;
            var (row, prefix, atEnd) = exit;
            if (atEnd ? row.Length != 0 || row.NextLine != null :
                row.Length != prefix.Length || _document.GetText(row) != prefix) return false;
            if (!atEnd && !text.AsSpan().ContainsAny('\r', '\n')) return false;
            var nl = TextUtilities.GetNewLineFromDocument(_document, row.LineNumber);
            var before = atEnd ? prefix + nl + prefix : "";
            var value = text.ReplaceLineEndings(nl + prefix);
            _document.Insert(offset, before + value);
            _editor.CaretOffset = offset + before.Length + (caretInText ?? value.Length);
            RevealListCaret();
            return true;
        }

        private void ExitList(DocumentLine line, string quote, string indent)
        {
            var nl = TextUtilities.GetNewLineFromDocument(_document, line.LineNumber);
            var prefix = quote + indent;
            var separator = quote.Length > 0 ? quote.TrimEnd() : indent;
            var previous = line.PreviousLine;
            var next = line.NextLine;
            var needsGap = previous != null && !Blank(previous);
            var defer = needsGap && next == null && quote.Length == 0;
            // A row next to nonblank prose is a separator. Reserve a row on
            // each such side so the caret lands on the editable paragraph.
            var before = needsGap && !defer ? separator + nl : "";
            var after = next != null && !Blank(next) ? nl + separator : "";
            var start = line.Offset;
            using (_document.RunUpdate())
            {
                _document.Replace(start, line.Length, defer ? "" : before + prefix + after);
                var caret = start + before.Length + (defer ? 0 : prefix.Length);
                var history = new ListExitHistory(this, caret, prefix, defer);
                history.Redo();
                _document.UndoStack.PushOptional(history);
            }
        }

        internal bool TryListKey(Key key, ModifierKeys modifiers)
        {
            if (_editor.SelectionLength != 0 || _editor.HasMultipleCarets ||
                key is not (Key.Enter or Key.Tab or Key.Home or Key.Back) ||
                (modifiers != ModifierKeys.None && (key != Key.Tab || modifiers != ModifierKeys.Shift)) ||
                (_editor.IsReadOnly && key != Key.Home)) return false;
            var offset = _editor.CaretOffset;
            var line = _document.GetLineByOffset(offset);
            var info = _lines.GetValueOrDefault(line);
            if (key is Key.Home or Key.Back)
            {
                if (!Current || info is not { ListDepth: > 0, Code: false, Rich: null } ||
                    info.Inlines.IsEmpty || info.Inlines[0] is not
                        { Kind: MarkdownInlineKind.Task or MarkdownInlineKind.Marker } prefix ||
                    prefix.Start != info.LayoutOffset + info.QuotePrefix ||
                    (info.QuotePrefix > 0 && key == Key.Back)) return false;
                var start = line.Offset + info.QuotePrefix + prefix.Length;
                if (key == Key.Home)
                {
                    var visual = _view.GetOrConstructVisualLine(line);
                    var caret = _editor.TextArea.Caret;
                    if (visual.GetTextLine(caret.VisualColumn, caret.Position.IsAtEndOfLine) != visual.TextLines[0])
                        return false;
                    _editor.CaretOffset = start;
                    caret.BringCaretToView();
                    return true;
                }
                if (offset != start || !_editor.CanReplaceRange(line.Offset, prefix.Length, true)) return false;
                if (info.PreviousListColumn < 0)
                {
                    var prior = line.PreviousLine;
                    while (prior != null && Blank(prior)) prior = prior.PreviousLine;
                    if (prior == null || _lines.GetValueOrDefault(prior) is { Code: true } or { Rich: not null })
                        return false;
                    return RemoveJoin(prior.EndOffset, offset);
                }
                var nl = TextUtilities.GetNewLineFromDocument(_document, line.LineNumber);
                var before = line.PreviousLine is { } prev && !Blank(prev) ? nl : "";
                // Keep a nested first item's text under its parent, without a new bullet.
                var indentText = info.PreviousListColumn == 0 && info.ListDepth > 1
                    ? LeadingWhitespace(_document.GetText(line.Offset, prefix.Length))
                    : new string(' ', info.PreviousListColumn);
                var after = info.PreviousListColumn == 0 &&
                    line.NextLine is { } nextRow && !Blank(nextRow) ? nl : "";
                var from = line.Offset;
                var end = line.EndOffset;
                using (_document.RunUpdate())
                {
                    if (after.Length > 0) _document.Insert(end, after);
                    _document.Replace(from, prefix.Length, before + indentText);
                }
                _editor.CaretOffset = from + before.Length + indentText.Length;
                _editor.TextArea.Caret.BringCaretToView();
                return true;
            }
            var text = _document.GetText(line);
            var quoteLength = key != Key.Enter ? 0 : Current ? info?.QuotePrefix ?? 0 : QuotePrefixLength(text, int.MaxValue);
            var content = text[quoteLength..];
            var match = ItemPrefix.Match(content);
            if (!match.Success) return false;
            if (info is { Code: true } or { Rich: not null } or { Heading: > 0 }) return false;
            if (key == Key.Enter)
            {
                if (!Current && content.AsSpan(match.Length).StartsWith(">") && TryContinueQuote()) return true;
                if (match.Length == content.Length)
                {
                    if (!_editor.CanReplaceRange(line.Offset, line.Length, true)) return false;
                    ExitList(line, text[..quoteLength], match.Groups["indent"].Value);
                }
                else
                {
                    if (offset < line.Offset + quoteLength + match.Length) return false;
                    var prefix = TextUtilities.GetNewLineFromDocument(_document, line.LineNumber) +
                        text[..quoteLength] + NextItemPrefix(content, match);
                    _document.Insert(offset, prefix);
                    _editor.CaretOffset = offset + prefix.Length;
                }
            }
            else
            {
                var indent = match.Groups["indent"].Length;
                var marker = match.Groups["marker"].Value;
                var outdent = modifiers == ModifierKeys.Shift;
                var target = indent;
                var newMarker = marker;
                DocumentLine? previousItem = null;
                string previousMarker = "";
                // The parent marker determines the child's content column. In
                // particular "10. " needs four spaces while "- " only needs two.
                for (var prior = line.PreviousLine; prior != null; prior = prior.PreviousLine)
                {
                    var previous = _document.GetText(prior);
                    var item = ItemPrefix.Match(previous);
                    if (!item.Success)
                    {
                        if (!string.IsNullOrWhiteSpace(previous) && !previous.StartsWith(' ')) break;
                        continue;
                    }
                    var column = item.Groups["indent"].Length;
                    if (column > indent || outdent && column == indent) continue;
                    previousItem = prior;
                    previousMarker = item.Groups["marker"].Value;
                    if (outdent) target = column;
                    else if (column == indent) target = indent + previousMarker.Length + 1;
                    break;
                }
                if (indent == target) return true;
                if (marker.Length > 1)
                {
                    // A new ordered child must start at 1 to interrupt the parent's paragraph.
                    var sibling = outdent ? previousMarker : "";
                    if (!outdent)
                    {
                        for (var row = line.PreviousLine; row != previousItem && row != null; row = row.PreviousLine)
                        {
                            var prior = ItemPrefix.Match(_document.GetText(row));
                            if (!prior.Success || prior.Groups["indent"].Length != target) continue;
                            sibling = prior.Groups["marker"].Value;
                            break;
                        }
                    }
                    newMarker = sibling.Length > 1 && sibling[^1] == marker[^1] ? NextNumber(sibling) : "1" + marker[^1];
                }
                // Include continuation lines and descendants in the same undo step.
                var last = line;
                for (var next = line.NextLine; next != null; next = next.NextLine)
                {
                    var child = _document.GetText(next);
                    if (string.IsNullOrWhiteSpace(child)) continue;
                    if (child.Length - child.AsSpan().TrimStart(' ').Length <= indent) break;
                    last = next;
                }
                var delta = target - indent;
                var markerChange = newMarker.Length - marker.Length;
                using (_document.RunUpdate())
                {
                    for (var row = last; row != line; row = row.PreviousLine!)
                    {
                        var shift = delta + markerChange;
                        if (shift > 0 && row.Length > 0) _document.Insert(row.Offset, new string(' ', shift));
                        else if (shift < 0)
                        {
                            var child = _document.GetText(row);
                            _document.Remove(row.Offset, Math.Min(-shift, child.Length - child.AsSpan().TrimStart(' ').Length));
                        }
                    }
                    _document.Replace(line.Offset, indent + marker.Length, new string(' ', target) + newMarker);
                    _editor.CaretOffset = Math.Max(line.Offset, offset + delta + markerChange);
                }
            }
            if (key == Key.Enter) RevealListCaret();
            else _editor.TextArea.Caret.BringCaretToView();
            return true;
        }

        private static string LeadingWhitespace(string prefix) =>
            prefix[..(prefix.Length - prefix.AsSpan().TrimStart().Length)];

        private static string NextNumber(string marker)
        {
            var number = int.Parse(marker.AsSpan(0, marker.Length - 1), CultureInfo.InvariantCulture);
            return (number == 999999999 ? 1 : number + 1).ToString(CultureInfo.InvariantCulture) + marker[^1];
        }

        private sealed class ListMarker(int length, string marker, double labelEnd, double size, double quote = 0) : VisualLineElement(1, length)
        {
            public override bool IsWhitespace(int visualColumn) => true;
            public override TextRun CreateTextRun(int startVisualColumn, ITextRunConstructionContext context) =>
                marker == MarkdownDocumentLayout.ListIndent
                    ? new MarkdownLineLayout.Space(1, labelEnd, TextRunProperties, context.TextView, 0)
                    : new MarkerRun(marker, labelEnd, size, TextRunProperties, context.TextView, quote);
        }

        private sealed class MarkerRun(string marker, double labelEnd, double size, TextRunProperties properties, TextView view, double quote) : TextEmbeddedObject
        {
            private readonly FormattedText _label = new(marker, properties.CultureInfo, FlowDirection.LeftToRight,
                marker is "☑" or "☐" ? CheckBoxTypeface : ReadingTypeface, size,
                properties.ForegroundBrush, VisualTreeHelper.GetDpi(view).PixelsPerDip);
            private double Width => Math.Max(labelEnd, _label.Width + size * .45);
            public override LineBreakCondition BreakBefore => LineBreakCondition.BreakRestrained;
            public override LineBreakCondition BreakAfter => LineBreakCondition.BreakRestrained;
            public override bool HasFixedSize => true;
            public override CharacterBufferReference CharacterBufferReference => new();
            public override int Length => 1;
            public override TextRunProperties Properties => properties;
            public override TextEmbeddedObjectMetrics Format(double remainingParagraphWidth) => new(Width + quote, _label.Height, _label.Baseline);
            public override Rect ComputeBoundingBox(bool rightToLeft, bool sideways) => new(0, -_label.Baseline, Width, _label.Height);
            public override void Draw(DrawingContext context, Point origin, bool rightToLeft, bool sideways) =>
                context.DrawText(_label, new Point(origin.X + Width - size * .45 - _label.Width, origin.Y - _label.Baseline));
        }

        internal int TaskAt(Point point)
        {
            if (!Current || _editor.IsReadOnly || point.X < 0 || point.Y < 0 ||
                _view.GetPosition(point + _view.ScrollOffset) is not { } position) return -1;
            var line = _document.GetLineByNumber(position.Line);
            if (!_lines.TryGetValue(line, out var info)) return -1;
            foreach (var item in info.Inlines)
            {
                if (item.Kind != MarkdownInlineKind.Task || Reveals(info, item, _caret)) continue;
                var column = item.Start - info.LayoutOffset + 1;
                var start = _view.GetVisualPosition(new(position.Line, column), VisualYPosition.LineMiddle);
                var end = _view.GetVisualPosition(new(position.Line, column + item.Length), VisualYPosition.LineMiddle);
                var x = point.X + _view.ScrollOffset.X;
                if (x >= Math.Max(start.X, end.X - 2 * VisualSize) && x < end.X)
                    return item.RevealStart + item.RevealLength + info.OffsetDelta - 2;
            }
            return -1;
        }
    }
}
