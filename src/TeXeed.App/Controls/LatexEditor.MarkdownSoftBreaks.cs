using ICSharpCode.AvalonEdit.Document;
using ICSharpCode.AvalonEdit.Editing;

namespace TeXeed.App.Controls;

public sealed partial class LatexEditor
{
    private sealed partial class MarkdownPresentation
    {
        // Until the first character is typed a new continuation can look exactly
        // like a paragraph separator. Only the row created by Shift+Enter is live.
        private DocumentLine? _softRow;
        private int _softDepth;
        private string _softPrefix = "";

        private sealed class SoftBreakHistory(MarkdownPresentation owner, int offset, int depth, string prefix) : IUndoableOperation
        {
            private readonly WeakReference<MarkdownPresentation> _owner = new(owner);
            public void Undo()
            {
                if (_owner.TryGetTarget(out var target)) target._softRow = null;
            }

            public void Redo()
            {
                if (!_owner.TryGetTarget(out var target) || !target._attached) return;
                target._softRow = target._document.GetLineByOffset(offset);
                target._softDepth = depth;
                target._softPrefix = prefix;
            }
        }

        private void TrackSoftRow(int caret, int depth, string prefix)
        {
            var history = new SoftBreakHistory(this, caret, depth, prefix);
            history.Redo();
            _document.UndoStack.PushOptional(history);
        }

        private bool PendingSoftRow(DocumentLine line) =>
            line == _softRow && line.Length == _softPrefix.Length &&
            (_softPrefix.Length == 0 || _document.GetText(line) == _softPrefix);

        internal bool TrySoftBreak()
        {
            if (_editor.IsReadOnly || _editor.HasMultipleCarets ||
                _editor.TextArea.Selection is RectangleSelection) return false;
            var length = _editor.SelectionLength;
            var start = length == 0 ? _editor.CaretOffset : _editor.SelectionStart;
            var line = _document.GetLineByOffset(start);
            var info = _lines.GetValueOrDefault(line);
            if (info is { Code: true } or { Rich: not null } || start + length > line.EndOffset ||
                start < ProseStart(line) || !_editor.CanReplaceRange(start, length, true)) return false;
            var newline = TextUtilities.GetNewLineFromDocument(_document, line.LineNumber);
            var prefix = "";
            var depth = PendingSoftRow(line) ? _softDepth : info?.ListDepth ?? 0;
            if (info is { Heading: > 0 })
            {
                newline += newline;
                if (start + length < line.EndOffset)
                    prefix = new string('#', info.Heading) + " ";
            }
            else if (info is { ListedQuotes: > 0 })
            {
                prefix = ListedQuoteContinuation(line, info.QuoteDepth);
                depth = info.QuoteListDepth;
            }
            else if (depth > 0 || info is { QuoteDepth: > 0 } || !Current)
            {
                var text = _document.GetText(line);
                var quote = QuotePrefixLength(text, info?.QuoteDepth ?? int.MaxValue);
                prefix = text[..quote];
                if (prefix.EndsWith('>')) prefix += " ";
                var content = text[quote..];
                var item = ItemPrefix.Match(content);
                if (item.Success && item.Length <= start - line.Offset - quote)
                {
                    var marker = item.Groups["marker"];
                    var column = marker.Index + marker.Length;
                    var padding = content.AsSpan(column).Length - content.AsSpan(column).TrimStart(' ').Length;
                    prefix += new string(' ', column + (padding is >= 1 and <= 4 ? padding : 1));
                    if (depth == 0) depth = 1;
                }
                else if (depth > 0) prefix += LeadingWhitespace(content);
            }
            var insert = newline + prefix;
            if (info != null && start + length < line.EndOffset)
            {
                if (TrySplitInline(insert)) return true;
                var from = start - info.OffsetDelta;
                if (Current)
                    foreach (var span in info.Inlines)
                    {
                        if (span.Start > from) break;
                        if (span.End >= from + length && span.Kind is MarkdownInlineKind.Bold or MarkdownInlineKind.Italic
                            or MarkdownInlineKind.Strike or MarkdownInlineKind.Underline)
                            return SplitInlineSpan(info, span, from, from + length, 0, softBreak: insert);
                    }
            }
            var atEnd = start + length == line.EndOffset;
            var caret = start + insert.Length;
            using (_document.RunUpdate())
            {
                _document.Replace(start, length, insert);
                if (atEnd) TrackSoftRow(caret, depth, prefix);
                _editor.TextArea.ClearSelection();
                _editor.CaretOffset = caret;
            }
            _editor.TextArea.Caret.BringCaretToView();
            return true;
        }

        internal bool TryRemoveSoftBreak()
        {
            if (_softRow is not { IsDeleted: false, PreviousLine: { } prior } row ||
                _editor.IsReadOnly || _editor.SelectionLength != 0 || _editor.HasMultipleCarets ||
                _editor.CaretOffset != row.EndOffset) return false;
            if (!PendingSoftRow(row)) return false;
            return RemoveJoin(prior.EndOffset, row.EndOffset);
        }

        internal bool TryContinueAfterSoftBreak()
        {
            if (_editor.IsReadOnly || _editor.HasMultipleCarets || _editor.SelectionLength != 0) return false;
            var offset = _editor.CaretOffset;
            var line = _document.GetLineByOffset(offset);
            var info = _lines.GetValueOrDefault(line);
            if (info is not { ListDepth: > 0, PreviousListColumn: -1, Code: false, Rich: null } ||
                offset < ProseStart(line) || !_editor.CanReplaceRange(offset, 0, true)) return false;
            for (var row = line.PreviousLine; row != null; row = row.PreviousLine)
            {
                if (!_lines.TryGetValue(row, out var parent) || parent.ListDepth != info.ListDepth) break;
                if (parent.PreviousListColumn == -1) continue;
                var source = _document.GetText(row);
                var content = source[parent.QuotePrefix..];
                var item = ItemPrefix.Match(content);
                if (!item.Success) break;
                var insert = TextUtilities.GetNewLineFromDocument(_document, line.LineNumber) +
                    source[..parent.QuotePrefix] + NextItemPrefix(content, item);
                _document.Insert(offset, insert);
                _editor.CaretOffset = offset + insert.Length;
                _editor.TextArea.Caret.BringCaretToView();
                return true;
            }
            return false;
        }
    }
}
