using System.Windows.Input;
using ICSharpCode.AvalonEdit.Document;
using ICSharpCode.AvalonEdit.Editing;

namespace TeXeed.App.Controls;

public sealed partial class LatexEditor
{
    private sealed partial class MarkdownPresentation
    {
        internal bool TrySplitInline(string? softBreak = null)
        {
            if (_editor.IsReadOnly || _editor.HasMultipleCarets ||
                _editor.TextArea.Selection is RectangleSelection) return false;
            var length = _editor.SelectionLength;
            var start = length == 0 ? _editor.CaretOffset : _editor.SelectionStart;
            var line = _document.GetLineByOffset(start);
            if (!_lines.TryGetValue(line, out var info) || info.Code || info.Rich != null) return false;
            var from = start - info.OffsetDelta;
            if (Current && InlineCodeBody(info, from, length, out var body))
                return SplitInlineSpan(info, body, from, from + length, 0, softBreak: softBreak);
            if (start + length > line.EndOffset) return false;
            var growth = line.Length - (info.LayoutEnd - info.LayoutOffset);
            MarkdownInlineDecoration? link = null;
            foreach (var span in info.Inlines)
            {
                if (span.Start > from) break;
                // Only a Markdown label with its own pair of brackets can be
                // reopened. Autolinks and reference definitions are plain URLs.
                if (span.Kind == MarkdownInlineKind.Link && span.RevealStart == span.Start - 1 &&
                    span.RevealStart >= info.LayoutOffset && span.RevealStart + span.RevealLength <= info.LayoutEnd &&
                    from < span.RevealStart + span.RevealLength + growth &&
                    _document.GetCharAt(span.RevealStart + info.OffsetDelta) == '[')
                    link = span;
                if (Current || span.Kind != MarkdownInlineKind.Code || span.End + growth < from + length ||
                    span.RevealStart < info.LayoutOffset || span.RevealStart + span.RevealLength > info.LayoutEnd) continue;
                if (!PendingInlineInput(span, info.OffsetDelta, growth)) continue;
                return SplitInlineSpan(info, span, from, from + length, growth, softBreak: softBreak);
            }
            if (link is not { } label || !Current && !PendingInlineInput(label, info.OffsetDelta, growth)) return false;
            if (from + length > label.End + growth)
            {
                // Keep the address together on the preceding line. A selection
                // wholly inside the destination still replaces only those characters.
                var end = label.RevealStart + label.RevealLength + growth;
                if (length > 0 && (from < label.End + growth + 2 || from + length >= end ||
                    !_editor.CanReplaceRange(start, length, true))) return false;
                return SplitInlineSpan(info, label, end, end, growth, length, softBreak);
            }
            if (length == 0)
            {
                // Never separate an escape from its punctuation. A formula in
                // the label stays intact when the caret is inside its TeX.
                foreach (var item in info.Inlines)
                    if (item.Kind is MarkdownInlineKind.Math or MarkdownInlineKind.Image &&
                        item.Start < from && from < item.End && item.End <= label.End)
                        from = item.End;
                var prefix = from;
                while (prefix > label.Start && _document.GetCharAt(prefix - 1 + info.OffsetDelta) == '\\') prefix--;
                if (((from - prefix) & 1) != 0) from--;
            }
            return SplitInlineSpan(info, label, from, from + length, growth, softBreak: softBreak);
        }

        // Enter can arrive before a long document has parsed the previous
        // keystrokes. Reuse the delimiters only for edits inside this one span.
        private bool PendingInlineInput(MarkdownInlineDecoration span, int delta, int growth)
        {
            if (_layoutVersion == null) return false;
            var start = span.Start + delta;
            var end = start + span.Length;
            var markers = span.Kind == MarkdownInlineKind.Code ? "\r\n`" : "\r\n`[]\\*_~$<>";
            foreach (var edit in _layoutVersion.GetChangesTo(_document.Version))
            {
                if (edit.Offset < start || edit.Offset + edit.RemovalLength > end ||
                    edit.InsertedText.Text.AsSpan().ContainsAny(markers.AsSpan()) ||
                    edit.RemovedText.Text.AsSpan().ContainsAny(markers.AsSpan())) return false;
                end += edit.InsertionLength - edit.RemovalLength;
            }
            return end == start + span.Length + growth && end > start &&
                _document.GetCharAt(start) != '`' && _document.GetCharAt(end - 1) != '`';
        }

