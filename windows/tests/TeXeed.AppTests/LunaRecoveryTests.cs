using System.IO;
using System.Net;
using System.Net.Http;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using TeXeed.App;
using TeXeed.App.AI;
using TeXeed.App.Controls;

internal static partial class Program
{
    // Only the first catalog request and the first submission fail locally.
    // All successful responses come from the actual service.
    private sealed class LunaFaults() : DelegatingHandler(new HttpClientHandler { AllowAutoRedirect = false })
    {
        internal int CatalogCalls, Submissions;
        internal bool InjectLoginFailure = true;
        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken token)
        {
            if (request.RequestUri?.AbsoluteUri == "https://api.openai.com/v1/models" && request.Method == HttpMethod.Get)
            {
                if (Interlocked.Increment(ref CatalogCalls) == 1) return new(HttpStatusCode.ServiceUnavailable);
            }
            else
            {
                if (request.RequestUri?.AbsoluteUri != "https://api.openai.com/v1/responses" || request.Method != HttpMethod.Post)
                    throw new InvalidOperationException("Unexpected destination");
                using var json = JsonDocument.Parse(await request.Content!.ReadAsStringAsync(token));
                var input = JsonSerializer.Serialize(json.RootElement.GetProperty("input"), new JsonSerializerOptions
                {
                    Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping
                });
                if (input.Contains("登录或密钥已失效")) Console.WriteLine("Failure notice leaked to retry");
                if (input.Contains("DRAFT-719")) Console.WriteLine("Draft leaked to retry");
                if (json.RootElement.GetProperty("model").GetString() != DailyModel || input.Contains("DRAFT-719") ||
                    input.Contains("PRIVATE_MARKER") || input.Contains("登录或密钥已失效"))
                    throw new InvalidOperationException("Unexpected request content");
                if (Interlocked.Increment(ref Submissions) == 1 && InjectLoginFailure)
                    return new(HttpStatusCode.Unauthorized) { Content = new StringContent("""{"error":{"message":"PRIVATE_MARKER"}}""") };
            }
            return await base.SendAsync(request, token);
        }
    }

    private static async Task CheckLunaRecoveryAsync(MainWindow owner, string output)
    {
        var project = Path.Combine(output, "retry", "notes.md");
        Directory.CreateDirectory(Path.GetDirectoryName(project)!);
        File.WriteAllText(project, "# 练习\n");
        var key = AiStorage.DirectoryKey(project);
        const string draft = "DRAFT-719";
        foreach (var retry in new[] { false, true })
        {
            var faults = new LunaFaults { InjectLoginFailure = !retry };
            using var connection = new AiConnection(faults);
            using var panel = new AiPanel(connection);
            panel.InitializeBranchUi();
            var store = await AiWorkspaceStore.LoadDirectoryAsync(project);
            panel.Bind(store, store.Book.Active.Id);
            var chat = panel.Conversation;
            chat.SelectedModelId = DailyModel;
            chat.SelectedReasoningEffort = "";
            chat.Permission = AiPermission.ReadOnly;
            Invoke(panel, "SyncPermission");
            await panel.Settings.LoadModelsAsync(default);
            if (faults.CatalogCalls != 2 || !panel.Settings.AvailableModels.Any(m => m.Id == DailyModel))
                throw new Exception("Catalog retry failed");
            var host = new Window { Owner = owner, Content = panel, Width = 720, Height = 660, ShowActivated = false };
            host.Show();
            try
            {
                var composer = (TextBox)panel.FindName("Composer");
                if (!retry)
                {
                    composer.Text = "只输出算式 6×7 的十进制结果，不用工具。";
                    await panel.SubmitAsync();
                    composer.Text = draft;
                    await panel.SaveAsync();
                    if (faults.Submissions != 1) throw new Exception("Permanent failure automatically resent");
                }
                else
                {
                    var failed = chat.Turns.Single();
                    var notice = failed.Segments.Single(s => s.Id == "failure");
                    if (!failed.IsIncomplete || !notice.Text.Contains("登录") || !notice.Details.Contains("重新登录") ||
                        JsonSerializer.Serialize(failed).Contains("PRIVATE_MARKER") || composer.Text != draft)
                        throw new Exception("Failure history was not recovered");
                    await Task.Delay(300);
                    var view = Descendants<AiActivityView>(panel).Single(v => v.DataContext is AiSegment { Id: "failure" });
                    view.IsExpanded = true;
                    await Task.Delay(200);
                    Capture(host, Path.Combine(output, "login.png"));
                    var button = Descendants<Button>(panel).Single(b =>
                        System.Windows.Automation.AutomationProperties.GetName(b) == "重试本轮" && b.IsVisible);
                    button.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                    await WaitUntilAsync(() => panel.HasActiveOperation && ((Button)panel.FindName("QueueButton")).IsEnabled, "Retry did not start");
                    if (composer.Text != draft) throw new Exception("Retry consumed independent draft");
                    composer.Text = "只输出算式 7×9 的十进制结果，不用工具。";
                    await CallAsync(panel, "AddFollowUpAsync", "queue");
                    if (AiFollowUpQueue.Load(chat).Items.Count != 1) throw new Exception("Queue not saved");
                    composer.Text = draft;
                    await panel.SaveAsync();
                    for (var n = 0; n < 1200 && (chat.Turns.Count < 3 || panel.HasActiveOperation || chat.Turns[^1].IsIncomplete); n++)
                        await Task.Delay(150);
                    await Task.Delay(350);
                    Capture(host, Path.Combine(output, "queue.png"));
                    Console.WriteLine($"Luna recovery submissions={faults.Submissions}, turns={chat.Turns.Count}");
                }
                await panel.StopAndSaveAsync();
            }
            finally { host.Content = null; host.Close(); }
        }
        var saved = AiStorage.Load(key);
        var answers = saved.Turns.Where(t => !t.IsIncomplete).ToList();
        if (answers.Count != 2 || !answers[0].Answer.Contains("42") || !answers[1].Answer.Contains("63") ||
            answers.Any(t => t.Model != DailyModel) || saved.Draft != draft || AiFollowUpQueue.Load(saved.Active).Items.Count != 0)
            throw new Exception("Reopened queue, answers or draft mismatch");
        Console.WriteLine("PASS 503 catalog retry, 401 persisted, Luna retry, queue and independent draft");
    }
}
