using System.IO;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media;
using ICSharpCode.AvalonEdit.Rendering;
using ICSharpCode.AvalonEdit.Document;

namespace TeXeed.App.Controls;

public sealed partial class LatexEditor
{
    private sealed class ImageDropCaret : IBackgroundRenderer
    {
        internal Point Center;
        public KnownLayer Layer => KnownLayer.Selection;
        public void Draw(TextView view, DrawingContext drawing)
        {
            var brush = (Brush)view.FindResource("Accent");
            drawing.DrawRectangle(brush, null, new Rect(Center.X - 1.5, Center.Y - 10, 3, 20));
        }
    }

    private ImageDropCaret? _imageDropCaret;

    private void HideImageDropCaret()
    {
        if (_imageDropCaret == null) return;
        TextArea.TextView.BackgroundRenderers.Remove(_imageDropCaret);
        _imageDropCaret = null;
    }

    private void MarkdownImageDrag(object sender, DragEventArgs e)
    {
        if (e.RoutedEvent == PreviewDropEvent) HideImageDropCaret();
        if (!IsMarkdownDocument || Document == null) return;
        string[]? files = e.Data.GetDataPresent(MainWindow.ExplorerDragFormat, false) &&
            e.Data.GetData(MainWindow.ExplorerDragFormat, false) is string path
            ? [path] : e.Data.GetData(DataFormats.FileDrop, false) as string[];
        if (files is not { Length: > 0 } || !files.All(IsLocalPicture)) return;

        // Never let a file manager interpret a reference as a request to move the original.
        e.Handled = true;
        e.Effects = DragDropEffects.None;
        var view = TextArea.TextView;
        var point = e.GetPosition(view);
        if (IsReadOnly || point.X < 0 || point.X >= view.ActualWidth || point.Y < 0 || point.Y >= view.ActualHeight ||
            view.GetPosition(point + view.ScrollOffset) is not { } hit ||
            (e.AllowedEffects & (DragDropEffects.Link | DragDropEffects.Copy)) == 0 ||
            !TextArea.ReadOnlySectionProvider.CanInsert(Document.GetOffset(hit.Location)) ||
            _markdown?.IsEmbeddedBlock(hit.Line) == true)
        {
            HideImageDropCaret();
            return;
        }
        e.Effects = (e.AllowedEffects & DragDropEffects.Link) != 0 ? DragDropEffects.Link : DragDropEffects.Copy;
        if (e.RoutedEvent != PreviewDropEvent)
        {
            var center = view.GetVisualPosition(hit, VisualYPosition.LineMiddle) - view.ScrollOffset;
            if (_imageDropCaret == null)
                view.BackgroundRenderers.Add(_imageDropCaret = new ImageDropCaret { Center = center });
            else if (center != _imageDropCaret.Center)
            {
                _imageDropCaret.Center = center;
                view.InvalidateLayer(KnownLayer.Selection);
            }
            return;
        }
        var offset = Document.GetOffset(hit.Location);
        if (!files.All(File.Exists)) { e.Effects = DragDropEffects.None; return; }

        TextArea.Focus();
        ClearMultiCaretState();
        TextArea.ClearSelection();
        var line = Document.GetLineByOffset(offset);
        var newline = TextUtilities.GetNewLineFromDocument(Document, line.LineNumber);
        var end = line.EndOffset;
        // The first picture belongs at the pointer. Further pictures follow the
        // complete paragraph, keeping its suffix in place and undoing one at a time.
        if (files.Length > 1 && !string.IsNullOrWhiteSpace(Document.GetText(line)) &&
            _markdown?.StartsSeparateBlock(line) != true)
            while (line.NextLine is { } next && !string.IsNullOrWhiteSpace(Document.GetText(next)) &&
                   _markdown?.StartsSeparateBlock(next) != true)
            {
                end = next.EndOffset;
                line = next;
            }
        var first = ImageReference(files[0]);
        Document.Insert(offset, first);
        end += first.Length;
        CaretOffset = offset + first.Length - 1;
        for (int i = 1; i < files.Length; i++)
        {
            var extra = newline + newline + ImageReference(files[i]);
            Document.Insert(end, extra);
            end += extra.Length;
            CaretOffset = end - 1;
        }
        TextArea.Caret.BringCaretToView();
    }

    private static bool IsLocalPicture(string path)
        => !string.IsNullOrEmpty(path) && Path.IsPathFullyQualified(path) &&
           char.IsAsciiLetter(path[0]) && path[1] == ':' &&
           Path.GetExtension(path).ToLowerInvariant() is ".png" or ".jpg" or ".jpeg" or ".bmp" or ".gif" or ".tif" or ".tiff" or ".ico" or ".svg";

