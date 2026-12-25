using System.IO;
using System.Text.RegularExpressions;
using System.Windows;
using TeXeed.App.AI;
using TeXeed.Core;

namespace TeXeed.App.Controls;

public partial class AiPanel
{
    private string? _sourceLinkError, _missingSourcePath;
    private int _sourceLinkRequest;

    private void ClearSourceLinkError()
    {
        if (_sourceLinkError != null && StatusText.Text == _sourceLinkError) StatusText.Text = "";
        _sourceLinkError = _missingSourcePath = null;
    }

    internal void SourceFileOpened(ProjectFile file)
    {
        if (_missingSourcePath is { } path &&
            (file.RelativePath.Replace('\\', '/').Equals(path, StringComparison.OrdinalIgnoreCase) ||
             file.Name.Equals(path, StringComparison.OrdinalIgnoreCase)))
            ClearSourceLinkError();
    }

    private async void OpenChatSource(string reference)
    {
        if (_disposed || _lifetime.IsCancellationRequested) return;
        var match = Regex.Match(reference, @"^(.+?)(?::(\d+)(?:[–—-](\d+))?)?$");
        var path = match.Groups[1].Value.Replace('\\', '/');
        var bareName = !path.Contains('/');
        while (path.StartsWith("./", StringComparison.Ordinal)) path = path[2..];
        var request = ++_sourceLinkRequest;
        var token = _lifetime.Token;
        var book = _book;
        var root = ProjectRoot?.Invoke() ?? Path.GetDirectoryName(_project);
        bool Current() => request == _sourceLinkRequest && !token.IsCancellationRequested && book == _book &&
            root == (ProjectRoot?.Invoke() ?? Path.GetDirectoryName(_project));
        ClearSourceLinkError();
        try
        {
            var files = ProjectFiles?.Invoke() ?? [];
            var source = FindSourceBuffer(files, path);
            if (source == null)
            {
                // The editor's live buffers include dependencies and open tabs only.
                // A click can also refer to a project file that has never been opened.
                var disk = await Task.Run(() => ReadSourceLinkAsync(root, path, bareName, files, token), token);
                if (!Current()) return;
                var live = ProjectFiles?.Invoke() ?? [];
                source = FindSourceBuffer(live, path) ??
                    (disk == null ? null : FindSourceBuffer(live, disk.RelativePath.Replace('\\', '/')) ?? disk);
            }
            if (source == null)
            {
                _missingSourcePath = path;
                StatusText.Text = _sourceLinkError = "当前项目未找到：" + path;
                return;
            }
            var editor = new ICSharpCode.AvalonEdit.TextEditor
            {
                Text = source.Content, IsReadOnly = true, ShowLineNumbers = true,
                FontFamily = Composer.FontFamily, FontSize = 14, WordWrap = true
            };
            editor.SetResourceReference(BackgroundProperty, "EditorBackground");
            editor.SetResourceReference(ForegroundProperty, "Ink");
            editor.TextArea.SetResourceReference(ICSharpCode.AvalonEdit.Editing.TextArea.SelectionBrushProperty, "TextSelectionBackground");
            editor.TextArea.SetResourceReference(ICSharpCode.AvalonEdit.Editing.TextArea.SelectionForegroundProperty, "TextSelectionForeground");
            var preview = new Window { Owner = Window.GetWindow(this), Title = "当前项目源码 · " + reference, Width = 760, Height = 600, Content = editor };
            preview.Show();
            if (int.TryParse(match.Groups[2].Value, out var line))
            {
                line = Math.Clamp(line, 1, editor.Document.LineCount);
                editor.ScrollToLine(line);
                var target = editor.Document.GetLineByNumber(line);
                editor.Select(target.Offset, target.Length);
            }
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { }
        catch (Exception ex) when (ex is IOException or InvalidDataException or InvalidOperationException or UnauthorizedAccessException or ArgumentException or NotSupportedException)
        {
            if (Current()) StatusText.Text = _sourceLinkError = "无法预览 " + path + "：" + ex.Message;
        }
    }

    private static ProjectFile? FindSourceBuffer(IReadOnlyList<ProjectFile> files, string path) =>
        files.FirstOrDefault(f => f.IsEditable && f.RelativePath.Replace('\\', '/').Equals(path, StringComparison.OrdinalIgnoreCase));

    private static async Task<ProjectFile?> ReadSourceLinkAsync(string? root, string path, bool bareName,
        IReadOnlyList<ProjectFile> files, CancellationToken token)
    {
        if (!string.IsNullOrEmpty(root))
        {
            try { return await AiWorkspaceFiles.ReadAsync(root, path, token); }
            catch (Exception ex) when (ex is FileNotFoundException or DirectoryNotFoundException) { }
        }
        if (!bareName) return null;

        // Only a bare filename may fall back to a unique match in a subdirectory.
        var matches = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var file in files)
            if (file.IsEditable && file.Name.Equals(path, StringComparison.OrdinalIgnoreCase))
                matches.Add(file.RelativePath.Replace('\\', '/'));
        if (!string.IsNullOrEmpty(root))
        {
            var catalog = AiWorkspaceFiles.Discover(root, ".", AiWorkspaceFiles.MaximumDepth, token);
            foreach (var file in catalog.Entries)
                if (!file.IsDirectory && Path.GetFileName(file.Path).Equals(path, StringComparison.OrdinalIgnoreCase))
                    matches.Add(file.RelativePath.Replace('\\', '/'));
            if (catalog.Truncated || catalog.Unreadable > 0)
                throw new InvalidOperationException("项目目录未能完整查找，请使用项目内完整相对路径。");
        }
        if (matches.Count > 1) throw new InvalidOperationException("存在同名源码，请使用项目内完整相对路径。");
        if (matches.Count == 0) return null;
        var relative = matches.Single();
        return FindSourceBuffer(files, relative) ?? await AiWorkspaceFiles.ReadAsync(root!, relative, token);
    }
}