        private bool SplitInlineSpan(LineDecoration info, MarkdownInlineDecoration span, int from, int to, int growth,
            int removeInTarget = 0, string? softBreak = null)
        {
            var delta = info.OffsetDelta;
            var code = span.Kind == MarkdownInlineKind.Code;
            var open = code ? span.RevealStart : from;
            var end = code ? open + span.RevealLength : to - growth;
            var fence = code ? _document.GetText(open + delta, span.Start - open) : "";
            var left = from > span.Start;
            var right = to < span.End + growth;
            var atStart = code && !left && from == to;
            var close = left ? fence : "";
            var reopen = right ? fence : "";
            if (code && !left) from = open;
            if (code && !right) to = end + growth;

            // A literal backtick touching its new delimiter would change the
            // length of the run. Code spans discard one paired padding space.
            var padLeft = code && left && _document.GetCharAt(from + delta - 1) == '`';
            var padRight = code && right && _document.GetCharAt(to + delta) == '`';
            if (padLeft) close = " " + close;
            if (padRight) reopen += " ";

            // Close enclosing emphasis and links inside out. Reuse the exact
            // source, including a link's destination, title or reference label.
            var spans = info.Inlines;
            string? reference = null;
            var referenceOffset = 0;
            for (var i = spans.Length - 1; i >= 0; i--)
            {
                var outer = spans[i];
                if (outer.Kind != MarkdownInlineKind.Hidden || outer.Start != outer.RevealStart ||
                    outer.End > open || outer.Start < info.LayoutOffset) continue;
                var limit = outer.Start + outer.RevealLength;
                if (limit <= end || limit > info.LayoutEnd) continue;
                foreach (var last in spans[(i + 1)..])
                {
                    if (last.Start < end || last.Kind != MarkdownInlineKind.Hidden ||
                        last.RevealStart != outer.Start || last.End != limit) continue;
                    var isLabel = outer.Length == 1 && _document.GetCharAt(outer.Start + delta) == '[';
                    var suffix = _document.GetText(last.Start + delta + growth, last.Length);
                    // A collapsed reference [name][] uses the original label as
                    // its lookup key. Spell it out before changing either half.
                    if (isLabel && suffix == "][]" && (!code || to < last.Start + growth))
                    {
                        reference = _document.GetText(outer.End + delta, last.Start + growth - outer.End);
                        referenceOffset = last.End + delta + growth - 1;
                        suffix = "][" + reference + "]";
                    }
                    if (outer.End == from) from = outer.Start;
                    else close += suffix;
                    if (last.Start + growth == to && (!isLabel || code)) to = limit + growth;
                    else reopen = _document.GetText(outer.Start + delta, outer.Length) + reopen;
                    break;
                }
            }

            var breakText = softBreak ?? InlineParagraphBreak(info);
            var start = from + delta;
            var atEnd = softBreak != null && reopen.Length == 0 && to + delta == info.Line.EndOffset;
            if (!_editor.CanReplaceRange(start, to - from, true) ||
                reference != null && !_editor.CanReplaceRange(referenceOffset, 0, true) ||
                padLeft && !_editor.CanReplaceRange(span.Start + delta, 0, true) ||
                padRight && !_editor.CanReplaceRange(span.End + delta + growth, 0, true)) return false;
            using (_document.RunUpdate())
            {
                var removeStart = removeInTarget == 0 ? 0 : _editor.SelectionStart;
                if (reference != null) _document.Insert(referenceOffset, reference);
                if (padRight) _document.Insert(span.End + delta + growth, " ");
                _document.Replace(start, to - from, close + breakText + reopen);
                if (padLeft) _document.Insert(span.Start + delta, " ");
                if (removeInTarget > 0) _document.Remove(removeStart, removeInTarget);
                if (atEnd)
                    TrackSoftRow(start - removeInTarget + (padLeft ? 1 : 0) + close.Length + breakText.Length,
                        info.ListDepth, breakText.TrimStart('\r', '\n'));
            }
            _editor.TextArea.ClearSelection();
            _editor.CaretOffset = start - removeInTarget + (padLeft ? 1 : 0) + close.Length + breakText.Length +
                (atStart || softBreak != null ? 0 : reopen.Length);
            _editor.TextArea.Caret.BringCaretToView();
            return true;
        }

