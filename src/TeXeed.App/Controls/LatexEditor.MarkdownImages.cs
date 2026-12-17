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
           Path.GetExtension(path).ToLowerInvariant() is ".png" or ".jpg" or ".jpeg" or ".bmp" or ".gif" or ".tif" or ".tiff" or ".ico";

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
