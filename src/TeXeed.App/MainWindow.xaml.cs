using System.ComponentModel;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using Microsoft.Win32;
using TeXeed.App.Services;
using TeXeed.Core;
using TeXeed.App.Controls;

namespace TeXeed.App;
public partial class MainWindow : Window
{
    private readonly ProjectService _projects = new();
    private readonly CompileService _compiler = new();
    private readonly SyncTexService _sync = new() { PdfPageSize = PdfDocument.GraphicPageSize };
    private ProjectIndexCache _sidebarIndex = new();
    private ProjectIndex? _outlineIndex;
    private AppSettings _settings = SettingsStore.Load();
    private TexProject? _project;
    private readonly Dictionary<string, string> _changes = new(StringComparer.OrdinalIgnoreCase);
    private readonly List<string> _tabs = [];
    private readonly SemaphoreSlim _saveGate = new(1, 1);
    private readonly DispatcherTimer _liveTimer = new();
    private readonly DispatcherTimer _indexTimer = new() { Interval = TimeSpan.FromMilliseconds(250) };
    private readonly DispatcherTimer _syncTimer = new() { Interval = TimeSpan.FromMilliseconds(150) };
    private readonly DispatcherTimer _watchTimer = new() { Interval = TimeSpan.FromMilliseconds(650) };
    private FileSystemWatcher? _watcher;
    private Task<CompileResult>? _compileTask;
    private CancellationTokenSource? _forwardSyncCancellation;
    private CancellationTokenSource? _syncPreparationCancellation;
    private string _sidebar = "outline";
    private string? _pdfPath;
    private int _session, _revision, _pdfRevision = -1, _buildEpoch, _navigationRequest, _pdfGeneration, _inverseNavigationOwner, _inverseQueryOwner;
    private long _userNavigationSequence, _previewScrollSequence;
    private int _activeBuildRevision = -1, _activeBuildEpoch;
    private long _liveBuildDueAt;
    private AppSettings? _activeBuildSettings;
    private bool _building, _buildAgain, _closing, _allowClose;
    private bool _buildAgainExplicit, _scheduledBuildExplicit;
    private bool _refreshing, _transitioning, _externalChangePending, _assetChangePending, _previewUserOwnsView;

    public static readonly DependencyProperty HasCompileErrorsProperty =
        DependencyProperty.Register(nameof(HasCompileErrors), typeof(bool), typeof(MainWindow));
    public bool HasCompileErrors
    {
        get => (bool)GetValue(HasCompileErrorsProperty);
        private set => SetValue(HasCompileErrorsProperty, value);
    }

    static MainWindow()
    {
        TextBoxEmoji.Register();
        TextBoxHistory.Register();
        EditorCompositionFont.Register();
        EditorFocus.Register();
    }

    public MainWindow(string? initialPath = null)
    {
        try { ThemeManager.Apply(_settings.ThemeId); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.Text.Json.JsonException or ArgumentException)
        { ThemeManager.UseDefault(); _settings = _settings with { ThemeId = ThemeManager.DefaultId }; }
        CurrencyInput.Enabled = _settings.ReplaceCurrencySymbols;
        InitializeComponent();
        _defaultSidebarButtons = WorkspaceIconBar.Children.OfType<Button>().ToArray();
        RegisterName("Preview", InitialPreview);
        InitializeWelcome();
        InitializeTitleBar();
        InitializeFullscreen();
        InitializeTabs();
        InitializeAi();
        RefreshThemeMenu();
        UpdateWorkspaceIcons();
        WindowTheme.Attach(this);
        LiveMenuItem.IsChecked = _settings.LivePreview;
        foreach (var preview in ExistingPreviews)
        {
            preview.InvertColors = _settings.InvertPdfColors;
            preview.SetCropOptions(_settings.AutoCropPdf, _settings.CompressPdfWhitespace);
            preview.AutoWidthMaximumCm = _settings.AutoWidthMaximumCm;
        }
        foreach (var sourceEditor in Editors) { sourceEditor.FontSize = _settings.FontSize; sourceEditor.FontFamily = new FontFamily(_settings.EditorFontFamily); sourceEditor.FontWeight = EditorTypography.WeightFor(_settings.EditorFontFamily); }
        ApplyWordWrap();
        _liveTimer.Interval = TimeSpan.FromMilliseconds(_settings.DebounceMs);
        _liveTimer.Tick += async (_, _) =>
        {
            var explicitRequest = _scheduledBuildExplicit;
            _scheduledBuildExplicit = false; _liveTimer.Stop();
            await BuildAsync(explicitRequest);
        };
        _indexTimer.Tick += (_, _) => { _indexTimer.Stop(); RefreshIndex(); };
        _syncTimer.Tick += async (_, _) =>
        {
            _syncTimer.Stop();
            if (BidirectionalFollow) await FollowBidirectionallyAsync();
            else await ForwardAsync(false);
        };
        _watchTimer.Tick += async (_, _) => { _watchTimer.Stop(); await ReloadExternalAsync(); };
        foreach (var owner in Editors) WireEditorChanges(owner);
        ConfigurePreview(InitialPreview, null, PreviewStatusBar);
        UpdateRecent();
        Loaded += async (_, _) =>
        {
            if (!string.IsNullOrWhiteSpace(initialPath)) await OpenAsync(initialPath);
            else
            {
                var tools = CompileService.DetectTools();
                if (_project != null || _transitioning || _closing) return;
                StatusText.Text = tools.Engines.Count > 0 ? $"就绪 · 检测到 {tools.Engines[0].Name}" : "就绪 · 首次排版前请在设置中配置 TeX Live 或 MiKTeX";
            }
        };
    }

    private void WireEditorChanges(LatexEditor owner)
    {
        owner.ContentEdited += (_, _) => { _activeEditor = owner; OnEdited(); };
        owner.CursorLocationChanged += (_, location) =>
        {
            if (_updatingWorkspace) return;
            if (BidirectionalFollow) QueueBidirectionalSource(owner, caret: true);
            if (!ReferenceEquals(owner, Editor)) return;
            ActiveOutline.MarkCaret(location);
            BookmarkTree.MarkCaret(location);
            UpdateCursorStatus();
            if (_settings.FollowMode == PreviewFollowMode.Cursor) QueueFollowSync();
        };
        owner.ViewportLocationChanged += (_, _) =>
        {
            if (_updatingWorkspace) return;
            if (BidirectionalFollow) QueueBidirectionalSource(owner, caret: false);
            if (!ReferenceEquals(owner, Editor)) return;
            if (_settings.FollowMode == PreviewFollowMode.Viewport) QueueFollowSync();
        };
        owner.VisibleRangeChanged += (_, _) =>
        {
            if (_updatingWorkspace || !ReferenceEquals(owner, Editor)) return;
            var range = owner.VisibleSourceRange;
            ActiveOutline.HighlightViewport(range);
            BookmarkTree.HighlightViewport(range);
        };
    }

    private IEnumerable<ProjectFile> CurrentFiles() => _project?.Files.Select(f => _changes.TryGetValue(f.Path, out var text) ? f with { Content = text } : f) ?? [];
    private void Status(string message) { StatusText.Text = message; StatusText.ToolTip = message; }
    private void Error(Exception error) { Status(error.Message); MessageBox.Show(this, error.Message, "TeXeed", MessageBoxButton.OK, MessageBoxImage.Warning); }
    private void PersistSettings()
    {
        try { SettingsStore.Save(_settings); } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { Status("设置暂未保存：" + ex.Message); }
    }
    private async Task<bool> ConfirmLeaveAsync()
    {
        if (_changes.Count == 0) return true;
        var answer = MessageBox.Show(this, "保存当前工作区中的修改？", "未保存的修改", MessageBoxButton.YesNoCancel, MessageBoxImage.Question);
        return answer == MessageBoxResult.No || answer == MessageBoxResult.Yes && await SaveAsync(true) && _changes.Count == 0;
    }
    private bool IsInsideProject(string path)
    {
        if (_project is null) return false;
        var relative = Path.GetRelativePath(_project.Root, path);
        return !Path.IsPathRooted(relative) && relative != ".." && !relative.StartsWith(".." + Path.DirectorySeparatorChar, StringComparison.Ordinal);
    }

