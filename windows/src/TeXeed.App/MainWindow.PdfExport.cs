using System.IO;
using System.Windows;
using System.Windows.Controls;
using Microsoft.Win32;

namespace TeXeed.App;

public partial class MainWindow
{
    internal Func<SaveFileDialog, Window, bool?> ShowPdfSaveDialog { get; set; } =
        static (dialog, owner) => dialog.ShowDialog(owner);

    private void FileMenu_Opened(object sender, RoutedEventArgs e)
    {
        if (e.OriginalSource == FirstMenuItem)
            ExportPdfMenu.IsEnabled = _project is { IsMarkdown: false };
    }

    private void ExportPdfMenu_Opened(object sender, RoutedEventArgs e)
    {
        if (e.OriginalSource != ExportPdfMenu || _project is not { IsMarkdown: false } project) return;
        // Keep HasItems true throughout the update so keyboard navigation stays in the submenu.
        var oldCount = ExportPdfMenu.Items.Count;
        foreach (var entry in _entryPreviews.Keys.Append(project.MainPath)
                     .Distinct(StringComparer.OrdinalIgnoreCase).Order(StringComparer.OrdinalIgnoreCase))
            if (PdfExportItem(entry, showSource: true) is { } item)
                ExportPdfMenu.Items.Add(item);
        for (var i = oldCount - 1; i >= 0; i--) ExportPdfMenu.Items.RemoveAt(i);
    }

    // The active preview is written back to its entry only when switching previews.
    private (string? Pdf, bool Previous) PdfOutput(string entry)
    {
        if (string.Equals(entry, _activePreviewEntry, StringComparison.OrdinalIgnoreCase))
            return (_pdfPath, HasCompileErrors || _previewWarning);
        return _entryPreviews.TryGetValue(entry, out var state) ? (state.Pdf, state.HasCompileErrors || state.Warning) : default;
    }

    private MenuItem? PdfExportItem(string? entry, bool showSource = false)
    {
        if (entry == null || _project is not { IsMarkdown: false } project) return null;
        var (pdf, previous) = PdfOutput(entry);
        var label = Path.GetRelativePath(project.Root, entry);
        var stamp = PdfStamp(pdf);
        var available = stamp != null;
        var suffix = !available ? "（无 PDF）" : previous ? "（上次成功版本）" : "";
        var item = new MenuItem
        {
            Header = (showSource ? label : "导出 PDF") + suffix + (available ? "…" : ""),
            IsEnabled = available,
            ToolTip = $"导出 {label} 的 PDF{suffix}"
        };
        if (!available || pdf == null) return item;
        var session = _session;
        var root = project.Root;
        var name = project.IsolateEntryOutputs ? Path.GetFileNameWithoutExtension(entry) : project.Name;
        item.Click += (_, _) =>
        {
            bool Available() => session == _session && PdfOutput(entry) == (pdf, previous) &&
                PdfStamp(pdf) == stamp;
            if (!Available()) { Status($"请重新选择 {label} 的编译结果。"); return; }
            var dialog = new SaveFileDialog { Title = $"导出 PDF · {label}{suffix}", Filter = "PDF 文档 (*.pdf)|*.pdf",
                FileName = name + ".pdf", InitialDirectory = root };
            if (ShowPdfSaveDialog(dialog, this) != true) return;
            if (!Available()) { Status($"编译结果已变化，未导出 {label}。"); return; }
            try
            {
                if (!Path.GetFullPath(dialog.FileName).Equals(Path.GetFullPath(pdf), StringComparison.OrdinalIgnoreCase))
                    File.Copy(pdf, dialog.FileName, true);
                Status($"已导出 {label} 的 PDF{suffix}：{dialog.FileName}");
            }
            catch (Exception ex) { Error(ex); }
        };
        return item;
    }
}
