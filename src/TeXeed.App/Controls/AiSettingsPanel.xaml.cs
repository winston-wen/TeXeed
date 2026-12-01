using System.Net.Http;
using System.Security.Cryptography;
using System.Windows;
using System.Windows.Controls;
using TeXeed.App.AI;
using TeXeed.App.Services;

namespace TeXeed.App.Controls;

public partial class AiSettingsPanel : UserControl, IDisposable
{
    internal sealed record AccountChoice(string ClientId, string Subject, string WorkspaceName, string Label);

    private readonly AiConnection _connection;
    private bool _updating, _disposed, _loaded;
    private CancellationTokenSource? _operation;
    private TaskCompletionSource? _operationDone;
    private long _operationRequest;
    private Task? _modelLoad;
    private CancellationTokenSource? _catalogCancellation;
    private string? _catalogIdentity;
    private bool _workspaceLabelLoaded;
    private string _workspaceLabel = "未登录";
    public event EventHandler? ConnectionChanged;
    internal event EventHandler? WorkspaceLabelChanged;
    internal string WorkspaceLabel => _workspaceLabel;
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
            try { if (RefreshAccounts(AiCredentials.Load())) await RunOperationAsync(LoadModelsAsync); }
            catch (Exception ex) { ShowError(ex); }
        };
    }
    internal static bool HasConnection() => HasConnection(AiCredentials.Load());
    private static bool HasConnection(AiCredentials saved) =>
        saved.UseApiKey ? saved.ApiKey.Length > 0 : saved.Active?.AccessToken.Length > 0;

    internal void RefreshAccounts() => RefreshAccounts(AiCredentials.Load());

    private bool RefreshAccounts(AiCredentials saved)
    {
        _updating = true;
        try
        {
            var choices = saved.Accounts.Select(account => new AccountChoice(account.ClientId, account.Subject,
                account.WorkspaceName, $"{saved.WorkspaceLabel(account)} · {account.Email}")).ToArray();
            if (Accounts.ItemsSource is AccountChoice[] previous && choices.SequenceEqual(previous))
                choices = previous;
            else
                Accounts.ItemsSource = choices;
            var active = choices.FirstOrDefault(choice => choice.ClientId == saved.ActiveClient);
            Accounts.SelectedItem = active;
            WorkspaceNameButton.IsEnabled = active is not null;
            DeleteAccountButton.IsEnabled = active is not null;
            UseKey.IsChecked = saved.UseApiKey;
            AccountStatus.Text = saved.UseApiKey ? (saved.ApiKey.Length > 0 ? "使用已保存的 API Key · 单独计费" : "尚未设置 API Key")
                : active is not null && saved.Active?.AccessToken.Length > 0 ? "ChatGPT · " + active.Label
                : active is null && choices.Length > 0 ? "请选择账号或工作区" : "尚未登录 ChatGPT";
            RefreshWorkspaceLabel(saved);
            return HasConnection(saved);
        }
        finally { _updating = false; }
    }
    internal void RefreshWorkspaceLabel(bool onlyIfUnloaded = false)
    {
        if (onlyIfUnloaded && _workspaceLabelLoaded) return;
        try { RefreshWorkspaceLabel(AiCredentials.Load()); }
        catch (Exception ex) { ShowError(ex); }
    }

    private void RefreshWorkspaceLabel(AiCredentials saved)
    {
        _workspaceLabelLoaded = true;
        var label = saved.ConnectionWorkspaceLabel();
        if (_workspaceLabel == label) return;
        _workspaceLabel = label;
        WorkspaceLabelChanged?.Invoke(this, EventArgs.Empty);
    }

    private async void WorkspaceName_Click(object sender, RoutedEventArgs e)
    {
        if (Accounts.SelectedItem is not AccountChoice choice) return;
        var input = new TextBox { Text = choice.WorkspaceName, MinWidth = 300 };
        System.Windows.Automation.AutomationProperties.SetName(input, "工作区名称");
        var prompt = new TextBlock { Text = "输入授权时选中的工作区名称，例如「个人账户」。", TextWrapping = TextWrapping.Wrap, Margin = new(0, 0, 0, 10) };
        var cancel = new Button { Content = "取消", IsCancel = true };
        var save = new Button { Content = "保存", IsDefault = true };
        var actions = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Margin = new(0, 12, 0, 0) };
        actions.Children.Add(cancel);
        actions.Children.Add(save);
        var content = new StackPanel { Width = 340, Margin = new(20) };
        content.Children.Add(prompt);
        content.Children.Add(input);
        content.Children.Add(actions);
        var dialog = CreateAccountDialog("工作区名称", content);
        save.Click += (_, _) => dialog.DialogResult = true;
        dialog.Loaded += (_, _) => { input.Focus(); input.SelectAll(); };
        if (dialog.ShowDialog() != true) return;
        try { await SaveWorkspaceNameAsync(choice, input.Text); }
        catch (Exception ex) { ShowError(ex); }
    }

    private Window CreateAccountDialog(string title, StackPanel content)
    {
        var dialog = new Window
        {
            Owner = Window.GetWindow(this), Title = title, Content = content, ShowInTaskbar = false,
            SizeToContent = SizeToContent.WidthAndHeight, ResizeMode = ResizeMode.NoResize, WindowStartupLocation = WindowStartupLocation.CenterOwner
        };
        WindowTheme.Attach(dialog);
        return dialog;
    }

    private async void DeleteAccount_Click(object sender, RoutedEventArgs e)
    {
        if (Accounts.SelectedItem is not AccountChoice choice) return;
        var content = new StackPanel { Width = 340, Margin = new(20) };
        content.Children.Add(new TextBlock
        {
            Text = $"从 TeXeed 删除「{choice.Label}」？", TextWrapping = TextWrapping.Wrap
        });
        var explanation = new TextBlock
        {
            Text = "此操作会移除本机保存的连接与登录凭据。ChatGPT 网页中的登录关联可在网页管理。",
            TextWrapping = TextWrapping.Wrap, Margin = new(0, 10, 0, 0)
        };
        explanation.SetResourceReference(TextBlock.ForegroundProperty, "Muted");
        content.Children.Add(explanation);
        var cancel = new Button { Content = "取消", IsCancel = true, IsDefault = true };
        var remove = new Button { Content = "删除" };
        var actions = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Margin = new(0, 12, 0, 0) };
        actions.Children.Add(cancel);
        actions.Children.Add(remove);
        content.Children.Add(actions);
        var dialog = CreateAccountDialog("删除连接", content);
        dialog.Loaded += (_, _) => cancel.Focus();
        remove.Click += (_, _) => dialog.DialogResult = true;
        if (dialog.ShowDialog() == true)
            await RunOperationAsync(token => DeleteAccountAsync(choice, token));
    }

    private async Task DeleteAccountAsync(AccountChoice registration, CancellationToken token)
    {
        bool removed, connectionChanged;
        using (await AiCredentials.LockAsync(token))
        {
            var credentials = AiCredentials.Load();
            var target = credentials.Accounts.FirstOrDefault(a => a.ClientId == registration.ClientId && a.Subject == registration.Subject);
            var wasSelected = target is not null && target == credentials.Active;
            removed = target is not null && credentials.Accounts.Remove(target);
            connectionChanged = wasSelected && !credentials.UseApiKey;
            if (removed)
            {
                if (wasSelected) credentials.ActiveClient = null;
                if (connectionChanged) credentials.Model = credentials.ReasoningEffort = "";
                credentials.Save();
            }
        }
        if (connectionChanged)
        {
            _catalogCancellation?.Cancel();
            ClearModelChoices();
        }
        RefreshAccounts();
        if (connectionChanged) ConnectionChanged?.Invoke(this, EventArgs.Empty);
        StatusText.Text = removed ? "已删除本机连接。" : "该连接已删除。";
    }

    private async Task SaveWorkspaceNameAsync(AccountChoice registration, string name)
    {
        using (await AiCredentials.LockAsync(CancellationToken.None))
        {
            var credentials = AiCredentials.Load();
            var account = credentials.Accounts.FirstOrDefault(a => a.ClientId == registration.ClientId && a.Subject == registration.Subject)
                ?? throw new InvalidOperationException("该工作区的授权已不存在。");
            name = name.Trim();
            if (account.WorkspaceName == name) return;
            account.WorkspaceName = name;
            credentials.Save();
        }
        if (!_disposed) RefreshAccounts();
    }
    private async Task<bool> MutateCredentialsAsync(Action<AiCredentials> action, CancellationToken token = default)
    {
        AiCredentials credentials;
        using (await AiCredentials.LockAsync(token))
        {
            credentials = AiCredentials.Load();
            action(credentials);
            credentials.ReasoningEffort = "";
            credentials.Save();
        }
        ClearModelChoices();
        var connected = RefreshAccounts(credentials);
        ConnectionChanged?.Invoke(this, EventArgs.Empty);
        return connected;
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
        try { await work(cancellation.Token); }
        catch (OperationCanceledException) { StatusText.Text = "已取消连接操作。"; }
        catch (Exception ex) { ShowError(ex); }
        finally
        {
            cancellation.Dispose();
            _operation = null;
            if (!_disposed) CancelButton.IsEnabled = false;
            _operationDone = null;
            done.TrySetResult();
        }
    }
    private void ShowError(Exception ex) => StatusText.Text = ex is HttpRequestException ? "网络连接失败，请检查网络后重试。"
        : ex is CryptographicException ? "加密凭据或登录身份验证失败，请重新登录。" : ex.Message;

    internal Task LoadModelsAsync(CancellationToken token)
    {
        var identity = _connection.ConnectionIdentity;
        if (_modelLoad is { IsCompleted: false } && _catalogIdentity == identity && _catalogCancellation?.IsCancellationRequested == false) return _modelLoad;
        _catalogCancellation?.Cancel();
        _catalogCancellation?.Dispose();
        _catalogCancellation = CancellationTokenSource.CreateLinkedTokenSource(token);
        _catalogIdentity = identity;
        return _modelLoad = LoadModelCatalogAsync(identity, _catalogCancellation.Token);
    }
    private async Task LoadModelCatalogAsync(string identity, CancellationToken token)
    {
        var models = await _connection.ModelsAsync(token);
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
        await SaveSelectionAsync(token, identity);
        StatusText.Text = models.Count > 0 ? "模型与推理强度已就绪。" : "该账号尚无可用模型。";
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
        var identity = catalogIdentity ?? _connection.ConnectionIdentity;
        using (await AiCredentials.LockAsync(token))
        {
            var saved = AiCredentials.Load();
            if (saved.ConnectionIdentity != identity) return;
            if (saved.Model != model.Id || saved.ReasoningEffort != effort)
            {
                saved.Model = model.Id;
                saved.ReasoningEffort = effort;
                saved.Save();
            }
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
    private async void Login_Click(object sender, RoutedEventArgs e) => await RunOperationAsync(async token =>
    {
        StatusText.Text = "请在系统浏览器完成登录；可点取消。";
        await _connection.LoginAsync((Accounts.SelectedItem as AccountChoice)?.ClientId, token);
        RefreshAccounts();
        await LoadModelsAsync(token);
    });
    private async void AddAccount_Click(object sender, RoutedEventArgs e) => await RunOperationAsync(async token =>
    {
        StatusText.Text = "请在系统浏览器授权新的账号或工作区。";
        await _connection.LoginAsync(null, token);
        RefreshAccounts();
        await LoadModelsAsync(token);
    });
    private async void Logout_Click(object sender, RoutedEventArgs e) => await RunOperationAsync(async token =>
    {
        StatusText.Text = await _connection.LogoutAsync(token);
        ClearModelChoices();
        RefreshAccounts();
        ConnectionChanged?.Invoke(this, EventArgs.Empty);
    });
    private async void Models_Click(object sender, RoutedEventArgs e) => await RunOperationAsync(LoadModelsAsync);
    private async void Account_Changed(object sender, SelectionChangedEventArgs e)
    {
        if (_updating || Accounts.SelectedItem is not AccountChoice account) return;
        await RunOperationAsync(async token =>
        {
            var connected = await MutateCredentialsAsync(c =>
            {
                if (!c.Accounts.Any(a => a.ClientId == account.ClientId && a.Subject == account.Subject))
                    throw new InvalidOperationException("该连接已删除。");
                c.ActiveClient = account.ClientId; c.UseApiKey = false; c.Model = "";
            }, token);
            if (connected) await LoadModelsAsync(token);
        });
    }
    private async void UseKey_Click(object sender, RoutedEventArgs e)
    {
        var value = UseKey.IsChecked == true;
        await RunOperationAsync(token => MutateCredentialsAsync(c => { c.UseApiKey = value; c.Model = ""; }, token));
    }
    private async void SaveKey_Click(object sender, RoutedEventArgs e)
    {
        var typed = ApiKeyBox.Password;
        var key = typed.Trim();
        if (key.Length == 0) { StatusText.Text = "请先输入 API Key。"; return; }
        await RunOperationAsync(async token =>
        {
            await MutateCredentialsAsync(c => { c.ApiKey = key; c.UseApiKey = true; c.Model = ""; }, token);
            if (ApiKeyBox.Password == typed) ApiKeyBox.Clear();
            await LoadModelsAsync(token);
        });
    }
    private async void ClearKey_Click(object sender, RoutedEventArgs e)
    {
        var typed = ApiKeyBox.Password;
        await RunOperationAsync(async token =>
        {
            await MutateCredentialsAsync(c => { c.ApiKey = ""; c.UseApiKey = false; c.Model = ""; }, token);
            if (ApiKeyBox.Password == typed) ApiKeyBox.Clear();
        });
    }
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
