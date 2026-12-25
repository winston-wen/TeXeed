using System.ComponentModel;
using System.Net.Http;
using System.Security.Cryptography;
using System.Windows;
using System.Windows.Controls;
using TeXeed.App.AI;

namespace TeXeed.App.Controls;

public partial class AiSettingsPanel : UserControl, IDisposable
{
    internal sealed class ConnectionRow(AiConnectionProfile profile, bool active) : INotifyPropertyChanged
    {
        public string Id { get; } = profile.Id;
        public string Name { get; } = profile.DisplayName;
        public string Kind { get; } = profile.Kind;
        public string KindLabel { get; } = profile.KindLabel;
        private string? Email { get; } = profile.Account?.Email;
        public string Description { get; } = profile.Kind == AiConnectionProfile.ChatGpt && !string.IsNullOrWhiteSpace(profile.Account?.Email)
            ? $"{profile.KindLabel} · {profile.Account.Email}" : profile.KindLabel;
        public bool CanEdit => Kind is AiConnectionProfile.ChatGpt or AiConnectionProfile.Magpie or AiConnectionProfile.LegacyApiKey;
        public bool IsActive { get; private set; } = active;
        public string SwitchLabel => (IsActive ? "停用 " : "激活 ") + Name;
        public event PropertyChangedEventHandler? PropertyChanged;
        internal bool Matches(AiConnectionProfile candidate) =>
            Id == candidate.Id && Kind == candidate.Kind && Name == candidate.DisplayName && Email == candidate.Account?.Email;
        internal void SetActive(bool value)
        {
            if (IsActive == value) return;
            IsActive = value;
            PropertyChanged?.Invoke(this, new(nameof(IsActive)));
            PropertyChanged?.Invoke(this, new(nameof(SwitchLabel)));
        }
    }

    private readonly AiConnection _connection;
    private bool _updating, _disposed, _loaded;
    private CancellationTokenSource? _operation;
    private TaskCompletionSource? _operationDone;
    private long _operationRequest;
    private Task? _modelLoad;
    private CancellationTokenSource? _catalogCancellation;
    private string? _catalogIdentity;
    private string? _displayedIdentity;
    private bool _workspaceLabelLoaded;
    private string _workspaceLabel = "未激活连接";
    public event EventHandler? ConnectionChanged;
    internal event EventHandler? WorkspaceLabelChanged;
    internal string WorkspaceLabel => _workspaceLabel;
    internal bool HasActiveConnection { get; private set; }
    internal bool IsBusy => _operation is not null;
    internal AiModel? SelectedModel => Models.SelectedItem as AiModel;
    internal string SelectedEffort => (Reasoning.SelectedItem as AiEffort)?.Value ?? "";
    internal IReadOnlyList<AiModel> AvailableModels => Models.ItemsSource as IReadOnlyList<AiModel>
        ?? (Models.ItemsSource as IEnumerable<AiModel>)?.ToArray() ?? [];

    internal AiSettingsPanel(AiConnection connection)
    {
        _connection = connection;
        InitializeComponent();
        Loaded += async (_, _) =>
        {
            if (_loaded) return;
            _loaded = true;
            try
            {
                var saved = AiCredentials.Load();
                if (RefreshAccounts(saved)) await RunOperationAsync(token => LoadModelsForIdentityAsync(saved.ConnectionIdentity, token));
            }
            catch (Exception ex) { ShowError(ex); }
        };
    }
    internal static bool HasConnection() => AiCredentials.Load().HasConnection;

    internal void RefreshAccounts() => RefreshAccounts(AiCredentials.Load());

    private bool RefreshAccounts(AiCredentials saved)
    {
        var changed = _displayedIdentity is not null && _displayedIdentity != saved.ConnectionIdentity;
        _displayedIdentity = saved.ConnectionIdentity;
        if (changed)
        {
            _catalogCancellation?.Cancel();
            ClearModelChoices();
        }
        if (ConnectionRows.ItemsSource is ConnectionRow[] rows && RowsMatch(rows, saved.Profiles))
        {
            foreach (var row in rows) row.SetActive(row.Id == saved.ActiveProfileId);
        }
        else ConnectionRows.ItemsSource = saved.Profiles.Select(p => new ConnectionRow(p, p.Id == saved.ActiveProfileId)).ToArray();
        EmptyConnections.Visibility = saved.Profiles.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        bool selectionChanged = !changed && RestoreSavedSelection(saved);
        UpdateModelOptions(saved.ActiveProfileId, saved.ConnectionIdentity);
        RefreshWorkspaceLabel(saved);
        if (changed || selectionChanged) ConnectionChanged?.Invoke(this, EventArgs.Empty);
        return saved.HasConnection;
    }