        private string InlineParagraphBreak(LineDecoration info)
        {
            var newline = TextUtilities.GetNewLineFromDocument(_document, info.Line.LineNumber);
            if (info.QuoteDepth == 0 && info.ListDepth == 0) return newline + newline;
            if (info.ListedQuotes > 0)
            {
                var continuation = ListedQuoteContinuation(info.Line, info.QuoteDepth);
                return newline + continuation.TrimEnd() + newline + continuation;
            }
            var text = _document.GetText(info.Line);
            var prefix = QuotePrefixLength(text, info.QuoteDepth);
            var quote = text[..prefix];
            if (quote.EndsWith('>')) quote += " ";
            // A list inside a quote can share its line with the quote prefix
            // without having a separate top-level list decoration.
            var content = text[prefix..];
            var item = ItemPrefix.Match(content);
            if (item.Success) return newline + quote + NextItemPrefix(content, item);
            if (info.ListDepth > 0) quote += LeadingWhitespace(content);
            return newline + quote.TrimEnd() + newline + quote;
        }

        // Row decorations share the original delimiter pair. Splitting or
        // replacing text must use the complete body, even on an interior row.
        private bool InlineCodeBody(LineDecoration info, int from, int length, out MarkdownInlineDecoration body)
        {
            body = default;
            foreach (var part in info.Inlines)
            {
                if (part.Start > from) break;
                if (part.Kind != MarkdownInlineKind.Code || part.End < from) continue;
                var left = part.RevealStart;
                var right = left + part.RevealLength;
                while (left < right && _document.GetCharAt(left + info.OffsetDelta) == '`')
                {
                    left++;
                    right--;
                }
                if (from < left || from + length > right) return false;
                body = part with { Start = left, Length = right - left };
                return true;
            }
            return false;
        }

        internal bool TryInsertMathTab() => ReplaceInlineSelection("\t", paste: false);

        internal bool TryPasteInlineSource(string text)
        {
            // Ignore line endings copied with a complete line of code or TeX.
            if ((text[0] is '\r' or '\n' || text[^1] is '\r' or '\n') &&
                ReplaceInlineSelection(text, paste: true)) return true;
            return TryPasteQuotedItem(text);
        }

        private bool ReplaceInlineSelection(string text, bool paste)
        {
            if (_editor.IsReadOnly || _editor.HasMultipleCarets ||
                _editor.TextArea.Selection is RectangleSelection) return false;
            var length = _editor.SelectionLength;
            var start = length == 0 ? _editor.CaretOffset : _editor.SelectionStart;
            if (!(InlineMathBody(start, out var left, out var right) && start >= left && start + length <= right) &&
                !(paste && Current && LineAt(start) is { } line &&
                    InlineCodeBody(line, start - line.OffsetDelta, length, out _))) return false;
            if (!_editor.CanReplaceRange(start, length, true)) return false;
            if (paste)
            {
                var body = text.AsSpan().Trim("\r\n");
                if (body.IsEmpty && length == 0) return true;
                text = body.ToString();
                if (body.ContainsAny('\r', '\n'))
                    text = text.ReplaceLineEndings(TextUtilities.GetNewLineFromDocument(_document,
                        _document.GetLineByOffset(start).LineNumber));
            }
            if (paste) ReplacePasteRange(start, length, text, start + text.Length);
            else
            {
                _document.Replace(start, length, text);
                _editor.TextArea.ClearSelection();
                _editor.CaretOffset = start + text.Length;
            }
            _editor.TextArea.Caret.BringCaretToView();
            return true;
        }

        private bool IsProseSelection(DocumentLine line, int start, int length)
        {
            if (!Current || start + length > line.EndOffset ||
                _editor.TextArea.Selection is RectangleSelection || start < ProseStart(line)) return false;
            if (_lines.GetValueOrDefault(line) is { } info)
            {
                if (info.Code || info.Rich != null) return false;
                var from = start - info.OffsetDelta;
                foreach (var item in info.Inlines)
                    if (item.Start < from + length && item.End > from &&
                        (item.Kind is MarkdownInlineKind.Math or MarkdownInlineKind.Code or
                            MarkdownInlineKind.Link or MarkdownInlineKind.Image or MarkdownInlineKind.Hidden or
                            MarkdownInlineKind.Marker or MarkdownInlineKind.Task)) return false;
            }
            return _editor.CanReplaceRange(start, length, true);
        }

