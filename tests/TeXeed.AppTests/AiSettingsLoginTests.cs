using System.Net;
using System.Net.Http;
using System.Text;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;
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
            var old = request.Headers.Authorization?.Parameter == "old-test-key";
            if (old) { OldEntered.TrySetResult(); await OldRelease.Task; }
            var retry = request.Headers.Authorization?.Parameter == "retry-test-key";
            if (retry && Interlocked.Increment(ref _retryCalls) == 1) { RetryEntered.TrySetResult(); await RetryRelease.Task; }
            var id = old ? "gpt-old-fixture" : retry ? "gpt-retry-fixture" : "gpt-new-fixture";
            return new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent("{\"data\":[{\"id\":\"" + id + "\"}]}", Encoding.UTF8, "application/json") };
        }
    }

    private static async Task CheckAiSettingsLoginAsync(MainWindow owner)
    {
        static void Check(bool value, string message) { if (!value) throw new InvalidOperationException(message); }
        using var handler = new SettingsCatalogHandler();
        using var connection = new AiConnection(handler);
        using var settings = new AiSettingsPanel(connection);
        var initial = new AiCredentials { ActiveClient = "client-a", Accounts = [
            new AiAccount { ClientId = "client-a", Subject = "a", Email = "a@example.invalid", WorkspaceName = "个人账户" },
            new AiAccount { ClientId = "client-b", Subject = "a", Email = "a@example.invalid" }
        ] };
        initial.Save();
        var host = new Window { Owner = owner, Width = 760, Height = 680, Content = settings, ShowInTaskbar = false };
        host.Show(); host.UpdateLayout();
        try
        {
            await Task.Delay(100);
            var options = (StackPanel)settings.FindName("ConnectionOptions");
            var cancel = (Button)settings.FindName("CancelButton");
            var accounts = (ComboBox)settings.FindName("Accounts");
            var status = (TextBlock)settings.FindName("StatusText");
            AiSettingsPanel.AccountChoice Choice(string client) => accounts.Items.Cast<AiSettingsPanel.AccountChoice>()
                .Single(choice => choice.Account.ClientId == client);
            Task Run(Func<CancellationToken, Task> work) => (Task)Invoke(settings, "RunOperationAsync", work)!;
            async Task Until(Func<bool> condition)
            {
                for (var i = 0; i < 100 && !condition(); i++) await Task.Delay(20);
                Check(condition(), "Timed out waiting for settings operation");
            }

            var started = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            var waiting = Run(async token => { started.TrySetResult(); await Task.Delay(Timeout.Infinite, token); });
            await started.Task;
            Check(options.IsEnabled && accounts.IsEnabled && cancel.IsEnabled, "An in-progress login disabled the settings page");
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
            Check(Choice("client-a").Label == "个人账户 · a@example.invalid" && Choice("client-b").Label == "未命名工作区 2 · a@example.invalid",
                "Same-email accounts must be distinguishable without client IDs");
            accounts.SelectedItem = Choice("client-b");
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

            credentials = AiCredentials.Load();
            credentials.UseApiKey = false;
            foreach (var account in credentials.Accounts)
            {
                account.AccessToken = "test-token-" + account.ClientId;
                account.ExpiresAt = DateTimeOffset.UtcNow.AddHours(1);
            }
            credentials.Save();
            settings.RefreshAccounts();
            using var composer = new AiPanel(connection, settings);
            var workspaceText = (TextBlock)composer.FindName("WorkspaceText");
            var accountStatus = (TextBlock)settings.FindName("AccountStatus");
            var nameButton = (Button)settings.FindName("WorkspaceNameButton");
            Check(Grid.GetColumn((TextBlock)composer.FindName("ContextUsageText")) < Grid.GetColumn(workspaceText)
                && Grid.GetColumn(workspaceText) < Grid.GetColumn((ComboBox)composer.FindName("ModelPicker"))
                && !workspaceText.Focusable, "Workspace should be static text between context usage and model");
            Check(workspaceText.Text == "未命名工作区 2", "Composer did not identify an existing unnamed registration");
            var dialogWork = settings.Dispatcher.InvokeAsync(() =>
            {
                var dialog = Application.Current.Windows.OfType<Window>().Single(window => window.Title == "工作区名称");
                var content = (StackPanel)dialog.Content;
                content.Children.OfType<TextBox>().Single().Text = " 示例团队 ";
                content.Children.OfType<StackPanel>().Single().Children.OfType<Button>().Single(button => button.IsDefault)
                    .RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            }, DispatcherPriority.Background);
            nameButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            await dialogWork.Task;
            await Until(() => workspaceText.Text == "示例团队");
            credentials = AiCredentials.Load();
            Check(Choice("client-b").Label == "示例团队 · a@example.invalid" && accountStatus.Text == "ChatGPT · 示例团队 · a@example.invalid"
                && credentials.Active?.WorkspaceName == "示例团队" && credentials.Accounts[0].WorkspaceName == "个人账户"
                && credentials.Model == "gpt-retry-fixture", "Naming a work registration affected another workspace or the model");
            accounts.SelectedItem = Choice("client-a");
            await Until(() => !settings.IsBusy && workspaceText.Text == "个人账户");
            credentials = AiCredentials.Load();
            credentials.UseApiKey = true;
            credentials.Save();
            settings.RefreshAccounts();
            Check(workspaceText.Text == "API Key", "API Key mode showed a ChatGPT workspace");
            credentials.ApiKey = "";
            credentials.Save();
            settings.RefreshAccounts();
            Check(workspaceText.Text == "未登录", "Missing credentials showed an active workspace");
            credentials.UseApiKey = false;
            credentials.Save();
            settings.RefreshAccounts();

            var deleteButton = (Button)settings.FindName("DeleteAccountButton");
            async Task DeleteFromPicker(string label, bool confirm)
            {
                Check(deleteButton.IsEnabled, "A selected registration must be deletable");
                var click = settings.Dispatcher.InvokeAsync(() =>
                {
                    var dialog = Application.Current.Windows.OfType<Window>().Single(window => window.Title == "删除连接");
                    try
                    {
                        var content = (StackPanel)dialog.Content;
                        Check(content.Children.OfType<TextBlock>().First().Text.Contains(label), "Confirmation did not identify the selected account");
                        var buttons = content.Children.OfType<StackPanel>().Single().Children.OfType<Button>().ToArray();
                        Check(buttons.Single(button => button.IsDefault).IsCancel, "Deleting must not be the default action");
                        if (confirm)
                            buttons.Single(button => Equals(button.Content, "删除")).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                        else
                            dialog.DialogResult = false;
                    }
                    finally { if (dialog.IsVisible) dialog.Close(); }
                }, DispatcherPriority.Background);
                deleteButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                await click.Task;
                await Until(() => !settings.IsBusy);
            }

            await DeleteFromPicker("个人账户 · a@example.invalid", confirm: false);
            Check(AiCredentials.Load().Accounts.Count == 2 && ReferenceEquals(accounts.SelectedItem, Choice("client-a")), "Cancelling deleted or deselected the account");
            await DeleteFromPicker("个人账户 · a@example.invalid", confirm: true);
            credentials = AiCredentials.Load();
            Check(credentials.ActiveClient is null && credentials.Accounts.Single().ClientId == "client-b"
                && accounts.SelectedIndex == -1 && accounts.Items.Count == 1 && !deleteButton.IsEnabled
                && accountStatus.Text == "请选择账号或工作区" && workspaceText.Text == "未登录" && settings.SelectedModel is null,
                "Deleting a ChatGPT registration switched workspace, kept its catalog, or removed an unrelated registration");
            try
            {
                await connection.LoginAsync("client-a", CancellationToken.None);
                throw new Exception("A stale reauthorization opened after deletion");
            }
            catch (InvalidOperationException ex) when (ex.Message.Contains("已删除")) { }
            accounts.SelectedItem = Choice("client-b");
            await Until(() => !settings.IsBusy && workspaceText.Text == "示例团队");
            credentials = AiCredentials.Load();
            credentials.ApiKey = "new-test-key";
            credentials.UseApiKey = true;
            credentials.Save();
            settings.RefreshAccounts();
            await settings.LoadModelsAsync(CancellationToken.None);
            await DeleteFromPicker("示例团队 · a@example.invalid", confirm: true);
            credentials = AiCredentials.Load();
            Check(credentials.Accounts.Count == 0 && credentials.ActiveClient is null && accounts.Items.Count == 0 && !deleteButton.IsEnabled
                && credentials.UseApiKey && credentials.ApiKey == "new-test-key" && credentials.Model == "gpt-new-fixture"
                && settings.SelectedModel?.Id == "gpt-new-fixture" && workspaceText.Text == "API Key",
                "Deleting the only ChatGPT registration affected the saved API connection");
            Console.WriteLine("PASS: settings stay usable during login, cancellation, failure, retry, account switch and stale catalog.");
            Console.WriteLine("PASS: settings and the composer show the same saved workspace, including same-email and API Key cases.");
            Console.WriteLine("PASS: confirmed deletion removes only the selected local registration and does not switch credentials.");
        }
        finally { handler.OldRelease.TrySetResult(); handler.RetryRelease.TrySetResult(); host.Close(); }
    }
}