    private bool RestoreSavedSelection(AiCredentials saved)
    {
        if (_catalogIdentity != saved.ConnectionIdentity || saved.Model.Length == 0
            || SelectedModel?.Id == saved.Model && SelectedEffort == saved.ReasoningEffort) return false;
        if (AvailableModels.FirstOrDefault(m => m.Id == saved.Model) is not { } model) return false;
        _updating = true;
        try { Models.SelectedItem = model; ConfigureEfforts(saved.ReasoningEffort); }
        finally { _updating = false; }
        return true;
    }

    private static bool RowsMatch(ConnectionRow[] rows, IReadOnlyList<AiConnectionProfile> profiles)
    {
        if (rows.Length != profiles.Count) return false;
        for (int i = 0; i < rows.Length; i++)
            if (!rows[i].Matches(profiles[i])) return false;
        return true;
    }

    internal void RefreshWorkspaceLabel(bool onlyIfUnloaded = false)
    {
        if (_disposed || onlyIfUnloaded && _workspaceLabelLoaded) return;
        try
        {
            var saved = AiCredentials.Load();
            if (!_loaded && _modelLoad is null) { RefreshWorkspaceLabel(saved); return; }
            var changed = _displayedIdentity is not null && _displayedIdentity != saved.ConnectionIdentity;
            if (RefreshAccounts(saved) && changed) _ = RefreshCatalogAfterExternalChangeAsync();
        }
        catch (Exception ex) { ShowError(ex); }
    }

    private async Task RefreshCatalogAfterExternalChangeAsync()
    {
        try { await LoadModelsAsync(CancellationToken.None); }
        catch (OperationCanceledException) { }
        catch (Exception ex) { if (!_disposed) ShowError(ex); }
    }

    private void RefreshWorkspaceLabel(AiCredentials saved)
    {
        _workspaceLabelLoaded = true;
        var label = saved.ConnectionWorkspaceLabel();
        if (_workspaceLabel == label && HasActiveConnection == saved.HasConnection) return;
        HasActiveConnection = saved.HasConnection;
        _workspaceLabel = label;
        WorkspaceLabelChanged?.Invoke(this, EventArgs.Empty);
    }

    private void ClearModelChoices()
    {
        _updating = true;
        Models.ItemsSource = null;
        Reasoning.ItemsSource = null;
        _updating = false;
    }
    private async Task RunOperationAsync(Func<CancellationToken, Task> work)
    {
        var request = ++_operationRequest;
        while (_operation is { } previous)
        {
            previous.Cancel();
            var pending = _operationDone;
            if (pending is null) return;
            await pending.Task;
            if (_disposed || request != _operationRequest) return;
        }
        if (_disposed || request != _operationRequest) return;
        var cancellation = new CancellationTokenSource();
        var done = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        _operationDone = done;
        _operation = cancellation;
        CancelButton.IsEnabled = true;
        CancelButton.Visibility = Visibility.Visible;
        try { await work(cancellation.Token); }
        catch (OperationCanceledException) { StatusText.Text = "已取消连接操作。"; }
        catch (Exception ex) { ShowError(ex); }
        finally
        {
            cancellation.Dispose();
            _operation = null;
            if (!_disposed) { CancelButton.IsEnabled = false; CancelButton.Visibility = Visibility.Collapsed; }
            _operationDone = null;
            done.TrySetResult();
        }
    }
    private void ShowError(Exception ex) => StatusText.Text = ex is HttpRequestException ? "网络连接失败，请检查网络后重试。"
        : ex is CryptographicException ? "加密凭据或登录身份验证失败，请重新登录。" : ex.Message;

    internal Task LoadModelsAsync(CancellationToken token) => LoadModelsForIdentityAsync(_connection.ConnectionIdentity, token);