        private static string? Brackets(char left) => left switch
        {
            '(' => "()", '[' => "[]", '{' => "{}", _ => null
        };

        // Long documents can still be parsing the previous keystroke. Only
        // trust delimiters inserted here while the inline layout is stale.
        private Stack<(TextAnchor Left, TextAnchor Right, string Pair)>? _pendingPairs;

        private void DiscardExitedPairs(int offset)
        {
            while (_pendingPairs != null && _pendingPairs.TryPeek(out var p))
            {
                if (p.Left.IsDeleted || p.Right.IsDeleted || p.Left.Offset >= offset || p.Right.Offset < offset ||
                    p.Right.Offset >= _document.TextLength || _document.GetCharAt(p.Left.Offset) != p.Pair[0] ||
                    _document.GetCharAt(p.Right.Offset) != p.Pair[1])
                {
                    _pendingPairs.Pop();
                    continue;
                }
                break;
            }
        }

        private bool PendingPairAt(int offset, char close, bool empty = false)
        {
            DiscardExitedPairs(offset);
            return _pendingPairs != null && _pendingPairs.TryPeek(out var p) &&
                p.Right.Offset == offset && p.Pair[1] == close && (!empty || p.Left.Offset == offset - 1);
        }

        internal bool TryRemoveEmptyPair()
        {
            var offset = _editor.CaretOffset;
            if (offset == 0 || offset >= _document.TextLength ||
                Brackets(_document.GetCharAt(offset - 1)) is not { } pair ||
                _document.GetCharAt(offset) != pair[1] ||
                (offset > 1 && _document.GetCharAt(offset - 2) == '\\') ||
                !_editor.TextArea.Selection.IsEmpty || _editor.IsReadOnly || _editor.HasMultipleCarets) return false;
            var pending = PendingPairAt(offset, pair[1], empty: true);
            var canRemove = Current ? IsProseSelection(_document.GetLineByOffset(offset), offset - 1, 2) :
                pending && _editor.CanReplaceRange(offset - 1, 2, true);
            if (!canRemove) return false;
            if (pending) _pendingPairs!.Pop();
            _document.Remove(offset - 1, 2);
            _editor.TextArea.Caret.BringCaretToView();
            return true;
        }

        internal bool TryProsePair(string text)
        {
            if (text.Length != 1 || text[0] is not ('(' or '[' or '{' or ')' or ']' or '}' or '"' or '\'')) return false;
            if (!_editor.TextArea.Selection.IsEmpty) return TryWrapProseSelection(text);
            if (text[0] is '"' or '\'' || _editor.IsReadOnly || _editor.HasMultipleCarets) return false;
            var offset = _editor.CaretOffset;
            // Leave escaped Markdown and TeX delimiters to the source editor.
            if (offset != 0 && _document.GetCharAt(offset - 1) == '\\') return false;
            var next = offset == _document.TextLength ? '\n' : _document.GetCharAt(offset);
            var line = _document.GetLineByOffset(offset);
            if (Brackets(text[0]) is { } pair)
            {
                if (!char.IsWhiteSpace(next) && next is not ('(' or '[' or '{' or ')' or ']' or '}' or '>')) return false;
                if (!IsProseSelection(line, offset, 0)) return false;
                _document.Insert(offset, pair);
                if (_document.TextLength > BackgroundParseThreshold)
                {
                    DiscardExitedPairs(offset);
                    var left = _document.CreateAnchor(offset);
                    var right = _document.CreateAnchor(offset + 1);
                    left.MovementType = right.MovementType = AnchorMovementType.AfterInsertion;
                    (_pendingPairs ??= new()).Push((left, right, pair));
                }
            }
            else
            {
                if (next != text[0]) return false;
                var pending = PendingPairAt(offset, next);
                var canSkip = Current ? IsProseSelection(line, offset, 0) || AtClosingMarker(line, offset, next) : pending;
                if (!canSkip) return false;
                if (pending) _pendingPairs!.Pop();
            }
            _editor.CaretOffset = offset + 1;
            _editor.TextArea.Caret.BringCaretToView();
            return true;
        }

