using ICSharpCode.AvalonEdit.Document;

namespace TeXeed.App.Controls;

public sealed partial class LatexEditor
{
    private sealed partial class MarkdownPresentation
    {
        internal bool PasteBlocks(int start, int length, string value, PastedBlocks blocks)
        {
            if (blocks.Web is { } web) return PasteWebBlocks(start, length, value, blocks, web);
            var line = _document.GetLineByOffset(start);
            var last = _document.GetLineByOffset(start + length);
            var info = _lines.GetValueOrDefault(line);
            var nl = TextUtilities.GetNewLineFromDocument(_document, line.LineNumber);
            var from = start == line.Offset ? start : ProseStart(line);
            if (start < from) return false;
            var titleLength = 0;
            if (blocks.Only && info is { Heading: > 0 } && start > from && line == last)
            {
                var title = _document.GetText(from, start - from);
                if (title.TrimEnd(' ', '\t') == new string('#', info.Heading))
                {
                    if (start + length == last.EndOffset)
                    {
                        length += start - from;
                        start = from;
                        if (!_editor.CanReplaceRange(start, length, true)) return false;
                    }
                    else titleLength = title.Length;
                }
            }
            var left = start > from + titleLength;
            var right = start + length < last.EndOffset;
            if (blocks is { Only: true, SingleLine: { } text } && left)
            {
                _editor.TextArea.Selection.ReplaceSelectionWithText(text);
                _editor.TextArea.Caret.BringCaretToView();
                return true;
            }

            var prefix = start == line.Offset ? "" : info is { ListedQuotes: > 0 }
                ? ListedQuoteContinuation(line, info.QuoteDepth) : _document.GetText(line.Offset, info?.QuotePrefix ?? 0);
            if (prefix.EndsWith('>')) prefix += " ";
            var separator = nl + prefix.TrimEnd(' ') + nl;
            if (blocks.Only && info is { ListDepth: > 0 } && start >= ProseStart(line) && line == last)
            {
                var source = _document.GetText(line)[info.QuotePrefix..];
                var item = ItemPrefix.Match(source);
                if (item.Success && start >= line.Offset + info.QuotePrefix + item.Length)
                    return PasteListCode(line.Offset, start, length, value, source, item, prefix, separator, nl, left, right);
                prefix += LeadingWhitespace(source);
            }
            if (prefix.Length > 0)
            {
                if ((long)prefix.Length * value.AsSpan().Count('\n') > 4_000_000) return false;
                value = value.Replace(nl, nl + prefix);
            }
            // A single block beside text leaves the insertion point in that
            // text. Preserve the unselected suffix, even for a reverse selection.
            if (blocks.Only && (left || right))
            {
                var at = left ? last.EndOffset : start - titleLength;
                if (!_editor.CanReplaceRange(at, 0, true)) return false;
                using (_document.RunUpdate())
                {
                    if (length > 0) _document.Remove(start, length);
                    if (left) _document.Insert(at - length, separator + prefix + value);
                    else _document.Insert(at, value + separator + prefix);
                }
                _editor.Select(left ? start : start + value.Length + separator.Length + prefix.Length, 0);
            }
            else
            {
                if (blocks.First && left) value = separator + prefix + value;
                if (blocks.Last && right) value += separator + prefix;
                _document.Replace(start, length, value);
                _editor.Select(start + value.Length, 0);
                if (blocks.Only) FocusPastedCode(line.Offset);
            }
            _editor.TextArea.Caret.BringCaretToView();
            return true;
        }

        private bool PasteListCode(int lineStart, int start, int length, string value, string source,
            System.Text.RegularExpressions.Match item, string quote, string separator, string nl, bool left, bool right)
        {
            var marker = item.Groups["marker"].Value;
            var indent = item.Groups["indent"].Value;
            var next = left && marker.Length > 1 ? NextNumber(marker) : marker;
            var opening = quote + indent + next + " ";
            var continuation = MarkdownBlockContainer.Continue(opening);
            if ((long)continuation.Length * value.AsSpan().Count('\n') > 4_000_000) return false;
            value = value.Replace(nl, nl + continuation);
            var header = lineStart;
            if (left)
            {
                header = start + separator.Length;
                value = separator + opening + value;
            }
            else if (right)
            {
                length += start - lineStart;
                start = lineStart;
                if (!_editor.CanReplaceRange(start, length, true)) return false;
                value = opening + value;
            }
            else if (item.Groups["check"].Success)
            {
                // Keep an existing task and its checked state when only
                // its text was selected. Put the code inside the same item.
                value = nl + continuation + value;
                header = start + nl.Length;
            }
            if (right)
            {
                var tail = next.Length > 1 ? indent + NextNumber(next) + " " :
                    left ? NextItemPrefix(source, item) : source[..item.Length];
                value += separator + quote + tail;
            }
            _document.Replace(start, length, value);
            _editor.Select(start + value.Length, 0);
            if (!right) FocusPastedCode(header);
            _editor.TextArea.Caret.BringCaretToView();
            return true;
        }

        private void FocusPastedCode(int offset)
        {
            FocusInsertedBlock(offset, preview =>
            {
                if (preview?.Child is not MarkdownCodeEditor code) return;
                var header = code.Body.Document.GetLineByNumber(1);
                var text = code.Body.Document.GetText(header);
                if (text.Length == 0) return;
                var language = text.AsSpan().IndexOfAnyExcept(text[0]);
                code.Body.CaretOffset = language >= 0 ? language : text.Length;
                code.Body.TextArea.Focus();
            });
        }
    }
}
