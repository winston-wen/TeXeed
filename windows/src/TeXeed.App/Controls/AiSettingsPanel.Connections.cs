using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using TeXeed.App.AI;
using TeXeed.App.Services;

namespace TeXeed.App.Controls;

public partial class AiSettingsPanel
{
    private sealed record EditorDraft(string Name, string Address, string Secret);

    private string? _editorId;
    private string? _editorKind;
    private readonly Dictionary<string, EditorDraft> _wizardDrafts = new();

    private T FormField<T>(string name) where T : FrameworkElement =>
        (T)((FrameworkElement)FormHost.Content).FindName(name);

    private bool _fillingDraftModels, _draftModelChanged;
    private string? _draftModelIdentity;

    private void UpdateModelOptions(string? activeId, string? identity = null)
    {
        if (FormHost.Content is not FrameworkElement form || form.FindName("EditorModels") is not StackPanel fields) return;
        if (_editorId is null || _editorId != activeId || identity is null)
        {
            fields.Visibility = Visibility.Collapsed;
            _draftModelIdentity = null;
            _draftModelChanged = false;
            return;
        }
        fields.Visibility = Visibility.Visible;
        var picker = FormField<ComboBox>("ProfileModels");
        var efforts = FormField<ComboBox>("ProfileReasoning");
        bool keepDraft = _draftModelChanged && _draftModelIdentity == identity;
        var id = keepDraft ? (picker.SelectedItem as AiModel)?.Id : SelectedModel?.Id;
        var effort = keepDraft ? (efforts.SelectedItem as AiEffort)?.Value : SelectedEffort;
        if (ReferenceEquals(picker.ItemsSource, Models.ItemsSource) && _draftModelIdentity == identity
            && (picker.SelectedItem as AiModel)?.Id == id && (efforts.SelectedItem as AiEffort)?.Value == effort) return;
        _fillingDraftModels = true;
        try
        {
            picker.ItemsSource = Models.ItemsSource;
            picker.SelectedItem = AvailableModels.FirstOrDefault(m => m.Id == id);
            FillDraftEfforts(effort);
            _draftModelIdentity = identity;
            _draftModelChanged = keepDraft;
        }
        finally { _fillingDraftModels = false; }
    }

    private void FillDraftEfforts(string? preferred)
    {
        var efforts = FormField<ComboBox>("ProfileReasoning");
        var choices = AiEffort.Choices(FormField<ComboBox>("ProfileModels").SelectedItem as AiModel);
        efforts.ItemsSource = choices;
        efforts.SelectedItem = choices.FirstOrDefault(choice => choice.Value == preferred) ?? choices[0];
    }

    private void ProfileModel_Changed(object sender, SelectionChangedEventArgs e)
    {
        if (_fillingDraftModels || _draftModelIdentity is null || FormHost.Content is null) return;
        _fillingDraftModels = true;
        try
        {
            FillDraftEfforts((FormField<ComboBox>("ProfileReasoning").SelectedItem as AiEffort)?.Value);
            _draftModelChanged = true;
        }
        finally { _fillingDraftModels = false; }
    }

    private void ProfileReasoning_Changed(object sender, SelectionChangedEventArgs e)
    {
        if (!_fillingDraftModels && _draftModelIdentity is not null) _draftModelChanged = true;
    }

    private AiProfileDefaults? DraftDefaults() =>
        _draftModelChanged && _draftModelIdentity is { } identity && FormField<ComboBox>("ProfileModels").SelectedItem is AiModel model
            ? new(identity, model.Id, (FormField<ComboBox>("ProfileReasoning").SelectedItem as AiEffort)?.Value ?? "") : null;

    private void ShowForm(string template)
    {
        UpdateModelOptions(null);
        FormHost.Content = ((DataTemplate)Resources[template]).LoadContent();
        FormHost.Visibility = Visibility.Visible;
        ConnectionOptions.Visibility = Visibility.Collapsed;
        StatusText.Text = "";
        PageScroll.ScrollToTop();
    }

