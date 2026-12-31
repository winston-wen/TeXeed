using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;
using TeXeed.App.AI;
using TeXeed.App.Controls;
using TeXeed.App.Services;
using TeXeed.Core;

namespace TeXeed.App;

public partial class MainWindow
{
    private PdfReadingPosition? _pendingPreviewPosition;
    private string? _restoredPreviewEntry;

    private ProjectReadingStore.Session? _readingSession;
    private void SaveReadingHistory()
    {
        if (_project is null) return;
        CaptureEntryPreview();
        foreach (var pair in _entryPreviews)
            if (!string.Equals(pair.Key, _activePreviewEntry, StringComparison.OrdinalIgnoreCase) && pair.Value.View is { } view && view.CaptureReadingPosition() is { } position)
                pair.Value.Position = position;
        var editorPositions = new Dictionary<string, EditorReadingPosition>(StringComparer.OrdinalIgnoreCase);
        foreach (var editor in Editors)
            foreach (var pair in editor.CaptureReadingPositions()) editorPositions[pair.Key] = pair.Value;
        var leftWidth = _wasSplit ? Workspace.ColumnDefinitions[2].ActualWidth : _splitLeftWidth.Value;
        var rightWidth = _wasSplit ? Workspace.ColumnDefinitions[4].ActualWidth : _splitRightWidth.Value;
        var bounds = _fullscreen ? _beforeFullscreenBounds : WindowState == WindowState.Normal ? new Rect(Left, Top, Width, Height) : RestoreBounds;
        var state = new ProjectReadingState
        {
            LeftTabs = _workspaceTabs.Tabs(TabSide.Left).ToArray(), RightTabs = _workspaceTabs.Tabs(TabSide.Right).ToArray(),
            LeftActive = _workspaceTabs.Active(TabSide.Left), RightActive = _workspaceTabs.Active(TabSide.Right), FocusedSide = _workspaceTabs.FocusedSide,
            PreviewDocks = CapturePreviewDocks(), DockLayout = CaptureLocalLayout(),
            PreviewTopShare = PreviewTopShare(),
            ActivePreviewEntry = _activePreviewEntry,
            Editors = editorPositions, Preview = _project.IsMarkdown ? null : EntryState(_project.MainPath).Position,
            PreviewPositions = _entryPreviews.Where(p => p.Value.Position is not null).ToDictionary(p => p.Key, p => p.Value.Position!, StringComparer.OrdinalIgnoreCase),
            MainEntries = _project.IsMarkdown ? [] : _entryPreviews.Keys.Append(_project.MainPath).Distinct(StringComparer.OrdinalIgnoreCase).ToArray(),
            LeftWidth = leftWidth, RightWidth = rightWidth, SidebarExpanded = _workspaceExpanded,
            SidebarWidth = _workspaceExpanded ? SidebarColumn.ActualWidth : _expandedWorkspaceWidth, Sidebar = _sidebar,
            WindowLeft = bounds.Left, WindowTop = bounds.Top, WindowWidth = bounds.Width, WindowHeight = bounds.Height,
            Maximized = (_fullscreen ? _beforeFullscreenState : WindowState) == WindowState.Maximized, Fullscreen = _fullscreen
        };
        try
        {
            if (_readingSession is null) return;
            if (!_readingSession.Save(_project.MainPath, state))
                Status("另一窗口已更新布局，当前布局已另存副本。");
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException or System.Text.Json.JsonException)
        { Status("浏览位置暂未保存：" + ex.Message); }
    }

    private static ProjectReadingState RemapEntryPreviews(ProjectReadingState state, string prior, string current)
    {
        // The unqualified preview key belongs to the previous TeX entry.
        string Map(string key) => key == TabWorkspace.PreviewKey ? TabWorkspace.PreviewKeyFor(prior)
            : current.Equals(TabWorkspace.PreviewEntry(key), StringComparison.OrdinalIgnoreCase) ? TabWorkspace.PreviewKey : key;
        string? Active(string? key) => key is null ? null : Map(key);
        return state with
        {
            LeftTabs = (state.LeftTabs ?? []).OfType<string>().Select(Map).ToArray(), LeftActive = Active(state.LeftActive),
            RightTabs = (state.RightTabs ?? []).OfType<string>().Select(Map).ToArray(), RightActive = Active(state.RightActive),
            PreviewDocks = (state.PreviewDocks ?? []).OfType<PreviewDockState>().Select(d => d with
                { Tabs = (d.Tabs ?? []).OfType<string>().Select(Map).ToArray(), Active = Active(d.Active) }).ToArray(),
            Preview = null
        };
    }