    private static string ImageReference(string path, string? description = null)
    {
        var alt = System.Net.WebUtility.HtmlEncode(description ?? Path.GetFileNameWithoutExtension(path))
            .Replace("[", "&#91;").Replace("]", "&#93;");
        // Typora also treats an unmatched ')' inside an angle destination as the end.
        var target = new Uri(path).AbsoluteUri.Replace("(", "%28").Replace(")", "%29")
            .Replace("[", "%5B").Replace("]", "%5D").Replace("&", "%26");
        return $"![{alt}]({target})";
    }

    private sealed partial class MarkdownPresentation
    {
        // List and quote markers belong to their containers. Never consume
        // them while joining an ordinary paragraph to a standalone picture.
        private static bool PlainPicture(RichBlock? block) =>
            block is { Decoration: { Kind: MarkdownBlockKind.Image, Level: 0, Container: null } } &&
            block.First == block.Last;

        // An image has a rendered edge and an editable end at the same source
        // offset. Entering it from the right first exposes the destination.
        internal enum PictureEdge : byte { None, Source, BackwardSelection, Editing, JustExited }

        // While editing the source, one arrow moves one character, including
        // the first step back from the adjacent text. A fresh approach from
        // the right instead lands on the rendered edge before opening it.
        private void MovePictureEdge(LineDecoration line, int from, int to)
        {
            var previous = line.PictureEdge;
            var next = PictureEdge.None;
            if (_editor.SelectionLength == 0)
            {
                if (previous == PictureEdge.Editing && to == from + 1) next = PictureEdge.JustExited;
                else if (previous == PictureEdge.JustExited && to == from - 1) next = PictureEdge.Editing;
                else if (to == from + 1 && line.InlinePreviews != null)
                {
                    foreach (var item in line.Inlines)
                        if (item.Kind == MarkdownInlineKind.Image && to == item.End + line.OffsetDelta)
                        {
                            next = PictureEdge.Editing;
                            break;
                        }
                }
            }
            if (previous == next) return;
            line.PictureEdge = next;
            if (!line.Line.IsDeleted) _view.Redraw(line.Line);
        }

        internal bool TryInlineObjectKey(Key key, ModifierKeys modifiers)
        {
            var delete = key is Key.Back or Key.Delete;
            if (!Current || _editor.HasMultipleCarets ||
                (modifiers & ~(ModifierKeys.Control | ModifierKeys.Shift)) != 0 ||
                delete && ((modifiers & ModifierKeys.Shift) != 0 || _editor.SelectionLength != 0)) return false;
            var area = _editor.TextArea;
            var offset = area.Caret.Offset;
            if (LineAt(offset) is not { Rich: null, Code: false } line || line.Inlines.IsEmpty) return false;
            var word = (modifiers & ModifierKeys.Control) != 0;
            var extend = (modifiers & ModifierKeys.Shift) != 0;
            var back = key is Key.Left or Key.Back;
            var anchor = area.Selection.IsEmpty ? offset : _document.GetOffset(area.Selection.StartPosition.Location);
            if (line.PictureEdge == PictureEdge.Source && key == Key.Right && anchor == offset && !extend)
            {
                line.PictureEdge = PictureEdge.None;
                _view.Redraw(line.Line);
                return true;
            }
            if (line.PictureEdge == PictureEdge.BackwardSelection && anchor == offset)
            {
                if (!extend) line.PictureEdge = key == Key.Back ? PictureEdge.Source : PictureEdge.None;
                if (line.PictureEdge == PictureEdge.None) _view.Redraw(line.Line);
                return true;
            }
            var items = line.Inlines;
            var delta = line.OffsetDelta;
            for (int i = 0; i < items.Length; i++)
            {
                ref readonly var item = ref items[i];
                var start = item.Start + delta;
                if (start > offset) break;
                var end = item.End + delta;
                if (item.Kind == MarkdownInlineKind.Math)
                {
                    // One source interval can cover several rendered pieces.
                    if (word && !extend && !delete && area.Selection.IsEmpty)
                    {
                        if (back && start < offset && offset <= end) return MoveTo(start);
                        if (!back && offset < end && SkipFormulaWord(start, offset, item.Value)) return MoveTo(end);
                    }
                    continue;
                }
                if (item.Kind != MarkdownInlineKind.Image ||
                    line.HasBrokenImage && PictureError(line.InlinePreviews?.GetValueOrDefault(item.Start - line.LayoutOffset)))
                    continue;
                // A plain deletion edits the delimiter itself, even when the
                // layout represents the complete image as one visual object.
                if (delete && !word)
                {
                    if (offset == (back ? end : start)) return Remove(back ? offset - 1 : offset, 1);
                    continue;
                }
                if (anchor != offset && !extend)
                {
                    if (Math.Min(offset, anchor) > start || Math.Max(offset, anchor) < end) continue;
                    if (!word) return MoveTo(back ? Math.Min(anchor, offset) : Math.Max(anchor, offset));
                    // Ctrl+Right continues from the active end of the range.
                    if (!back && anchor < offset && offset == line.Line.EndOffset &&
                        AdjacentLine(line.Line, false) is { } next && PictureProse(next))
                        return MoveTo(next.Offset);
                    return false;
                }
                if (back)
                {
                    if (end != offset)
                    {
                        if (!word || !extend || anchor >= offset || end > offset || start < anchor ||
                            i + 1 < items.Length && items[i + 1].Start + delta < offset ||
                            !PictureGap(end, offset)) continue;
                    }
                    if (extend && anchor < offset)
                    {
                        if (word)
                        {
                            // Retract a run without passing the original anchor.
                            for (var j = i - 1; j >= 0; j--)
                            {
                                ref readonly var previous = ref items[j];
                                if (previous.Kind != MarkdownInlineKind.Image || previous.Start + delta < anchor ||
                                    !PictureGap(previous.End + delta, start)) break;
                                start = previous.Start + delta;
                            }
                        }
                        return MoveTo(Math.Max(start, anchor));
                    }
                    if (anchor != offset) return false;
                    if (word && key == Key.Left && !extend) return MoveTo(offset - 1);
                    if (line.PictureEdge is PictureEdge.Source or PictureEdge.Editing) return false;
                    MoveCaret(offset);
                    line.PictureEdge = extend ? PictureEdge.BackwardSelection : PictureEdge.Source;
                    _view.Redraw(line.Line);
                    area.Caret.BringCaretToView();
                    return true;
                }
                if (start != offset) continue;
                var target = word ? PictureWordEnd(line, i) : end;
                return delete ? Remove(offset, target - offset) : MoveTo(anchor > offset ? Math.Min(anchor, target) : target);
            }
            return false;

            bool Remove(int start, int length)
            {
                if (_editor.IsReadOnly || !_editor.CanReplaceRange(start, length, false)) return true;
                _document.Remove(start, length);
                _editor.Select(start, 0);
                area.Caret.BringCaretToView();
                return true;
            }

            bool MoveTo(int target)
            {
                if (extend)
                {
                    area.Selection = ICSharpCode.AvalonEdit.Editing.Selection.Create(area, anchor, target);
                    area.Caret.Offset = target;
                }
                else if (area.Selection.IsEmpty) area.Caret.Offset = target;
                else _editor.Select(target, 0);
                area.Caret.BringCaretToView();
                return true;
            }
        }

