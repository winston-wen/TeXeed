using System.Windows.Input;
using ICSharpCode.AvalonEdit.Document;

namespace TeXeed.App.Controls;

public sealed partial class LatexEditor
{
    private sealed partial class MarkdownPresentation
    {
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
            if (!IsSeparator(line) || BesideFence(line)) return offset;
            var previous = line.PreviousLine!;
            var next = line.NextLine!;
            var destination = Blank(previous) || _lines.GetValueOrDefault(previous)?.Rich != null && !Blank(next)
                ? next.Offset : previous.EndOffset;
            _editor.CaretOffset = destination;
            return destination;
        }

        internal bool TryJoinParagraph(Key key)
        {
            if (!Current || _editor.IsReadOnly || _editor.HasMultipleCarets || _editor.SelectionLength != 0)
                return false;
            var offset = _editor.CaretOffset;
            var line = _document.GetLineByOffset(offset);
            var back = key == Key.Back;
            if (offset != (back ? line.Offset : line.EndOffset)) return false;
            var direct = back ? line.PreviousLine : line.NextLine;
            if (direct == null || !IsSeparator(direct)) return false;
            var other = AdjacentLine(line, back);
            if (other == null) return false;
            var left = back ? other : line;
            var right = back ? line : other;
            // Do not merge prose into a fence, table, image or display formula.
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
            if (to <= from || !_editor.CanReplaceRange(from, to - from, true)) return false;
            _document.Remove(from, to - from);
            _editor.CaretOffset = from;
            _editor.TextArea.Caret.BringCaretToView();
            return true;
        }
    }
}
