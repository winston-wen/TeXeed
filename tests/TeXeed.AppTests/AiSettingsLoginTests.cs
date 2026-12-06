using System.IO;
using System.Net;
using System.Net.Http;
using System.Text;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;
using System.Windows.Controls.Primitives;
using TeXeed.App;
using TeXeed.App.AI;
using TeXeed.App.Controls;

internal static partial class Program
{
    private sealed class SettingsCatalogHandler : HttpMessageHandler
    {
        internal readonly TaskCompletionSource OldEntered = new(TaskCreationOptions.RunContinuationsAsynchronously);
        internal readonly TaskCompletionSource OldRelease = new(TaskCreationOptions.RunContinuationsAsynchronously);
        internal readonly TaskCompletionSource RetryEntered = new(TaskCreationOptions.RunContinuationsAsynchronously);
        internal readonly TaskCompletionSource RetryRelease = new(TaskCreationOptions.RunContinuationsAsynchronously);
        private int _retryCalls;
        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken token)
        {
            if (request.RequestUri!.IsLoopback)
            {
                var body = request.RequestUri.AbsolutePath == "/api/hello" ? """{"name":"magpie","version":"fixture"}"""
                    : """{"data":[{"id":"codex/example-a","reasoning_levels":["low","high"]},{"id":"codex/example-b","reasoning_levels":["low","high"]}]}""";
                return new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent(body, Encoding.UTF8, "application/json") };
            }
            var old = request.Headers.Authorization?.Parameter == "old-test-key";
            if (old) { OldEntered.TrySetResult(); await OldRelease.Task; }
            var retry = request.Headers.Authorization?.Parameter == "retry-test-key";
            if (retry && Interlocked.Increment(ref _retryCalls) == 1) { RetryEntered.TrySetResult(); await RetryRelease.Task; }
            var id = old ? "gpt-old-fixture" : retry ? "gpt-retry-fixture" : "gpt-new-fixture";
            return new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent("{\"data\":[{\"id\":\"" + id + "\"}]}", Encoding.UTF8, "application/json") };
        }
    }

    private static async Task CheckAiSettingsLoginAsync(MainWindow owner, string output)
    {
        static void Check(bool value, string message) { if (!value) throw new InvalidOperationException(message); }
        using var handler = new SettingsCatalogHandler();
        using var connection = new AiConnection(handler);
        using var settings = new AiSettingsPanel(connection);
        var initial = new AiCredentials { ActiveClient = "client-a", Accounts = [
            new AiAccount { ClientId = "client-a", Subject = "a", Email = "a@example.invalid", WorkspaceName = "个人账户", AccessToken = "test-a", ExpiresAt = DateTimeOffset.UtcNow.AddDays(1) },
            new AiAccount { ClientId = "client-b", Subject = "a", Email = "a@example.invalid", AccessToken = "test-b", ExpiresAt = DateTimeOffset.UtcNow.AddDays(1) }
        ] };
        initial.Save();
        var host = new Window { Owner = owner, Width = 760, Height = 680, Content = settings, ShowInTaskbar = false };
        host.Show(); host.UpdateLayout();
        try
        {
            await Task.Delay(100);
            var options = (StackPanel)settings.FindName("ConnectionOptions");
            var cancel = (Button)settings.FindName("CancelButton");
            var rows = (ItemsControl)settings.FindName("ConnectionRows");
            T Control<T>(string name) where T : FrameworkElement =>
                Descendants<T>(settings).Single(c => c.Name == name && c.IsVisible);
            T RowControl<T>(string profileName, string name) where T : ButtonBase
            {
                settings.UpdateLayout();
                return Descendants<T>(rows).Single(c => c.Name == name && c.DataContext is AiSettingsPanel.ConnectionRow r && r.Name == profileName);
            }
            static void Click(ButtonBase button) => button.RaiseEvent(new RoutedEventArgs(ButtonBase.ClickEvent));
            async Task Activate(string name)
            {
                Click(RowControl<ToggleButton>(name, "ActivateConnection"));
                await WaitUntilAsync(() => !settings.IsBusy, "Activation did not finish");
                settings.UpdateLayout();
            }
            void Press(string name) { settings.UpdateLayout(); Click(Control<Button>(name)); settings.UpdateLayout(); }
            var status = (TextBlock)settings.FindName("StatusText");
            Task Run(Func<CancellationToken, Task> work) => (Task)Invoke(settings, "RunOperationAsync", work)!;
            async Task Until(Func<bool> condition)
            {
                for (var i = 0; i < 100 && !condition(); i++) await Task.Delay(20);
                Check(condition(), "Timed out waiting for settings operation");
            }

            var started = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            var waiting = Run(async token => { started.TrySetResult(); await Task.Delay(Timeout.Infinite, token); });
            await started.Task;
            Check(options.IsEnabled && rows.IsEnabled && cancel.IsEnabled, "An in-progress login disabled the settings page");
            cancel.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            await waiting.WaitAsync(TimeSpan.FromSeconds(5));
            Check(options.IsEnabled && !cancel.IsEnabled && status.Text.Contains("取消"), "Cancelling login did not restore the settings page");

            await Run(_ => Task.FromException(new InvalidOperationException("授权失败测试")));
            Check(options.IsEnabled && !cancel.IsEnabled && status.Text == "授权失败测试", "Failed login did not restore the settings page");
            var retried = false;
            await Run(_ => { retried = true; return Task.CompletedTask; });
            Check(retried && options.IsEnabled, "Settings could not retry after login failure");

            started = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            waiting = Run(async token => { started.TrySetResult(); await Task.Delay(Timeout.Infinite, token); });
            await started.Task;
            Check(RowControl<ToggleButton>("个人账户", "ActivateConnection").IsChecked == true &&
                RowControl<ToggleButton>("未命名工作区 2", "ActivateConnection").IsChecked == false,
                "Independent registrations with the same email lost their saved selection");
            await Activate("未命名工作区 2");
            await waiting.WaitAsync(TimeSpan.FromSeconds(5));
            await Until(() => !settings.IsBusy && AiCredentials.Load().ActiveClient == "client-b");
            Check(options.IsEnabled, "Switching an existing account left settings disabled");

            var release = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            started = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            waiting = Run(async token => { started.TrySetResult(); try { await Task.Delay(Timeout.Infinite, token); } catch (OperationCanceledException) { await release.Task; throw; } });
            await started.Task;
            var obsoleteStarted = false; var newestStarted = false;
            var obsolete = Run(_ => { obsoleteStarted = true; return Task.CompletedTask; });
            var newest = Run(_ => { newestStarted = true; return Task.CompletedTask; });
            Check(options.IsEnabled, "Waiting to replace login disabled the settings page");
            release.TrySetResult(); await Task.WhenAll(waiting, obsolete, newest).WaitAsync(TimeSpan.FromSeconds(5));
            Check(!obsoleteStarted && newestStarted, "Rapid replacement operations did not retain the latest request");

            release = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            started = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            waiting = Run(async token => { started.TrySetResult(); try { await Task.Delay(Timeout.Infinite, token); } catch (OperationCanceledException) { await release.Task; throw; } });
            await started.Task;
            var cancelledReplacementStarted = false;
            var cancelledReplacement = Run(_ => { cancelledReplacementStarted = true; return Task.CompletedTask; });
            cancel.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            release.TrySetResult(); await Task.WhenAll(waiting, cancelledReplacement).WaitAsync(TimeSpan.FromSeconds(5));
            Check(!cancelledReplacementStarted && options.IsEnabled && !cancel.IsEnabled, "Cancelling also needs to cancel a queued replacement");

            var credentials = AiCredentials.Load(); credentials.UseApiKey = true; credentials.ApiKey = "old-test-key"; credentials.Save();
            var oldLoad = settings.LoadModelsAsync(CancellationToken.None);
            await handler.OldEntered.Task.WaitAsync(TimeSpan.FromSeconds(5));
            credentials = AiCredentials.Load(); credentials.ApiKey = "new-test-key"; credentials.Save();
            var newLoad = settings.LoadModelsAsync(CancellationToken.None);
            await newLoad.WaitAsync(TimeSpan.FromSeconds(5));
            handler.OldRelease.TrySetResult();
            try { await oldLoad; } catch (OperationCanceledException) { }
            Check(settings.SelectedModel?.Id == "gpt-new-fixture" && AiCredentials.Load().Model == "gpt-new-fixture",
                "A stale model response replaced the selected account's catalog");
            credentials = AiCredentials.Load(); credentials.ApiKey = "retry-test-key"; credentials.Save();
            using var retryCancellation = new CancellationTokenSource();
            var cancelledLoad = settings.LoadModelsAsync(retryCancellation.Token);
            await handler.RetryEntered.Task.WaitAsync(TimeSpan.FromSeconds(5));
            retryCancellation.Cancel();
            var retriedLoad = settings.LoadModelsAsync(CancellationToken.None);
            await retriedLoad.WaitAsync(TimeSpan.FromSeconds(5));
            handler.RetryRelease.TrySetResult();
            try { await cancelledLoad; } catch (OperationCanceledException) { }
            Check(settings.SelectedModel?.Id == "gpt-retry-fixture", "Retry reused a cancelled catalog request");

            settings.RefreshAccounts();
            using var composer = new AiPanel(connection, settings);
            var workspaceText = (TextBlock)composer.FindName("WorkspaceText");
            await Activate("未命名工作区 2");
            Check(workspaceText.Text == "未命名工作区 2", "Composer did not update to the active connection");
            Click(RowControl<Button>("未命名工作区 2", "EditConnection"));
            settings.UpdateLayout();
            Check(!Descendants<Button>(settings).Any(b => b.IsVisible && b.Name is "OAuthChoice" or "MagpieChoice"),
                "Edit page offered a type change");
            Control<TextBox>("ConnectionNameBox").Text = "工作账号";
            Press("SaveConnectionButton");
            await Until(() => !settings.IsBusy && workspaceText.Text == "工作账号");

            Press("NewConnectionButton");
            Check(Control<Button>("OAuthChoice").IsVisible && Control<Button>("MagpieChoice").IsVisible &&
                !Descendants<Button>(settings).Any(b => b.IsVisible && Equals(b.Content, "API Key")),
                "Wizard must offer exactly OAuth and Magpie connection types");
            Check(Control<Button>("OAuthChoice").IsKeyboardFocused, "The new connection wizard did not focus its OAuth choice");
            Press("OAuthChoice");
            Check(Control<TextBox>("ConnectionNameBox").IsKeyboardFocused, "The OAuth editor did not focus the connection name");
            Press("BackButton");
            Check(Control<Button>("OAuthChoice").IsKeyboardFocused, "Going back did not restore the OAuth choice focus");
            Press("BackButton");
            Check(Control<Button>("NewConnectionButton").IsKeyboardFocused, "Returning to the list did not focus New Connection");
            Console.WriteLine("PASS: AI connection wizard keyboard focus follows the type picker, editor and list");

            Press("NewConnectionButton");
            Press("MagpieChoice");
            var nameBox = Control<TextBox>("ConnectionNameBox");
            nameBox.Text = "网关测试";
            Control<TextBox>("MagpieEndpointBox").Text = "http://127.0.0.1:3425/v1";
            Control<PasswordBox>("SecretBox").Password = "fixture-gateway";
            Press("SaveConnectionButton");
            await Until(() => !settings.IsBusy && AiCredentials.Load().Profiles.Any(p => p.Name == "网关测试"));
            Check(workspaceText.Text == "工作账号", "Creating a connection took over the active account");
            await Activate("网关测试");
            Check(workspaceText.Text == "网关测试" && Descendants<ToggleButton>(rows).Count(b => b.IsChecked == true) == 1,
                "Activation did not select just one row");

            Click(RowControl<Button>("个人账户", "EditConnection"));
            settings.UpdateLayout();
            Control<TextBox>("ConnectionNameBox").Text = "另一账号";
            Press("SaveConnectionButton");
            await Until(() => !settings.IsBusy && AiCredentials.Load().Profiles.Any(p => p.Name == "另一账号"));
            Check(workspaceText.Text == "网关测试", "Editing an inactive profile changed the active connection");
            Check(!Descendants<ComboBox>(settings).Any(b => b.IsVisible), "Model selectors appeared on the list page");
            Capture(host, Path.Combine(output, "connection-list.png"));
            Click(RowControl<Button>("网关测试", "EditConnection"));
            settings.UpdateLayout();
            Check(Control<PasswordBox>("SecretBox").Password.Length == 0, "Edit page exposed a stored key");
            var currentDefault = AiCredentials.Load().Model;
            var alternative = currentDefault == "codex/example-b" ? "codex/example-a" : "codex/example-b";
            void PickDifferentDefaults()
            {
                var picker = Control<ComboBox>("ProfileModels");
                picker.SelectedItem = picker.Items.OfType<AiModel>().Single(m => m.Id == alternative);
                var strength = Control<ComboBox>("ProfileReasoning");
                strength.SelectedItem = strength.Items.OfType<AiEffort>().Single(e => e.Value == "high");
            }
            PickDifferentDefaults();
            Check(settings.SelectedModel?.Id == currentDefault && AiCredentials.Load().Model == currentDefault,
                "The edited defaults escaped the form before saving");
            Capture(host, Path.Combine(output, "connection-edit.png"));
            Press("BackButton");
            Click(RowControl<Button>("网关测试", "EditConnection"));
            settings.UpdateLayout();
            Check(((AiModel)Control<ComboBox>("ProfileModels").SelectedItem).Id == currentDefault, "Cancel saved an edited default");
            PickDifferentDefaults();
            Press("SaveConnectionButton");
            await Until(() => !settings.IsBusy && settings.SelectedModel?.Id == alternative && AiCredentials.Load().ReasoningEffort == "high");
            await Activate("工作账号");
            await Activate("网关测试");
            Check(settings.SelectedModel?.Id == alternative && settings.SelectedEffort == "high",
                "Reactivating a connection lost its model or reasoning default");

            await Activate("网关测试");
            Check(AiCredentials.Load().ActiveProfileId is null && !AiSettingsPanel.HasConnection() &&
                !Descendants<ToggleButton>(rows).Any(b => b.IsChecked == true), "Disabling the last connection activated a fallback");
            var project = Path.Combine(output, "disconnected-draft.tex");
            await composer.SetProjectAsync(project);
            ((TextBox)composer.FindName("Composer")).Text = "停用期间写的草稿";
            await composer.SubmitAsync();
            Check(((TextBox)composer.FindName("Composer")).Text == "停用期间写的草稿" && AiStorage.Load(project).Turns.Count == 0,
                "A submission with every connection off consumed the draft or created a turn");

            async Task DeleteFromList(string label, bool confirm)
            {
                var dialogWork = settings.Dispatcher.InvokeAsync(() =>
                {
                    var dialog = Application.Current.Windows.OfType<Window>().Single(w => w.Title == "删除连接");
                    try
                    {
                        Check(Descendants<TextBlock>(dialog).Any(t => t.Text.Contains(label)), "Confirmation did not identify the profile");
                        var cancelButton = Descendants<Button>(dialog).Single(b => b.IsCancel);
                        Check(cancelButton.IsDefault, "Enter should cancel a deletion");
                        if (confirm) Click(Descendants<Button>(dialog).Single(b => Equals(b.Content, "删除")));
                        else dialog.DialogResult = false;
                    }
                    finally { if (dialog.IsVisible) dialog.Close(); }
                }, DispatcherPriority.Background);
                Click(RowControl<Button>(label, "DeleteConnection"));
                await dialogWork.Task;
                await Until(() => !settings.IsBusy);
                settings.UpdateLayout();
            }
            await Activate("网关测试");
            await DeleteFromList("网关测试", false);
            Check(AiCredentials.Load().ActiveProfile?.Name == "网关测试", "Cancel deleted or disabled the active connection");
            await DeleteFromList("另一账号", true);
            Check(AiCredentials.Load().ActiveProfile?.Name == "网关测试", "Deleting another connection changed the active one");
            await DeleteFromList("网关测试", true);
            var remaining = AiCredentials.Load();
            Check(remaining.ActiveProfileId is null && remaining.Profiles.Count == 2 &&
                remaining.Profiles.Any(p => p.Kind == AiConnectionProfile.LegacyApiKey) && settings.SelectedModel is null,
                "Deleting the active profile chose a fallback or lost an unrelated saved connection");
            using var reopened = new AiSettingsPanel(connection);
            reopened.RefreshAccounts();
            Check(!AiSettingsPanel.HasConnection() && ((ItemsControl)reopened.FindName("ConnectionRows")).Items.Count == 2,
                "Reopening the settings did not restore the list and all-off selection");
            Console.WriteLine("PASS: create, edit, mutually exclusive activation, all off, confirmed deletion, disconnected drafts and catalog races.");
        }
        finally { handler.OldRelease.TrySetResult(); handler.RetryRelease.TrySetResult(); host.Close(); }
    }
}