    private void ShowList(AiCredentials? saved = null)
    {
        _editorId = _editorKind = null;
        UpdateModelOptions(null);
        _wizardDrafts.Clear();
        FormHost.Content = null;
        FormHost.Visibility = Visibility.Collapsed;
        ConnectionOptions.Visibility = Visibility.Visible;
        PageScroll.ScrollToTop();
        RefreshAccounts(saved ?? AiCredentials.Load());
        NewConnectionButton.Focus();
    }

    private void NewConnection_Click(object sender, RoutedEventArgs e)
    {
        _wizardDrafts.Clear();
        ShowTypePicker();
    }

    private void ShowTypePicker()
    {
        _editorId = _editorKind = null;
        ShowForm("TypePickerTemplate");
        FormField<Button>("OAuthChoice").Focus();
    }

    private void OAuthChoice_Click(object sender, RoutedEventArgs e) => ShowEditor(AiConnectionProfile.ChatGpt, null);
    private void MagpieChoice_Click(object sender, RoutedEventArgs e) => ShowEditor(AiConnectionProfile.Magpie, null);

    private void EditConnection_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not FrameworkElement { DataContext: ConnectionRow row }) return;
        try
        {
            var profile = AiCredentials.Load().Profiles.FirstOrDefault(p => p.Id == row.Id)
                ?? throw new InvalidOperationException("该连接已删除。");
            ShowEditor(profile.Kind, profile);
        }
        catch (Exception ex) { RefreshAccounts(); ShowError(ex); }
    }

    private void ShowEditor(string kind, AiConnectionProfile? profile)
    {
        _editorKind = kind;
        _editorId = profile?.Id;
        ShowForm("ConnectionEditorTemplate");
        var creating = profile is null;
        var draft = creating ? _wizardDrafts.GetValueOrDefault(kind) : null;
        FormField<TextBlock>("EditorHeading").Text = creating ? "新建连接" : "编辑连接";
        FormField<TextBlock>("EditorKind").Text = profile?.KindLabel ?? (kind == AiConnectionProfile.Magpie ? "Magpie" : "ChatGPT OAuth");
        var name = FormField<TextBox>("ConnectionNameBox");
        name.Text = draft?.Name ?? profile?.DisplayName ?? "";
        FormField<Button>("BackButton").Content = creating ? "上一步" : "取消";
        if (kind == AiConnectionProfile.ChatGpt)
        {
            FormField<StackPanel>("OAuthFields").Visibility = Visibility.Visible;
            var details = FormField<TextBlock>("OAuthDetails");
            if (creating)
            {
                details.Text = "在系统浏览器中选择 ChatGPT 账号和工作区。";
                FormField<WrapPanel>("OAuthActions").Visibility = Visibility.Collapsed;
                FormField<Button>("SaveConnectionButton").Content = "登录并保存";
            }
            else
            {
                var account = profile!.Account;
                var authorized = !string.IsNullOrEmpty(account?.AccessToken);
                details.Text = authorized ? "已登录 " + account!.Email : "尚未登录 ChatGPT。";
                FormField<Button>("ReauthorizeButton").Content = authorized ? "重新授权" : "登录 ChatGPT";
                FormField<Button>("LogoutButton").IsEnabled = authorized;
            }
        }
        else
        {
            bool magpie = kind == AiConnectionProfile.Magpie;
            if (magpie)
            {
                FormField<StackPanel>("MagpieFields").Visibility = Visibility.Visible;
                FormField<TextBox>("MagpieEndpointBox").Text = draft?.Address ?? profile?.BaseUrl ?? AiConnectionProfile.DefaultMagpieBaseUrl;
            }
            FormField<StackPanel>("SecretFields").Visibility = Visibility.Visible;
            var secret = FormField<PasswordBox>("SecretBox");
            var label = magpie ? "网关密钥（可选）" : "替换 API Key";
            FormField<TextBlock>("SecretLabel").Text = label;
            AutomationProperties.SetName(secret, label);
            secret.Password = draft?.Secret ?? "";
            var hasSaved = magpie ? !string.IsNullOrEmpty(profile?.GatewayKey) : !string.IsNullOrEmpty(profile?.ApiKey);
            FormField<TextBlock>("SecretHint").Text = hasSaved ? "留空可保留已保存的密钥。"
                : magpie ? "按 Magpie 的网关设置填写。" : "使用此 Key 的模型请求由 API 单独计费。";
            FormField<CheckBox>("ClearGatewaySecret").Visibility = magpie && hasSaved ? Visibility.Visible : Visibility.Collapsed;
        }
        var activeRow = (ConnectionRows.ItemsSource as ConnectionRow[])?.FirstOrDefault(row => row.IsActive);
        UpdateModelOptions(activeRow?.Id, _displayedIdentity);
        name.Focus();
    }

    private void ClearSecret_Changed(object sender, RoutedEventArgs e)
    {
        if (FormHost.Content is FrameworkElement form && form.FindName("SecretBox") is PasswordBox box)
            box.IsEnabled = ((CheckBox)sender).IsChecked != true;
    }

    private void BackFromEditor_Click(object sender, RoutedEventArgs e)
    {
        StopFormOperation();
        StatusText.Text = "";
        if (_editorId is not null) { ShowList(); return; }
        if (_editorKind is { } kind)
            _wizardDrafts[kind] = new(FormField<TextBox>("ConnectionNameBox").Text,
                FormField<TextBox>("MagpieEndpointBox").Text, FormField<PasswordBox>("SecretBox").Password);
        ShowTypePicker();
    }

    private void BackToList_Click(object sender, RoutedEventArgs e)
    {
        StopFormOperation();
        StatusText.Text = "";
        ShowList();
    }

    private void StopFormOperation()
    {
        _operationRequest++;
        _operation?.Cancel();
    }

    private async void ActivateConnection_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not ToggleButton { DataContext: ConnectionRow row } toggle) return;
        bool enable = !row.IsActive;
        bool refreshed = false;
        await RunOperationAsync(async token =>
        {
            var saved = enable ? await _connection.SetActiveProfileAsync(row.Id, token)
                : await _connection.DeactivateProfileAsync(row.Id, token);
            var connected = RefreshAccounts(saved);
            refreshed = true;
            StatusText.Text = enable ? $"已激活「{row.Name}」。" : $"已停用「{row.Name}」。";
            if (connected) await LoadModelsForIdentityAsync(saved.ConnectionIdentity, token);
        });
        if (!_disposed && !refreshed)
        {
            RefreshAccounts();
            toggle.GetBindingExpression(ToggleButton.IsCheckedProperty)?.UpdateTarget();
        }
    }

    private async void Reauthorize_Click(object sender, RoutedEventArgs e)
    {
        if (_editorId is not { } id) return;
        var form = FormHost.Content;
        await RunOperationAsync(async token =>
        {
            StatusText.Text = "请在系统浏览器中完成授权。";
            await _connection.SaveOAuthAsync(id, null, token);
            if (_disposed) return;
            var saved = AiCredentials.Load();
            RefreshAccounts(saved);
            if (ReferenceEquals(FormHost.Content, form))
            {
                var account = saved.Profiles.FirstOrDefault(p => p.Id == id)?.Account;
                FormField<TextBlock>("OAuthDetails").Text = "已登录 " + account?.Email;
                FormField<Button>("ReauthorizeButton").Content = "重新授权";
                FormField<Button>("LogoutButton").IsEnabled = true;
                StatusText.Text = "已完成授权。";
            }
            if (saved.ActiveProfileId == id) await LoadModelsForIdentityAsync(saved.ConnectionIdentity, token);
        });
    }

    private async void SaveConnection_Click(object sender, RoutedEventArgs e)
    {
        var kind = _editorKind;
        var id = _editorId;
        var form = FormHost.Content;
        var name = FormField<TextBox>("ConnectionNameBox").Text.Trim();
        if (name.Length == 0)
        {
            StatusText.Text = "请输入连接名称。";
            FormField<TextBox>("ConnectionNameBox").Focus();
            return;
        }
        var baseUrl = FormField<TextBox>("MagpieEndpointBox").Text.Trim();
        var secret = FormField<PasswordBox>("SecretBox").Password;
        bool clearSecret = FormField<CheckBox>("ClearGatewaySecret").IsChecked == true;
        var defaults = DraftDefaults();
        await RunOperationAsync(async token =>
        {
            var before = _displayedIdentity;
            switch (kind)
            {
                case AiConnectionProfile.ChatGpt when id is null:
                    StatusText.Text = "请在系统浏览器中完成授权。";
                    await _connection.SaveOAuthAsync(id, name, token);
                    break;
                case AiConnectionProfile.ChatGpt:
                    await _connection.RenameProfileAsync(id!, name, token, defaults);
                    break;
                case AiConnectionProfile.Magpie:
                    await _connection.SaveMagpieAsync(id, name, baseUrl, clearSecret ? "" : secret.Length == 0 ? null : secret, token, defaults);
                    break;
                case AiConnectionProfile.LegacyApiKey when id is not null:
                    await _connection.SaveLegacyApiKeyAsync(id, name, secret, token, defaults);
                    break;
                default: throw new InvalidOperationException("不支持编辑此连接类型。");
            }
            if (_disposed) return;
            var saved = AiCredentials.Load();
            if (ReferenceEquals(FormHost.Content, form)) ShowList(saved);
            else RefreshAccounts(saved);
            StatusText.Text = id is null ? $"已添加「{name}」。可在列表中激活。" : $"已保存「{name}」。";
            if (saved.HasConnection && before != saved.ConnectionIdentity)
                await LoadModelsForIdentityAsync(saved.ConnectionIdentity, token);
        });
    }

    private async void Logout_Click(object sender, RoutedEventArgs e)
    {
        if (_editorId is not { } id) return;
        var form = FormHost.Content;
        await RunOperationAsync(async token =>
        {
            var message = await _connection.LogoutProfileAsync(id, token);
            if (_disposed) return;
            var saved = AiCredentials.Load();
            RefreshAccounts(saved);
            if (ReferenceEquals(FormHost.Content, form))
            {
                FormField<TextBlock>("OAuthDetails").Text = "尚未登录 ChatGPT。";
                FormField<Button>("ReauthorizeButton").Content = "登录 ChatGPT";
                FormField<Button>("LogoutButton").IsEnabled = false;
            }
            StatusText.Text = message;
        });
    }

    private async void DeleteConnection_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not FrameworkElement { DataContext: ConnectionRow row }) return;
        var content = new StackPanel { Width = 330, Margin = new(20) };
        content.Children.Add(new TextBlock { Text = $"删除「{row.Name}」？", TextWrapping = TextWrapping.Wrap });
        var detail = new TextBlock { Text = $"{row.Description}\n将移除本机保存的连接配置与凭据。", TextWrapping = TextWrapping.Wrap, Margin = new(0, 6, 0, 0) };
        detail.SetResourceReference(TextBlock.ForegroundProperty, "Muted");
        content.Children.Add(detail);
        var cancel = new Button { Content = "取消", IsCancel = true, IsDefault = true };
        var remove = new Button { Content = "删除" };
        var actions = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Margin = new(0, 16, 0, 0) };
        actions.Children.Add(cancel);
        actions.Children.Add(remove);
        content.Children.Add(actions);
        var dialog = new Window { Title = "删除连接", Owner = Window.GetWindow(this), Content = content,
            ShowInTaskbar = false, SizeToContent = SizeToContent.WidthAndHeight, ResizeMode = ResizeMode.NoResize,
            WindowStartupLocation = WindowStartupLocation.CenterOwner };
        WindowTheme.Attach(dialog);
        dialog.Loaded += (_, _) => cancel.Focus();
        remove.Click += (_, _) => dialog.DialogResult = true;
        if (dialog.ShowDialog() != true) return;
        await RunOperationAsync(async token =>
        {
            await _connection.DeleteProfileAsync(row.Id, token);
            if (_disposed) return;
            RefreshAccounts();
            StatusText.Text = $"已删除「{row.Name}」。";
        });
    }
}