    private Task LoadModelsForIdentityAsync(string identity, CancellationToken token)
    {
        _displayedIdentity ??= identity;
        if (_modelLoad is { IsCompleted: false } && _catalogIdentity == identity && _catalogCancellation?.IsCancellationRequested == false) return _modelLoad;
        _catalogCancellation?.Cancel();
        _catalogCancellation?.Dispose();
        _catalogCancellation = CancellationTokenSource.CreateLinkedTokenSource(token);
        _catalogIdentity = identity;
        return _modelLoad = LoadModelCatalogAsync(identity, _catalogCancellation.Token);
    }
    private async Task LoadModelCatalogAsync(string identity, CancellationToken token)
    {
        var models = await _connection.ModelsAsync(token, identity);
        token.ThrowIfCancellationRequested();
        if (_disposed) return;
        using (await AiCredentials.LockAsync(token))
        {
            token.ThrowIfCancellationRequested();
            if (_disposed) return;
            var saved = AiCredentials.Load();
            if (saved.ConnectionIdentity != identity) return;
            _updating = true;
            try
            {
                Models.ItemsSource = models;
                Models.SelectedItem = models.FirstOrDefault(m => m.Id == saved.Model) ?? models.FirstOrDefault();
                ConfigureEfforts(saved.ReasoningEffort);
            }
            finally { _updating = false; }
            if (SelectedModel is { } choice) PersistSelection(saved, choice.Id, SelectedEffort);
        }
        ConnectionChanged?.Invoke(this, EventArgs.Empty);
        if (_draftModelIdentity == identity)
        {
            UpdateModelOptions(_editorId, identity);
            StatusText.Text = models.Count > 0 ? "模型与推理强度已就绪。" : "当前连接尚无可用模型。";
        }
        else if (models.Count == 0) StatusText.Text = "当前连接尚无可用模型。";
    }

    private static void PersistSelection(AiCredentials saved, string model, string effort)
    {
        if (saved.Model == model && saved.ReasoningEffort == effort) return;
        saved.Model = model;
        saved.ReasoningEffort = effort;
        saved.Save();
    }
    private void ConfigureEfforts(string preferred)
    {
        var choices = AiEffort.Choices(SelectedModel);
        Reasoning.ItemsSource = choices;
        Reasoning.SelectedItem = choices.FirstOrDefault(e => e.Value == preferred) ?? choices[0];
    }
    internal async Task SelectModelAsync(AiModel model)
    {
        _updating = true;
        try { Models.SelectedItem = AvailableModels.FirstOrDefault(m => m.Id == model.Id); ConfigureEfforts(SelectedEffort); }
        finally { _updating = false; }
        await SaveSelectionAsync(CancellationToken.None);
    }
    internal async Task SelectEffortAsync(string effort)
    {
        _updating = true;
        try { ConfigureEfforts(effort); }
        finally { _updating = false; }
        await SaveSelectionAsync(CancellationToken.None);
    }
    internal async Task SaveSelectionAsync(CancellationToken token, string? catalogIdentity = null)
    {
        if (SelectedModel is not { } model) { ConnectionChanged?.Invoke(this, EventArgs.Empty); return; }
        var effort = SelectedEffort;
        var identity = catalogIdentity ?? _catalogIdentity ?? _connection.ConnectionIdentity;
        using (await AiCredentials.LockAsync(token))
        {
            var saved = AiCredentials.Load();
            if (saved.ConnectionIdentity != identity) return;
            PersistSelection(saved, model.Id, effort);
        }
        ConnectionChanged?.Invoke(this, EventArgs.Empty);
    }
    private async void Model_Changed(object sender, SelectionChangedEventArgs e)
    {
        if (_updating || SelectedModel is null) return;
        try
        {
            _updating = true;
            ConfigureEfforts(AiCredentials.Load().ReasoningEffort);
            _updating = false;
            await SaveSelectionAsync(CancellationToken.None);
        }
        catch (Exception ex) { _updating = false; ShowError(ex); }
    }
    private async void Reasoning_Changed(object sender, SelectionChangedEventArgs e)
    {
        if (_updating) return;
        try { await SaveSelectionAsync(CancellationToken.None); } catch (Exception ex) { ShowError(ex); }
    }
    private async void Models_Click(object sender, RoutedEventArgs e) => await RunOperationAsync(LoadModelsAsync);
    private void Stop_Click(object sender, RoutedEventArgs e) { _operationRequest++; _operation?.Cancel(); }
    internal async Task StopAsync()
    {
        _operationRequest++;
        _operation?.Cancel();
        _catalogCancellation?.Cancel();
        if (_operationDone is { } pending) await pending.Task;
        if (_modelLoad is { } modelWork) { try { await modelWork; } catch (Exception) { } }
    }
    public void Dispose() { _disposed = true; _operationRequest++; _operation?.Cancel(); _catalogCancellation?.Cancel(); _catalogCancellation?.Dispose(); }
}