    private Task OpenAsync(string path)
    {
        path = Path.GetFullPath(path);
        if (IsInsideProject(path))
        {
            if (ProjectFile.IsMarkdownPath(path)) return OpenExplorerFileAsync(path);
            if (!_project!.IsMarkdown && Path.GetExtension(path).Equals(".tex", StringComparison.OrdinalIgnoreCase)) return OpenProjectEntryAsync(path);
        }
        return SwitchProjectAsync(path, false);
    }
    private async Task SwitchProjectAsync(string path, bool createNew)
    {
        if (_transitioning || _closing || _switchingEntryPreview) return;
        var openedMarkdown = false;
        _transitioning = true; foreach (var sourceEditor in Editors) sourceEditor.IsEnabled = false;
        try
        {
            FinishCaption(true);
            await _captionSave;
            await PauseWorkAsync();
            if (!await ConfirmLeaveAsync()) return;
            SaveReadingHistory();
            if (createNew) CreateEmptyDocument(path);
            var history = ProjectReadingStore.Load(path);
            var requested = path;
            if (ProjectFile.IsMarkdownPath(path) && history?.Entry is { } previous &&
                Path.GetDirectoryName(previous)?.Equals(Path.GetDirectoryName(path), StringComparison.OrdinalIgnoreCase) == true &&
                File.Exists(previous) && Path.GetExtension(previous).Equals(".tex", StringComparison.OrdinalIgnoreCase))
                path = previous;
            var project = await Task.Run(() => _projects.LoadAsync(path));
            var preparedIndex = new ProjectIndexCache();
            var iconOrder = await Task.Run(() =>
            {
                preparedIndex.Update(project.Files);
                return ProjectExplorerSettings.LoadSidebarOrder(project.Root);
            });
            _session++; _revision = 0; _pdfRevision = -1; _pdfGeneration++; _navigationRequest++;
            _followAwaitingSourceInteraction = false; _previewUserOwnsView = false;
            _externalChangePending = false; _assetChangePending = false;
            if (_aiStore is null || !_aiStore.Project.Equals(AI.AiStorage.DirectoryKey(project.MainPath), StringComparison.OrdinalIgnoreCase))
                await InitializeAiProjectAsync(project.MainPath);
            SetAiMarking(false);
            DisposeAdditionalPreviews();
            _pendingFollowSources.Clear(); _pendingFollowPreviews.Clear();
            _previewWarning = false; _project = project; _entryPreviews.Clear(); _restoredPreviewEntry = null; _activePreviewEntry = project.IsMarkdown ? null : project.MainPath; _changes.Clear(); _tabs.Clear(); _pdfPath = null; _previewProject = null; _previewInputs = null;
            // The XAML preview already exists even if the restored workspace has no PDF tab.
            if (!project.IsMarkdown) PreviewContainerForKey(TabWorkspace.PreviewKey);
            ResetDirectoryCatalog();
            RestoreSidebarOrder(iconOrder);
            _sidebarIndex = preparedIndex;
            ResetOutlineViews();
            foreach (var sourceEditor in Editors) sourceEditor.ClearSession(); Preview.Clear();
            CloseWelcomeSettings(); Workspace.Visibility = Visibility.Visible; Welcome.Visibility = Visibility.Collapsed;
            Title = project.Name + " — TeXeed";
            LogText.Text = ""; DiagnosticsList.ItemsSource = null; LogExpander.IsExpanded = false; HasCompileErrors = false;
            LogExpander.Visibility = LogToggle.Visibility = RightLogToggle.Visibility = project.IsMarkdown ? Visibility.Collapsed : Visibility.Visible;
            PdfStatus.Message = "等待首次编译";
            var main = project.Files.First(f => string.Equals(f.Path, project.MainPath, StringComparison.OrdinalIgnoreCase));
            ResetPreviewDocks(); _workspaceTabs.Reset(main.Path); _activeEditor = LeftEditor;
            if (project.IsMarkdown) _workspaceTabs.Close(TabWorkspace.PreviewKey, TabCloseRange.This);
            _pendingPreviewPosition = null;
            if (!await RestoreReadingHistoryAsync(history))
            { ActivateFile(main.Path); RefreshIndex(); }
            if (history?.Entry is { } last && !last.Equals(requested, StringComparison.OrdinalIgnoreCase))
            {
                if (!CurrentFiles().Any(f => f.Path.Equals(requested, StringComparison.OrdinalIgnoreCase)))
                {
                    var document = await AI.AiWorkspaceFiles.ReadAsync(project.Root, Path.GetRelativePath(project.Root, requested), CancellationToken.None);
                    _project = _project! with { Files = [.. _project.Files, document] };
                }
                ActivateFile(requested);
            }
            project = _project!;
            var previewProject = project.IsMarkdown ? null : project.IsolateEntryOutputs
                ? await LoadCompileEntryAsync(project, Path.GetRelativePath(project.Root, project.MainPath), CancellationToken.None) : project;
            var initialInputs = previewProject is null ? null : new CompileInputSnapshot(previewProject);
            _previewInputs = initialInputs;
            SetupWatcher();
            _settings = _settings with { RecentProjects = new[] { requested }.Concat(_settings.RecentProjects.Where(p => !string.Equals(Path.GetDirectoryName(p), project.Root, StringComparison.OrdinalIgnoreCase))).Take(10).ToArray() };
            PersistSettings(); UpdateRecent();
            if (previewProject is null || initialInputs is null)
            { openedMarkdown = true; Status($"已打开 {Path.GetFileName(project.MainPath)}"); return; }
            Status(project.Warnings.Count > 0 ? string.Join("；", project.Warnings) : $"已打开 {project.Name} · {project.Files.Count} 个文件");
            var cached = await _compiler.GetCachedPreviewAsync(previewProject, _settings);
            if (cached is not null)
            {
                try
                {
                    var cacheCurrent = cached.IsCurrent && await initialInputs.IsCurrentAsync(_projects);
                    var dependencyVersion = initialInputs.ChangeVersion;
                    if (cacheCurrent) PrepareSync(cached.PdfPath);
                    await LoadActivePreviewAsync(cached.PdfPath);
                    RestorePendingPreviewPosition();
                    _pdfPath = cached.PdfPath;
                    _previewProject = previewProject;
                    cacheCurrent &= dependencyVersion == initialInputs.ChangeVersion;
                    _pdfRevision = cacheCurrent ? _revision : -1;
                    Status(cacheCurrent ? "已加载本地编译缓存 · 无需重新编译"
                        : _settings.LivePreview ? "已恢复上次预览 · 正在后台更新…" : "已恢复上次预览 · 可手动编译更新");
                }
                catch (Exception ex) when (ex is IOException or InvalidOperationException or ArgumentException)
                { Preview.Clear(); Status("本地预览无法读取 · 等待编译更新"); }
            }
        }
        catch (Exception ex) { Error(ex); }
        finally
        {
            _transitioning = false; foreach (var sourceEditor in Editors) sourceEditor.IsEnabled = true;
            if (openedMarkdown && !_closing && _workspaceTabs.FocusedTab is { } source && TabWorkspace.IsSource(source))
                SourceEditor(_workspaceTabs.FocusedSide).TextArea.Focus();
            if (_restoredPreviewEntry is { } restored)
            {
                _restoredPreviewEntry = null;
                if (!await SelectEntryPreviewAsync(restored) && _workspaceTabs.Owner(TabWorkspace.PreviewKey) is { } previewSide)
                    _workspaceTabs.Select(previewSide, TabWorkspace.PreviewKey);
                RefreshTabs();
            }
            QueueExternalRefresh();
            if (_settings.LivePreview && _project != null && (HasCompileEdits || _pdfRevision != _revision)) ScheduleLiveBuild();
            else if (_pdfRevision == _revision && _pdfPath is not null) QueueFollowSync();
        }
    }
    private async Task PauseWorkAsync()
    {
        _indexTimer.Stop();
        _liveTimer.Stop(); _syncTimer.Stop(); _watchTimer.Stop();
        _scheduledBuildExplicit = false; _buildAgainExplicit = false;
        CancelForwardSync();
        _syncPreparationCancellation?.Cancel();
        _buildAgain = false; _buildEpoch++; _navigationRequest++; _compiler.Cancel();
        if (_compileTask is { } compilation) await compilation;
        // Finish any in-flight save before asking whether the remaining buffers should be discarded.
        await _saveGate.WaitAsync(); _saveGate.Release();
    }
    private void ActivateFile(string path) => ActivateFileCore(path, userInitiated: true);

