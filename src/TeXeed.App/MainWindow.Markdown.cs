using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;

namespace TeXeed.App;

public partial class MainWindow
{
    private void UpdateMarkdownChrome()
    {
        Update(LeftEditor, LeftMarkdownMode);
        Update(RightEditor, RightMarkdownMode);
        var markdown = Editor.IsMarkdownDocument;
        SaveMenuItem.Header = markdown || _project?.IsMarkdown == true ? "保存" : "保存并编译";
        SourceModeMenuItem.Header = markdown
            ? Editor.IsMarkdownSourceMode ? "切换到就地编辑" : "切换到 Markdown 源码"
            : "切换注释";
        FormatDocumentMenuItem.IsEnabled = !markdown;
        LogToggleHint.Visibility = _project?.IsMarkdown == true ? Visibility.Collapsed : Visibility.Visible;
        LogToggle.IsHitTestVisible = _project?.IsMarkdown != true;
        LogToggle.Focusable = LogToggle.IsHitTestVisible;
        if (_project?.IsMarkdown == true) LogExpander.IsExpanded = false;

        static void Update(Controls.LatexEditor editor, Button button)
        {
            button.Visibility = editor.IsMarkdownDocument ? Visibility.Visible : Visibility.Collapsed;
            if (!editor.IsMarkdownDocument) return;
            button.Content = editor.IsMarkdownSourceMode ? "源码" : "就地编辑";
            var action = editor.IsMarkdownSourceMode ? "切换到就地编辑" : "切换到 Markdown 源码";
            button.ToolTip = action + "（Ctrl+/）";
            AutomationProperties.SetName(button, action);
        }
    }

    private void MarkdownMode_Click(object sender, RoutedEventArgs e)
    {
        if (_closing || _transitioning) return;
        (ReferenceEquals(sender, LeftMarkdownMode) ? LeftEditor : RightEditor).ToggleMarkdownSourceMode();
    }

    private void SourceMode_Click(object sender, RoutedEventArgs e)
    {
        if (_closing || _transitioning) return;
        if (Editor.IsMarkdownDocument) Editor.ToggleMarkdownSourceMode();
        else Editor.ExecuteCommand("comment");
    }
}