    private async Task<bool> RestoreReadingHistoryAsync(ProjectReadingState? state)
    {
        if (state is null || _project is null) return false;
        var root = _project.Root;
        var markdownWorkspace = _project.IsMarkdown;
        if (!markdownWorkspace && state.Entry is { } prior && !prior.Equals(_project.MainPath, StringComparison.OrdinalIgnoreCase))
            state = RemapEntryPreviews(state, prior, _project.MainPath);
        var entries = markdownWorkspace ? [] : state.MainEntries ?? [];
        foreach (var entry in entries.Where(p => !string.IsNullOrWhiteSpace(p)).Take(100))
        {
            try
            {
                var relative = Path.GetRelativePath(root, entry);
                var project = await LoadCompileEntryAsync(_project, relative, CancellationToken.None);
                if (project.MainPath.Equals(_project.MainPath, StringComparison.OrdinalIgnoreCase)) continue;
                foreach (var file in project.Files.Where(f => f.IsEditable))
                    if (!_project.Files.Any(f => f.Path.Equals(file.Path, StringComparison.OrdinalIgnoreCase))) _project = _project with { Files = [.. _project.Files, file] };
                var preview = EntryState(project.MainPath);
                state.PreviewPositions?.TryGetValue(project.MainPath, out preview.Position);
                project = project with { IsolateEntryOutputs = true };
                var inputs = new CompileInputSnapshot(project);
                preview.Inputs = inputs;
                var cached = await _compiler.GetCachedPreviewAsync(project, _settings);
                if (cached is not null)
                {
                    preview.Pdf = cached.PdfPath; preview.Project = project;
                    preview.Revision = cached.IsCurrent && await inputs.IsCurrentAsync(_projects) ? _revision : -1;
                    preview.Warning = preview.Revision < 0;
                }
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidOperationException or ArgumentException) { }
        }
        if (_entryPreviews.Count > 0) _project = _project with { IsolateEntryOutputs = true };
        var requested = (state.LeftTabs ?? []).Concat(state.RightTabs ?? []).Concat((state.PreviewDocks ?? []).Where(d => d is not null).SelectMany(d => d.Tabs ?? [])).Where(item => !string.IsNullOrWhiteSpace(item)).Take(200).ToArray();
        foreach (var path in requested.Where(TabWorkspace.IsSource))
        {
            if (CurrentFiles().Any(f => f.IsEditable && f.Path.Equals(path, StringComparison.OrdinalIgnoreCase))) continue;
            try
            {
                if (!AiWorkspaceFiles.IsText(path)) continue;
                var file = await AiWorkspaceFiles.ReadAsync(_project.Root, Path.GetRelativePath(_project.Root, path), CancellationToken.None);
                if (file.IsEditable) _project = _project with { Files = _project.Files.Where(f => !f.Path.Equals(path, StringComparison.OrdinalIgnoreCase)).Append(file).ToArray() };
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidOperationException or ArgumentException) { }
        }
        var openIds = requested.Where(TabWorkspace.IsAiConversation).ToHashSet();
        if (_aiStore is { } ai)
            foreach (var conversation in ai.Book.Conversations.Where(c => openIds.Contains(TabWorkspace.AiConversationKey(c.Id))))
                await conversation.PrepareBodyAsync();
        bool Valid(string key)
        {
            if (markdownWorkspace && TabWorkspace.IsPreview(key)) return false;
            if (key == TabWorkspace.PreviewKey || key == TabWorkspace.AiSettingsKey) return true;
            if (key == TabWorkspace.AiHistoryKey)
            {
                if (_aiStore is null) return false;
                EnsureAiHistoryView();
                return true;
            }
            if (TabWorkspace.IsAiRelations(key))
            {
                var id = TabWorkspace.AiRelationsId(key);
                if (_aiStore?.Book.Conversations.Any(c => c.Id == id) != true) return false;
                EnsureAiRelations(id); return true;
            }
            if (TabWorkspace.IsPreview(key)) return PreviewEntryForKey(key) is { } entry && _entryPreviews.ContainsKey(entry);
            if (TabWorkspace.IsAiConversation(key))
            {
                var id = key.StartsWith(TabWorkspace.AiKey + ":", StringComparison.Ordinal) ? key[(TabWorkspace.AiKey.Length + 1)..] : "";
                if (_aiStore?.Book.Conversations.Any(c => c.Id == id) != true) return false;
                EnsureAiPanel(id); return true;
            }
            return CurrentFiles().Any(f => f.IsEditable && f.Path.Equals(key, StringComparison.OrdinalIgnoreCase));
        }
        var left = (state.LeftTabs ?? []).Where(key => key is not null && Valid(key)).Take(200).ToArray();
        var right = (state.RightTabs ?? []).Where(key => key is not null && Valid(key)).Take(200).ToArray();
        if (markdownWorkspace && !left.Concat(right).Contains(_project.MainPath, StringComparer.OrdinalIgnoreCase))
            left = [_project.MainPath, .. left];
        _workspaceTabs.Restore(left, right, state.LeftActive, state.RightActive, state.FocusedSide);
        var groupIds = new Dictionary<TabSide, TabSide> { [TabSide.Left] = TabSide.Left, [TabSide.Right] = TabSide.Right };
        PreviewDock? focusedDock = null;
        _previewTopShare = state.PreviewTopShare is > 0 and < 1 ? state.PreviewTopShare : .5;
        var restoredTabs = new HashSet<string>(left.Concat(right), StringComparer.OrdinalIgnoreCase);
        foreach (var saved in (state.PreviewDocks ?? []).Take(100))
        {
            if (saved is null) continue;
            if (!Enum.TryParse<Dock>(saved.Edge, out var edge) || !Enum.IsDefined(edge)) continue;
            var tabs = (saved.Tabs ?? []).Where(key => key is not null && (state.DockLayout is not null || TabWorkspace.IsPreview(key)) && Valid(key) && restoredTabs.Add(key)).ToArray();
            if (tabs.Length == 0) continue;
            PreviewCorner? corner = Enum.TryParse<PreviewCorner>(saved.Corner, out var parsed) && Enum.IsDefined(parsed) &&
                CornerDock(CornerColumn(parsed)) is null ? parsed : null;
            var dock = AddPreviewDock(edge, double.IsFinite(saved.Share) ? saved.Share : .5, corner);
            if (saved.Group is >= 2) groupIds.TryAdd((TabSide)saved.Group, dock.Side);
            if (saved.Focused) focusedDock = dock;
            foreach (var key in tabs)
            {
                if (_workspaceTabs.Owner(key) is null) _workspaceTabs.Open(key);
                _workspaceTabs.Move(key, dock.Side);
            }
            if (saved.Active is not null) _workspaceTabs.Select(dock.Side, saved.Active);
        }
        _dockTree = MapLeaves(state.DockLayout, side => groupIds.TryGetValue(side, out var mapped) ? Leaf(mapped) : null);
        foreach (var (path, position) in state.Editors ?? [])
        {
            if (position is null || !TabWorkspace.IsSource(path) || _workspaceTabs.Owner(path) is not { } owner) continue;
            var file = CurrentFiles().FirstOrDefault(f => f.Path.Equals(path, StringComparison.OrdinalIgnoreCase));
            if (file is not null) SourceEditor(owner).RestoreReadingPosition(file, position);
        }
        RebuildPreviewDocks();
        if (state.LeftActive is not null && _workspaceTabs.Owner(state.LeftActive) == TabSide.Left) _workspaceTabs.Select(TabSide.Left, state.LeftActive);
        if (state.RightActive is not null && _workspaceTabs.Owner(state.RightActive) == TabSide.Right) _workspaceTabs.Select(TabSide.Right, state.RightActive);
        if (focusedDock is not null) _workspaceTabs.Focus(focusedDock.Side);
        else if (state.FocusedSide is TabSide.Left or TabSide.Right) _workspaceTabs.Focus(state.FocusedSide);
        _splitLeftWidth = new GridLength(ValidWidth(state.LeftWidth, 1), GridUnitType.Star);
        _splitRightWidth = new GridLength(ValidWidth(state.RightWidth, 1), GridUnitType.Star);
        if (_columnNode is null)
        {
            Workspace.ColumnDefinitions[2].Width = _splitLeftWidth;
            Workspace.ColumnDefinitions[4].Width = _splitRightWidth;
        }
        _wasSplit = true;
        _sidebar = new[] { "outline", "files", "search", "bookmarks", "labels", "todos" }.Contains(state.Sidebar) ? state.Sidebar : "outline";
        var sidebarWidth = Math.Clamp(ValidWidth(state.SidebarWidth, 294), 242, 1000);
        if (_workspaceExpanded != state.SidebarExpanded) ToggleWorkspace();
        _expandedWorkspaceWidth = sidebarWidth;
        if (_workspaceExpanded) SidebarColumn.Width = new GridLength(_expandedWorkspaceWidth);
        RestoreWindowBounds(state);
        _pendingPreviewPosition = state.PreviewPositions is not null && state.PreviewPositions.TryGetValue(_project.MainPath, out var mainPosition) ? mainPosition : state.Preview;
        var rememberedEntry = state.ActivePreviewEntry;
        if (rememberedEntry is not null && (rememberedEntry.Equals(_project.MainPath, StringComparison.OrdinalIgnoreCase) || _entryPreviews.ContainsKey(rememberedEntry))
            && _workspaceTabs.Owner(PreviewKeyForEntry(rememberedEntry)) is not null)
            _restoredPreviewEntry = rememberedEntry.Equals(_project.MainPath, StringComparison.OrdinalIgnoreCase) ? null : rememberedEntry;
        else
            _restoredPreviewEntry = new[] { _workspaceTabs.FocusedTab, state.LeftActive, state.RightActive }
                .Concat(_previewDocks.Select(d => _workspaceTabs.Active(d.Side)))
                .Where(key => key is not null && TabWorkspace.IsPreview(key))
                .Select(key => PreviewEntryForKey(key!)).FirstOrDefault(path => path is not null && !path.Equals(_project.MainPath, StringComparison.OrdinalIgnoreCase));
        _followAwaitingSourceInteraction = _pendingPreviewPosition is not null;
        RefreshWorkspaceViews(); RefreshIndex();
        return true;
    }

