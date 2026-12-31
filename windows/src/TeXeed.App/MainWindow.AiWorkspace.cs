using System.Windows;
using System.Windows.Controls;
using TeXeed.App.AI;
using TeXeed.App.Controls;
using TeXeed.Core;

namespace TeXeed.App;
public partial class MainWindow
{
    private readonly AiConnection _aiConnection = new();
    private AiSettingsPanel _aiSettings = null!;
    private AiWorkspaceStore? _aiStore;
    private AiHistoryView? _aiHistory;
    private readonly Dictionary<string,AiPanel> _aiPanels = [];
    private readonly HashSet<string> _closingAi = [];
    private readonly HashSet<Task> _aiCloseTasks = [];
    private readonly HashSet<string> _deletingAi = [];
    private AiAnnotationLayer? _pdfAnnotations => _pdfAnnotationLayers.GetValueOrDefault(Preview);
    private AiPanel CreateAiPanel()
    {
        var panel = new AiPanel(_aiConnection, _aiSettings);
        panel.InitializeBranchUi();
        panel.ResponseStateChanged += () =>
        {
            if (_workspaceTabs.Owner(TabWorkspace.AiConversationKey(panel.ConversationId)) is { } side)
                UpdateTabStrip(side);
        };
        panel.ConversationRelationsRequested += (_, id) => OpenAiRelations(id);
        panel.ConversationOpenRequested += async (_, id) => await OpenAiConversationAsync(id);
        panel.AnswerSourceRequested += async (id, anchor, before, after) =>
        {
            await OpenAiConversationCoreAsync(id, async source =>
            {
                if (!await source.NavigateBranchSourceAsync(anchor, before, after)) Status("无法定位引用出处，原回答可能已改变。");
            });
        };
        panel.BranchSourceRequested += async (_, branch) =>
        {
            if (branch.ParentConversationId is not { } id || branch.BranchAnchor is not { } anchor) return;
            await OpenAiConversationCoreAsync(id, async source =>
            {
                if (!await source.NavigateBranchSourceAsync(anchor, branch.BranchContextBefore, branch.BranchContextAfter, branch.Id)) Status("无法定位提问出处，原回答可能已改变。");
            });
        };
        panel.SettingsRequested += (_,_) => OpenAiSettings();
        panel.ProjectFiles = () => CurrentFiles().Where(f => f.IsEditable).ToArray();
        panel.ProjectRoot = () => _project?.Root;
        panel.CreateToolRunner = () => CreateAiToolRunner(panel.Permission, panel.ShellApprovals);
        panel.AnnotationTargets = () => AnnotationTargets(panel);
        panel.CanUseAnnotationTarget = CanAnnotateIn;
        panel.AnnotationsChanged += (_,_) =>
        {
            if (ReferenceEquals(_aiPanel, panel)) RefreshAiAnnotations();
            else RefreshCrossAnswerAnnotations();
        };
        panel.AnswerMarkingStarted += (_, _) => CancelOtherMarkingModes(keepAnswer: panel);
        panel.PreviewMouseDown += (_,_) => SetAiTarget(panel);
        panel.GotKeyboardFocus += (_,_) => SetAiTarget(panel);
        return panel;
    }
    private string? _lastAiSourcePath;
    private void RefreshAiEditorContext()
    {
        // Selecting chat can hide the last editor and switch Editor to a
        // different visible pane. Preserve the user's actual file selection.
        if (_workspaceTabs.FocusedTab is { } focused && TabWorkspace.IsSource(focused))
            _lastAiSourcePath = focused;
        else if (_lastAiSourcePath is null || _workspaceTabs.Owner(_lastAiSourcePath) is null)
            _lastAiSourcePath = Editor.CurrentFilePath;
        if (_aiPanels.Count == 0) return;
        var path = _lastAiSourcePath;
        var file = path is not null && _workspaceTabs.Owner(path) is not null
            ? _project?.Files.FirstOrDefault(f => f.IsEditable && string.Equals(f.Path, path, StringComparison.OrdinalIgnoreCase))
            : null;
        var relative = file?.RelativePath.Replace('\\', '/');
        foreach (var panel in _aiPanels.Values) panel.SetActiveSource(relative);
    }

    private void SetAiTarget(AiPanel panel)
    {
        if (ReferenceEquals(_aiPanel,panel)) return;
        _aiPanel = panel;
        if (_aiStore is not null) _aiStore.Book.ActiveConversationId = panel.ConversationId;
        RefreshAiAnnotations();
    }
    private void RefreshAiAnnotations()
    {
        foreach (var layer in _pdfAnnotationLayers.Values) layer.Refresh();
        foreach (var layer in _sourceAnnotations.Values) layer.Refresh();
        RefreshCrossAnswerAnnotations();
    }