        private bool PictureGap(int from, int to)
        {
            for (var i = from; i < to; i++)
                if (!PictureSeparator(_document.GetCharAt(i))) return false;
            return true;
        }

        private static bool PictureSeparator(char c) =>
            char.IsWhiteSpace(c) || char.IsPunctuation(c) && c is not ('[' or ']' or '(' or ')' or '*' or '_' or '\\');

        private int PictureWordEnd(LineDecoration line, int index)
        {
            var items = line.Inlines;
            var delta = line.OffsetDelta;
            var end = items[index].End + delta;
            // Stop before other markup, even when its opening delimiter is
            // punctuation. Only adjacent image spans can extend the run.
            for (int j = index + 1; ; j++)
            {
                var limit = j < items.Length ? items[j].Start + delta : line.Line.EndOffset;
                while (end < limit && PictureSeparator(_document.GetCharAt(end))) end++;
                if (end != limit || j == items.Length || items[j].Kind != MarkdownInlineKind.Image ||
                    line.HasBrokenImage && PictureError(line.InlinePreviews?.GetValueOrDefault(items[j].Start - line.LayoutOffset)))
                    return end;
                end = items[j].End + delta;
            }
        }

        // AvalonEdit paints selection behind inline controls. Let the native
        // highlight show through opaque images without dimming partial edits.
        private bool _visiblePictures;

        private void ShadePicture(MarkdownPicture picture, int start, int length)
        {
            var range = _editor.TextArea.Selection.SurroundingSegment;
            var opacity = length > 0 && range != null && range.Offset <= start && range.EndOffset >= start + length ? .62 : 1;
            if (picture.Opacity != opacity) picture.Opacity = opacity;
        }

        private void PictureSelectionChanged(object? sender, EventArgs e)
        {
            if (!_visiblePictures || !_view.VisualLinesValid) return;
            var lines = _view.VisualLines;
            for (var i = 0; i < lines.Count; i++)
            {
                var line = lines[i];
                if (_lines.GetValueOrDefault(line.FirstDocumentLine)?.InlinePreviews == null) continue;
                var elements = line.Elements;
                for (var j = 0; j < elements.Count; j++)
                    if (elements[j] is InlineObjectElement { Element: MarkdownObjectBorder { Child: MarkdownPicture picture } } item)
                        ShadePicture(picture, line.StartOffset + item.RelativeTextOffset, item.DocumentLength);
            }
        }

