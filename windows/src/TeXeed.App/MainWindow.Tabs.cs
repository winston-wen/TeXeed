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
    private LatexEditor SourceEditor(TabSide side) => side == TabSide.Left ? LeftEditor : side == TabSide.Right ? RightEditor : EnsureDockEditor(DockFor(side));
    private Grid SourceView(TabSide side) => side == TabSide.Left ? LeftSourceView : side == TabSide.Right ? RightSourceView : DockFor(side).Source!;
    private Grid GroupBody(TabSide side) => side == TabSide.Left ? LeftGroupBody : side == TabSide.Right ? RightGroupBody : DockFor(side).Body;
    private Grid GroupPane(TabSide side) => side == TabSide.Left ? EditorPane : side == TabSide.Right ? PreviewPane : DockFor(side).Pane;
    private EditorTabStrip GroupStrip(TabSide side) => side == TabSide.Left ? FileTabs : side == TabSide.Right ? RightFileTabs : PreviewDockStrip(side)!;
    private readonly List<LatexEditor> _editors = [];
    private IReadOnlyList<LatexEditor> Editors => _editors;
    private void InitializeTabs()
    {
        _editors.AddRange([LeftEditor, RightEditor]);
        RegisterName("Editor", LeftEditor); // Compatibility for source-editor accessibility/test clients.
        foreach (var side in new[] { TabSide.Left, TabSide.Right })
        {
            var strip = GroupStrip(side); var editor = SourceEditor(side);
            InitializeTabStrip(strip, side);
            TrackGroupFocus(GroupPane(side), side);
            WireTabEditor(editor);
        }
        LogToggle.Click += (_, _) => MoveLogTo(TabSide.Left);
    }
    private void WireTabEditor(LatexEditor editor)
    {
        editor.GotKeyboardFocus += (_, _) => SetActiveSource(editor);
        editor.MarkdownPasteFailed += Status;
        editor.MarkdownLinkRequested += target => FollowMarkdownLink(editor, target);
        editor.MarkdownModeChanged += (_, _) => UpdateMarkdownChrome();
        editor.PreviewMouseDown += (_, _) => ResumeFollowFromSource(editor);
        editor.PreviewKeyDown += (_, _) => ResumeFollowFromSource(editor);
        editor.PreviewMouseWheel += (_, _) => ResumeFollowFromSource(editor, viewportGesture: true);
    }
    private void TrackGroupFocus(FrameworkElement pane, TabSide side)
    {
        void FocusGroup() { if (!_updatingWorkspace) _workspaceTabs.Focus(side); }
        pane.PreviewMouseDown += (_, _) => FocusGroup();
        pane.GotKeyboardFocus += (_, _) => FocusGroup();
    }
    private void InitializeTabStrip(EditorTabStrip strip, TabSide side)
    {
        strip.PreviewExportItem = key => PdfExportItem(PreviewEntryForKey(key));
        strip.Selected += key => SelectWorkspaceTab(side, key);
        strip.PreviewRequested += async entry => await ShowEntryPreviewAsync(entry);
        strip.RenameRequested += ShowAiConversationRename;
        strip.CloseRequested += CloseTabs;
        strip.DockDragMoved = UpdateDockDrag;
        strip.DockDropped += DropWorkspaceTab;
        strip.DragEnded += ClearTabDragFeedback;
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
        _workspaceTabs.Focus(SideForEditor(editor));
        RefreshAiEditorContext();
        UpdateMarkdownChrome();
        RefreshOutlineTarget();
        ActiveOutline.MarkCaret(editor.CurrentLocation); BookmarkTree.MarkCaret(editor.CurrentLocation);
        ActiveOutline.HighlightViewport(editor.VisibleSourceRange); BookmarkTree.HighlightViewport(editor.VisibleSourceRange);
        MoveLogTo(SideForEditor(editor));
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
        var priorFocus = Keyboard.FocusedElement;
        if (TabWorkspace.IsSource(key))
        {
            var editor = SourceEditor(side);
            if (!BidirectionalFollow) ResumeFollowFromSource(editor);
            if (!editor.TextArea.Focus())
            {
                // A previously hidden editor can acquire its text area's visual tree during layout.
                await Dispatcher.InvokeAsync(() =>
                {
                    if (IsActive && !_closing && !_transitioning && _workspaceTabs.FocusedSide == side
                        && (Keyboard.FocusedElement is null || Keyboard.FocusedElement == priorFocus || fromKeyboard)
                        && string.Equals(_workspaceTabs.Active(side), key, StringComparison.OrdinalIgnoreCase))
                        editor.TextArea.Focus();
                }, DispatcherPriority.Loaded);
            }
        }
        else if (fromKeyboard && IsActive)
        {
            if (AiConversationForKey(key) is not { } chat || !_aiPanels.TryGetValue(chat.Id, out var panel))
                GroupStrip(side).FocusTitle(key);
            else if (!panel.FocusComposer())
                await Dispatcher.InvokeAsync(() =>
                {
                    if (IsActive && !_closing && !_transitioning && _workspaceTabs.FocusedSide == side &&
                        _workspaceTabs.Active(side) == key && panel.IsVisible && (Keyboard.FocusedElement is null || Keyboard.FocusedElement == priorFocus))
                        panel.FocusComposer();
                }, DispatcherPriority.Loaded);
        }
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
        if (_project.IsMarkdown)
        {
            if (!entry.EndsWith(".tex", StringComparison.OrdinalIgnoreCase))
            { Status("Markdown 文档在编辑区实时排版。"); return; }
            await OpenProjectEntryAsync(entry, buildIfMissing: false);
            if (_project is not { IsMarkdown: false } || !_project.MainPath.Equals(entry, StringComparison.OrdinalIgnoreCase)) return;
        }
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
        if (_dockTree is null && side is not (TabSide.Left or TabSide.Right) && !TabWorkspace.IsPreview(key))
        {
            _dockTree = LegacyLayout();
            _localLayoutDirty = true;
        }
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
        if (_dockTree is not null) EnsureLocalLayout();
        else if (_previewDocks.Count > 0 && (Workspace.Parent is null) == NeedsBaseWorkspace)
            RebuildPreviewDocks();
        _updatingWorkspace = true;
        try
        {
            var grid = Workspace;
            var fourCells = Workspace.RowDefinitions.Count == 3;
            var split = fourCells || _workspaceTabs.Has(TabSide.Left) && _workspaceTabs.Has(TabSide.Right);
            if (_dockTree is null && _wasSplit && !split)
            { _splitLeftWidth = grid.ColumnDefinitions[2].Width; _splitRightWidth = grid.ColumnDefinitions[4].Width; }
            else if (_dockTree is null && !_wasSplit && split)
            { grid.ColumnDefinitions[2].Width = _splitLeftWidth; grid.ColumnDefinitions[4].Width = _splitRightWidth; }
            foreach (var side in new[] { TabSide.Left, TabSide.Right }.Concat(_workspaceTabs.ExtraGroups))
            {
                var has = _workspaceTabs.Has(side);
                var pane = GroupPane(side);
                pane.Visibility = has ? Visibility.Visible : Visibility.Collapsed;
                if (side is TabSide.Left or TabSide.Right)
                {
                    var column = grid.ColumnDefinitions[side == TabSide.Left ? 2 : 4];
                    column.MinWidth = _columnNode is not null || fourCells ? MinPreviewCellWidth : _dockTree is null && has ? 240 : 0;
                    if (_dockTree is not null)
                    {
                        if (_columnNode is null) column.Width = side == TabSide.Left ? new GridLength(1, GridUnitType.Star) : new GridLength(0);
                    }
                    else if (!has && !fourCells) column.Width = new GridLength(0);
                    else if (!split) column.Width = new GridLength(1, GridUnitType.Star);
                    else if (column.Width.IsAbsolute && column.Width.Value == 0) column.Width = new GridLength(1, GridUnitType.Star);
                }
                var active = _workspaceTabs.Active(side);
                var isSource = active is not null && TabWorkspace.IsSource(active);
                var editor = isSource || side is TabSide.Left or TabSide.Right ? SourceEditor(side) : DockFor(side).Editor;
                if (editor is not null)
                {
                    SourceView(side).Visibility = isSource ? Visibility.Visible : Visibility.Collapsed;
                    editor.Visibility = isSource ? Visibility.Visible : Visibility.Collapsed;
                }
                if (isSource && editor is not null)
                {
                    var file = CurrentFiles().FirstOrDefault(item => string.Equals(item.Path, active, StringComparison.OrdinalIgnoreCase));
                    if (file is not null)
                    {
                        if (!editor.HasFileSession(file.Path))
                            Editors.FirstOrDefault(e => e != editor && e.HasFileSession(file.Path))?.TransferSessionTo(editor, file.Path);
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
            RefreshPreviewContainers(new[] { TabSide.Left, TabSide.Right }.Concat(_workspaceTabs.ExtraGroups)
                .Select(_workspaceTabs.Active).Where(key => key is not null && TabWorkspace.IsPreview(key)).Select(key => key!));
            if (_dockTree is null) _wasSplit = split;
            var showColumnSplitter = _columnNode is not null || split && _dockTree is null;
            PreviewSplitter.Visibility = showColumnSplitter ? Visibility.Visible : Visibility.Collapsed;
            Workspace.ColumnDefinitions[3].Width = new GridLength(showColumnSplitter ? 2 : 0);
            NoOpenFile.Visibility = Visibility.Collapsed;
            _tabs.Clear(); _tabs.AddRange(_workspaceTabs.Sources);
            if (_workspaceTabs.FocusedTab is { } selected && TabWorkspace.IsSource(selected)) _activeEditor = SourceEditor(_workspaceTabs.FocusedSide);
            UpdateCursorStatus();
            UpdateMarkdownChrome();
        }
        finally { _updatingWorkspace = false; }
        if (!Editor.IsVisible && Editors.FirstOrDefault(editor => editor.IsVisible) is { } visible) _activeEditor = visible;
        RefreshAiEditorContext();
        RefreshOutlineTarget();
        ActiveOutline.MarkCaret(Editor.CurrentLocation); BookmarkTree.MarkCaret(Editor.CurrentLocation);
        ActiveOutline.HighlightViewport(Editor.IsVisible ? Editor.VisibleSourceRange : null); BookmarkTree.HighlightViewport(Editor.IsVisible ? Editor.VisibleSourceRange : null);
    }
    private enum DropAction { Insert, Merge, Split, BaseSplit, Corner, OuterEdge }
    private readonly record struct TabDrop(TabSide Side, DropAction Action, Rect Bounds, Dock Edge = Dock.Left, PreviewCorner Corner = default, int Index = 0);
    private Border? _dragLabel;

    private void ClearTabDragFeedback()
    {
        DockDropCue.Visibility = Visibility.Collapsed;
        if (_dragLabel is not null) { _dragLabel.Visibility = Visibility.Collapsed; _dragLabel.Tag = null; }
    }

    private void ShowDraggedTab(string key, Point screen)
    {
        var point = DockDropOverlay.PointFromScreen(screen);
        if (!new Rect(DockDropOverlay.RenderSize).Contains(point)) { ClearTabDragFeedback(); return; }
        if (_dragLabel is null)
        {
            var text = new TextBlock { TextTrimming = TextTrimming.CharacterEllipsis, MaxWidth = 220 };
            text.SetResourceReference(ForegroundProperty, "Ink");
            _dragLabel = new Border { Child = text, Padding = new Thickness(8, 3, 8, 3), CornerRadius = new CornerRadius(4), BorderThickness = new Thickness(1) };
            _dragLabel.SetResourceReference(BackgroundProperty, "SidebarBackground");
            _dragLabel.SetResourceReference(Border.BorderBrushProperty, "Line");
            DockDropOverlay.Children.Add(_dragLabel);
        }
        if (!Equals(_dragLabel.Tag, key))
        {
            ((TextBlock)_dragLabel.Child).Text = DescribeTab(key).Title;
            _dragLabel.Tag = key;
            _dragLabel.Visibility = Visibility.Visible;
            _dragLabel.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
        }
        Canvas.SetLeft(_dragLabel, Math.Max(0, Math.Min(point.X + 14, DockDropOverlay.ActualWidth - _dragLabel.DesiredSize.Width)));
        Canvas.SetTop(_dragLabel, Math.Max(0, Math.Min(point.Y + 16, DockDropOverlay.ActualHeight - _dragLabel.DesiredSize.Height)));
    }

    private TabDrop? DockTarget(string key, Point screen)
    {
        var point = DockDropOverlay.PointFromScreen(screen);
        var area = new Rect(DockDropOverlay.RenderSize);
        if (!area.Contains(point) || _workspaceTabs.Owner(key) is not { } owner) return null;
        var preview = TabWorkspace.IsPreview(key);
        var outsideCorner = Math.Min(point.X, area.Right - point.X) < 12 && Math.Min(point.Y, area.Bottom - point.Y) < 12;
        // Keep the explicit quarter-window shortcut at the outermost corners.
        if (_dockTree is null && preview && outsideCorner && !WorkspaceGroups().Any(side => _workspaceTabs.Has(side) && (side != owner || _workspaceTabs.Tabs(side).Count > 1) && GroupStrip(side).OverTab(screen)) &&
            PreviewCornerTarget(key, point) is { } cell)
            return new(default, DropAction.Corner, cell.Bounds, Corner: cell.Corner);
        if (preview && Keyboard.Modifiers.HasFlag(ModifierKeys.Shift) &&
            NearestEdge(area, point, .07) is { } outer)
            return new(default, DropAction.OuterEdge, Half(area, outer), outer);
        // A saved four-corner layout can contain a visible cell without a tab strip yet.
        if (_dockTree is null && Workspace.RowDefinitions.Count == 3)
        {
            foreach (var side in new[] { TabSide.Left, TabSide.Right })
            {
                if (_workspaceTabs.Has(side)) continue;
                var column = Workspace.ColumnDefinitions[side == TabSide.Left ? 2 : 4];
                var corner = CornerDock(side)?.Corner;
                var row = corner is { } occupied && IsTopCorner(occupied) ? 2 : 0;
                var origin = Workspace.TranslatePoint(new Point(column.Offset, Workspace.RowDefinitions[row].Offset), DockDropOverlay);
                var vacant = new Rect(origin, new Size(column.ActualWidth, corner is null ? Workspace.ActualHeight : Workspace.RowDefinitions[row].ActualHeight));
                if (vacant.Contains(point)) return new(side, DropAction.Merge, vacant);
            }
        }
        foreach (var side in WorkspaceGroups())
        {
            if (!_workspaceTabs.Has(side)) continue;
            var pane = GroupPane(side);
            var bounds = pane.TransformToVisual(DockDropOverlay).TransformBounds(new Rect(pane.RenderSize));
            if (!bounds.Contains(point)) continue;
            var strip = GroupStrip(side);
            if (new Rect(strip.RenderSize).Contains(strip.PointFromScreen(screen)))
            {
                var index = strip.InsertionIndex(screen);
                return new(side, DropAction.Insert, strip.InsertionMarker(index, DockDropOverlay), Index: index);
            }
            var body = GroupBody(side);
            var bodyBox = body.TransformToVisual(DockDropOverlay).TransformBounds(new Rect(body.RenderSize));
            if (NearestEdge(bodyBox, point, .24) is { } edge)
            {
                if (side == owner && _workspaceTabs.Tabs(owner).Count == 1) return null;
                if (_dockTree is null && _previewDocks.Count == 0 && edge is Dock.Left or Dock.Right &&
                    (!_workspaceTabs.Has(TabSide.Left) || !_workspaceTabs.Has(TabSide.Right)))
                    return new(edge == Dock.Left ? TabSide.Left : TabSide.Right, DropAction.BaseSplit, Half(bounds, edge), edge);
                return new(side, DropAction.Split, Half(bounds, edge), edge);
            }
            return owner == side ? null : new(side, DropAction.Merge, bounds);
        }
        return null;
    }

    private static Dock? NearestEdge(Rect bounds, Point point, double band)
    {
        if (!bounds.Contains(point) || bounds.Width <= 0 || bounds.Height <= 0) return null;
        var x = (point.X - bounds.Left) / bounds.Width;
        var y = (point.Y - bounds.Top) / bounds.Height;
        var dx = Math.Min(x, 1 - x); var dy = Math.Min(y, 1 - y);
        if (Math.Min(dx, dy) > band) return null;
        return dx < dy ? x < .5 ? Dock.Left : Dock.Right : y < .5 ? Dock.Top : Dock.Bottom;
    }

    private static Rect Half(Rect box, Dock edge)
    {
        var rows = edge is Dock.Top or Dock.Bottom;
        var width = rows ? box.Width : Math.Max(0, (box.Width - 4) / 2);
        var height = rows ? Math.Max(0, (box.Height - 4) / 2) : box.Height;
        return new Rect(edge == Dock.Right ? box.Right - width : box.Left, edge == Dock.Bottom ? box.Bottom - height : box.Top, width, height);
    }

    private bool UpdateDockDrag(string key, Point screen)
    {
        ShowDraggedTab(key, screen);
        if (DockTarget(key, screen) is not { } target) { DockDropCue.Visibility = Visibility.Collapsed; return false; }
        var box = target.Bounds;
        var inset = target.Action == DropAction.Insert ? 0 : 3;
        Canvas.SetLeft(DockDropCue, box.X + inset); Canvas.SetTop(DockDropCue, box.Y + inset);
        DockDropCue.Width = Math.Max(0, box.Width - 2 * inset); DockDropCue.Height = Math.Max(0, box.Height - 2 * inset);
        DockDropCue.Opacity = target.Action == DropAction.Insert ? .95 : .23;
        DockDropCue.Visibility = Visibility.Visible;
        return true;
    }

    private void DropWorkspaceTab(string key, Point screen)
    {
        ClearTabDragFeedback();
        if (DockTarget(key, screen) is not { } target) return;
        if (target.Action != DropAction.Insert || _workspaceTabs.Owner(key) != target.Side)
            foreach (var preview in ExistingPreviews) preview.RetainScaleForTabDrop();
        switch (target.Action)
        {
            case DropAction.Corner: DockPreviewInCorner(key, target.Corner); break;
            case DropAction.OuterEdge: CreatePreviewDock(key, target.Edge); break;
            case DropAction.BaseSplit: MoveWorkspaceTab(key, target.Side, split: true); break;
            case DropAction.Split: SplitLocalGroup(key, target.Side, target.Edge); break;
            case DropAction.Insert when _workspaceTabs.Owner(key) == target.Side:
                var old = _workspaceTabs.Tabs(target.Side).ToList().IndexOf(key);
                var index = target.Index > old ? target.Index - 1 : target.Index;
                if (index != old) MoveTab(key, index);
                break;
            case DropAction.Insert: MoveWorkspaceTab(key, target.Side, target.Index); break;
            case DropAction.Merge: MoveWorkspaceTab(key, target.Side); break;
        }
    }
}