    private static double ValidWidth(double value, double fallback) => double.IsFinite(value) && value > 0 ? value : fallback;
    private void RestoreWindowBounds(ProjectReadingState state)
    {
        if (_fullscreen) ToggleFullscreen();
        if (double.IsFinite(state.WindowLeft) && double.IsFinite(state.WindowTop) && double.IsFinite(state.WindowWidth) && double.IsFinite(state.WindowHeight)
            && state.WindowWidth >= MinWidth && state.WindowHeight >= MinHeight && state.WindowWidth <= 10000 && state.WindowHeight <= 10000)
        {
            var bounds = new Rect(state.WindowLeft, state.WindowTop, state.WindowWidth, state.WindowHeight);
            var screens = new Rect(SystemParameters.VirtualScreenLeft, SystemParameters.VirtualScreenTop, SystemParameters.VirtualScreenWidth, SystemParameters.VirtualScreenHeight);
            if (screens.IntersectsWith(bounds))
            {
                var width = Math.Min(bounds.Width, Math.Max(MinWidth, screens.Width));
                var height = Math.Min(bounds.Height, Math.Max(MinHeight, screens.Height));
                var left = Math.Clamp(bounds.Left, screens.Left, Math.Max(screens.Left, screens.Right - width));
                var top = Math.Clamp(bounds.Top, screens.Top, Math.Max(screens.Top, screens.Bottom - height));
                var current = WindowState == WindowState.Normal ? new Rect(Left, Top, Width, Height) : RestoreBounds;
                if (current.IsEmpty || Math.Abs(current.Left - left) > .1 || Math.Abs(current.Top - top) > .1
                    || Math.Abs(current.Width - width) > .1 || Math.Abs(current.Height - height) > .1)
                {
                    if (WindowState != WindowState.Normal) WindowState = WindowState.Normal;
                    Left = left; Top = top; Width = width; Height = height;
                }
            }
        }
        var targetState = state.Maximized ? WindowState.Maximized : WindowState.Normal;
        if (WindowState != targetState) WindowState = targetState;
        if (state.Fullscreen) ToggleFullscreen();
    }

    private void RestorePendingPreviewPosition()
    {
        if (_pendingPreviewPosition is not { } position || !Preview.IsVisible) return;
        UpdateLayout();
        if (Preview.RestoreReadingPosition(position))
        {
            _pendingPreviewPosition = null;
            if (_activePreviewEntry is { } entry) EntryState(entry).PositionPending = false;
        }
    }

    private void QueueRestorePendingPreviewPosition() => Dispatcher.BeginInvoke(DispatcherPriority.Loaded, new Action(RestorePendingPreviewPosition));
}
