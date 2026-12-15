using System.IO;
using System.Windows;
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
        internal bool IsEmbeddedBlock(int line) => Current &&
            _lines.GetValueOrDefault(_document.GetLineByNumber(line)) is { Rich: not null } or { Code: true };

        internal bool StartsSeparateBlock(DocumentLine line) => Current &&
            _lines.GetValueOrDefault(line) is { Rich: not null } or { Heading: > 0 } or { ListDepth: > 0 } or { QuoteDepth: > 0 };
    }
}
