using System.IO;
using TeXeed.App.Controls;
using TeXeed.Core;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;

namespace TeXeed.App;

public partial class MainWindow
{
    private async void FollowMarkdownLink(LatexEditor source, string target)
    {
        if (_closing || _transitioning || _project is not { } project || source.CurrentFilePath is not { } path) return;
        var parts = target.Split('#', 2);
        var relative = Uri.UnescapeDataString(parts[0]);
        if (relative.Length > 0)
        {
            try
            {
                if (Path.IsPathRooted(relative) || !ProjectFile.IsMarkdownPath(relative)) return;
                var file = Path.GetFullPath(relative, Path.GetDirectoryName(path)!);
                var local = Path.GetRelativePath(project.Root, file);
                if (Path.IsPathRooted(local) || local.StartsWith("..\\", StringComparison.Ordinal))
                {
                    Status("链接指向项目外的文件");
                    return;
                }
                if (!file.Equals(path, StringComparison.OrdinalIgnoreCase))
                {
                    await OpenExplorerFileAsync(file);
                    if (_closing || _transitioning || !file.Equals(Editor.CurrentFilePath, StringComparison.OrdinalIgnoreCase)) return;
                    source = Editor;
                }
            }
            catch (Exception ex) when (ex is ArgumentException or IOException or NotSupportedException)
            {
                Status("无法打开 Markdown 链接：" + ex.Message);
                return;
            }
        }
        if (parts.Length < 2) return;
        var anchor = Uri.UnescapeDataString(parts[1]);
        var line = 1;
        if (anchor.Length > 0)
        {
            var text = source.Text;
            line = MarkdownDocumentLayout.ReadHeadings(text).FirstOrDefault(h =>
                h.Title.StartsWith(anchor, StringComparison.OrdinalIgnoreCase) ||
                h.Title.Replace(' ', '-').StartsWith(anchor, StringComparison.OrdinalIgnoreCase)).Line;
            if (line == 0) line = MarkdownMathNotation.FindEquation(text, anchor);
            if (line == 0) { Status("未找到标题或公式：" + anchor); return; }
        }
        source.TextArea.Focus();
        source.CaretOffset = source.Document.GetLineByNumber(line).Offset;
        source.ScrollToLine(line);
    }

    private void UpdateMarkdownChrome()
    {
        Update(LeftEditor, LeftMarkdownMode);
        Update(RightEditor, RightMarkdownMode);
        foreach (var dock in _previewDocks)
            if (dock.Editor is not null) Update(dock.Editor, dock.MarkdownMode!);
        var markdown = Editor.IsMarkdownDocument;
        SaveMenuItem.Header = markdown || _project?.IsMarkdown == true ? "保存" : "保存并编译";
        SourceModeMenuItem.Header = markdown ? ModeAction(Editor) : "切换注释";
        SourceModeMenuItem.IsEnabled = !Editor.IsAiReadOnlyPreview;
        FormatDocumentMenuItem.IsEnabled = !markdown;
        InsertMarkdownTableMenuItem.Visibility = markdown && !Editor.IsMarkdownSourceMode && !Editor.IsAiReadOnlyPreview
            ? Visibility.Visible : Visibility.Collapsed;

        static string ModeAction(Controls.LatexEditor editor) =>
            editor.IsAiReadOnlyPreview ? "只读预览" : editor.IsMarkdownSourceMode ? "切换到即时编辑" : "切换到源码";

        void Update(Controls.LatexEditor editor, Button button)
        {
            editor.SetAiReplacingFile(_markdownWrites.Count != 0 && editor.CurrentFilePath is { } path &&
                _markdownWrites.Contains(path, StringComparer.OrdinalIgnoreCase));
            button.Visibility = editor.IsMarkdownDocument ? Visibility.Visible : Visibility.Collapsed;
            if (!editor.IsMarkdownDocument) return;
            var action = ModeAction(editor);
            button.Content = action;
            button.IsEnabled = !editor.IsAiReadOnlyPreview;
            button.ToolTip = editor.IsAiReadOnlyPreview ? "AI 正在处理文件，仍可阅读和滚动" : action + "（Ctrl+/）";
            AutomationProperties.SetName(button, action);
        }
    }

    private void MarkdownMode_Click(object sender, RoutedEventArgs e)
    {
        if (_closing || _transitioning) return;
        (ReferenceEquals(sender, LeftMarkdownMode) ? LeftEditor : RightEditor).ToggleMarkdownSourceMode();
    }

    private void InsertMarkdownTable_Click(object sender, RoutedEventArgs e)
    {
        if (!_closing && !_transitioning && Editor.IsVisible) Editor.InsertMarkdownTable();
    }

    private void SourceMode_Click(object sender, RoutedEventArgs e)
    {
        if (_closing || _transitioning) return;
        if (Editor.IsMarkdownDocument) Editor.ToggleMarkdownSourceMode();
        else Editor.ExecuteCommand("comment");
    }
}