    private void RefreshCrossAnswerAnnotations()
    {
        Dictionary<AiPanel, Dictionary<AiEntry, AiPanel>>? bySource = null;
        if (_aiPanels.Count > 1)
            foreach (var target in _aiPanels.Values)
                foreach (var entry in target.AnnotationEntries)
                {
                    if (entry.AnswerAnchor is null || AiSessionExcerptReferences.IsProtected(entry) ||
                        !AiSessionExcerptReferences.TryRead(entry, out var reference) ||
                        !_aiPanels.TryGetValue(reference!.SourceConversationId, out var source) || source == target) continue;
                    bySource ??= [];
                    if (!bySource.TryGetValue(source, out var annotations)) bySource[source] = annotations = [];
                    annotations[entry] = target;
                }
        foreach (var source in _aiPanels.Values)
            source.SetExternalAnswerAnnotations(bySource?.GetValueOrDefault(source));
    }
    private AiPanel EnsureAiPanel(string id)
    {
        var panel = PrepareAiPanel(id);
        panel.ShowBoundTranscript();
        return panel;
    }
    private AiPanel PrepareAiPanel(string id)
    {
        if (_aiPanels.TryGetValue(id,out var panel)) return panel;
        panel = CreateAiPanel(); panel.BindMetadata(_aiStore!,id);
        _aiPanels.Add(id,panel); return panel;
    }
    private async Task InitializeAiProjectAsync(string project)
    {
        await StopAiWorkspaceAsync();
        _lastAiSourcePath = null;
        _aiStore = await AiWorkspaceStore.LoadDirectoryAsync(project);
        if (_aiStore.EmptyCleanupBackupFailed) Status("无法备份会话，已保留空白会话。");
        _aiStore.Changed += AiStoreChanged;
        _aiHistory = null;
        _aiPanel = PrepareAiPanel(_aiStore.Book.Active.Id);
    }
    private async Task StopAiWorkspaceAsync()
    {
        foreach (var key in _aiRelationViews.Keys.ToArray()) RemoveAiRelations(key);
        // Tab closing saves asynchronously after removing its view from the map.
        // Finish it before a project switch snapshots/disposes the remaining panels.
        if (_aiCloseTasks.Count > 0) await Task.WhenAll(_aiCloseTasks.ToArray());
        if (_aiHistory is not null) { await _aiHistory.CommitRenameAsync(); if (_aiHistory.Parent is Panel historyParent) historyParent.Children.Remove(_aiHistory); }
        var panels = _aiPanels.Values.Append(_aiPanel).Where(p => p is not null).Distinct().ToArray();
        try
        {
            foreach (var panel in panels) await panel.StopAndSaveAsync();
        }
        catch
        {
            foreach (var panel in panels) panel.ResumeAfterFailedClose();
            throw;
        }
        foreach (var panel in panels)
        {
            if (panel.Parent is Panel parent) parent.Children.Remove(panel);
            panel.Dispose();
        }
        _aiPanels.Clear(); _closingAi.Clear(); _deletingAi.Clear();
        // Drop cached titles when leaving a project, including the unopened overflow list.
        var start = AiMenuItem.Items.IndexOf(AiHistorySeparator) + 1;
        while (AiMenuItem.Items[start] != AiOtherMenu) AiMenuItem.Items.RemoveAt(start);
        AiOtherMenu.Items.Clear();
        AiOtherMenu.Items.Add(new MenuItem { IsEnabled = false });
        AiOtherMenu.IsEnabled = false;
        if (_aiStore is not null) _aiStore.Changed -= AiStoreChanged;
        _aiStore = null;
    }
    private bool IsAiConversationOpen(string id) => _closingAi.Contains(id) || _workspaceTabs.Owner(TabWorkspace.AiConversationKey(id)) is not null;
    private Task OpenAiConversationAsync(string id) => OpenAiConversationCoreAsync(id, null);
    private async Task OpenAiConversationCoreAsync(string id, Func<AiPanel, Task>? afterOpen, TabSide? preferred = null)
    {
        if (_aiStore is null || !_aiStore.Book.Conversations.Any(c=>c.Id==id)) return;
        if (_closingAi.Contains(id)) { Status("该会话正在关闭并保存，请稍后再打开。"); return; }
        if (_deletingAi.Contains(id)) { Status("该会话正在删除，无法打开。"); return; }
        try
        {
            var store = _aiStore;
            var conversation = store.Book.Conversations.First(c => c.Id == id);
            await conversation.PrepareBodyAsync();
            if (_aiStore != store || _deletingAi.Contains(id) || _closingAi.Contains(id) || !store.Book.Conversations.Contains(conversation)) return;
            var panel = EnsureAiPanel(id); SetAiTarget(panel);
            _aiStore.Book.ActiveConversationId = id;
            _workspaceTabs.Open(TabWorkspace.AiConversationKey(id), preferred); RefreshWorkspaceViews();
            if (afterOpen is not null) panel.Focus();
            var navigation = afterOpen?.Invoke(panel);
            _aiHistory?.RefreshExternal(); await _aiStore.SaveAsync();
            if (navigation is not null) await navigation; else panel.Focus();
        }
        catch(Exception ex) { Error(ex); }
    }
    private TabSide ActiveAiConversationPane => _workspaceTabs.Has(_workspaceTabs.FocusedSide) ? _workspaceTabs.FocusedSide : TabSide.Left;

