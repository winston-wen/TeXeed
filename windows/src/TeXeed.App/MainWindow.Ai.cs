using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using TeXeed.App.AI;
using TeXeed.App.Controls;
using TeXeed.Core;

namespace TeXeed.App;
public partial class MainWindow
{
    private AiPanel _aiPanel = null!;
    private bool _aiMarking;
    private (LatexEditor Editor, AiPanel Target)? _sourceMarkTarget;

    private IReadOnlyList<AiPanel> AnnotationTargets(AiPanel preferred)
    {
        if (_aiStore is null) return [];
        var panels = WorkspaceGroups().SelectMany(_workspaceTabs.Tabs)
            .Where(key => key.StartsWith(TabWorkspace.AiKey + ":", StringComparison.Ordinal))
            .Select(key => _aiPanels.GetValueOrDefault(key[(TabWorkspace.AiKey.Length + 1)..]))
            .OfType<AiPanel>().Where(CanAnnotateIn).ToList();
        if (panels.Remove(preferred)) panels.Insert(0, preferred);
        return panels;
    }

    private bool CanAnnotateIn(AiPanel panel) => !_transitioning && !_closing &&
        _aiPanels.GetValueOrDefault(panel.ConversationId) == panel && !_closingAi.Contains(panel.ConversationId) &&
        !_deletingAi.Contains(panel.ConversationId);

    private AiPanel? AnnotationOwner(AiEntry entry) =>
        _aiPanels.Values.FirstOrDefault(panel => panel.AnnotationEntries.Contains(entry));

