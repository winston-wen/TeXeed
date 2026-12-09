using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Threading;
using TeXeed.App.Controls;
using TeXeed.Core;

namespace TeXeed.App;

public partial class MainWindow
{
    private readonly TabWorkspace _workspaceTabs = new();
    private LatexEditor? _activeEditor;
    private bool _updatingWorkspace;
    private bool _followAwaitingSourceInteraction;
    private bool _wasSplit = true;
    private GridLength _splitLeftWidth = new(1, GridUnitType.Star), _splitRightWidth = new(.95, GridUnitType.Star);
    private LatexEditor Editor => _activeEditor ?? LeftEditor;
    private LatexEditor SourceEditor(TabSide side) => side == TabSide.Left ? LeftEditor : RightEditor;
    private Grid SourceView(TabSide side) => side == TabSide.Left ? LeftSourceView : RightSourceView;
    private Grid GroupBody(TabSide side) => side == TabSide.Left ? LeftGroupBody : RightGroupBody;
    private Grid GroupPane(TabSide side) => side == TabSide.Left ? EditorPane : PreviewPane;
    private EditorTabStrip GroupStrip(TabSide side) => side == TabSide.Left ? FileTabs : side == TabSide.Right ? RightFileTabs : PreviewDockStrip(side)!;
    private IEnumerable<LatexEditor> Editors => new[] { LeftEditor, RightEditor };
    private void InitializeTabs()
    {
        RegisterName("Editor", LeftEditor); // Compatibility for source-editor accessibility/test clients.
        foreach (var side in new[] { TabSide.Left, TabSide.Right })
        {
            var strip = GroupStrip(side); var editor = SourceEditor(side);
            InitializeTabStrip(strip, side);
            TrackGroupFocus(GroupPane(side), side);
            editor.GotKeyboardFocus += (_, _) => SetActiveSource(editor);
            editor.MarkdownModeChanged += (_, _) => UpdateMarkdownChrome();
            editor.PreviewMouseDown += (_, _) => ResumeFollowFromSource(editor);
            editor.PreviewKeyDown += (_, _) => ResumeFollowFromSource(editor);
            editor.PreviewMouseWheel += (_, _) => ResumeFollowFromSource(editor, viewportGesture: true);
        }
        LogToggle.Click += (_, _) => MoveLogTo(TabSide.Left);
    }
    private void TrackGroupFocus(FrameworkElement pane, TabSide side)
    {
        void FocusGroup() { if (!_updatingWorkspace) _workspaceTabs.Focus(side); }
        pane.PreviewMouseDown += (_, _) => FocusGroup();
        pane.GotKeyboardFocus += (_, _) => FocusGroup();
    }
    private void InitializeTabStrip(EditorTabStrip strip, TabSide side)
    {
        strip.Selected += key => SelectWorkspaceTab(side, key);
        strip.PreviewRequested += async entry => await ShowEntryPreviewAsync(entry);
        strip.RenameRequested += ShowAiConversationRename;
        strip.CloseRequested += CloseTabs;
        strip.ReorderRequested += (key, target) => MoveTab(key, target);
        strip.DockDragMoved = UpdateDockDrag;
        strip.DockDropped += DropWorkspaceTab;
        strip.DragEnded += () => DockDropCue.Visibility = Visibility.Collapsed;
    }
    private void ResumeFollowFromSource(LatexEditor editor, bool viewportGesture = false)
    {
        editor.ResumePendingViewportFollow();
        if (_updatingWorkspace) return;
        if (BidirectionalFollow)
        {
            StartSourceFollow(editor);
            if (viewportGesture) _followSourceCaret = false;
            return;
        }
        _userNavigationSequence++;
        var resumeFollow = _followAwaitingSourceInteraction || _previewUserOwnsView;
        _previewUserOwnsView = false;
        if (_inverseQueryOwner != 0) CancelPendingNavigation();
        if (!resumeFollow) return;
        _followAwaitingSourceInteraction = false;
        _pendingPreviewPosition = null;
        _activeEditor = editor;
        // Mouse handling can move the caret after this preview event.
        var request = _navigationRequest;
        Dispatcher.BeginInvoke(System.Windows.Threading.DispatcherPriority.ContextIdle, new Action(() =>
        { if (request == _navigationRequest && !_followAwaitingSourceInteraction) QueueFollowSync(); }));
    }
    private void SetActiveSource(LatexEditor editor)
    {
        if (_updatingWorkspace) return;
        _activeEditor = editor;
        _workspaceTabs.Focus(ReferenceEquals(editor, LeftEditor) ? TabSide.Left : TabSide.Right);
        UpdateMarkdownChrome();
        OutlineTree.MarkCaret(editor.CurrentLocation); BookmarkTree.MarkCaret(editor.CurrentLocation);
        OutlineTree.HighlightViewport(editor.VisibleSourceRange); BookmarkTree.HighlightViewport(editor.VisibleSourceRange);
        MoveLogTo(ReferenceEquals(editor, LeftEditor) ? TabSide.Left : TabSide.Right);
        QueueFollowSync();
    }
    private void MoveLogTo(TabSide side)
    {
        var source = SourceView(side);
        if (LogExpander.Parent is Panel parent && parent != source) { parent.Children.Remove(LogExpander); source.Children.Add(LogExpander); Grid.SetRow(LogExpander, 1); }
    }
    private void RightLog_Click(object sender, RoutedEventArgs e) => MoveLogTo(TabSide.Right);
    private async Task CycleWorkspaceTabAsync(bool backwards)
    {
        var side = _workspaceTabs.FocusedSide;
        if (_workspaceTabs.Adjacent(side, backwards) is { } key)
            await SelectWorkspaceTabAsync(side, key, fromKeyboard: true);
    }
    private async void SelectWorkspaceTab(TabSide side, string key) => await SelectWorkspaceTabAsync(side, key);
    private async Task SelectWorkspaceTabAsync(TabSide side, string key, bool fromKeyboard = false)
    {
        if (_transitioning || _closing) return;
        if (BidirectionalFollow) PrepareFollowForTab(key);
        if (!TabWorkspace.IsPreview(key)) CancelQueuedBuildPreview();
        if (_switchingEntryPreview && !TabWorkspace.IsPreview(key)) { Status("正在切换预览，请稍候。"); return; }
        if (TabWorkspace.IsPreview(key) && PreviewEntryForKey(key) is { } entry && !await SelectEntryPreviewAsync(entry)) return;
        if (_workspaceTabs.Owner(key) != side) return;
        _workspaceTabs.Select(side, key);
        if (AiConversationForKey(key) is { } selectedAi && _aiPanels.TryGetValue(selectedAi.Id,out var selectedPanel)) SetAiTarget(selectedPanel);
        RefreshWorkspaceViews();
        if (TabWorkspace.IsSource(key))
        {
            var editor = SourceEditor(side);
            if (!BidirectionalFollow) ResumeFollowFromSource(editor);
            if (!editor.TextArea.Focus() && fromKeyboard)
            {
                // A previously hidden editor can acquire its text area's visual tree during layout.
                await Dispatcher.InvokeAsync(() =>
                {
                    if (IsActive && !_closing && !_transitioning && _workspaceTabs.FocusedSide == side
                        && string.Equals(_workspaceTabs.Active(side), key, StringComparison.OrdinalIgnoreCase))
                        editor.TextArea.Focus();
                }, DispatcherPriority.Loaded);
            }
        }
        else if (fromKeyboard && IsActive) GroupStrip(side).FocusTitle(key);
    }
    private async void CloseTabs(string path, TabCloseScope scope)
    {
        if (_transitioning || _closing || _allowClose) return;
        if (_switchingEntryPreview || (_building && _entryPreviews.Count > 0)) { Status("请等待编译或预览切换完成。"); return; }
        var range = scope switch { TabCloseScope.All => TabCloseRange.All, TabCloseScope.Others => TabCloseRange.Others,
            TabCloseScope.Left => TabCloseRange.Before, TabCloseScope.Right => TabCloseRange.After, _ => TabCloseRange.This };
        if (_project is not null && _activePreviewEntry is { } activeEntry
            && _workspaceTabs.Owner(path) is { } side)
        {
            var tabs = _workspaceTabs.Tabs(side); var index = tabs.ToList().FindIndex(item => item.Equals(path, StringComparison.OrdinalIgnoreCase));
            var activeKey = PreviewKeyForEntry(activeEntry);
            var selected = range switch { TabCloseRange.All => tabs, TabCloseRange.Others => tabs.Where(item => !item.Equals(path, StringComparison.OrdinalIgnoreCase)),
                TabCloseRange.Before => tabs.Take(index), TabCloseRange.After => tabs.Skip(index + 1), _ => new[] { path } };
            if (selected.Contains(activeKey, StringComparer.OrdinalIgnoreCase))
            {
                var removed = selected.ToHashSet(StringComparer.OrdinalIgnoreCase);
                var remaining = new[] { TabSide.Left, TabSide.Right }.Concat(_workspaceTabs.ExtraGroups)
                    .SelectMany(_workspaceTabs.Tabs).FirstOrDefault(key => TabWorkspace.IsPreview(key) && !removed.Contains(key));
                if (remaining is not null && PreviewEntryForKey(remaining) is { } other && !await SelectEntryPreviewAsync(other)) return;
                if (remaining is null) CaptureEntryPreview();
            }
        }
        var closed = _workspaceTabs.Close(path, range);
        ReleaseClosedPreviewViews(closed);
        foreach (var key in closed.Where(TabWorkspace.IsAiRelations)) RemoveAiRelations(key);
        foreach (var editor in Editors)
            if (editor.CurrentFilePath is { } current && closed.Contains(current, StringComparer.OrdinalIgnoreCase)) editor.CloseView();
        RemoveEmptyPreviewDocks(); RefreshTabs();
        var aiClose = CloseAiPanelsAsync(closed); _aiCloseTasks.Add(aiClose);
        try
        {
            await aiClose;
            if (closed.Contains(TabWorkspace.AiHistoryKey) && _aiHistory is not null) await _aiHistory.CommitRenameAsync();
        }
        catch (Exception ex) { Error(ex); }
        finally { _aiCloseTasks.Remove(aiClose); }
        if (_workspaceTabs.FocusedTab is { } active && TabWorkspace.IsSource(active)) SourceEditor(_workspaceTabs.FocusedSide).TextArea.Focus();
        if (closed.Any(tab => _changes.ContainsKey(tab))) Status("标签已关闭 · 未保存内容仍保留，重新打开可继续编辑");
    }
    private async void ShowPreview_Click(object sender, RoutedEventArgs e)
    {
        if (_project is null || _closing || _transitioning) { Status("请先打开项目。"); return; }
        await ShowEntryPreviewAsync(_project.MainPath);
    }
    private async Task ShowEntryPreviewAsync(string entry)
    {
        if (_project is null || _closing || _transitioning) return;
        if (_project.IsMarkdown) { Status("Markdown 文档在编辑区实时排版。"); return; }
        var session = _session;
        var key = PreviewKeyForEntry(entry);
        var owner = _workspaceTabs.Owner(key);
        if (owner is { } existing) _workspaceTabs.Focus(existing);
        else _workspaceTabs.Open(key);
        var selected = await SelectEntryPreviewAsync(entry);
        if (_session != session || _closing || _transitioning) return;
        if (!selected)
        {
            if (owner is null) _workspaceTabs.Close(key, TabCloseRange.This);
            RefreshTabs(); return;
        }
        if (_workspaceTabs.Owner(key) is { } side) _workspaceTabs.Select(side, key);
        RefreshTabs();
    }
    private void MoveTab(string path, int target)
    {
        if (_transitioning || _closing || _allowClose || _workspaceTabs.Owner(path) is not { } side) return;
        var active = _workspaceTabs.Active(side); var focused = _workspaceTabs.FocusedSide;
        _workspaceTabs.Move(path, side, target);
        if (active is not null) _workspaceTabs.Select(side, active);
        _workspaceTabs.Focus(focused); RefreshTabs();
    }
    private void MoveWorkspaceTab(string key, TabSide side, int index = int.MaxValue, bool split = false)
    {
        if (_transitioning || _closing || _workspaceTabs.Owner(key) is null) return;
        CancelPendingNavigation();
        if (split && TabWorkspace.IsPreview(key) && (!_workspaceTabs.Has(TabSide.Left) || !_workspaceTabs.Has(TabSide.Right))
            && TabWorkspace.IsPreview(_workspaceTabs.FocusedTab ?? ""))
            _followAwaitingSourceInteraction = true;
        var before = _workspaceTabs.Sources.ToDictionary(path => path, path => _workspaceTabs.Owner(path)!.Value, StringComparer.OrdinalIgnoreCase);
        _updatingWorkspace = true;
        try
        {
            if (split) _workspaceTabs.Split(key, side); else _workspaceTabs.Move(key, side, index);
            foreach (var (path, oldSide) in before)
                if (_workspaceTabs.Owner(path) is { } newSide && oldSide != newSide) SourceEditor(oldSide).TransferSessionTo(SourceEditor(newSide), path);
        }
        finally { _updatingWorkspace = false; }
        if (TabWorkspace.IsSource(key)) _activeEditor = SourceEditor(side);
        RemoveEmptyPreviewDocks(); RefreshTabs();
        if (TabWorkspace.IsSource(key)) SourceEditor(side).TextArea.Focus();
        else if (TabWorkspace.IsPreview(key)) ActivateMovedPreviewIfNeeded(side, key);
    }
    private void ActivateMovedPreviewIfNeeded(TabSide side, string key)
    {
        if (_entryPreviewSwitch is { IsCompleted: false } ||
            !string.Equals(_activePreviewEntry, PreviewEntryForKey(key), StringComparison.OrdinalIgnoreCase))
            SelectWorkspaceTab(side, key);
    }
    private void RefreshWorkspaceViews()
    {
        if (_updatingWorkspace) return;
        if (_previewDocks.Count > 0 && (Workspace.Parent is null) == NeedsBaseWorkspace)
            RebuildPreviewDocks();
        _updatingWorkspace = true;
        try
        {
            var grid = Workspace;
            var fourCells = Workspace.RowDefinitions.Count == 3;
            var split = fourCells || _workspaceTabs.Has(TabSide.Left) && _workspaceTabs.Has(TabSide.Right);
            if (_wasSplit && !split)
            { _splitLeftWidth = grid.ColumnDefinitions[2].Width; _splitRightWidth = grid.ColumnDefinitions[4].Width; }
            else if (!_wasSplit && split)
            { grid.ColumnDefinitions[2].Width = _splitLeftWidth; grid.ColumnDefinitions[4].Width = _splitRightWidth; }
            foreach (var side in new[] { TabSide.Left, TabSide.Right })
            {
                var has = _workspaceTabs.Has(side); var pane = GroupPane(side); var source = SourceView(side); var editor = SourceEditor(side);
                pane.Visibility = has ? Visibility.Visible : Visibility.Collapsed;
                var column = grid.ColumnDefinitions[side == TabSide.Left ? 2 : 4];
                column.MinWidth = fourCells ? MinPreviewCellWidth : has ? 240 : 0;
                if (!has && !fourCells) column.Width = new GridLength(0);
                else if (!split) column.Width = new GridLength(1, GridUnitType.Star);
                else if (column.Width.IsAbsolute && column.Width.Value == 0) column.Width = new GridLength(1, GridUnitType.Star);
                var active = _workspaceTabs.Active(side);
                var isSource = active is not null && TabWorkspace.IsSource(active);
                source.Visibility = isSource ? Visibility.Visible : Visibility.Collapsed;
                editor.Visibility = isSource ? Visibility.Visible : Visibility.Collapsed;
                if (isSource)
                {
                    var file = CurrentFiles().FirstOrDefault(item => string.Equals(item.Path, active, StringComparison.OrdinalIgnoreCase));
                    if (file is not null)
                    {
                        var other = SourceEditor(side == TabSide.Left ? TabSide.Right : TabSide.Left);
                        other.TransferSessionTo(editor, file.Path);
                        editor.SetProjectFiles(CurrentFiles());
                        if (!string.Equals(editor.CurrentFilePath, file.Path, StringComparison.OrdinalIgnoreCase) || editor.Text != file.Content) editor.ShowFile(file, file.Content);
                        RestoreFollowSource(editor, file.Path);
                    }
                }
                if (active is not null && AiConversationForKey(active) is { } activeAi && _aiPanels.TryGetValue(activeAi.Id,out var activePanel))
                {
                    if (activePanel.Parent is Panel oldAi && oldAi != GroupBody(side)) oldAi.Children.Remove(activePanel);
                    if (activePanel.Parent is null) GroupBody(side).Children.Add(activePanel);
                }
                if (active == TabWorkspace.AiSettingsKey)
                {
                    if (_aiPanel.Settings.Parent is Panel oldSettings && oldSettings != GroupBody(side)) oldSettings.Children.Remove(_aiPanel.Settings);
                    if (_aiPanel.Settings.Parent is null) GroupBody(side).Children.Add(_aiPanel.Settings);
                }
                if (active is not null && TabWorkspace.IsPreview(active) && PreviewEntryForKey(active) is not null) AttachPreviewContainer(active, GroupBody(side));
                if (active == TabWorkspace.AiHistoryKey && _aiHistory is not null)
                {
                    if (_aiHistory.Parent is Panel oldHistory && oldHistory != GroupBody(side)) oldHistory.Children.Remove(_aiHistory);
                    if (_aiHistory.Parent is null) GroupBody(side).Children.Add(_aiHistory);
                }
                if (active is not null && TabWorkspace.IsAiRelations(active)) EnsureAiRelations(TabWorkspace.AiRelationsId(active));
                if (active is not null && _aiRelationViews.TryGetValue(active, out var relations))
                {
                    if (relations.Parent is Panel oldRelations && oldRelations != GroupBody(side)) oldRelations.Children.Remove(relations);
                    if (relations.Parent is null) GroupBody(side).Children.Add(relations);
                }
                UpdateTabStrip(side);
            }
            foreach(var (id,panel) in _aiPanels)
            {
                var key=TabWorkspace.AiConversationKey(id);
                panel.Visibility=_workspaceTabs.Owner(key) is { } aiSide && _workspaceTabs.Active(aiSide)==key ? Visibility.Visible : Visibility.Collapsed;
            }
            _aiSettings.Visibility = _workspaceTabs.Owner(TabWorkspace.AiSettingsKey) is { } settingsSide && _workspaceTabs.Active(settingsSide)==TabWorkspace.AiSettingsKey ? Visibility.Visible : Visibility.Collapsed;
            if(_aiHistory is not null) _aiHistory.Visibility=_workspaceTabs.Owner(TabWorkspace.AiHistoryKey) is { } historySide && _workspaceTabs.Active(historySide)==TabWorkspace.AiHistoryKey ? Visibility.Visible : Visibility.Collapsed;
            foreach (var (key, relations) in _aiRelationViews)
                relations.Visibility = _workspaceTabs.Owner(key) is { } relationsSide && _workspaceTabs.Active(relationsSide) == key ? Visibility.Visible : Visibility.Collapsed;
            foreach (var group in _previewDocks)
            {
                var active = _workspaceTabs.Active(group.Side);
                if (active is not null && TabWorkspace.IsPreview(active) && PreviewEntryForKey(active) is not null) AttachPreviewContainer(active, group.Body);
                UpdateTabStrip(group.Side);
            }
            RefreshPreviewContainers(new[] { TabSide.Left, TabSide.Right }.Concat(_workspaceTabs.ExtraGroups)
                .Select(_workspaceTabs.Active).Where(key => key is not null && TabWorkspace.IsPreview(key)).Select(key => key!));
            _wasSplit = split;
            PreviewSplitter.Visibility = split ? Visibility.Visible : Visibility.Collapsed;
            Workspace.ColumnDefinitions[3].Width = new GridLength(split ? 2 : 0);
            NoOpenFile.Visibility = Visibility.Collapsed;
            _tabs.Clear(); _tabs.AddRange(_workspaceTabs.Sources);
            if (_workspaceTabs.FocusedTab is { } selected && TabWorkspace.IsSource(selected)) _activeEditor = SourceEditor(_workspaceTabs.FocusedSide);
            UpdateCursorStatus();
            UpdateMarkdownChrome();
        }
        finally { _updatingWorkspace = false; }
        if (!Editor.IsVisible && Editors.FirstOrDefault(editor => editor.IsVisible) is { } visible) _activeEditor = visible;
        OutlineTree.MarkCaret(Editor.CurrentLocation); BookmarkTree.MarkCaret(Editor.CurrentLocation);
        OutlineTree.HighlightViewport(Editor.IsVisible ? Editor.VisibleSourceRange : null); BookmarkTree.HighlightViewport(Editor.IsVisible ? Editor.VisibleSourceRange : null);
    }
    private (TabSide Side, bool Split, Rect Bounds, Dock? Edge, PreviewCorner? Corner)? DockTarget(string key, Point screen)
    {
        var point = DockDropOverlay.PointFromScreen(screen);
        if (point.Y < 0 || point.Y > DockDropOverlay.ActualHeight || point.X < 0 || point.X > DockDropOverlay.ActualWidth) return null;
        if (TabWorkspace.IsPreview(key) && PreviewCornerTarget(key, point) is { } cell)
            return (default, true, cell.Bounds, null, cell.Corner);
        var onlyOneBaseGroup = _previewDocks.Count == 0 && (!_workspaceTabs.Has(TabSide.Left) || !_workspaceTabs.Has(TabSide.Right));
        if (TabWorkspace.IsPreview(key) && (point.X < 52 || point.X > DockDropOverlay.ActualWidth - 52 || point.Y < 52 || point.Y > DockDropOverlay.ActualHeight - 52))
        {
            var distances = new[] { (Dock.Left, point.X), (Dock.Right, DockDropOverlay.ActualWidth - point.X), (Dock.Top, point.Y), (Dock.Bottom, DockDropOverlay.ActualHeight - point.Y) };
            var edge = distances.OrderBy(item => item.Item2).First().Item1;
            var w = DockDropOverlay.ActualWidth; var h = DockDropOverlay.ActualHeight;
            var bounds = edge switch { Dock.Left => new Rect(0, 0, w / 2, h), Dock.Right => new Rect(w / 2, 0, w / 2, h), Dock.Top => new Rect(0, 0, w, h / 2), _ => new Rect(0, h / 2, w, h / 2) };
            if (!onlyOneBaseGroup || edge is Dock.Top or Dock.Bottom) return (default, true, bounds, edge, null);
        }
        var single = Workspace.RowDefinitions.Count == 0 && (!_workspaceTabs.Has(TabSide.Left) || !_workspaceTabs.Has(TabSide.Right));
        if (single && (point.X < 52 || point.X > DockDropOverlay.ActualWidth - 52))
        {
            var left = point.X < 52;
            return (left ? TabSide.Left : TabSide.Right, true, new Rect(left ? 0 : DockDropOverlay.ActualWidth / 2, 0, DockDropOverlay.ActualWidth / 2, DockDropOverlay.ActualHeight), null, null);
        }
        foreach (var side in new[] { TabSide.Left, TabSide.Right })
        {
            if (!_workspaceTabs.Has(side)) continue;
            var pane = GroupPane(side); var bounds = pane.TransformToVisual(DockDropOverlay).TransformBounds(new Rect(pane.RenderSize));
            if (bounds.Contains(point)) return (side, false, bounds, null, null);
        }
        foreach (var group in _previewDocks)
        {
            var bounds = group.Pane.TransformToVisual(DockDropOverlay).TransformBounds(new Rect(group.Pane.RenderSize));
            if (bounds.Contains(point) && TabWorkspace.IsPreview(key)) return (group.Side, false, bounds, null, null);
        }
        return null;
    }
    private bool UpdateDockDrag(string key, Point screen)
    {
        var target = DockTarget(key, screen);
        if (target is null || !target.Value.Split && target.Value.Side == _workspaceTabs.Owner(key)) { DockDropCue.Visibility = Visibility.Collapsed; return false; }
        var box = target.Value.Bounds;
        Canvas.SetLeft(DockDropCue, box.X + 3); Canvas.SetTop(DockDropCue, box.Y + 3);
        DockDropCue.Width = Math.Max(0, box.Width - 6); DockDropCue.Height = Math.Max(0, box.Height - 6); DockDropCue.Visibility = Visibility.Visible;
        return true;
    }
    private void DropWorkspaceTab(string key, Point screen)
    {
        DockDropCue.Visibility = Visibility.Collapsed;
        if (DockTarget(key, screen) is not { } target || !target.Split && target.Side == _workspaceTabs.Owner(key)) return;
        if (target.Corner is { } corner) { DockPreviewInCorner(key, corner); return; }
        if (target.Edge is { } edge) { CreatePreviewDock(key, edge); return; }
        var strip = PreviewDockStrip(target.Side) ?? GroupStrip(target.Side);
        var point = strip.IsVisible ? strip.PointFromScreen(screen) : new Point();
        var index = strip.IsVisible && point.Y <= strip.ActualHeight ? strip.InsertionIndex(screen) : int.MaxValue;
        MoveWorkspaceTab(key, target.Side, index, target.Split);
    }
}