    private void ActivateFileCore(string path, bool userInitiated)
    {
        var file = CurrentFiles().FirstOrDefault(f => f.Path.Equals(path, StringComparison.OrdinalIgnoreCase));
        if (file == null) return;
        if (!file.IsEditable) { Status("此文件是项目资源或不可编辑的编码：" + file.RelativePath); return; }
        if (userInitiated)
        {
            _previewUserOwnsView = false; _userNavigationSequence++;
            foreach (var panel in _aiPanels.Values) panel.SourceFileOpened(file);
        }
        _workspaceTabs.Open(path); _activeEditor = SourceEditor(_workspaceTabs.Owner(path)!.Value);
        RefreshTabs();
        QueueFollowSync();
    }
    private void UpdateCursorStatus()
    {
        foreach (var sourceEditor in Editors)
        {
            var format = ProjectFile.IsMarkdownPath(sourceEditor.CurrentFilePath) ? "Markdown"
                : Path.GetExtension(sourceEditor.CurrentFilePath ?? "").Equals(".bib", StringComparison.OrdinalIgnoreCase) ? "BibTeX" : "LaTeX";
            var location = sourceEditor.CurrentLocation;
            var status = ReferenceEquals(sourceEditor, LeftEditor) ? CursorStatus : ReferenceEquals(sourceEditor, RightEditor) ? RightCursorStatus : DockForEditor(sourceEditor).CursorStatus!;
            status.Text = location is null ? "未打开文件" : $"行 {location.Line}，列 {location.Column}  ·  {format}";
        }
    }
    private void RefreshTabs()
    {
        RefreshWorkspaceViews();
        RefreshCaption();
    }
    private void RefreshCaption()
    {
        Title = (_changes.Count > 0 ? "● " : "") + (_project?.Name ?? "") + " — TeXeed";
    }
    private void OnEdited()
    {
        if (_project == null || Editor.CurrentFilePath == null) return;
        var file = _project.Files.FirstOrDefault(f => f.Path.Equals(Editor.CurrentFilePath, StringComparison.OrdinalIgnoreCase));
        if (file == null) return;
        var wasDirty = _changes.ContainsKey(file.Path);
        var text = Editor.Text;
        var isDirty = text != file.Content;
        if (isDirty) _changes[file.Path] = text; else _changes.Remove(file.Path);
        var compileEdit = !_project.IsMarkdown && AffectsCompilation(file.Path);
        if (compileEdit)
        {
            _syncTimer.Stop(); CancelForwardSync(); _revision++;
            if (_scheduledBuildExplicit) ScheduleBuildAt(Environment.TickCount64, true);
            else { _liveTimer.Stop(); if (_settings.LivePreview) ScheduleLiveBuild(); }
        }
        if (compileEdit || wasDirty != isDirty) RefreshTabs();
        if (file.Kind != ProjectFileKind.Markdown || _sidebar == "search" || _sidebar == "outline")
        { _indexTimer.Stop(); _indexTimer.Start(); }
        if (_changes.Count == 0) QueueExternalRefresh();
        Status(_changes.Count == 0 ? "已保存" : ProjectFile.IsMarkdownPath(file.Path) || _project.IsMarkdown ? "已修改 · Ctrl+S 保存"
            : _settings.LivePreview ? "已修改 · 等待自动保存并编译…" : "已修改 · Ctrl+S 保存并编译");
    }

    private bool AffectsCompilation(string path) => !ProjectFile.IsMarkdownPath(path)
        || _project?.Files.Any(file => file.Kind == ProjectFileKind.Tex && file.Path.Equals(path, StringComparison.OrdinalIgnoreCase)) == true
        || _activeCompileInputs?.Contains(path) == true || _previewInputs?.Contains(path) == true
        || _entryPreviews.Values.Any(entry => entry.Inputs?.Contains(path) == true);
    private bool HasCompileEdits => _changes.Keys.Any(AffectsCompilation);

    private async Task<bool> SaveAsync(bool duringTransition = false, bool reportErrors = true, Func<string, bool>? includeFile = null)
    {
        if (_project == null || (_transitioning || _closing) && !duringTransition) return false;
        var session = _session;
        await _saveGate.WaitAsync();
        try
        {
            if (_project == null || session != _session || (_transitioning || _closing) && !duringTransition) return false;
            var original = _project;
            var snapshot = _changes.Where(change => includeFile is null || includeFile(change.Key))
                .ToDictionary(change => change.Key, change => change.Value, StringComparer.OrdinalIgnoreCase);
            if (_compileTask is { IsCompleted: false } compilation && snapshot.Keys.Any(AffectsCompilation))
            {
                // Do not change files underneath an engine still reading them.
                _buildEpoch++; _compiler.Cancel(); _buildAgain |= _settings.LivePreview;
                await compilation;
            }
            var updated = await _projects.SaveAsync(original, snapshot);
            if (session != _session) return false;
            foreach (var path in snapshot.Keys)
            {
                _previewInputs?.Observe(path);
                foreach (var entry in _entryPreviews.Values)
                    if (!ReferenceEquals(entry.Inputs, _previewInputs)) entry.Inputs?.Observe(path);
            }
            // The user may type, or undo back to the old baseline, while the disk write is awaited.
            var liveEdits = CurrentFiles().Where(f => snapshot.ContainsKey(f.Path) || _changes.ContainsKey(f.Path))
                .ToDictionary(f => f.Path, f => f.Content, StringComparer.OrdinalIgnoreCase);
            var externalChanges = updated.Files.Any(f => AffectsCompilation(f.Path) && !original.Files.Any(old => old.Path.Equals(f.Path, StringComparison.OrdinalIgnoreCase) &&
                (snapshot.TryGetValue(f.Path, out var saved) ? saved : old.Content) == f.Content));
            // A newly edited buffer keeps its original disk baseline, so an external edit
            // discovered during this save still produces a conflict on the next save.
            var baselines = updated.Files.Select(f =>
            {
                var old = original.Files.FirstOrDefault(previous => previous.Path.Equals(f.Path, StringComparison.OrdinalIgnoreCase));
                return old != null && liveEdits.ContainsKey(f.Path)
                    ? old with { Content = snapshot.TryGetValue(f.Path, out var saved) ? saved : old.Content }
                    : f;
            });
            var retained = _project!.Files.Where(f => !updated.Files.Any(next => next.Path.Equals(f.Path, StringComparison.OrdinalIgnoreCase)) &&
                (_tabs.Contains(f.Path, StringComparer.OrdinalIgnoreCase) || liveEdits.ContainsKey(f.Path)))
                .Select(f => snapshot.TryGetValue(f.Path, out var saved) ? f with { Content = saved } : f);
            _project = updated with { ConfiguredName = _project?.ConfiguredName, Files = baselines.Concat(retained).ToArray(), IsolateEntryOutputs = original.IsolateEntryOutputs };
            _changes.Clear();
            foreach (var file in _project.Files)
            {
                if (liveEdits.TryGetValue(file.Path, out var text) && text != file.Content) _changes[file.Path] = text;
            }
            if (externalChanges) _revision++;
            RefreshTabs(); RefreshIndex(); Status(_changes.Count == 0 ? "所有修改已保存" : "保存完成 · 仍有更新的未保存修改"); return true;
        }
        catch (Exception ex) { _liveTimer.Stop(); _scheduledBuildExplicit = false; if (!reportErrors) throw; Error(ex); return false; }
        finally { _saveGate.Release(); QueueExternalRefresh(); }
    }
    private void ScheduleBuildAt(long dueAt, bool explicitRequest)
    {
        _liveTimer.Stop();
        _liveBuildDueAt = dueAt; _scheduledBuildExplicit = explicitRequest;
        _liveTimer.Interval = TimeSpan.FromMilliseconds(Math.Max(1, dueAt - Environment.TickCount64));
        _liveTimer.Start();
    }

    private void ScheduleLiveBuild()
    {
        // An explicit save/build already waiting to run must not become another
        // automatic debounce when the user types or changes settings meanwhile.
        if (_scheduledBuildExplicit || _project is null or { IsMarkdown: true }) return;
        ScheduleBuildAt(Environment.TickCount64 + _settings.DebounceMs, false);
    }

    private bool ActiveBuildNeedsReplacement => _revision != _activeBuildRevision || _buildEpoch != _activeBuildEpoch ||
        _activeBuildSettings is { } active && (active.Engine != _settings.Engine || active.EnginePath != _settings.EnginePath);

