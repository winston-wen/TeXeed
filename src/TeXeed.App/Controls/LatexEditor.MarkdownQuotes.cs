using System.Text;
using Markdig;
using Markdig.Syntax;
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
        private static int QuotePrefixLength(ReadOnlySpan<char> source, int depth) =>
            MarkdownDocumentLayout.QuotePrefixLength(source, depth);

        internal bool TryQuoteHome()
        {
            if (!Current || _editor.HasMultipleCarets) return false;
            var line = _document.GetLineByOffset(_editor.CaretOffset);
            if (_lines.GetValueOrDefault(line) is not { QuotePrefix: > 0, Code: false } info) return false;
            var visual = _view.GetOrConstructVisualLine(line);
            var caret = _editor.TextArea.Caret;
            if (visual.GetTextLine(caret.VisualColumn, caret.Position.IsAtEndOfLine) != visual.TextLines[0]) return false;
            _editor.TextArea.ClearSelection();
            _editor.CaretOffset = line.Offset + info.QuotePrefix;
            caret.BringCaretToView();
            return true;
        }

        internal bool TryBackspaceQuote()
        {
            if (_editor.IsReadOnly || _editor.SelectionLength != 0 || _editor.HasMultipleCarets) return false;
            var line = _document.GetLineByOffset(_editor.CaretOffset);
            if (!_lines.TryGetValue(line, out var info) || info.QuoteDepth == 0 ||
                _editor.CaretOffset != line.Offset + info.QuotePrefix) return false;

            if (Current && !info.Code && info.QuotePrefix > 0 && info.QuotePrefix == line.Length)
                return TryContinueQuote();

            // Only parse at a quote boundary. Markdig distinguishes lazy continuation
            // lines from a new paragraph, a nested list and a quoted code fence.
            var document = Markdig.Markdown.Parse(_document.Text, MarkdownDocumentLayout.Pipeline);
            var paragraph = document.Descendants<ParagraphBlock>().FirstOrDefault(p =>
                p.Parent is QuoteBlock && p.Span.Start <= line.EndOffset && p.Span.End >= line.Offset);
            if (paragraph == null) return false;
            var depth = 0;
            for (var parent = paragraph.Parent; parent is QuoteBlock; parent = parent.Parent) depth++;
            if (depth != info.QuoteDepth || QuotePrefixLength(_document.GetText(line), depth) != info.QuotePrefix)
                return false;
            var first = _document.GetLineByOffset(paragraph.Span.Start);
            var last = _document.GetLineByOffset(paragraph.Span.End);
            int caret;
            if (first != line && line.PreviousLine is { } previous)
            {
                caret = previous.EndOffset;
                _document.Remove(caret, _editor.CaretOffset - caret);
            }
            else
            {
                var next = new StringBuilder();
                var outer = QuotePrefixLength(_document.GetText(line), depth - 1);
                caret = line.Offset + outer;
                var length = last.EndOffset - line.Offset;
                for (var current = line; current != null; current = current.NextLine)
                {
                    var raw = _document.GetText(current.Offset, current == last ? current.Length : current.TotalLength);
                    var keep = QuotePrefixLength(raw, depth - 1);
                    next.Append(raw, 0, keep);
                    next.Append(raw.AsSpan(QuotePrefixLength(raw, depth)));
                    if (current == last) break;
                }
                _document.Replace(line.Offset, length, next.ToString());
            }
            _editor.CaretOffset = caret;
            _editor.TextArea.Caret.BringCaretToView();
            return true;
        }

        internal bool TryContinueQuote()
        {
            if (_editor.IsReadOnly || _editor.SelectionLength != 0 || _editor.HasMultipleCarets) return false;
            var offset = _editor.CaretOffset;
            var line = _document.GetLineByOffset(offset);
            var info = _lines.GetValueOrDefault(line);
            var depth = info?.QuoteDepth ?? 0;
            if (Current && depth == 0) return false;
            var source = _document.GetText(line);
            var singleBreak = info?.Code == true || info?.Rich?.Decoration.Kind == MarkdownBlockKind.Math &&
                (line != info.Rich.Last || offset < line.EndOffset);
            if (!Current)
            {
                if (depth == 0 && QuotePrefixLength(source, 1) == 0) return false;
                // A fast Enter can precede the background parse of a newly typed marker.
                depth = 0;
                singleBreak = false;
                foreach (var block in MarkdownDocumentLayout.Parse(_document.Text).Blocks)
                {
                    if (block.Start > line.EndOffset) break;
                    if (block.End < line.Offset) continue;
                    if (block.Kind == MarkdownBlockKind.Quote) depth++;
                    if (block.Kind == MarkdownBlockKind.Code || block.Kind == MarkdownBlockKind.Math && block.End > offset) singleBreak = true;
                }
            }
            if (depth == 0) return false;
            var prefix = QuotePrefixLength(source, depth);
            if (offset < line.Offset + prefix) return false;
            if (!singleBreak && prefix > 0 && _editor.TryCompleteMarkdownDisplay(prefix)) return true;
            if (!singleBreak && offset == line.EndOffset && prefix > 0 && source.AsSpan(prefix).StartsWith("|") &&
                source.EndsWith('|') && TryInsertTable(Key.Enter, ModifierKeys.None)) return true;
            var newline = TextUtilities.GetNewLineFromDocument(_document, line.LineNumber);
            var start = offset;
            var count = 0;
            string replacement;
            if (!singleBreak && source.AsSpan(prefix).Trim().IsEmpty)
            {
                // Remove one level, including the empty separator of the new paragraph.
                start = line.Offset;
                var outer = source[..QuotePrefixLength(source, depth - 1)];
                replacement = outer;
                if (line.PreviousLine is { } previous && _document.GetText(previous) == source[..prefix].TrimEnd())
                {
                    start = previous.Offset;
                    replacement = outer.TrimEnd() + newline + outer;
                }
                count = line.EndOffset - start;
            }
            else
            {
                var marker = source[..prefix];
                var missing = depth - marker.Count(ch => ch == '>');
                if (marker.Length > 0 && marker[^1] == '>') marker += " ";
                if (missing > 0) marker += string.Concat(Enumerable.Repeat("> ", missing));
                replacement = singleBreak ? newline + marker : newline + marker.TrimEnd() + newline + marker;
            }
            _document.Replace(start, count, replacement);
            _editor.CaretOffset = start + replacement.Length;
            _editor.TextArea.Caret.BringCaretToView();
            return true;
        }

        // AvalonEdit asks each generator only once per offset. Emit the indent
        // or live preview here so the ordinary inline generator can still render
        // an image, formula or other markup starting at that same offset.
        private sealed class MarkdownLineLayout(MarkdownPresentation owner) : VisualLineElementGenerator, IBackgroundRenderer
        {
            private LineDecoration? _line;
            private int _imageIndex;
            private bool _indentPending;
            private int _softIndent;
            private int _exitIndent;

            public override void StartGeneration(ITextRunConstructionContext context)
            {
                base.StartGeneration(context);
                var row = context.VisualLine.FirstDocumentLine;
                _line = owner.Current ? owner._lines.GetValueOrDefault(row) : null;
                _softIndent = owner._softDepth > 0 && owner.PendingSoftRow(row) ? owner._softDepth : 0;
                _exitIndent = owner._listExit == null ? 0 : owner.ListExitIndent(row);
                _indentPending = _exitIndent > 0 || _softIndent > 0 || _line is { QuoteDepth: > 0, Rich: null } or { CodeLine: > 0 } ||
                    _line?.Rich is { } rich && (_line.QuoteDepth > 0 || rich.Decoration.Container != null) &&
                    rich.RevealedAt(owner._caretLine?.Rich);
                _imageIndex = _line is { Rich: null } && (_line == owner._caretLine || _line.HasBrokenImage) ? 0 : -1;
            }

            public override int GetFirstInterestedOffset(int startOffset)
            {
                if (_indentPending && startOffset == CurrentContext.VisualLine.FirstDocumentLine.Offset) return startOffset;
                if (_imageIndex < 0) return -1;
                var line = _line!;
                var items = line.Inlines;
                for (; _imageIndex < items.Length; _imageIndex++)
                {
                    var item = items[_imageIndex];
                    if (item.Kind == MarkdownInlineKind.Image && item.End + line.OffsetDelta >= startOffset &&
                        Reveals(line, item, owner._caret)) return item.End + line.OffsetDelta;
                }
                _imageIndex = -1;
                return -1;
            }

            public override VisualLineElement? ConstructElement(int offset)
            {
                if (_indentPending && _exitIndent > 0)
                {
                    _indentPending = false;
                    var row = CurrentContext.VisualLine.FirstDocumentLine;
                    return new Indent(row.Length, owner.VisualSize * 2 * _exitIndent, 0,
                        row.NextLine == null ? 24 + MarkdownLineHeight : MarkdownLineHeight);
                }
                if (_indentPending && _softIndent > 0)
                {
                    _indentPending = false;
                    var quote = _line is { QuoteDepth: > 0 } quoted ? Width(quoted.QuoteDepth) : 0;
                    return new Indent(CurrentContext.VisualLine.FirstDocumentLine.Length,
                        quote + owner.VisualSize * 2 * _softIndent, 0);
                }
                if (_line is not { } line) return null;
                if (offset != line.Line.Offset)
                    return new InlineObjectElement(0, owner.RenderInline(line, line.Inlines[_imageIndex++]));
                _indentPending = false;
                if (line.Rich is { Decoration.Container: { } container } block)
                    return new Indent(container.PrefixAt(line.Line.LineNumber - block.First.LineNumber),
                        owner.BlockIndent(block.Decoration), 0);
                double width = line.QuoteDepth == 0 ? 0 : Width(line.QuoteDepth);
                if (line.CodeLine > 0)
                {
                    var digits = Math.Max(2, 1 + (int)Math.Log10(owner._document.LineCount));
                    width += owner._editor.GridCellWidth * digits + 6;
                }
                return new Indent(line.QuotePrefix, width, line.CodeLine);
            }

            internal double Width(int depth) => owner.VisualSize * (3.75 + (depth - 1) * .95);

            internal bool HasGuides { get; set; }
            public KnownLayer Layer => KnownLayer.Background;

            public void Draw(TextView view, DrawingContext drawing)
            {
                if (!HasGuides || !owner.Current || !view.VisualLinesValid) return;
                var background = (Brush)view.FindResource("PanelBackground");
                var guide = (Brush)view.FindResource("Guide");
                foreach (var visual in view.VisualLines)
                {
                    var line = owner._lines.GetValueOrDefault(visual.FirstDocumentLine);
                    if (line != null && !line.Inlines.IsEmpty)
                    {
                        var elements = visual.Elements;
                        for (int i = 0; i < elements.Count; i++)
                            if (elements[i] is InlineCodeText code) code.DrawBackground(drawing, background, view.ScrollOffset);
                    }
                    var depth = line?.QuoteDepth ?? 0;
                    if (line?.Rich is { Decoration.Container: { Label.Length: > 0 } container } block && line.Line == block.First)
                    {
                        // Use the list's display number even when each source marker is "1.".
                        var text = container.Label is "-" or "*" or "+" ? "•" : container.Label;
                        if (line.Inlines is [{ Kind: MarkdownInlineKind.Marker, Value: { } marker }, ..] &&
                            marker != MarkdownDocumentLayout.ListIndent)
                            text = marker;
                        var label = new FormattedText(text, System.Globalization.CultureInfo.CurrentCulture,
                            FlowDirection.LeftToRight, ReadingTypeface, owner.VisualSize, Brush("EditorForeground"),
                            VisualTreeHelper.GetDpi(view).PixelsPerDip);
                        var top = visual.VisualTop - view.VerticalOffset;
                        var gap = 6d;
                        if (block.Decoration.Kind == MarkdownBlockKind.Table &&
                            block.Preview?.TryGetTarget(out var frame) == true && MountedTable(visual) is { } table)
                        {
                            // The action strip occupies the padding above the header.
                            var header = table.RowDefinitions[0];
                            // Match the line box inside the cell, above its bottom rule.
                            top += frame.Padding.Top + header.Offset + (header.ActualHeight - 1 - AiChatTypography.LineHeight) / 2;
                            // The bullet sits lower than digits in the reading face.
                            top -= owner.VisualSize * (text == "•" ? .19 : .11);
                            gap = owner.VisualSize * .45;
                        }
                        drawing.DrawText(label, new Point(owner.BlockIndent(block.Decoration) - label.Width - gap - view.HorizontalOffset, top));
                    }
                    if (line is { CodeLine: > 0 })
                    {
                        var x = depth == 0 ? 0 : Width(depth);
                        drawing.DrawRectangle(background, null, new Rect(x - view.HorizontalOffset,
                            visual.VisualTop - view.VerticalOffset, Math.Max(0, view.ActualWidth - x), visual.Height));
                    }
                    if (depth == 0) continue;
                    // Snap both ends to the same pixel at a shared line boundary.
                    var dpi = VisualTreeHelper.GetDpi(view);
                    var y = visual.VisualTop - view.VerticalOffset;
                    var first = Math.Round(y * dpi.DpiScaleY) / dpi.DpiScaleY;
                    var last = Math.Round((y + visual.Height) * dpi.DpiScaleY) / dpi.DpiScaleY;
                    for (var level = 0; level < depth; level++)
                    {
                        var x = Math.Round((Width(level) - view.HorizontalOffset) * dpi.DpiScaleX) / dpi.DpiScaleX;
                        drawing.DrawRectangle(guide, null, new Rect(x - 3, first, 3, last - first));
                    }
                }
            }

            private sealed class Indent(int length, double width, int number, double height = 0) : VisualLineElement(Math.Max(1, length), length)
            {
                public override bool IsWhitespace(int visualColumn) => true;
                public override int GetVisualColumn(int relativeTextOffset) =>
                    DocumentLength == 0 ? VisualColumn + VisualLength : base.GetVisualColumn(relativeTextOffset);
                public override TextRun CreateTextRun(int startVisualColumn, ITextRunConstructionContext context) =>
                    new Space(VisualLength, width, TextRunProperties, context.TextView, number, height);
            }

            internal sealed class Space(int length, double width, TextRunProperties properties, TextView view, int number, double height = 0) : TextEmbeddedObject
            {
                public override LineBreakCondition BreakBefore => LineBreakCondition.BreakRestrained;
                public override LineBreakCondition BreakAfter => LineBreakCondition.BreakRestrained;
                public override bool HasFixedSize => true;
                public override CharacterBufferReference CharacterBufferReference => new();
                public override int Length => length;
                public override TextRunProperties Properties => properties;
                public override TextEmbeddedObjectMetrics Format(double remainingParagraphWidth) =>
                    height > 0 ? new(width, height, height - (MarkdownLineHeight - MarkdownBaseline))
                        : new(width, view.DefaultLineHeight, view.DefaultBaseline);
                public override Rect ComputeBoundingBox(bool rightToLeft, bool sideways) =>
                    number > 0 ? new Rect(0, -view.DefaultBaseline, width, view.DefaultLineHeight) : Rect.Empty;
                public override void Draw(DrawingContext drawingContext, Point origin, bool rightToLeft, bool sideways)
                {
                    if (number <= 0) return;
                    var label = new FormattedText(number.ToString(System.Globalization.CultureInfo.InvariantCulture),
                        properties.CultureInfo, FlowDirection.LeftToRight, properties.Typeface, properties.FontRenderingEmSize,
                        Brush("Muted"), VisualTreeHelper.GetDpi(view).PixelsPerDip);
                    drawingContext.DrawText(label, new Point(origin.X + width - 6 - label.Width, origin.Y - label.Baseline));
                }
            }
        }
    }
}
