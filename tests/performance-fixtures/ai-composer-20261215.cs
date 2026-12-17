using System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.Http;
using System.Text;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;
using TeXeed.App;
using TeXeed.App.AI;
using TeXeed.App.Controls;

internal static partial class Program
{
    private sealed class Recorder(bool wait) : HttpMessageHandler
    {
        internal readonly TaskCompletionSource Entered = new(TaskCreationOptions.RunContinuationsAsynchronously);
        internal readonly TaskCompletionSource Release = new(TaskCreationOptions.RunContinuationsAsynchronously);
        public readonly List<string> Bodies = [];
        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken token)
        {
            var body = await request.Content!.ReadAsStringAsync(token);
            Bodies.Add(body);
            if (Bodies.Count == 1 && wait) { Entered.TrySetResult(); await Release.Task.WaitAsync(token); }
            return new(HttpStatusCode.OK) { Content = new StringContent("data: {\"type\":\"response.output_text.delta\",\"delta\":\"done\"}\n\ndata: {\"type\":\"response.completed\",\"response\":{\"output\":[]}}\n\n", Encoding.UTF8, "text/event-stream") };
        }
    }
    private static async Task TestDeliveryAsync(MainWindow owner, string output)
    {
        using var handler = new Recorder(true);
        using var panel = new AiPanel(new AiConnection(handler));
        var project = Path.Combine(output, "fixture.tex");
        File.WriteAllText(project, @"\documentclass{article}");
        var host = new Window { Owner = owner, Width = 420, Height = 660, Content = panel, ShowInTaskbar = false, WindowStyle = WindowStyle.None, ResizeMode = ResizeMode.NoResize };
        host.Show(); await panel.SetProjectAsync(project);
        var composer = (TextBox)panel.FindName("Composer");
        var dock = (Panel)panel.FindName("FollowUpItems");
        var add = (Button)panel.FindName("AddButton");
        var service = (TextBlock)panel.FindName("WorkspaceText");
        Task Idle() => panel.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle).Task;
        async Task Measure(string label, Action change, FrameworkElement watch)
        {
            for (int i = -3; i < 9; ++i)
            {
                var bytes = GC.GetAllocatedBytesForCurrentThread();
                long start = Stopwatch.GetTimestamp();
                change(); await Idle();
                var ms = Stopwatch.GetElapsedTime(start).TotalMilliseconds;
                var total = GC.GetAllocatedBytesForCurrentThread() - bytes;
                if (i >= 0) Console.WriteLine(JsonSerializer.Serialize(new { label, i, ms, total, visible = Descendants<Control>(watch).Count(c => c.IsVisible), height = composer.ActualHeight }));
            }
        }
        async Task CapturePanel(string label, int width)
        {
            host.Width = width; await Task.Delay(110); await Idle(); host.UpdateLayout();
            Capture(host, Path.Combine(output, label + "-" + width + ".png"));
            foreach (var name in new[] { "Composer", "AddButton", "PermissionPicker", "EntriesButton", "AttachmentsButton", "WorkspaceText", "ContextUsageText", "ModelPicker", "EffortPicker", "SendControls" })
            {
                var x = (FrameworkElement)panel.FindName(name);
                if (x.IsVisible) Console.WriteLine($"{name} {x.TranslatePoint(new Point(), panel)} {x.ActualWidth:F1} x {x.ActualHeight:F1}");
            }
        }
        await Task.Delay(200);
        if (Environment.GetEnvironmentVariable("TEXEED_COMPOSER_FOCUS") == "1")
        {
            var strip = (Border)((FrameworkElement)panel.FindName("ComposerReferences")).Parent;
            var editor = (Border)panel.FindName("ComposerBorder");
            var other = (Button)panel.FindName("EntriesButton");
            composer.Text = "帮我检查这段文字。";
            host.Width = 780;
            host.Activate();
            foreach (var theme in new[] { "ristretto", "github-light-default" })
            {
                TeXeed.App.Services.ThemeManager.Apply(theme);
                await Task.Delay(120);
                await Idle();
                for (int i = -4; i < 12; ++i)
                {
                    var bytes = GC.GetAllocatedBytesForCurrentThread();
                    var start = Stopwatch.GetTimestamp();
                    if (!composer.Focus()) throw new Exception("focus input");
                    await Idle();
                    if (!editor.IsKeyboardFocusWithin) throw new Exception("input lost focus");
                    if (i == -2) await CapturePanel(theme + "-on", 780);
                    if (!other.Focus()) throw new Exception("focus strip");
                    await Idle();
                    var ms = Stopwatch.GetElapsedTime(start).TotalMilliseconds;
                    var total = GC.GetAllocatedBytesForCurrentThread() - bytes;
                    if (editor.IsKeyboardFocusWithin) throw new Exception("input retained focus");
                    if (i == -2) await CapturePanel(theme + "-off", 780);
                    if (i >= 0) Console.WriteLine(JsonSerializer.Serialize(new { label = theme, i, ms, total, visible = Descendants<Control>(panel).Count(c => c.IsVisible), height = composer.ActualHeight }));
                }
                Console.WriteLine($"{theme}: {strip.BorderBrush} {editor.BorderBrush}");
            }
            host.Close();
            return;
        }
        composer.Text = "看看这一段。";
        foreach (var width in new[] { 300, 360, 420, 780 }) await CapturePanel("offline", width);
        await Measure("resize", () => host.Width = host.Width == 420 ? 780 : 420, panel);
        host.Width = 420; await Idle();
        await Measure("menu", () => { add.ContextMenu!.PlacementTarget = add; add.ContextMenu.IsOpen = true; add.ContextMenu.UpdateLayout(); add.ContextMenu.IsOpen = false; }, panel);
        new AiCredentials { ApiKey = "fixture-not-real", UseApiKey = true }.Save();
        panel.Settings.RefreshWorkspaceLabel();
        var models = (ComboBox)panel.Settings.FindName("Models");
        models.ItemsSource = new[] { new AiModel("fixture", "测试模型") }; models.SelectedIndex = 0;
        composer.Text = "检查第二节的单位。";
        var first = panel.SubmitAsync();
        await handler.Entered.Task.WaitAsync(TimeSpan.FromSeconds(10));
        foreach (var message in new[] { "把第二节改成英文，但保留中文引文。", "统一公式编号。", "把摘要改成三段。" })
        {
            composer.Text = message;
            await CallAsync(panel, "AddFollowUpAsync", "queue");
        }
        await Task.Delay(100);
        await Measure("queue", () => Invoke(panel, "RefreshFollowUps"), dock);
        foreach (var width in new[] { 300, 360, 420, 780 }) await CapturePanel("queue", width);
        handler.Release.TrySetResult();
        await first.WaitAsync(TimeSpan.FromSeconds(10));
        await WaitUntilAsync(() => !panel.HasActiveOperation && ((AiNotebook)Field(panel, "_book")!).Turns.Count == 4, "pending");
        service.Text = "研究工作中的很长的服务名称";
        ((TextBlock)panel.FindName("ContextUsageText")).Text = "100%";
        models.ItemsSource = new[] { new AiModel("fixture", "A long reasoning model for academic research") }; models.SelectedIndex = 0;
        composer.Text = "检查这一段。";
        foreach (var width in new[] { 300, 360, 420, 780 }) await CapturePanel("long", width);
        TeXeed.App.Services.ThemeManager.Apply("github-light-default");
        await CapturePanel("light", 420); await CapturePanel("light", 780);
        host.Close();
    }
}