    private void CollectDocumentAnnotation(AiPanel target, AiEntry entry, AiAnnotationLayer layer)
    {
        if (!CanAnnotateIn(target)) { Status("批注目标会话已关闭。"); return; }
        if (target.AddEntry(entry, false))
        {
            SetAiTarget(target);
            layer.Edit(entry);
        }
    }
    private readonly Dictionary<LatexEditor, AiAnnotationLayer> _sourceAnnotations = [];
    private readonly Dictionary<PdfPreview, AiAnnotationLayer> _pdfAnnotationLayers = [];
    private void InitializeAi()
    {
        _aiSettings = new AiSettingsPanel(_aiConnection); _aiPanel = CreateAiPanel();
        Activated += (_, _) => _aiSettings.RefreshWorkspaceLabel();
        RegisterPdfAi(InitialPreview);
        foreach (var editor in Editors) RegisterSourceAi(editor);
    }
    private void RegisterSourceAi(LatexEditor editor)
    {
        var annotations = new AiAnnotationLayer(editor, () => _aiPanel.AnnotationEntries,
            entry => _project is null ? null : editor.AnnotationPosition(entry, _project.Root), entry=>AnnotationOwner(entry)?.RemoveAnnotation(entry), margin: true, confirm: entry=>AnnotationOwner(entry)?.ConfirmAnnotation(entry), commit: entry => AnnotationOwner(entry)?.SaveAnnotationChanges());
        _sourceAnnotations[editor] = annotations;
        editor.AiMarked += (_, mark) => CollectSourceMark(editor, mark);
        editor.AiMarkingEnded += (_, _) => { if (_sourceMarkTarget?.Editor == editor) _sourceMarkTarget = null; };
        editor.PreviewMouseRightButtonDown += (_, e) =>
        {
            if (!editor.IsMarkdownDocument) editor.CaptureAnnotationContext(e.GetPosition(editor.TextArea.TextView));
        };
        void AddAnnotations(ContextMenu context, MarkdownCodeEditor? code = null, MarkdownTableEditor? table = null)
        {
            var single = AiAnnotationMenu.Add(context, "批注到当前会话", () => AnnotationTargets(_aiPanel),
                () => _project is not null && editor.CurrentFilePath is not null && !_transitioning,
                target => AnnotateSource(editor, target ?? _aiPanel, code, table),
                table == null ? null : target => AnnotateSource(editor, target ?? _aiPanel, table: table, whole: true));
            context.Opened += (_, _) =>
            {
                var label = editor.IsMarkdownDocument && !editor.IsMarkdownSourceMode ? "AI 圈点" : "批注到当前会话";
                if (!Equals(single.Header, label)) single.Header = label;
            };
        }
        editor.AddTableAnnotations = (context, table) => AddAnnotations(context, table: table);
        var menu = new ContextMenu();
        AddAnnotations(menu);
        var preview = new MenuItem { Header = "打开预览", Visibility = Visibility.Collapsed };
        string? SourceEntry() => editor.CurrentFilePath is { } file && !editor.IsMarkdownDocument
            ? PreviewEntryForSource(file) : null;
        menu.Opened += (_, _) =>
        {
            var entry = SourceEntry();
            preview.Visibility = entry is null ? Visibility.Collapsed : Visibility.Visible;
            if (entry is null) return;
            var open = _workspaceTabs.Owner(PreviewKeyForEntry(entry)) is not null;
            preview.Header = open ? "显示已打开的预览" : "打开预览";
            preview.ToolTip = entry;
            preview.IsEnabled = !_transitioning;
        };
        preview.Click += async (_, _) =>
        {
            if (!_transitioning && SourceEntry() is { } entry) await ShowEntryPreviewAsync(entry);
        };
        menu.Items.Add(preview);
        menu.Items.Add(new Separator());
        void Command(string title, RoutedCommand command, string gesture)
        {
            // Avoid global CanExecute requery opening the shared Windows clipboard.
            var item = new MenuItem { Header = title, InputGestureText = gesture };
            menu.Opened += (_, _) => { try { item.IsEnabled = command.CanExecute(null, editor.TextArea); } catch (Exception ex) when (ex is System.Runtime.InteropServices.ExternalException or UnauthorizedAccessException) { item.IsEnabled = false; } };
            item.Click += (_, _) => { try { command.Execute(null, editor.TextArea); } catch (Exception ex) when (ex is System.Runtime.InteropServices.ExternalException or UnauthorizedAccessException) { Status("剪贴板暂时无法访问，请重试。"); } };
            menu.Items.Add(item);
        }
        Command("撤销", ApplicationCommands.Undo, "Ctrl+Z"); Command("重做", ApplicationCommands.Redo, "Ctrl+Y"); menu.Items.Add(new Separator());
        Command("剪切", ApplicationCommands.Cut, "Ctrl+X"); Command("复制", ApplicationCommands.Copy, "Ctrl+C"); Command("粘贴", ApplicationCommands.Paste, "Ctrl+V"); Command("全选", ApplicationCommands.SelectAll, "Ctrl+A"); menu.Items.Add(new Separator());
        foreach (var (title, action) in new[] { ("切换注释", "comment"), ("增加缩进", "indent"), ("减少缩进", "outdent"), ("查找", "find"), ("替换", "replace"), ("格式化文档", "format") })
        { var item = new MenuItem { Header = title }; item.Click += (_, _) => editor.ExecuteCommand(action); menu.Items.Add(item); }
        editor.ContextMenu = menu;
        editor.ContextMenuOpening += (_, e) =>
        {
            // A right press in Markdown can still become a pan. Resolve the
            // annotation target only when a pointer menu actually opens.
            if (editor.IsMarkdownDocument && e.CursorLeft >= 0)
                editor.CaptureAnnotationContext(Mouse.GetPosition(editor.TextArea.TextView));
            for (var node = e.OriginalSource as DependencyObject; node is System.Windows.Media.Visual && node != editor;
                 node = System.Windows.Media.VisualTreeHelper.GetParent(node))
            {
                if (node is not MarkdownCodeEditor code) continue;
                e.Handled = true;
                code.OpenCodeMenu(editor, e.CursorLeft >= 0, m => AddAnnotations(m, code),
                    () => Status("剪贴板暂时无法访问，请重试。"));
                break;
            }
        };
    }
    private void RegisterPdfAi(PdfPreview view)
    {
        var layer = new AiAnnotationLayer(view, () => _aiPanel.AnnotationEntries, view.AnnotationPosition, entry => AnnotationOwner(entry)?.RemoveAnnotation(entry), confirm: entry => AnnotationOwner(entry)?.ConfirmAnnotation(entry), commit: entry => AnnotationOwner(entry)?.SaveAnnotationChanges());
        _pdfAnnotationLayers[view] = layer;
        view.AnnotationTargets = () => AnnotationTargets(_aiPanel);
        view.DefaultAnnotationTarget = () => _aiPanel;
        view.RouteAnnotation = (entry, target) => CollectDocumentAnnotation(target ?? _aiPanel, entry, layer);
        view.AiMarkingChanged += (_, active) =>
        {
            if (active) CancelOtherMarkingModes(keepPdf: view);
            if (ReferenceEquals(view, Preview)) _aiMarking = active;
            Status(active ? "PDF AI 圈点：拖动选择区域；Esc 退出" : "已退出 PDF AI 圈点");
        };
    }
    private void RemovePdfAi(PdfPreview view)
    { if (_pdfAnnotationLayers.Remove(view, out var layer)) layer.Dispose(); }
    private void SetAiMarking(bool active)
    {
        if (active && (_project is null || _transitioning)) return;
        if (!active) { CancelOtherMarkingModes(); return; }
        if (!Preview.IsAiSelecting) Preview.SetAiMarking(true);
    }
    private void CancelOtherMarkingModes(LatexEditor? keepEditor = null, PdfPreview? keepPdf = null, AiPanel? keepAnswer = null)
    {
        foreach (var editor in Editors)
            if (!ReferenceEquals(editor, keepEditor) && editor.IsAiMarking) editor.SetAiMarking(false);
        foreach (var preview in ExistingPreviews)
            if (!ReferenceEquals(preview, keepPdf) && preview.IsAiSelecting) preview.SetAiMarking(false);
        foreach (var panel in _aiPanels.Values.Append(_aiPanel).Where(panel => panel is not null).Distinct())
            if (!ReferenceEquals(panel, keepAnswer)) panel.CancelAnswerMarking();
        _aiMarking = keepPdf is not null && ReferenceEquals(keepPdf, Preview) && keepPdf.IsAiSelecting;
    }
    private void AnnotateSource(LatexEditor editor, AiPanel target, MarkdownCodeEditor? code = null, MarkdownTableEditor? table = null, bool whole = false)
    {
        if (_project is null || _transitioning || editor.CurrentFilePath is not { } path || editor.Document is null) return;
        if (code != null && (!code.IsLoaded || code.Anchor.IsDeleted)) return;
        var area = code?.Body.TextArea ?? editor.TextArea;
        int SourceOffset(int offset) => code == null ? offset : editor.MarkdownCodeOffset(code, offset);
        if (table != null && !table.IsLoaded) return;
        var segments = table != null ? table.AnnotationSegments(whole) : area.Selection.Segments.Where(segment => segment.Length > 0)
            .Select(s => (StartOffset: SourceOffset(s.StartOffset), EndOffset: SourceOffset(s.EndOffset)))
            .Select(s => (s.StartOffset, s.EndOffset, Length: s.EndOffset - s.StartOffset)).ToArray();
        if (segments.Any(s => s.StartOffset < 0 || s.Length <= 0)) return;
        CancelOtherMarkingModes(keepEditor: editor);
        if (segments.Length == 0)
        {
            _sourceMarkTarget = (editor, target);
            editor.SetAiMarking(true);
            if (table == null && code == null) editor.TextArea.Focus();
            Status("源码 AI 批注：拖动选择文字；Esc 退出");
            return;
        }
        if (segments.Sum(segment => (long)segment.Length) > 40000) { Status("每个源码选区最多 4 万字符，请缩小选区。"); return; }
        var revision = AiStorage.Hash(editor.Text);
        var entry = new AiEntry { Title = $"{Path.GetFileName(path)} · 源码批注" };
        foreach (var segment in segments)
            entry.Sources.Add(new AiSourceBlock(Path.GetRelativePath(_project.Root, path), editor.Document.GetLineByOffset(segment.StartOffset).LineNumber,
                editor.Document.GetLineByOffset(segment.EndOffset - 1).LineNumber, segment.StartOffset, editor.Document.GetText(segment.StartOffset, segment.Length), revision));
        CollectDocumentAnnotation(target, entry, _sourceAnnotations[editor]);
    }
    private void CollectSourceMark(LatexEditor editor, SourceAiMark mark)
    {
        if (_project is null || editor.CurrentFilePath is not { } path || mark.IsPoint || mark.Length <= 0 || mark.Length > 40000 || mark.Offset < 0 || mark.Offset + mark.Length > editor.Document.TextLength) return;
        var line = editor.Document.GetLineByOffset(mark.Offset).LineNumber;
        var endLine = editor.Document.GetLineByOffset(mark.Offset + Math.Max(0, mark.Length - 1)).LineNumber;
        var entry = new AiEntry { Title = $"{Path.GetFileName(path)}:{line} · 源码批注" };
        entry.Sources.Add(new AiSourceBlock(Path.GetRelativePath(_project.Root, path), line, endLine,
            mark.Offset, editor.Document.GetText(mark.Offset, mark.Length), AiStorage.Hash(editor.Text)));
        var target = _sourceMarkTarget is { } selection && ReferenceEquals(selection.Editor, editor) ? selection.Target : _aiPanel;
        CollectDocumentAnnotation(target, entry, _sourceAnnotations[editor]);
    }
    private async void Ai_Click(object sender, RoutedEventArgs e) { HideMainMenu(false); await OpenNewAiConversationAsync(); }
    private void OpenAiTab()
    {
        if (_project is null) { Status("请先打开项目，再使用 AI。"); return; }
        if (_aiStore is not null) _ = OpenAiConversationAsync(_aiPanel.ConversationId);
    }
    private void OpenAiSettings()
    {
        if (_project is null) { ShowWelcomeSettings(); return; }
        _workspaceTabs.Open(TabWorkspace.AiSettingsKey);
        RefreshWorkspaceViews();
    }
    private void CollectSourceForAi(LatexEditor editor)
    {
        if (_project is null || editor.CurrentFilePath is not { } path || editor.Document is null) return;
        var segments = editor.TextArea.Selection.Segments.Where(s => s.Length > 0).ToArray();
        if (segments.Length == 0) return;
        if (segments.Sum(s => s.Length) > 40000) { Status("每个源码选区最多 4 万字符，请缩小选区。"); return; }
        var entry = new AiEntry { Title = $"{Path.GetFileName(path)} · {segments.Length} 个选区" }; var revision = AiStorage.Hash(editor.Text);
        foreach (var segment in segments)
            entry.Sources.Add(new AiSourceBlock(Path.GetRelativePath(_project.Root, path), editor.Document.GetLineByOffset(segment.StartOffset).LineNumber,
                editor.Document.GetLineByOffset(segment.EndOffset - 1).LineNumber, segment.StartOffset, editor.Document.GetText(segment.StartOffset, segment.Length), revision));
        OpenAiTab(); _aiPanel.AddEntry(entry);
    }
}
