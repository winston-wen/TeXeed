using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Data;
using TeXeed.App.Controls;
using TeXeed.Core;

namespace TeXeed.App;

public partial class MainWindow
{
    private PreviewDock DockFor(TabSide side) => _previewDocks.First(d => d.Side == side);
    private PreviewDock DockForEditor(LatexEditor editor) => _previewDocks.First(d => d.Editor == editor);
    private TabSide SideForEditor(LatexEditor editor) => editor == LeftEditor ? TabSide.Left : editor == RightEditor ? TabSide.Right : DockForEditor(editor).Side;

    private LatexEditor EnsureDockEditor(PreviewDock dock)
    {
        if (dock.Editor is { } existing) return existing;
        var source = (Grid)((DataTemplate)FindResource("DockedSource")).LoadContent();
        var editor = (LatexEditor)source.FindName("RightEditor");
        dock.Source = source;
        dock.Editor = editor;
        _editors.Add(editor);
        dock.CursorStatus = (TextBlock)source.FindName("RightCursorStatus");
        dock.MarkdownMode = (Button)source.FindName("RightMarkdownMode");
        dock.MarkdownMode.Click += (_, _) => editor.ToggleMarkdownSourceMode();
        var label = (TextBlock)source.FindName("CompileLabel");
        label.SetBinding(TextBlock.TextProperty, new Binding("Text") { Source = StatusText });
        label.SetBinding(ToolTipProperty, new Binding("ToolTip") { Source = StatusText });
        var log = (ToggleButton)source.FindName("RightLogToggle");
        log.SetBinding(ToggleButton.IsCheckedProperty, new Binding("IsExpanded") { Source = LogExpander, Mode = BindingMode.TwoWay });
        log.Click += (_, _) => MoveLogTo(dock.Side);
        editor.FontSize = LeftEditor.FontSize;
        editor.IsEnabled = !_transitioning && !_closing;
        if (_aiShellRunning) editor.SetAiCommandRunning(true, editor.IsEnabled);
        editor.FontFamily = LeftEditor.FontFamily;
        editor.FontWeight = LeftEditor.FontWeight;
        editor.SetWordWrap(_settings.WordWrap);
        WireTabEditor(editor);
        WireEditorChanges(editor);
        RegisterSourceAi(editor);
        dock.Body.Children.Add(source);
        return editor;
    }

    private void ReleaseDockEditor(PreviewDock dock)
    {
        if (dock.Editor is not { } editor) return;
        if (LogExpander.Parent == dock.Source) MoveLogTo(TabSide.Left);
        if (_activeEditor == editor) _activeEditor = LeftEditor;
        if (_sourceAnnotations.Remove(editor, out var layer)) layer.Dispose();
        foreach (var file in _project?.Files ?? [])
            if (editor.HasFileSession(file.Path)) editor.TransferSessionTo(LeftEditor, file.Path);
        _editors.Remove(editor);
        editor.ClearSession();
    }
}