    private Task OpenAiHistoryConversationAsync(string id) => OpenAiConversationCoreAsync(id, null,
        _workspaceTabs.Owner(TabWorkspace.AiHistoryKey) ?? ActiveAiConversationPane);

    private async Task OpenNewAiConversationAsync()
    {
        if (_aiStore is null) { Status("请先打开项目，再使用 AI。"); return; }
        var target = ActiveAiConversationPane;
        var c = _aiStore.Book.Conversations.FirstOrDefault(item => _aiStore.Book.IsEmptyNewConversation(item) &&
            (_workspaceTabs.Owner(TabWorkspace.AiConversationKey(item.Id)) is not { } owner || owner == target) &&
            !_closingAi.Contains(item.Id) && !_deletingAi.Contains(item.Id) &&
            (!_aiPanels.TryGetValue(item.Id, out var existing) || !existing.HasActiveOperation))
            ?? _aiStore.Book.NewConversation();
        await OpenAiConversationCoreAsync(c.Id, null, target);
    }
    private AiHistoryView EnsureAiHistoryView() => _aiHistory ??= new AiHistoryView(_aiStore!.Book,
        DeleteAiConversationsAsync, RenameAiConversationAsync, IsAiConversationOpen, id => _ = OpenAiHistoryConversationAsync(id));