        private bool PictureProse(DocumentLine line) =>
            _lines.GetValueOrDefault(line) is not ({ Rich: not null } or { Heading: > 0 } or
                { ListDepth: > 0 } or { QuoteDepth: > 0 } or { Code: true }) && !Blank(line);

        private int AfterDeletedPicture(DocumentLine picture)
        {
            var next = AdjacentLine(picture, false);
            if (next == null || Blank(next)) return picture.EndOffset;
            var info = _lines.GetValueOrDefault(next);
            if (PlainPicture(info?.Rich)) return next.Offset;
            if (info is { Rich: not null } or { Code: true }) return picture.EndOffset;
            if (info is not { Heading: > 0 }) return ProseStart(next);
            // Only an ATX heading has a leading marker on the same line.
            foreach (var item in info.Inlines)
                if (item.Kind == MarkdownInlineKind.Hidden && item.Start == info.LayoutOffset &&
                    _document.GetCharAt(next.Offset) == '#') return next.Offset + item.Length;
            return picture.EndOffset;
        }

        private bool SelectPictureLabel(DocumentLine line, ReadOnlySpan<char> source, int column = 0)
        {
            if (column > source.Length) return false;
            var image = source[column..].TrimStart();
            if (!image.StartsWith("![")) return false;
            var end = ImageAltEnd(image);
            if (end < 2) return false;
            _editor.Select(line.Offset + source.Length - image.Length + 2, end - 2);
            _editor.TextArea.Caret.BringCaretToView();
            return true;
        }

        internal bool TrySelectAcrossPicture(Key key)
        {
            if (!Current || _editor.HasMultipleCarets) return false;
            var area = _editor.TextArea;
            var offset = area.Caret.Offset;
            var line = _document.GetLineByOffset(offset);
            var back = key is Key.Left or Key.Up;
            var vertical = key is Key.Up or Key.Down;
            if (!vertical && offset != (back ? line.Offset : line.EndOffset)) return false;
            var adjacent = AdjacentLine(line, back);
            if (adjacent == null) return false;
            var anchor = area.Selection.IsEmpty ? offset : _document.GetOffset(area.Selection.StartPosition.Location);
            int destination;
            if (!vertical && PlainPicture(_lines.GetValueOrDefault(line)?.Rich))
            {
                // Retract a selection made from the adjacent text. From a
                // caret inside the source, Shift still selects literal text.
                if (area.Selection.IsEmpty || anchor < adjacent.Offset || anchor > adjacent.EndOffset ||
                    !PictureProse(adjacent)) return false;
                destination = back ? adjacent.EndOffset : adjacent.Offset;
            }
            else
            {
                if (!PlainPicture(_lines.GetValueOrDefault(adjacent)?.Rich) || !PictureProse(line)) return false;
                destination = back ? adjacent.EndOffset : adjacent.Offset;
                if (vertical)
                {
                    var other = AdjacentLine(adjacent, back);
                    if (other == null || !PictureProse(other)) return false;
                    var visual = _view.GetOrConstructVisualLine(line);
                    var caret = area.Caret;
                    if (visual.GetTextLine(caret.VisualColumn, caret.Position.IsAtEndOfLine) !=
                        visual.TextLines[back ? 0 : visual.TextLines.Count - 1]) return false;
                    var target = _view.GetOrConstructVisualLine(other);
                    var x = _view.GetVisualPosition(caret.Position, VisualYPosition.LineMiddle).X;
                    var row = target.TextLines[back ? target.TextLines.Count - 1 : 0];
                    destination = other.Offset + target.GetRelativeOffset(target.GetVisualColumn(row, x, false));
                    // Reversing across a shorter line should return to the original column.
                    if (anchor >= other.Offset && anchor <= other.EndOffset &&
                        target.GetTextLine(target.GetVisualColumn(anchor - other.Offset), false) == row)
                        destination = anchor;
                }
            }
            area.Selection = ICSharpCode.AvalonEdit.Editing.Selection.Create(area, anchor, destination);
            area.Caret.Offset = destination;
            area.Caret.BringCaretToView();
            return true;
        }

        internal bool IsEmbeddedBlock(int line) => Current &&
            _lines.GetValueOrDefault(_document.GetLineByNumber(line)) is { Rich: not null } or { Code: true };

        internal bool StartsSeparateBlock(DocumentLine line) => Current &&
            _lines.GetValueOrDefault(line) is { Rich: not null } or { Heading: > 0 } or { ListDepth: > 0 } or { QuoteDepth: > 0 };
    }
}