    private async Task BuildAsync(bool explicitRequest = true, CancellationToken cancellationToken = default, bool reportErrors = true, string? entryFile = null)
    {
        if (_aiShellRunning) { Status("AI 命令正在执行，结束后可编译。"); return; }
        if (_project == null || _transitioning || _closing || _switchingEntryPreview) return;
        if (_project.IsMarkdown) { if (explicitRequest) Status("Markdown 文档在编辑区实时排版。"); return; }
        if (!explicitRequest && !_settings.LivePreview) return;
        if (_building)
        {
            if (ActiveBuildNeedsReplacement) { _buildAgain = true; _buildAgainExplicit |= explicitRequest; }
            return;
        }
        if (entryFile is not null)
        {
            var requested = string.IsNullOrWhiteSpace(entryFile) ? _project.MainPath : ValidateAiPath(_project.Root, entryFile);
            if (!string.Equals(requested, _activePreviewEntry, StringComparison.OrdinalIgnoreCase))
            {
                await OpenProjectEntryAsync(requested, false, true, true);
                if (_project is null || !string.Equals(requested, _activePreviewEntry, StringComparison.OrdinalIgnoreCase)) return;
            }
        }
        _building = true; _buildAgain = false; var session = _session; var epoch = _buildEpoch;
        _buildAgainExplicit = false; _scheduledBuildExplicit = false;
        _activeBuildRevision = _revision; _activeBuildEpoch = epoch; _activeBuildSettings = _settings;
        _liveTimer.Stop(); CancelBuildMenuItem.IsEnabled = true;
        try
        {
            cancellationToken.ThrowIfCancellationRequested();
            if (!await SaveAsync(reportErrors: reportErrors, includeFile: AffectsCompilation)
                || session != _session || epoch != _buildEpoch || _project == null || _transitioning || _closing) return;
            cancellationToken.ThrowIfCancellationRequested();
            if (HasCompileEdits) { _buildAgain = true; _buildAgainExplicit |= explicitRequest; return; }
            var revision = _revision; var project = _project;
            var chosenEntry = entryFile ?? (_activePreviewEntry is not null && !string.Equals(_activePreviewEntry, project.MainPath, StringComparison.OrdinalIgnoreCase)
                ? Path.GetRelativePath(project.Root, _activePreviewEntry) : null);
            if (project.IsolateEntryOutputs && string.IsNullOrWhiteSpace(chosenEntry)) chosenEntry = Path.GetRelativePath(project.Root, project.MainPath);
            project = await LoadCompileEntryAsync(project, chosenEntry, cancellationToken);
            if (_project.IsolateEntryOutputs) project = project with { IsolateEntryOutputs = true };
            if (session != _session || epoch != _buildEpoch || _transitioning || _closing) return;
            if (revision != _revision || HasCompileEdits) { _buildAgain = true; _buildAgainExplicit |= explicitRequest; return; }
            _lastCompileEntryPath = project.MainPath; _lastCompileRevision = revision; _lastCompileBuildEpoch = epoch;
            _lastCompilePreviewPublished = false; _lastCompileDependenciesCurrent = false;
            var inputs = new CompileInputSnapshot(project); _activeCompileInputs = inputs;
            _activeBuildRevision = revision; _activeBuildSettings = _settings;
            if (!explicitRequest)
            {
                var cached = await _compiler.GetCachedPreviewAsync(project, _settings);
                if (revision != _revision || HasCompileEdits) { _buildAgain = true; return; }
                if (cached is { IsCurrent: true } && await inputs.IsCurrentAsync(_projects, cancellationToken))
                {
                    var dependencyVersion = inputs.ChangeVersion;
                    if (_pdfPath != cached.PdfPath) { _pdfGeneration++; await LoadActivePreviewAsync(cached.PdfPath); RestorePendingPreviewPosition(); }
                    if (session != _session || epoch != _buildEpoch || _transitioning || _closing) return;
                    var cacheCurrent = dependencyVersion == inputs.ChangeVersion && revision == _revision && !HasCompileEdits;
                    _pdfPath = cached.PdfPath; _pdfRevision = cacheCurrent ? revision : -1; _previewProject = project; _previewInputs = inputs;
                    if (cacheCurrent && HasCompileErrors)
                    {
                        LogText.Clear(); DiagnosticsList.ItemsSource = null; HasCompileErrors = false;
                        LogExpander.Header = "编译输出";
                    }
                    _previewWarning = !cacheCurrent; RefreshTabs();
                    Status(cacheCurrent ? "已复用本地编译缓存" : "预览载入期间依赖已修改 · 请重新编译");
                    if (cacheCurrent) QueueFollowSync();
                    return;
                }
            }
            Status("正在排版，仍可继续编辑…");
            _compileTask = _compiler.CompileAsync(project, _settings, cancellationToken);
            var result = await _compileTask;
            _lastCompileResult = result;
            if (session != _session || epoch != _buildEpoch || _transitioning || _closing) return;
            // The engine recorder also covers macro-driven inputs absent from the
            // static graph. An unavailable check is not evidence of stale input.
            _lastCompileDependenciesCurrent = result.InputsCurrent != false && await inputs.IsCurrentAsync(_projects, cancellationToken);
            if (session != _session || epoch != _buildEpoch || _transitioning || _closing) return;
            LogText.Text = result.Log; DiagnosticsList.ItemsSource = result.Diagnostics;
            HasCompileErrors = !result.Success || result.Diagnostics.Any(diagnostic => !diagnostic.IsWarning);
            var entryLabel = Path.GetRelativePath(project.Root, project.MainPath);
            LogExpander.Header = result.Success ? $"编译输出 · {entryLabel} · {result.Duration.TotalSeconds:F1}s · {result.Engine}" : $"编译输出 · {entryLabel} · 需要处理的问题";
            if (result.Success && result.PdfPath != null && revision == _revision && !HasCompileEdits && _lastCompileDependenciesCurrent)
            {
                var dependencyVersion = inputs.ChangeVersion;
                _pdfGeneration++; _pdfRevision = -1;
                PrepareSync(result.PdfPath);
                await LoadActivePreviewAsync(result.PdfPath);
                RestorePendingPreviewPosition();
                if (session != _session || epoch != _buildEpoch || _transitioning || _closing) return;
                _lastCompileDependenciesCurrent &= dependencyVersion == inputs.ChangeVersion;
                _pdfPath = result.PdfPath; _pdfRevision = _lastCompileDependenciesCurrent ? revision : -1; _previewProject = project; _previewInputs = inputs;
                _lastCompilePreviewPublished = revision == _revision && !HasCompileEdits && _lastCompileDependenciesCurrent;
                Status(_lastCompilePreviewPublished ? $"编译成功 · {entryLabel} · {result.Engine} · {result.Duration.TotalSeconds:F1}s" + (!result.SynctexAvailable ? " · 未生成 SyncTeX 定位信息" : "") : "预览载入期间源码已修改 · 结果已过期，请重新编译");
                if (revision == _revision) QueueFollowSync();
            }
            else
            {
                Status(result.Success ? "编译期间源码已修改 · 结果已过期，已保留上次预览" : "编译未完成 · 已保留上次预览，请查看编译输出");
            }
            _previewWarning = _pdfPath is not null && !_lastCompilePreviewPublished;
            RefreshTabs();
            if (_settings.LivePreview && revision != _revision) _buildAgain = true;
        }
        catch (OperationCanceledException) { MarkCachedPreview(); if (!reportErrors) throw; if (session == _session && epoch == _buildEpoch && !_transitioning && !_closing) Status("编译已取消"); }
        catch (Exception ex) { MarkCachedPreview(); if (!reportErrors) throw; if (session == _session && epoch == _buildEpoch && !_transitioning && !_closing) Error(ex); }
        finally
        {
            var again = _buildAgain && ActiveBuildNeedsReplacement;
            var explicitAgain = _buildAgainExplicit;
            _buildAgain = false; _buildAgainExplicit = false; _activeBuildRevision = -1; _activeBuildSettings = null;
            _compileTask = null; _activeCompileInputs = null; _building = false; CancelBuildMenuItem.IsEnabled = false;
            await CompleteQueuedBuildPreviewAsync();
            if (again && !_closing && !_transitioning && (explicitAgain || _settings.LivePreview))
                ScheduleBuildAt(explicitAgain ? Environment.TickCount64 : _liveBuildDueAt, explicitAgain);
            QueueExternalRefresh();
        }
        void MarkCachedPreview()
        {
            if (session != _session || epoch != _buildEpoch || _transitioning || _closing) return;
            _previewWarning = _pdfPath is not null; RefreshTabs();
        }
    }
    private void CancelForwardSync() => _forwardSyncCancellation?.Cancel();
    private void PrepareSync(string pdfPath)
    {
        _syncPreparationCancellation?.Cancel();
        _syncPreparationCancellation?.Dispose();
        _syncPreparationCancellation = new CancellationTokenSource();
        _ = _sync.PrepareAsync(pdfPath, _syncPreparationCancellation.Token);
    }

    private void CancelPendingNavigation()
    {
        _navigationRequest++; _syncTimer.Stop(); CancelForwardSync(); CancelBidirectionalQuery();
    }

    private SourceLocation? AutomaticSyncLocation => !Editor.IsVisible ? null : _settings.FollowMode switch
    {
        PreviewFollowMode.Cursor => Editor.CurrentLocation,
        PreviewFollowMode.Viewport => Editor.ViewportFollowLocation,
        _ => null
    };

    private void QueueFollowSync()
    {
        if (BidirectionalFollow) return;
        if (_inverseNavigationOwner != 0 || _followAwaitingSourceInteraction || _previewUserOwnsView) return;
        _navigationRequest++;
        CancelForwardSync();
        if (_settings.FollowMode == PreviewFollowMode.None || _transitioning || _closing ||
            ProjectFile.IsMarkdownPath(Editor.CurrentFilePath)) { _syncTimer.Stop(); return; }
        // Throttle updates without waiting for a long scroll/key gesture to finish.
        if (!_syncTimer.IsEnabled) _syncTimer.Start();
    }

