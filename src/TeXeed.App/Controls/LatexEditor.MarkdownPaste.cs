using System.IO;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media.Imaging;
using ICSharpCode.AvalonEdit.Document;
using ICSharpCode.AvalonEdit.Editing;

namespace TeXeed.App.Controls;

public sealed partial class LatexEditor
{
    internal event Action<string>? MarkdownPasteFailed;

    private bool MarkdownPasteTarget => IsLiveMarkdown && !IsReadOnly && !HasMultipleCarets &&
        TextArea.IsKeyboardFocused && TextArea.Selection is not RectangleSelection;

    private void EnableMarkdownImagePaste()
    {
        DataObject.AddPastingHandler(TextArea, (_, e) =>
        {
            if (!e.CommandCancelled && ReferenceEquals(e.OriginalSource, TextArea) && MarkdownPasteTarget &&
                (e.FormatToApply == DataFormats.UnicodeText || e.FormatToApply == DataFormats.Text) &&
                e.DataObject.GetData(e.FormatToApply) is string { Length: > 0 } text &&
                (_markdown?.TryInsertOutsideBlock(text) == true ||
                 !e.IsDragDrop && _markdown?.TryPasteInlineSource(text) == true))
                e.CancelCommand();
        });
        // AvalonEdit normally enables Paste only for text. Check format IDs
        // without opening the clipboard or requesting delayed bitmap data.
        CommandManager.AddPreviewCanExecuteHandler(this, (_, e) =>
        {
            if (e.Command != ApplicationCommands.Paste) return;
            if (e.Parameter is IDataObject)
            {
                e.CanExecute = MarkdownPasteTarget;
                e.Handled = true;
            }
            else if (MarkdownPasteTarget && HasPictureFormat())
            {
                e.CanExecute = true;
                e.Handled = true;
            }
        });
        CommandManager.AddPreviewExecutedHandler(this, (_, e) =>
        {
            if (e.Command != ApplicationCommands.Paste) return;
            // An explicit data object owns the entire command. AvalonEdit's
            // default handler would read the system clipboard a second time.
            if (e.Parameter is IDataObject data)
            {
                e.Handled = true;
                PasteMarkdownImage(data);
            }
            else if (e.Parameter == null && MarkdownPasteTarget && HasPictureFormat())
                e.Handled = PasteMarkdownImage();
        });

        static bool HasPictureFormat() => Available(DataFormats.FileDrop) || Available(DataFormats.Bitmap) ||
            Available(DataFormats.Dib) || Available("PNG") || Available(DataFormats.Html);

        static bool Available(string format) => IsClipboardFormatAvailable(DataFormats.GetDataFormat(format).Id);
    }

    [DllImport("user32.dll")]
    private static extern bool IsClipboardFormatAvailable(int format);