        // A URL or task may become a formatted object as it is being typed.
        private bool AtClosingMarker(DocumentLine line, int offset, char next)
        {
            if (next is not (')' or ']') || _lines.GetValueOrDefault(line) is not { Code: false, Rich: null } info) return false;
            foreach (var item in info.Inlines)
            {
                if (next == ']' && item.Kind == MarkdownInlineKind.Task &&
                    offset >= item.Start + info.OffsetDelta && offset < item.End + info.OffsetDelta) return true;
                if (next == ')' && item.End + info.OffsetDelta == offset + 1 &&
                    (item.Kind == MarkdownInlineKind.Image ||
                     item.Kind == MarkdownInlineKind.Hidden && _document.GetCharAt(item.Start + info.OffsetDelta) == ']'))
                    return true;
            }
            return false;
        }

        private bool TryWrapProseSelection(string text)
        {
            var close = text switch
            {
                "(" => ")", "[" => "]", "{" => "}", "\"" or "'" => text, _ => null
            };
            if (close == null || _editor.IsReadOnly || _editor.HasMultipleCarets) return false;
            var start = _editor.SelectionStart;
            var length = _editor.SelectionLength;
            if (!IsProseSelection(_document.GetLineByOffset(start), start, length)) return false;
            var backwards = _editor.CaretOffset == start;
            _document.Replace(start, length, text + _editor.SelectedText + close);
            var area = _editor.TextArea;
            var left = start + 1;
            var right = left + length;
            area.Caret.Offset = backwards ? left : right;
            area.Selection = Selection.Create(area, backwards ? right : left, area.Caret.Offset);
            area.Caret.BringCaretToView();
            return true;
        }

        private bool Blank(DocumentLine line)
        {
            if (line.Length == 0) return true;
            for (var i = line.Offset; i < line.EndOffset; i++)
                if (_document.GetCharAt(i) is not (' ' or '\t')) return false;
            return true;
        }

        // Both paragraphs own the blank immediately next to them. They may
        // share one separator. No source offsets are synthesized or rewritten.
        private bool IsSeparator(DocumentLine line) =>
            line.PreviousLine is { } previous && line.NextLine is { } next && Blank(line) &&
            _lines.GetValueOrDefault(line) is not ({ Rich: not null } or { Code: true }) &&
            _lines.GetValueOrDefault(previous)?.CodeLine != -1 &&
            (!Blank(previous) || !Blank(next));

        // A blank beside a fence doubles as a place to start a new paragraph.
        // It only becomes content when the user actually types or pastes.
        private bool BesideFence(DocumentLine line) =>
            line.Length == 0 && _lines.GetValueOrDefault(line)?.Rich == null &&
            (line.PreviousLine is { } prior && _lines.GetValueOrDefault(prior)?.Rich?.Decoration.Kind == MarkdownBlockKind.Code ||
             line.NextLine is { } next && _lines.GetValueOrDefault(next)?.Rich?.Decoration.Kind == MarkdownBlockKind.Code);

        private bool InsertBesideFence(DocumentLine line, string text, int? caretInText)
        {
            if (!BesideFence(line)) return false;
            var newline = TextUtilities.GetNewLineFromDocument(_document, line.LineNumber);
            var value = text.ReplaceLineEndings(newline);
            var prefix = line.PreviousLine is { } prior && !Blank(prior) && !value.StartsWith(newline, StringComparison.Ordinal)
                ? newline : "";
            var suffix = line.NextLine is { } next && !Blank(next) && !value.EndsWith(newline, StringComparison.Ordinal)
                ? newline : "";
            var offset = line.Offset;
            _document.Insert(offset, prefix + value + suffix);
            _editor.CaretOffset = offset + prefix.Length + (caretInText ?? value.Length);
            _editor.TextArea.Caret.BringCaretToView();
            return true;
        }

        private int SnapParagraphCaret(int offset)
        {
            var line = _document.GetLineByOffset(offset);
            if (line == _softRow || !IsSeparator(line) || BesideFence(line)) return offset;
            var previous = line.PreviousLine!;
            var next = line.NextLine!;
            var destination = Blank(previous) || _lines.GetValueOrDefault(previous)?.Rich != null && !Blank(next)
                ? next.Offset : previous.EndOffset;
            _editor.CaretOffset = destination;
            return destination;
        }