    private async Task ForwardAsync(bool explicitRequest)
    {
        if (_transitioning || _closing) return;
        if (ProjectFile.IsMarkdownPath(Editor.CurrentFilePath))
        { if (explicitRequest) Status("Markdown 文档在编辑区实时排版。"); return; }
        if (explicitRequest)
        {
            CancelBidirectionalQuery(); _pendingFollowPreviews.Remove(Preview);
            _pendingPreviewPosition = null; _followAwaitingSourceInteraction = false; _previewUserOwnsView = false; _userNavigationSequence++;
        }
        if (_building || _externalChangePending) return;
        if (!explicitRequest && (_settings.FollowMode == PreviewFollowMode.None || _inverseNavigationOwner != 0 || _followAwaitingSourceInteraction || _previewUserOwnsView)) return;
        _syncTimer.Stop();
        var mode = _settings.FollowMode;
        var location = explicitRequest ? Editor.CurrentLocation : AutomaticSyncLocation;
        if (_project == null || _pdfPath == null || location == null) { if (explicitRequest) Status("请先成功编译文档，再定位 PDF。"); return; }
        if (_pdfRevision != _revision) { if (explicitRequest) Status("源码已修改，请编译后再定位 PDF。"); return; }
        var session = _session; var revision = _revision;
        var generation = _pdfGeneration; var request = ++_navigationRequest;
        CancelForwardSync();
        using var cancellation = new CancellationTokenSource();
        _forwardSyncCancellation = cancellation;
        try
        {
            var point = !explicitRequest
                ? await _sync.ForwardViewportAsync(_previewProject ?? _project, _pdfPath, location, _settings, cancellation.Token)
                : await _sync.ForwardAsync(_previewProject ?? _project, _pdfPath, location, _settings, cancellation.Token);
            if (session != _session || request != _navigationRequest || revision != _revision || generation != _pdfGeneration ||
                _pdfRevision != revision || _building || _transitioning || _closing || _externalChangePending ||
                (explicitRequest ? Editor.CurrentLocation : AutomaticSyncLocation) != location ||
                !explicitRequest && (_settings.FollowMode != mode || _inverseNavigationOwner != 0 || _previewUserOwnsView)) return;
            if (point != null)
            {
                if (explicitRequest) _followAwaitingSourceInteraction = false;
                Preview.ShowLocation(point, highlight: explicitRequest,
                    viewportFraction: explicitRequest && mode != PreviewFollowMode.Cursor ? .35 : .5,
                    centerBounds: mode == PreviewFollowMode.Cursor,
                    pageStart: !explicitRequest && mode == PreviewFollowMode.Viewport && Editor.VerticalOffset <= .01);
            }
            else if (explicitRequest) Status("此处没有对应的 PDF 位置；请检查 SyncTeX 设置。");
        }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested) { }
        catch (Exception ex) { if (explicitRequest && session == _session && request == _navigationRequest && !_closing && !_transitioning) Status("定位失败：" + ex.Message); }
        finally { if (ReferenceEquals(_forwardSyncCancellation, cancellation)) _forwardSyncCancellation = null; }
    }
    private async Task InverseAsync(PdfLocation point)
    {
        if (_project == null || _pdfPath == null || _transitioning || _closing || _building || _externalChangePending) return;
        if (_pdfRevision != _revision) { Status("源码已修改，请编译后再进行反向定位。"); return; }
        _syncTimer.Stop(); CancelForwardSync(); CancelBidirectionalQuery();
        var session = _session; var revision = _revision; var generation = _pdfGeneration; var request = ++_navigationRequest;
        _inverseQueryOwner = request;
        var originalLocation = Editor.CurrentLocation;
        var originalViewport = Editor.ViewportLocation;
        try
        {
            var source = await _sync.InverseAsync(_previewProject ?? _project, _pdfPath, point, _settings);
            if (session != _session || request != _navigationRequest || revision != _revision || generation != _pdfGeneration ||
                _pdfRevision != revision || _building || _transitioning || _closing || _externalChangePending ||
                Editor.CurrentLocation != originalLocation || Editor.ViewportLocation != originalViewport) return;
            if (source == null) { Status("未找到对应源码，请检查 SyncTeX 设置。"); return; }
            if (!CurrentFiles().Any(f => f.IsEditable && f.Path.Equals(source.Path, StringComparison.OrdinalIgnoreCase)) && !await ImportPreviewSourceAsync(source))
            { Status("定位来源不属于当前预览依赖，或文件已改变；请重新编译后再定位。"); return; }
            if (session != _session || request != _navigationRequest || revision != _revision || generation != _pdfGeneration || _transitioning || _closing) return;
            _pendingPreviewPosition = null;
            _followAwaitingSourceInteraction = false;
            _inverseNavigationOwner = request;
            _pendingFollowSources.Remove(source.Path);
            ActivateFile(source.Path); Editor.NavigateTo(source); _syncTimer.Stop();
            // AvalonEdit restores scroll positions during layout; suppress those deferred
            // viewport events too, otherwise inverse navigation would pull the PDF back.
            await Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ContextIdle);
            Status($"已定位到 {Path.GetFileName(source.Path)}:{source.Line}");
        }
        catch (Exception ex) { if (session == _session && request == _navigationRequest && !_closing && !_transitioning) Status("定位失败：" + ex.Message); }
        finally
        {
            if (_inverseNavigationOwner == request) _inverseNavigationOwner = 0;
            if (_inverseQueryOwner == request) _inverseQueryOwner = 0;
        }
    }
    private void RefreshIndex()
    {
        if (_project == null) return;
        var files = CurrentFiles().ToArray();
        var projectIndex = _sidebarIndex.Update(files);
        var index = WithMarkdownOutline(projectIndex, files);
        foreach (var sourceEditor in Editors) sourceEditor.SetProjectFiles(files);
        SidebarTitle.ContextMenu = _sidebar == "files" ? ExplorerFileMenu(_project.Root, directory: true) : null;
        SidebarTitle.ToolTip = (_sidebar == "files" ? _project.Root + "\n" : "") + $"{files.Length} 个依赖文件 · {index.Labels.Count} 个标签\n{index.Citations.Count} 条参考文献";
        if (_project.Warnings.Count > 0) SidebarTitle.ToolTip += "\n" + string.Join(Environment.NewLine, _project.Warnings);
        FileTree.Visibility = _sidebar == "files" ? Visibility.Visible : Visibility.Collapsed;
        FileExplorer.Visibility = FileTree.Visibility;
        BookmarkTree.Visibility = _sidebar == "bookmarks" ? Visibility.Visible : Visibility.Collapsed;
        BookmarkSearchPanel.Visibility = _sidebar == "bookmarks" ? Visibility.Visible : Visibility.Collapsed;
        RefreshBookmarks(projectIndex);
        ShowOutline(index, _project.MainPath);
        ActiveOutline.MarkCaret(Editor.CurrentLocation);
        ActiveOutline.HighlightViewport(Editor.VisibleSourceRange);
        IndexList.Visibility = _sidebar is "files" or "outline" or "bookmarks" ? Visibility.Collapsed : Visibility.Visible;
        SearchBox.Visibility = _sidebar is "search" or "labels" ? Visibility.Visible : Visibility.Collapsed;
        FileSearchPanel.Visibility = _sidebar == "files" ? Visibility.Visible : Visibility.Collapsed;
        SidebarTreeActions.Visibility = _sidebar is "outline" or "files" or "bookmarks" ? Visibility.Visible : Visibility.Collapsed;
        SidebarTitle.Text = _sidebar switch { "files" => new DirectoryInfo(_project.Root).Name, "search" => "全文搜索", "bookmarks" => "书签", "labels" => "标签与引用", "todos" => "待办事项", _ => "文档大纲" };
        if (_sidebar == "files") { BuildFileTree(files); return; }
        if (_sidebar == "bookmarks") { UpdateBookmarkEmptyState(); return; }
        if (_sidebar == "outline")
        {
            EmptyIndex.Text = "添加章节标题后，大纲会显示在这里";
            EmptyIndex.Visibility = index.Outline.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
            return;
        }
        var entries = _sidebar switch
        {
            "search" => string.IsNullOrWhiteSpace(SearchBox.Text) ? [] : LatexIndexer.Search(files, SearchBox.Text),
            "labels" => index.Labels.Where(e => e.Title.Contains(SearchBox.Text, StringComparison.OrdinalIgnoreCase) || e.Detail.Contains(SearchBox.Text, StringComparison.OrdinalIgnoreCase)).ToArray(),
            "todos" => index.Todos,
            _ => Array.Empty<IndexEntry>()
        };
        IndexList.ItemsSource = entries;
        EmptyIndex.Text = _sidebar == "search" && string.IsNullOrWhiteSpace(SearchBox.Text) ? "输入文字，在整个项目中查找" : "暂无条目";
        EmptyIndex.Visibility = entries.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
    }
    private void SetupWatcher()
    {
        _watcher?.Dispose(); if (_project == null) return;
        var session = _session; var root = _project.Root; var markdownWorkspace = _project.IsMarkdown;
        var watcher = new FileSystemWatcher(root) { IncludeSubdirectories = true, NotifyFilter = NotifyFilters.LastWrite | NotifyFilters.FileName | NotifyFilters.DirectoryName | NotifyFilters.Size };
        _watcher = watcher;
        watcher.Created += (_, e) => QueueDirectoryCatalogChange(e.FullPath, session, watcher);
        watcher.Deleted += (_, e) => QueueDirectoryCatalogChange(e.FullPath, session, watcher);
        watcher.Renamed += (_, e) => { QueueDirectoryCatalogChange(e.OldFullPath, session, watcher); QueueDirectoryCatalogChange(e.FullPath, session, watcher); };
        void Changed(string path)
        {
            if (Dispatcher.HasShutdownStarted || !IsWatchedCompileLocation(root, path)) return;
            var potentialInput = !markdownWorkspace && IsPotentialCompileInput(root, path);
            var source = TeXeed.App.AI.AiWorkspaceFiles.IsSource(path);
            Dispatcher.BeginInvoke(() =>
            {
                if (session != _session || !ReferenceEquals(watcher, _watcher) || _closing) return;
                // A checked-in .bbl or other normally generated suffix can be an
                // explicit source dependency. Inspect UI-owned snapshots here.
                if (!potentialInput && _activeCompileInputs?.Contains(path) != true && _previewInputs?.Contains(path) != true &&
                    !_entryPreviews.Values.Any(entry => entry.Inputs?.Contains(path) == true) &&
                    _project?.Files.Any(f => f.Path.Equals(path, StringComparison.OrdinalIgnoreCase)) != true) return;
                _activeCompileInputs?.Observe(path);
                if (!ReferenceEquals(_activeCompileInputs, _previewInputs)) _previewInputs?.Observe(path);
                foreach (var entry in _entryPreviews.Values)
                    if (!ReferenceEquals(entry.Inputs, _activeCompileInputs) && !ReferenceEquals(entry.Inputs, _previewInputs)) entry.Inputs?.Observe(path);
                var editableMarkdown = ProjectFile.IsMarkdownPath(path) &&
                    _project?.Files.Any(file => file.IsEditable && file.Path.Equals(path, StringComparison.OrdinalIgnoreCase)) == true;
                _externalChangePending = true; _assetChangePending |= !source && !editableMarkdown;
                QueueExternalRefresh();
            });
        }
        watcher.Changed += (_, e) => Changed(e.FullPath); watcher.Created += (_, e) => Changed(e.FullPath); watcher.Deleted += (_, e) => Changed(e.FullPath);
        watcher.Renamed += (_, e) => { Changed(e.OldFullPath); Changed(e.FullPath); };
        watcher.Error += (_, _) =>
        {
            if (!Dispatcher.HasShutdownStarted) Dispatcher.BeginInvoke(() =>
            {
                if (session != _session || !ReferenceEquals(watcher, _watcher) || _closing) return;
                InvalidateCompileInputTracking();
                InvalidateDirectoryCatalog();
            });
        };
        watcher.EnableRaisingEvents = true;
    }
    private void QueueExternalRefresh()
    {
        if (!_externalChangePending || _transitioning || _closing || _building || _aiShellRunning || _refreshing || _saveGate.CurrentCount == 0) return;
        _watchTimer.Stop(); _watchTimer.Start();
    }
    private async Task ReloadExternalAsync()
    {
        if (_project == null || !_externalChangePending || _refreshing || _building || _aiShellRunning || _transitioning || _closing || _saveGate.CurrentCount == 0) return;
        if (_changes.Count != 0) { Status("检测到外部修改；保存时会检查冲突。可通过“重新加载项目”读取磁盘版本。"); return; }
        _refreshing = true; var session = _session;
        await _saveGate.WaitAsync();
        try
        {
            if (session != _session || _project == null || _transitioning || _closing || _changes.Count > 0) return;
            var assetChanged = _assetChangePending;
            _externalChangePending = false; _assetChangePending = false;
            var updated = await _projects.LoadAsync(_project.MainPath);
            var previewCurrent = _previewInputs is null || await _previewInputs.IsCurrentAsync(_projects);
            if (session != _session || _transitioning || _closing || _changes.Count > 0)
            { if (session == _session) { _externalChangePending = true; _assetChangePending |= assetChanged; } return; }
            // Keep detached tabs in this editing session. Their saved baseline remains
            // available for conflict detection if the now-unreferenced file changes on disk.
            var snapshot = _project;
            var detached = new List<ProjectFile>();
            foreach (var file in snapshot.Files.Where(f => _tabs.Contains(f.Path, StringComparer.OrdinalIgnoreCase) &&
                !updated.Files.Any(next => next.Path.Equals(f.Path, StringComparison.OrdinalIgnoreCase))))
            {
                if (!File.Exists(file.Path)) continue;
                // Detached editor tabs must also see changes made by shell commands.
                try { detached.Add(await TeXeed.App.AI.AiWorkspaceFiles.ReadAsync(snapshot.Root, file.RelativePath, CancellationToken.None)); }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidOperationException) { detached.Add(file); }
            }
            // Opening a new file while detached tabs are being read replaces
            // the project. Its absence from this scan is not a deletion.
            if (session != _session || _transitioning || _closing || _changes.Count > 0 ||
                !ReferenceEquals(snapshot, _project))
            {
                if (session == _session) { _externalChangePending = true; _assetChangePending |= assetChanged; }
                return;
            }
            updated = updated with { Files = updated.Files.Concat(detached).ToArray(), IsolateEntryOutputs = snapshot.IsolateEntryOutputs };
            var changed = assetChanged || updated.Files.Count != _project.Files.Count || updated.Files.Any(f => !_project.Files.Any(old => old.Path == f.Path && old.Content == f.Content));
            _project = updated;
            if (!previewCurrent)
            {
                _pdfRevision = -1; CancelForwardSync(); _syncTimer.Stop();
                Status("预览依赖已修改 · 请重新编译");
            }
            if (!changed)
            {
                return;
            }
            _revision++;
            foreach (var path in _workspaceTabs.Sources.Where(p => !updated.Files.Any(f => f.Path.Equals(p, StringComparison.OrdinalIgnoreCase))).ToArray())
                CloseTabs(path, TabCloseScope.This);
            if (_tabs.Count > 0) ActivateFileCore(updated.Files.Any(f => f.Path == Editor.CurrentFilePath) ? Editor.CurrentFilePath! : _tabs[0], userInitiated: false);
            RefreshIndex(); Status("已同步外部文件修改");
            if (_settings.LivePreview) ScheduleLiveBuild();
        }
        catch (Exception ex) { if (session == _session && !_transitioning && !_closing) Status("重新读取失败：" + ex.Message); }
        finally { _refreshing = false; _saveGate.Release(); if (_changes.Count == 0) QueueExternalRefresh(); }
    }
    private async void Open_Click(object sender, RoutedEventArgs e)
    {
        if (_transitioning || _closing) return;
        var dialog = new OpenFileDialog { Title = "打开文档", Filter = "支持的文档 (*.tex;*.md;*.markdown)|*.tex;*.md;*.markdown|LaTeX 文档 (*.tex)|*.tex|Markdown 文档 (*.md;*.markdown)|*.md;*.markdown", CheckFileExists = true };
        if (dialog.ShowDialog(this) == true) await OpenAsync(dialog.FileName);
    }
    private Task OpenSeparateProjectAsync(string path) =>
        _project is not null && _project.Root.Equals(Path.GetDirectoryName(Path.GetFullPath(path)), StringComparison.OrdinalIgnoreCase)
            ? OpenAsync(path) : SwitchProjectAsync(path, false);
    private async void OpenSeparateProject_Click(object sender, RoutedEventArgs e)
    {
        if (_transitioning || _closing) return;
        var dialog = new OpenFileDialog { Title = "作为独立项目打开", Filter = "支持的文档 (*.tex;*.md;*.markdown)|*.tex;*.md;*.markdown", CheckFileExists = true };
        if (dialog.ShowDialog(this) == true) await OpenSeparateProjectAsync(dialog.FileName);
    }
    private async void New_Click(object sender, RoutedEventArgs e)
    {
        if (_transitioning || _closing) return;
        var dialog = new SaveFileDialog { Title = "新建文档", Filter = "LaTeX 文档 (*.tex)|*.tex|Markdown 文档 (*.md)|*.md", FileName = "main", InitialDirectory = _project?.Root ?? "", OverwritePrompt = false };
        if (dialog.ShowDialog(this) != true) return;
        await CreateDocumentAsync(dialog.FileName);
    }

    private static void CreateEmptyDocument(string path)
    {
        using var stream = new FileStream(path, FileMode.CreateNew, FileAccess.Write);
        if (!ProjectFile.IsMarkdownPath(path)) stream.Write(System.Text.Encoding.UTF8.GetBytes(NewDocument));
    }

    private async Task CreateDocumentAsync(string path)
    {
        if (_transitioning || _closing || _switchingEntryPreview) return;
        path = Path.GetFullPath(path);
        if (File.Exists(path)) { await OpenAsync(path); Status("文件已存在，已保留原内容。"); return; }
        if (_project is null || !IsInsideProject(path) ||
            (!ProjectFile.IsMarkdownPath(path) && _project.IsMarkdown))
        {
            await SwitchProjectAsync(path, true);
            return;
        }
        try
        {
            CreateEmptyDocument(path);
            await OpenAsync(path);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { Error(ex); }
    }

    private async void Save_Click(object sender, RoutedEventArgs e) => await SaveCurrentDocumentAsync();

    private async Task SaveCurrentDocumentAsync()
    {
        if (_project is null) return;
        var path = Editors.FirstOrDefault(editor => editor.IsKeyboardFocusWithin)?.CurrentFilePath;
        if (path is null)
            path = _workspaceTabs.FocusedTab is { } focused && TabWorkspace.IsSource(focused)
                ? focused : Editor.IsVisible ? Editor.CurrentFilePath : null;
        if (path is not null && (_project.IsMarkdown || ProjectFile.IsMarkdownPath(path)))
            await SaveAsync(includeFile: candidate => candidate.Equals(path, StringComparison.OrdinalIgnoreCase));
        else if (!_project.IsMarkdown) await BuildAsync();
    }
    private async void Build_Click(object sender, RoutedEventArgs e) => await BuildAsync();
    private void Cancel_Click(object sender, RoutedEventArgs e) { _buildEpoch++; _buildAgain = false; _buildAgainExplicit = false; _scheduledBuildExplicit = false; _liveTimer.Stop(); _compiler.Cancel(); Status("编译已取消"); }
    private async void Sync_Click(object sender, RoutedEventArgs e) => await ForwardAsync(true);
    private async void Refresh_Click(object sender, RoutedEventArgs e) { if (_project != null) await SwitchProjectAsync(_project.MainPath, false); }
    private void Exit_Click(object sender, RoutedEventArgs e) => Close();
    private void Live_Click(object sender, RoutedEventArgs e)
    {
        _settings = _settings with { LivePreview = LiveMenuItem.IsChecked }; PersistSettings(); _liveTimer.Stop();
        if (!_settings.LivePreview) _buildAgain = _buildAgainExplicit;
        if (_scheduledBuildExplicit) ScheduleBuildAt(Environment.TickCount64, true);
        else if (_settings.LivePreview && _project != null) ScheduleLiveBuild();
    }
    private void SidebarMode_Click(object sender, RoutedEventArgs e)
    {
        if (_closing || _allowClose) return;
        var mode = (string)((Button)sender).Tag;
        if (_workspaceExpanded && _sidebar == mode) { ToggleWorkspace(); ((Button)sender).Focus(); return; }
        if (!_workspaceExpanded) ToggleWorkspace();
        if (_sidebar != mode) { _sidebar = mode; RefreshIndex(); }
        if (_sidebar == "files" && _catalogDirty) InvalidateDirectoryCatalog();
        UpdateWorkspaceIcons();
        if (_sidebar == "search") SearchBox.Focus();
        else WorkspaceIconBar.Children.OfType<Button>().First(button => Equals(button.Tag, mode)).Focus();
    }

    private void UpdateWorkspaceIcons()
    {
        foreach (var button in WorkspaceIconBar.Children.OfType<Button>())
            System.Windows.Controls.Primitives.Selector.SetIsSelected(button, _workspaceExpanded && Equals(button.Tag, _sidebar));
    }
    private void Search_Changed(object sender, TextChangedEventArgs e) { if (IsInitialized && _project != null) RefreshIndex(); }
    private void FileTree_Selected(object sender, RoutedPropertyChangedEventArgs<object> e) { if (!_buildingFileTree && e.NewValue is TreeViewItem { Tag: string path }) OpenExplorerFile(path); }
    private async void Outline_NavigateRequested(object? sender, SourceLocation location)
    {
        _pendingPreviewPosition = null; _followAwaitingSourceInteraction = false;
        if (await TryNavigateOutlinePreviewAsync(location)) return;
        ActivateFile(location.Path);
        if (BidirectionalFollow) StartSourceFollow(Editor);
        Editor.NavigateTo(location, center: true);
        if (BidirectionalFollow) QueueBidirectionalSource(Editor, caret: true);
        // A repeated click can leave the caret/viewport unchanged. It must still
        // resynchronize after the user has manually moved the PDF preview.
        QueueFollowSync();
    }
    private void Index_Selected(object sender, SelectionChangedEventArgs e)
    {
        if (IndexList.SelectedItem is not IndexEntry item) return;
        _pendingPreviewPosition = null; _followAwaitingSourceInteraction = false;
        ActivateFile(item.Path); Editor.NavigateTo(new SourceLocation(item.Path, item.Line)); IndexList.SelectedItem = null;
    }
    private void Diagnostic_Selected(object sender, SelectionChangedEventArgs e)
    {
        if (DiagnosticsList.SelectedItem is not Diagnostic item) return;
        _pendingPreviewPosition = null; _followAwaitingSourceInteraction = false;
        ActivateFile(item.Path); Editor.NavigateTo(new SourceLocation(item.Path, Math.Max(1, item.Line))); DiagnosticsList.SelectedItem = null;
    }
    private void EditorCommand_Click(object sender, RoutedEventArgs e) { if (!_transitioning && !_closing) Editor.ExecuteCommand((string)((MenuItem)sender).Tag); }
    private void ZoomOut_Click(object sender, RoutedEventArgs e) => SetManualZoom(Preview.Zoom / 1.15);
    private void ZoomIn_Click(object sender, RoutedEventArgs e) => SetManualZoom(Preview.Zoom * 1.15);
    private void Export_Click(object sender, RoutedEventArgs e)
    {
        if (_pdfPath == null || !File.Exists(_pdfPath)) { Status("请先编译成功，再导出 PDF。"); return; }
        var dialog = new SaveFileDialog { Title = "导出 PDF", Filter = "PDF 文档 (*.pdf)|*.pdf", FileName = _project?.Name + ".pdf", InitialDirectory = _project?.Root };
        if (dialog.ShowDialog(this) != true) return;
        try { if (!Path.GetFullPath(dialog.FileName).Equals(Path.GetFullPath(_pdfPath), StringComparison.OrdinalIgnoreCase)) File.Copy(_pdfPath, dialog.FileName, true); Status("PDF 已导出：" + dialog.FileName); }
        catch (Exception ex) { Error(ex); }
    }
    private async void Settings_Click(object sender, RoutedEventArgs e)
    {
        FinishCaption(true);
        await _captionSave;
        var project = _project is { IsMarkdown: false } latex ? latex with { Files = CurrentFiles().ToArray() } : _project;
        var dialog = new SettingsWindow(_settings, project, CurrentPreviewOptions, ApplyPreviewOptions, Preview) { Owner = this, ShowActivated = ShowActivated };
        if (dialog.ShowDialog() != true) return;
        if (_project != null) { _project = _project with { ConfiguredName = dialog.ProjectName }; RefreshCaption(); }
        _settings = dialog.Settings; CurrencyInput.Enabled = _settings.ReplaceCurrencySymbols;
        PersistSettings(); LiveMenuItem.IsChecked = _settings.LivePreview;
        foreach (var sourceEditor in Editors) { sourceEditor.FontSize = _settings.FontSize; sourceEditor.FontFamily = new FontFamily(_settings.EditorFontFamily); sourceEditor.FontWeight = EditorTypography.WeightFor(_settings.EditorFontFamily); }
        foreach (var preview in ExistingPreviews)
        {
            preview.InvertColors = _settings.InvertPdfColors;
            preview.SetCropOptions(_settings.AutoCropPdf, _settings.CompressPdfWhitespace);
            preview.AutoWidthMaximumCm = _settings.AutoWidthMaximumCm;
        }
        if (dialog.PreviewSettings is { } previewSettings)
        {
            if (previewSettings.AutoWidth) Preview.FitWidth(); else Preview.SetZoom(previewSettings.Zoom);
            UpdatePendingPreviewZoom();
        }
        CancelPendingNavigation();
        QueueFollowSync();
        _liveTimer.Stop(); _liveTimer.Interval = TimeSpan.FromMilliseconds(_settings.DebounceMs);
        if (!_settings.LivePreview) _buildAgain = _buildAgainExplicit;
        if (_scheduledBuildExplicit) ScheduleBuildAt(Environment.TickCount64, true);
        else if (_settings.LivePreview && _project != null) ScheduleLiveBuild();
    }
    private void Help_Click(object sender, RoutedEventArgs e) => MessageBox.Show(this,
        "打开主 .tex 文件会自动加载项目依赖。打开 .md 或 .markdown 文件可边看排版边编辑。\n\nAlt　激活菜单（菜单栏常驻）\nF11　进入 / 退出全屏\nCtrl+B　折叠 / 展开工作区\nCtrl+Tab / Ctrl+Shift+Tab　当前分栏的下一 / 上一标签\nCtrl+S　完成会话整理、保存 Markdown，或保存 TeX 并编译\nCtrl+Enter　编译 TeX 文档\nCtrl+Space　自动补全\nCtrl+/　切换 Markdown 源码视图或 TeX 注释\nTab / Shift+Tab　缩进 / 取消缩进\nCtrl+Shift+F　格式化\nCtrl+F　文件内查找\nCtrl+H　文件内替换\nAlt+左键单击　添加光标\nAlt+左键拖动 / 中键拖动　列框选\nEsc　返回单光标\nCtrl+J　按光标定位 PDF\nPDF 右键菜单“跳转到源码”或 Ctrl+左键　返回源码\nPDF Ctrl+I　临时切换页面配色，再按一次还原\nPDF Ctrl+滚轮　以鼠标下的内容为中心缩放\n\n编辑器字体可在设置中选择，固定按英文一格、中文两格排版。\nPDF 预览栏可选择不跟随、跟随光标或跟随视图，选择会自动保存；跟随光标时，对应内容始终垂直居中。\nTeX 实时预览开启时，修改会在短暂延迟后自动保存并编译。\n编译需要安装 TeX Live 或 MiKTeX，也支持配置 Tectonic。\n中文文档建议使用 ctex 宏包及 XeLaTeX。\n动态生成的文件路径、外部目录引用需要手动整理到主文件目录内。", "TeXeed 使用说明", MessageBoxButton.OK, MessageBoxImage.Information);
    private void About_Click(object sender, RoutedEventArgs e) => MessageBox.Show(this, $"TeXeed {typeof(MainWindow).Assembly.GetName().Version?.ToString(3)}\n原生 Windows LaTeX 工作区\n\nC# · .NET 10 · WPF\nAvalonEdit / WpfMath (MIT) · PDFiumCore (Apache-2.0) · PDFium\n\n第三方许可随发行包提供。", "关于 TeXeed", MessageBoxButton.OK, MessageBoxImage.Information);
    private async void Window_KeyDown(object sender, KeyEventArgs e)
    {
        if (_captionEditor?.IsKeyboardFocusWithin == true) return;
        if (e.Key == Key.Escape && AutoScrollController.StopForWindow(this))
        { e.Handled = true; return; }
        if (_aiMarking && e.Key == Key.Escape)
        { SetAiMarking(false); e.Handled = true; return; }
        if (e.Key == Key.Escape && WorkspaceGroups().Select(GroupStrip).FirstOrDefault(strip => strip.IsDraggingTab) is { } dragging)
        { dragging.CancelDrag(); e.Handled = true; return; }
        if (e.Key == Key.Escape && AiPanel.IsRevisionInput(e.OriginalSource as DependencyObject)) return;
        if (HandleMenuKeyDown(e)) return;
        await HandleShortcutAsync(e, Keyboard.Modifiers);
    }
    private async Task HandleShortcutAsync(KeyEventArgs e, ModifierKeys modifiers)
    {
        if (e.Key == Key.S && modifiers == ModifierKeys.Control &&
            AiPanel.IsRevisionInput(e.OriginalSource as DependencyObject ?? Keyboard.FocusedElement as DependencyObject)) return;
        if (e.Key == Key.Enter && modifiers == ModifierKeys.Control &&
            Keyboard.FocusedElement is TextBox { Tag: MarkdownTableEditor }) return;
        // Let the chat handle Ctrl+Enter before the window's compile shortcut.
        if (e.Key == Key.Enter && modifiers == ModifierKeys.Control && (_aiPanel.IsKeyboardFocusWithin || AiPanel.IsAnnotationInput(e.OriginalSource as IInputElement) || AiPanel.IsAnnotationInput(Keyboard.FocusedElement))) return;
        if (e.Key == Key.P && modifiers is ModifierKeys.Control or (ModifierKeys.Control | ModifierKeys.Shift))
        { e.Handled = true; if (!e.IsRepeat) OpenPdfPrint(); return; }
        if (e.Key == Key.Tab && modifiers is ModifierKeys.Control or (ModifierKeys.Control | ModifierKeys.Shift))
        {
            if (_project is null) return;
            e.Handled = true;
            if (!e.IsRepeat && !_closing && !_transitioning)
                await CycleWorkspaceTabAsync(modifiers.HasFlag(ModifierKeys.Shift));
            return;
        }
        if (e.Key == Key.F4 && modifiers == ModifierKeys.Control)
        { e.Handled = true; if (!e.IsRepeat && _workspaceTabs.FocusedTab is { } tab) CloseTabs(tab, TabCloseScope.This); return; }
        if ((e.Key == Key.System ? e.SystemKey : e.Key) == Key.Z && modifiers == ModifierKeys.Alt)
        { e.Handled = true; if (!e.IsRepeat) ToggleWordWrap(); return; }
        if (e.Key == Key.F11 && modifiers == ModifierKeys.None)
        { e.Handled = true; if (!e.IsRepeat) ToggleFullscreen(); return; }
        if (modifiers != ModifierKeys.Control) return;
        // The focused Markdown surface owns emphasis, including in a table.
        if (e.Key is Key.B or Key.I or Key.U && (Editor.MarkdownTextFocused ||
            Keyboard.FocusedElement is TextBox { Tag: MarkdownTableEditor })) return;
        if (e.Key == Key.I)
        {
            if (!_transitioning && !_closing && FocusedPdfPreview() is { } pdf)
            {
                e.Handled = true;
                if (!e.IsRepeat) pdf.TemporaryInversion = !pdf.TemporaryInversion;
            }
            return;
        }
        if (e.Key is not (Key.O or Key.N or Key.S or Key.Enter or Key.J or Key.B or Key.H)) return;
        e.Handled = true;
        if (e.IsRepeat) return;
        switch (e.Key)
        {
            case Key.O: Open_Click(this, e); break;
            case Key.N: New_Click(this, e); break;
            case Key.S: await SaveCurrentDocumentAsync(); break;
            case Key.Enter: await BuildAsync(); break;
            case Key.J: await ForwardAsync(true); break;
            case Key.B: ToggleWorkspace(); break;
            case Key.H: if (!_transitioning && !_closing) Editor.ExecuteCommand("replace"); break;
        }
    }
    private async void Window_Drop(object sender, DragEventArgs e)
    {
        if (e.Data.GetData(DataFormats.FileDrop) is string[] files && files.FirstOrDefault(f => f.EndsWith(".tex", StringComparison.OrdinalIgnoreCase) || ProjectFile.IsMarkdownPath(f)) is { } path)
        { e.Handled = true; await OpenAsync(path); }
    }
    private async void Window_Closing(object? sender, CancelEventArgs e)
    {
        if (_allowClose) return;
        e.Cancel = true; if (_closing || _transitioning) return; _closing = true; foreach (var sourceEditor in Editors) sourceEditor.IsEnabled = false;
        try
        {
            // Even idle/save-free shutdown must leave WPF's Closing callback before
            // invoking Close again; awaited cleanup may otherwise complete inline.
            await Dispatcher.Yield(DispatcherPriority.Background);
            FinishCaption(true);
            await _captionSave;
            await PauseWorkAsync();
            if (!await ConfirmLeaveAsync()) return;
            SaveReadingHistory();
            await StopAiWorkspaceAsync(); await _aiSettings.StopAsync(); _aiSettings.Dispose(); _aiConnection.Dispose();
            _allowClose = true; _session++; _compiler.Cancel(); _watcher?.Dispose();
            ResetDirectoryCatalog();
            _liveTimer.Stop(); _indexTimer.Stop(); _syncTimer.Stop(); _watchTimer.Stop(); DisposeAdditionalPreviews(); InitialPreview.Dispose(); Close();
        }
        catch (Exception ex) { Error(ex); }
        finally
        {
            if (!_allowClose)
            {
                _closing = false; foreach (var sourceEditor in Editors) sourceEditor.IsEnabled = true; QueueExternalRefresh();
                if (_settings.LivePreview && (_changes.Count > 0 || _pdfRevision != _revision)) ScheduleLiveBuild();
            }
        }
    }
    private const string NewDocument = """
        \documentclass[11pt]{article}
        \usepackage[a4paper,margin=28mm]{geometry}
        \usepackage{amsmath}
        \title{A New Beginning}
        \author{}
        \date{\today}

        \begin{document}
        \maketitle

        \section{Introduction}
        \label{sec:introduction}
        Every idea deserves a little space.

        \begin{equation}
          E = mc^2
          \label{eq:energy}
        \end{equation}

        See Equation~\eqref{eq:energy}.
        % TODO: Add your next idea here.

        \end{document}
        """;
}