    internal bool PasteMarkdownImage(IDataObject? supplied = null)
    {
        if (!MarkdownPasteTarget || CurrentFilePath is not { } file || Document == null) return false;
        var start = SelectionStart;
        var length = SelectionLength;
        var document = Document;
        if (_markdown?.AllowsPicture(start, start + length) != true ||
            !CanReplaceRange(start, length, true)) return false;
        var version = document.Version;
        try
        {
            if ((supplied ?? Clipboard.GetDataObject()) is not { } data) return false;
            string? markdown = null;
            PastedBlocks? blocks = null;
            BitmapSource? bitmap = null;
            if (data.GetData(DataFormats.FileDrop, false) is string[] { Length: > 0 } files)
            {
                if (!files.All(IsLocalPicture) || !files.All(File.Exists)) return false;
                markdown = string.Concat(files.Select(path => ImageReference(path)));
            }
            else
            {
                if (data.GetData(DataFormats.Html, false) is string html)
                {
                    var hasText = data.GetDataPresent(DataFormats.UnicodeText) || data.GetDataPresent(DataFormats.Text);
                    markdown = ReadMarkdownHtml(html, hasText, out var mixed, out blocks);
                    if (markdown == null && hasText) return false;
                    if (markdown == null && mixed)
                    {
                        MarkdownPasteFailed?.Invoke("无法完整粘贴这段图文。请分开复制文字和图片。");
                        return true;
                    }
                }
                if (markdown == null)
                {
                    if (data.GetData("PNG", false) is Stream png)
                    {
                        if (png.CanSeek) png.Position = 0;
                        bitmap = new PngBitmapDecoder(png, BitmapCreateOptions.PreservePixelFormat, BitmapCacheOption.OnLoad).Frames[0];
                    }
                    else bitmap = data.GetData(DataFormats.Bitmap, true) as BitmapSource;
                    if (bitmap == null) return false;
                }
            }
            // Delayed clipboard rendering may pump messages and change the active document.
            if (!MarkdownPasteTarget || Document != document || document.Version != version || file != CurrentFilePath ||
                SelectionStart != start || SelectionLength != length || !CanReplaceRange(start, length, true)) return true;
            markdown ??= SavePastedImage(file, bitmap!);
            if (markdown.Contains('\n'))
                markdown = markdown.ReplaceLineEndings(TextUtilities.GetNewLineFromDocument(document, document.GetLineByOffset(start).LineNumber));
            if (blocks is { } code)
                return _markdown?.PasteBlocks(start, length, markdown, code) == true;
            if (_markdown?.TryInsertOutsideBlock(markdown) != true)
                TextArea.Selection.ReplaceSelectionWithText(markdown);
            TextArea.Caret.BringCaretToView();
            return true;
        }
        catch (Exception ex) when (ex is ExternalException or IOException or UnauthorizedAccessException or
            InvalidOperationException or NotSupportedException or ArgumentException or FormatException)
        {
            MarkdownPasteFailed?.Invoke("无法粘贴图片，" + ex.Message);
            return true;
        }
    }

    private static string SavePastedImage(string file, BitmapSource bitmap)
    {
        var folder = Path.Combine(Path.GetDirectoryName(file)!, "assets");
        var directory = Directory.CreateDirectory(folder);
        if (directory.Attributes.HasFlag(FileAttributes.ReparsePoint))
            throw new IOException("图片目录指向其他位置。");
        var name = $"image-{Guid.NewGuid():N}.png";
        var path = Path.Combine(folder, name);
        var encoder = new PngBitmapEncoder();
        encoder.Frames.Add(BitmapFrame.Create(bitmap));
        using var output = new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.None);
        try { encoder.Save(output); output.Flush(); }
        catch
        {
            output.Dispose();
            File.Delete(path);
            throw;
        }
        return $"![图片](assets/{name})";
    }

    private sealed partial class MarkdownPresentation
    {
        internal bool AllowsPicture(int start, int end)
        {
            if (!Current) return false;
            var first = _document.GetLineByOffset(start);
            var last = _document.GetLineByOffset(end);
            for (var row = first; row != null; row = row.NextLine)
            {
                if (IsEmbeddedBlock(row.LineNumber)) return false;
                if (row == last) break;
            }
            return OutsideMarkup(first, start) && OutsideMarkup(last, end);
        }

        private bool OutsideMarkup(DocumentLine line, int offset)
        {
            if (!_lines.TryGetValue(line, out var info)) return true;
            foreach (var item in info.Inlines)
            {
                if (item.Kind is not (MarkdownInlineKind.Code or MarkdownInlineKind.Math or MarkdownInlineKind.Image or MarkdownInlineKind.Link)) continue;
                var left = (item.RevealStart >= 0 ? item.RevealStart : item.Start) + info.OffsetDelta;
                var right = (item.RevealStart >= 0 ? item.RevealStart + item.RevealLength : item.End) + info.OffsetDelta;
                if (offset > left && offset < right) return false;
            }
            return true;
        }
    }
}