        // Delete joins visible text. Consume only structural prefixes of
        // adjacent peers. A merged task keeps the first checkbox.
        private int ForwardJoinOffset(DocumentLine line, DocumentLine next)
        {
            if (_lines.GetValueOrDefault(line) is not { Code: false, Rich: null, Heading: 0 } left)
                return -1;
            if (left.QuoteDepth > 0 && left.ListDepth == 0)
            {
                bool Peer(DocumentLine row, out int prefix)
                {
                    prefix = 0;
                    if (_lines.GetValueOrDefault(row) is not
                        { Code: false, Rich: null, Heading: 0, ListDepth: 0 } info ||
                        info.QuoteDepth != left.QuoteDepth) return false;
                    prefix = info.QuotePrefix;
                    return prefix > 0;
                }
                if (!Peer(next, out var prefix)) return -1;
                if (prefix == next.Length && next.NextLine is { } following && Peer(following, out var more))
                    return following.Offset + more;
                return next.Offset + prefix;
            }
            if (left.ListDepth == 0 || _lines.GetValueOrDefault(next) is not
                { Code: false, Rich: null, Heading: 0, QuoteDepth: 0 } right ||
                right.ListDepth != left.ListDepth) return -1;
            var first = ItemPrefix.Match(_document.GetText(line));
            var second = ItemPrefix.Match(_document.GetText(next));
            if (!first.Success || !second.Success || first.Groups["check"].Success != second.Groups["check"].Success ||
                first.Groups["indent"].Length != second.Groups["indent"].Length ||
                first.Groups["marker"].Value[^1] != second.Groups["marker"].Value[^1]) return -1;
            return next.Offset + second.Length;
        }

        internal bool TryJoinParagraph(Key key, bool byWord = false)
        {
            if (!Current || _editor.IsReadOnly || _editor.HasMultipleCarets || _editor.SelectionLength != 0)
                return false;
            var offset = _editor.CaretOffset;
            var line = _document.GetLineByOffset(offset);
            var back = key == Key.Back;
            if (offset != (back ? line.Offset : line.EndOffset)) return false;
            var direct = back ? line.PreviousLine : line.NextLine;
            if (direct == null) return false;
            if (!back && !byWord)
            {
                var end = ForwardJoinOffset(line, direct);
                if (end > offset) return RemoveJoin(offset, end);
            }
            if (!IsSeparator(direct)) return false;
            var other = AdjacentLine(line, back);
            if (other == null) return false;
            var left = back ? other : line;
            var right = back ? line : other;
            var picture = _lines.GetValueOrDefault(other)?.Rich;
            if (PlainPicture(picture) && PictureProse(line))
            {
                // A forward word deletion consumes the picture. Backspace
                // joins the suffix without touching the target or its label.
                if (byWord && !back) return RemoveJoin(offset, AfterDeletedPicture(other));
                return RemoveJoin(left.EndOffset, right.Offset, picture: true);
            }
            if (byWord) return false;
            // Preserve the source boundary of other block editors.
            if (_lines.GetValueOrDefault(left) is { Rich: not null } or { Code: true } ||
                _lines.GetValueOrDefault(right) is { Rich: not null } or { Code: true }) return false;
            var from = left.EndOffset;
            var to = right.Offset;
            // Four or more blanks leave multiple editable paragraphs. Removing
            // one of them must keep a separator on each side of the remainder.
            if (Blank(right) && right.NextLine is { } after && !IsSeparator(after) && Blank(after))
                to = direct.Offset;
            else if (Blank(left) && left.PreviousLine is { } before && !IsSeparator(before) && Blank(before))
                from = direct.EndOffset;
            return RemoveJoin(from, to);
        }

        private bool RemoveJoin(int from, int to, bool picture = false)
        {
            if (to <= from || !_editor.CanReplaceRange(from, to - from, true)) return false;
            _document.Remove(from, to - from);
            _editor.CaretOffset = from;
            if (picture) TrackPictureInput();
            _editor.TextArea.Caret.BringCaretToView();
            return true;
        }
    }
}