    private void OpenAiHistory()
    {
        if (_aiStore is null) { Status("请先打开项目，再使用 AI。"); return; }
        var history = EnsureAiHistoryView();
        _workspaceTabs.Open(TabWorkspace.AiHistoryKey, ActiveAiConversationPane); RefreshWorkspaceViews(); history.RefreshExternal();
    }
    private async Task RenameAiConversationAsync(string id,string title)
    {
        if (_aiStore is null || string.IsNullOrWhiteSpace(title) || title.Length>200) return;
        var c=_aiStore.Book.Conversations.FirstOrDefault(c=>c.Id==id); if(c is null)return;
        var previous=c.Title; c.Title=title.Trim();
        try { await _aiStore.SaveAsync(); if (c.ParentConversationId is { } parent && _aiPanels.TryGetValue(parent, out var source)) source.RefreshVisibleBranchLinks(); }
        catch { c.Title=previous; AiStoreChanged(); throw; }
    }
    private void ShowAiConversationRename(string key)
    {
        if (AiConversationForKey(key) is not { } conversation || _closing || _transitioning) return;
        var input = new TextBox { Text = conversation.Title, MaxLength = 200, MinWidth = 280 };
        System.Windows.Automation.AutomationProperties.SetName(input, "AI 对话标题");
        var accept = new Button { Content = "确定", IsDefault = true };
        var cancel = new Button { Content = "取消", IsCancel = true };
        var actions = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 12, 0, 0) };
        actions.Children.Add(cancel); actions.Children.Add(accept);
        var content = new StackPanel { Margin = new Thickness(20) }; content.Children.Add(input); content.Children.Add(actions);
        var dialog = new Window { Owner = this, Title = "重命名 AI 对话", Content = content, SizeToContent = SizeToContent.WidthAndHeight,
            ResizeMode = ResizeMode.NoResize, WindowStartupLocation = WindowStartupLocation.CenterOwner };
        TeXeed.App.Services.WindowTheme.Attach(dialog);
        var saving = false;
        dialog.Closing += (_, e) => { if (saving) e.Cancel = true; };
        accept.IsEnabled = !string.IsNullOrWhiteSpace(input.Text);
        input.TextChanged += (_, _) => accept.IsEnabled = !string.IsNullOrWhiteSpace(input.Text);
        accept.Click += async (_, _) =>
        {
            saving = true; accept.IsEnabled = input.IsEnabled = cancel.IsEnabled = false;
            try { await RenameAiConversationAsync(conversation.Id, input.Text); saving = false; dialog.DialogResult = true; }
            catch (Exception ex) { Status("重命名失败：" + ex.Message); input.IsEnabled = accept.IsEnabled = cancel.IsEnabled = true; }
            finally { saving = false; }
        };
        dialog.Loaded += (_, _) => { input.Focus(); input.SelectAll(); };
        dialog.ShowDialog();
    }
    private async Task DeleteAiConversationsAsync(IReadOnlyCollection<string> ids)
    {
        if (_aiStore is null) return;
        if(ids.Any(IsAiConversationOpen)) throw new InvalidOperationException("会话窗口已打开，关闭后才能删除。请先关闭对应的会话标签。");
        foreach (var id in ids) _deletingAi.Add(id);
        try
        {
            foreach(var id in ids)
                if(_aiPanels.Remove(id,out var panel)) { await panel.StopAndSaveAsync(); panel.Dispose(); }
            var affectedParents = _aiStore.Book.Conversations.Where(c => ids.Contains(c.Id) && c.ParentConversationId is not null)
                .Select(c => c.ParentConversationId!).Distinct().ToArray();
            _aiStore.Book.Conversations.RemoveAll(c=>ids.Contains(c.Id));
            var active=_aiStore.Book.Active;
            if(!_aiPanels.Values.Contains(_aiPanel)) _aiPanel=PrepareAiPanel(active.Id);
            await _aiStore.SaveAsync();
            foreach (var parent in affectedParents)
                if (_aiPanels.TryGetValue(parent, out var source)) source.RefreshVisibleBranchLinks();
            foreach (var id in ids)
            {
                var key = TabWorkspace.AiRelationsKey(id);
                _workspaceTabs.Close(key, TabCloseRange.This);
                RemoveAiRelations(key);
            }
            RefreshTabs(); RefreshAiAnnotations();
        }
        finally { foreach (var id in ids) _deletingAi.Remove(id); }
    }
    private async Task CloseAiPanelsAsync(IEnumerable<string> keys)
    {
        var ids = keys.Where(TabWorkspace.IsAiConversation).Select(key => key[(TabWorkspace.AiKey.Length + 1)..]).ToArray();
        _closingAi.UnionWith(ids);
        Exception? failure = null;
        try
        {
            foreach (var id in ids)
            {
                try
                {
                    if (!_aiPanels.TryGetValue(id, out var panel)) continue;
                    try { await panel.StopAndSaveAsync(); }
                    catch
                    {
                        _workspaceTabs.Open(TabWorkspace.AiConversationKey(id));
                        RefreshWorkspaceViews();
                        throw;
                    }
                    _aiPanels.Remove(id);
                    try
                    {
                        if (_aiStore is { } store)
                        {
                            if (store.RemoveClosedDuplicateBlank(id))
                            {
                                await store.SaveAsync();
                                var key = TabWorkspace.AiRelationsKey(id);
                                _workspaceTabs.Close(key, TabCloseRange.This);
                                RemoveAiRelations(key);
                                RefreshTabs();
                            }
                            else
                            {
                                if (store.EmptyCleanupBackupFailed) Status("无法备份会话，已保留空白会话。");
                                panel.Conversation.ReleaseBody(store.Project);
                            }
                        }
                    }
                    finally
                    {
                        if (panel.Parent is Panel parent) parent.Children.Remove(panel);
                        panel.Dispose();
                        if (ReferenceEquals(panel, _aiPanel) && _aiStore is not null)
                            _aiPanel = _aiPanels.Values.FirstOrDefault() ?? PrepareAiPanel(_aiStore.Book.Active.Id);
                    }
                }
                catch (Exception ex) { failure ??= ex; }
            }
        }
        finally
        {
            foreach (var id in ids) _closingAi.Remove(id);
            _aiHistory?.RefreshExternal(); RefreshAiAnnotations();
        }
        if (failure is not null) throw failure;
    }
    private static string AiToolTabTitle(string key) => (TabWorkspace.IsAiRelations(key) ? "会话关系" : key==TabWorkspace.AiHistoryKey ? "AI 会话历史" : key==TabWorkspace.AiSettingsKey ? "AI 设置" : "AI 对话");
    private AiConversation? AiConversationForKey(string key) => _aiStore?.Book.Conversations.FirstOrDefault(c=>TabWorkspace.AiConversationKey(c.Id)==key);
    private void AiStoreChanged()
    {
        foreach(var side in new[]{TabSide.Left,TabSide.Right}.Concat(_workspaceTabs.ExtraGroups)) UpdateTabStrip(side);
        if (_aiHistory?.IsVisible==true) _aiHistory.RefreshExternal();
    }
    private void UpdateTabStrip(TabSide side) =>
        GroupStrip(side).SetTabs(_workspaceTabs.Tabs(side).Select(DescribeTab).ToArray(), _workspaceTabs.Active(side));

    private EditorTab DescribeTab(string key)
    {
        if (TabWorkspace.IsSource(key))
        {
            var entry = PreviewEntryForSource(key);
            return new EditorTab(key, System.IO.Path.GetFileName(key), _changes.ContainsKey(key), PreviewEntry: entry,
                PreviewOpen: entry is not null && _workspaceTabs.Owner(PreviewKeyForEntry(entry)) is not null);
        }
        if (TabWorkspace.IsPreview(key))
        {
            var entry = PreviewEntryForKey(key);
            var title = entry is not null && _entryPreviews.Count > 0 ? "预览 · " + System.IO.Path.GetFileName(entry) : "预览";
            var warning = string.Equals(entry, _activePreviewEntry, StringComparison.OrdinalIgnoreCase) ? _previewWarning : entry is not null && EntryState(entry).Warning;
            return new EditorTab(key, title, false, Warning: warning, FullTitle: entry);
        }
        var chat = AiConversationForKey(key);
        return new EditorTab(key, chat?.TabTitle ?? AiToolTabTitle(key), false, FullTitle: chat?.Title,
            Thinking: chat != null && AiPanel.ShowTabIndicator(chat, _aiPanels.GetValueOrDefault(chat.Id)));
    }
    private void AiSettings_Click(object sender,RoutedEventArgs e) { HideMainMenu(false); OpenAiSettings(); }
    private void AiHistory_Click(object sender,RoutedEventArgs e) { HideMainMenu(false); OpenAiHistory(); }
    private const int RecentLimit = 5;

    private void AiRecent_Opened(object sender, RoutedEventArgs e)
    {
        // SubmenuOpened bubbles from the overflow menu too.
        if (e.OriginalSource != AiMenuItem) return;
        var sent = _aiStore?.Book.Conversations.Where(c => c.LastSend is not null)
            .OrderByDescending(c => c.LastSend).Take(RecentLimit + 1).ToArray() ?? [];
        var start = AiMenuItem.Items.IndexOf(AiHistorySeparator) + 1;
        SetConversationItems(AiMenuItem, start, AiMenuItem.Items.IndexOf(AiOtherMenu) - start, sent.Take(RecentLimit));
        AiOtherMenu.IsEnabled = sent.Length > RecentLimit;
    }

    private void AiOther_Opened(object sender, RoutedEventArgs e)
    {
        if (e.OriginalSource != AiOtherMenu || _aiStore is null) return;
        var remaining = _aiStore.Book.Conversations.Where(c => c.LastSend is not null)
            .OrderByDescending(c => c.LastSend).Skip(RecentLimit);
        SetConversationItems(AiOtherMenu, 0, AiOtherMenu.Items.Count, remaining);
    }

    private void SetConversationItems(MenuItem parent, int start, int count, IEnumerable<AiConversation> conversations)
    {
        var index = 0;
        foreach (var conversation in conversations)
        {
            MenuItem item;
            if (index < count) item = (MenuItem)parent.Items[start + index];
            else
            {
                item = new MenuItem();
                parent.Items.Insert(start + index, item);
            }
            if (item.Tag is null) item.Click += OpenRecentConversation_Click;
            item.IsEnabled = true;
            item.Tag = conversation.Id;
            item.Header = conversation.TabTitle;
            item.ToolTip = conversation.Title + "\n最后发送：" + AiTimestamp.Full(conversation.LastSend!.Value);
            index++;
        }
        while (count > index) parent.Items.RemoveAt(start + --count);
    }

    private async void OpenRecentConversation_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not MenuItem { Tag: string id }) return;
        HideMainMenu(false);
        await OpenAiConversationCoreAsync(id, null, ActiveAiConversationPane);
    }
}
