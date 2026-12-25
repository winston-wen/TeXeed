using System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.Http;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Threading;
using TeXeed.App;
using TeXeed.App.AI;
using TeXeed.App.Controls;

internal static partial class Program
{
    private sealed class AnnotationResponse : HttpMessageHandler
    {
        internal TaskCompletionSource<JsonNode> Received = new(TaskCreationOptions.RunContinuationsAsynchronously);
        internal TaskCompletionSource StartReply = new(TaskCreationOptions.RunContinuationsAsynchronously);
        internal TaskCompletionSource FinishReply = new(TaskCreationOptions.RunContinuationsAsynchronously);

        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken token)
        {
            Received.SetResult(JsonNode.Parse(await request.Content!.ReadAsStringAsync(token))!);
            await StartReply.Task.WaitAsync(token);
            return new(HttpStatusCode.OK) { Content = new StreamContent(new AnnotationStream(FinishReply.Task)) };
        }
    }

    private sealed class AnnotationStream(Task finish) : MemoryStream(Encoding.UTF8.GetBytes(
        "data: {\"type\":\"response.completed\",\"response\":{\"output\":[]}}\n\n"))
    {
        private bool started;
        public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default)
        {
            if (!started)
            {
                started = true;
                return Encoding.UTF8.GetBytes("data: {\"type\":\"response.output_text.delta\",\"delta\":\"正在检查。\"}\n\n", buffer.Span);
            }
            await finish.WaitAsync(cancellationToken);
            return await base.ReadAsync(buffer, cancellationToken);
        }
    }

    private static async Task CheckLiveAnnotationTurnsAsync(MainWindow owner, string output)
    {
        using var handler = new AnnotationResponse();
        using var panel = new AiPanel(new AiConnection(handler));
        var project = Path.Combine(output, "live-annotation.tex");
        await panel.SetProjectAsync(project);
        var models = (ComboBox)panel.Settings.FindName("Models");
        models.ItemsSource = new[] { new AiModel("fixture", "测试模型") }; models.SelectedIndex = 0;
        var host = new Window { Owner = owner, Width = 820, Height = 720, Content = panel, Left = -3000,
            Top = -3000, ShowActivated = false, ShowInTaskbar = false };
        host.Show();
        var live = (MarkdownView)panel.FindName("LiveQuestion");
        var problems = new List<string>();
        var samples = new List<object>();
        const string first = "请标出 shape 和 dtype", second = "请检查 255 次多项式", third = "请解释系数的范围";
        const string prompt = "请看本轮", fourth = "比较基底", fifth = "检查零项";
        string[][] batches = [[first], [second], [third], [third], [fourth, fifth], [fifth, fourth],
            [fourth, fourth, second], [], [second, fifth], [], [""], ["", second]];
        var unselected = new AiEntry { Question = "留下的草稿", Selected = false };
        panel.AddEntry(unselected);
        var previousEntries = Array.Empty<AiEntry>();
        try
        {
            for (var i = 0; i < batches.Length; i++)
            {
                var expected = batches[i];
                var hasPrompt = i is >= 7 and <= 9;
                var entries = i == 3 ? previousEntries : expected.Select((q, j) => new AiEntry { Question = q,
                    Sources = [new("main.tex", j + 1, j + 1, 0, q.Length == 0 ? $"% TODO: SOURCE_{i}_{j} 核对公式下标" : $"SOURCE_{i}_{j}", "r")] }).ToArray();
                previousEntries = entries;
                handler.Received = new(TaskCreationOptions.RunContinuationsAsynchronously);
                handler.StartReply = new(TaskCreationOptions.RunContinuationsAsynchronously);
                handler.FinishReply = new(TaskCreationOptions.RunContinuationsAsynchronously);
                Button button;
                if (i == 3)
                    button = Descendants<Button>(panel).Single(b => b.IsVisible && AutomationProperties.GetName(b) == "重试本轮");
                else
                {
                    foreach (var entry in entries) panel.AddEntry(entry);
                    if (hasPrompt) ((TextBox)panel.FindName("Composer")).Text = prompt;
                    button = (Button)panel.FindName("SubmitButton");
                }
                await host.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
                var start = Stopwatch.GetTimestamp();
                var allocated = GC.GetAllocatedBytesForCurrentThread();
                button.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                await host.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
                host.UpdateLayout();
                samples.Add(new { turn = i + 1, ms = Stopwatch.GetElapsedTime(start).TotalMilliseconds,
                    bytes = GC.GetAllocatedBytesForCurrentThread() - allocated, visibleControls = Descendants<Control>(live).Count(c => c.IsVisible) });
                void CheckText(IEnumerable<MarkdownView> views, string phase)
                {
                    var visible = string.Join("\n", views.Where(v => v.IsVisible).Select(v =>
                        new TextRange(v.Document.ContentStart, v.Document.ContentEnd).Text.Trim()));
                    var labels = entries.Select(e => e.Question.Length == 0 ? e.Sources.Single().Text : e.Question);
                    if (hasPrompt) labels = labels.Prepend(prompt);
                    var offset = 0;
                    foreach (var label in labels)
                    {
                        var at = visible.IndexOf(label, offset, StringComparison.Ordinal);
                        if (at < 0) { problems.Add($"turn {i + 1} {phase}: missing '{label}' in '{visible}'"); break; }
                        offset = at + label.Length;
                    }
                    if (batches.SelectMany(batch => batch).Append(unselected.Question).Except(expected).Where(q => q.Length > 0).Any(visible.Contains))
                        problems.Add($"turn {i + 1} {phase}: unexpected annotation in '{visible}'");
                }
                CheckText([live], "on send");
                var payload = await handler.Received.Task.WaitAsync(TimeSpan.FromSeconds(10));
                var latest = payload["input"]!.AsArray().Last(item => item?["role"]?.ToString() == "user")!["content"]!;
                var text = latest is JsonArray parts ? string.Join("\n", parts.Select(p => p?["text"]?.ToString())) : latest.ToString();
                var sourceOrder = entries.Select(e => text.IndexOf(e.Sources.Single().Text, StringComparison.Ordinal)).ToArray();
                if (text.Contains("请结合统一问题分析此处。") || sourceOrder.Any(at => at < 0) || !sourceOrder.SequenceEqual(sourceOrder.Order()) ||
                    text.Split("SOURCE_").Length - 1 != expected.Length || expected.Any(q => !text.Contains(q)) ||
                    text.Contains(unselected.Question) || hasPrompt && !text.Contains(prompt))
                    throw new Exception($"turn {i + 1}: unexpected current request: {text}");
                if (!panel.AnnotationEntries.SequenceEqual([unselected]) ||
                    !((ItemsControl)panel.FindName("Entries")).Items.Cast<AiEntry>().SequenceEqual([unselected]))
                    throw new Exception("Pending annotations do not match the unsent list");
                CheckText([live], "waiting");
                handler.StartReply.SetResult();
                await WaitUntilAsync(() => Descendants<MarkdownView>((ItemsControl)panel.FindName("LiveSegments"))
                    .Any(v => v.IsVisible && v.Markdown.Contains("正在检查")), "Missing live response text");
                CheckText([live], "streaming");
                if (i == 1) Capture(host, Path.Combine(output, "annotation-natural-stream.png"));
                if (i == 2) ((Button)panel.FindName("StopButton")).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                else handler.FinishReply.SetResult();
                await WaitUntilAsync(() => !panel.HasActiveOperation, "Annotation turn did not settle");
                await host.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
                var saved = panel.Conversation.Turns.Last();
                var reopened = AiStorage.Load(project);
                if (!saved.SentAnnotations.Select(e => e.Question).SequenceEqual(expected) || saved.IsIncomplete != (i == 2) ||
                    !reopened.Turns.Last().SentAnnotations.Select(e => e.Id).SequenceEqual(entries.Select(e => e.Id)) ||
                    !reopened.Entries.Select(e => e.Id).SequenceEqual([unselected.Id]))
                    throw new Exception("Wrong saved annotation or end state");
                CheckText(Descendants<AiTurnView>(panel).Single(v => v.Turn.Id == saved.Id).Questions, "history");
            }
            File.WriteAllText(Path.Combine(output, "annotation-send-samples.json"), JsonSerializer.Serialize(samples));
            if (problems.Count > 0) throw new Exception(string.Join("\n", problems));
            var turnCount = panel.Conversation.Turns.Count;
            await panel.SubmitAsync();
            if (panel.Conversation.Turns.Count != turnCount || !panel.AnnotationEntries.SequenceEqual([unselected]))
                throw new Exception("An unchecked annotation made an empty message sendable");
            await CheckAnnotationHandoffAsync(panel, handler, project, unselected);
            Console.WriteLine("PASS: consecutive annotation-only sends, streamed text, natural completion, user stop, button retry and actual request bodies.");
        }
        finally { handler.StartReply.TrySetResult(); handler.FinishReply.TrySetResult(); host.Close(); }
    }

    private static async Task CheckSourceTodoAsync(MainWindow window, string output)
    {
        const string todo = "% TODO 核对式（3）的下标";
        var path = Path.Combine(Directory.CreateDirectory(Path.Combine(output, "todo-project")).FullName, "main.tex");
        File.WriteAllText(path, "\\documentclass{article}\n" + todo + "\n\\begin{document}OK\\end{document}\n");
        await CallAsync(window, "OpenAsync", path);
        var panel = (AiPanel)Field(window, "_aiPanel")!;
        var editor = (LatexEditor)window.FindName("LeftEditor");
        Invoke(window, "CollectSourceMark", editor, new SourceAiMark(editor.Text.IndexOf(todo, StringComparison.Ordinal), todo.Length, false));
        var entry = panel.AnnotationEntries.Single();
        var layer = ((Dictionary<LatexEditor, AiAnnotationLayer>)Field(window, "_sourceAnnotations")!)[editor];
        var key = CreateKey(window, System.Windows.Input.Key.Enter, System.Windows.Input.Keyboard.PreviewKeyDownEvent);
        layer.HandleEditorKey(key, System.Windows.Input.ModifierKeys.Control);
        if (!key.Handled || entry.Sources.Single().Text != todo || entry.Question.Length > 0 || panel.Conversation.Turns.Count != 0)
            throw new Exception("Confirming the blank note did not stage the selected TODO");
        await CallAsync(window, "OpenAiConversationAsync", panel.ConversationId);
        var models = (ComboBox)panel.Settings.FindName("Models");
        models.ItemsSource = new[] { new AiModel("fixture", "测试模型") }; models.SelectedIndex = 0;
        using var handler = new AnnotationResponse();
        using var connection = new AiConnection(handler);
        var field = typeof(AiPanel).GetField("_connection", System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic)!;
        var original = field.GetValue(panel);
        field.SetValue(panel, connection);
        try
        {
            var submit = (Button)panel.FindName("SubmitButton");
            // Opening the tab and selecting a model can still have pending UI work.
            await window.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            await WaitUntilAsync(() => !(bool)Field(panel, "_modelPreferenceSaving")!,
                "Model selection did not finish saving before the source TODO send");
            var composer = (TextBox)panel.FindName("Composer");
            if (!submit.IsVisible || !submit.IsEnabled || composer.Text.Length != 0)
                throw new Exception($"The selected TODO must be sendable with an empty composer: visible={submit.IsVisible}, enabled={submit.IsEnabled}, length={composer.Text.Length}");
            submit.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            var body = await handler.Received.Task.WaitAsync(TimeSpan.FromSeconds(10));
            var sent = body["input"]!.AsArray().Last(item => item?["role"]?.ToString() == "user")!["content"]!.AsArray();
            if (sent.Count(item => item?["text"]?.ToString().Contains(todo) == true) != 1 ||
                panel.AnnotationEntries.Count != 0 || Field(panel, "_foldingLiveTurn") is not AiTurn { Prompt: "" })
                throw new Exception("Sending a source TODO changed or omitted the quote");
            handler.StartReply.SetResult(); handler.FinishReply.SetResult();
            await WaitUntilAsync(() => !panel.HasActiveOperation, "TODO reply did not finish");
            await panel.SaveAsync();
            var stored = (await AiWorkspaceStore.LoadDirectoryAsync(path)).View(panel.ConversationId).Turns.Last();
            if (stored.Prompt != "" || stored.SentAnnotations.Single().Sources.Single().Text != todo || stored.SentAnnotations[0].Question != "")
                throw new Exception("Reopening lost the uncommented source TODO");
            Capture(window, Path.Combine(output, "source-todo.png"));
        }
        finally { handler.StartReply.TrySetResult(); handler.FinishReply.TrySetResult(); field.SetValue(panel, original); }
    }

    private static async Task CheckAnnotationHandoffAsync(AiPanel panel, AnnotationResponse handler, string project, AiEntry unselected)
    {
        var composer = (TextBox)panel.FindName("Composer");
        var mixed = new AiEntry { Question = "发送时的批注", Sources = [new("main.tex", 1, 1, 0, "source", "r")],
            Files = [new("note.txt", "text/plain", "YQ==")] };
        panel.AddEntry(mixed);
        composer.Text = "本次输入";
        await panel.SaveAsync();
        var blocked = AiTurnCheckpoint.PathFor(project) + ".tmp";
        Directory.CreateDirectory(blocked);
        handler.Received = new(TaskCreationOptions.RunContinuationsAsynchronously);
        try { await panel.SubmitAsync(); }
        finally { Directory.Delete(blocked); }
        if (handler.Received.Task.IsCompleted || composer.Text != "本次输入" || !panel.AnnotationEntries.Contains(mixed) ||
            ((FrameworkElement)panel.FindName("LiveContainer")).IsVisible)
            throw new Exception("A failed checkpoint consumed or displayed an unaccepted message");

        handler.StartReply = new(TaskCreationOptions.RunContinuationsAsynchronously);
        handler.FinishReply = new(TaskCreationOptions.RunContinuationsAsynchronously);
        var sending = panel.SubmitAsync();
        if (((Button)panel.FindName("QueueButton")).IsEnabled) throw new Exception("The same unsaved draft can also enter the queue");
        composer.Text = "下一条草稿";
        mixed.Question = "保存期间新改的批注";
        var fresh = new AiEntry { Question = "刚加的批注" };
        panel.AddEntry(fresh);
        await handler.Received.Task.WaitAsync(TimeSpan.FromSeconds(10));
        if (!((Button)panel.FindName("QueueButton")).IsEnabled || mixed.Files.Count != 0 || !mixed.HasReference ||
            !panel.AnnotationEntries.SequenceEqual([unselected, mixed, fresh]) || composer.Text != "下一条草稿")
            throw new Exception("Acknowledgement lost a new draft or left an unchanged attachment pending");
        handler.StartReply.SetResult(); handler.FinishReply.SetResult(); await sending;
        var recovered = AiStorage.Load(project);
        var snapshot = recovered.Turns.Last().SentAnnotations.Single();
        if (snapshot.Question != "发送时的批注" || snapshot.Files.Count != 1 || recovered.Draft != "下一条草稿" ||
            !recovered.Entries.Select(e => e.Question).SequenceEqual([unselected.Question, mixed.Question, fresh.Question]))
            throw new Exception("Reopen changed ownership of an accepted part or a later edit");

        var entry = new AiEntry { Question = "同一批注", AnswerAnchor = new("turn", "segment", 0, 1, "甲", "rev")
            { CapturedRevisionId = "old", PreviewParts = [new("text", "甲")] } };
        var queued = AiPanel.SnapshotSelectedParts(entry, true, false, 1);
        var conversation = new AiConversation { Entries = [entry] };
        var queue = AiFollowUpQueue.Load(conversation); queue.Enqueue("queue", "", [queued]); queue.Store(conversation);
        entry.AnswerAnchor = entry.AnswerAnchor with { CapturedRevisionId = "new" };
        conversation.ReconcileSentAnnotations();
        if (conversation.Entries.Count != 1) throw new Exception("Queued recovery consumed a later source version");
        entry.AnswerAnchor = entry.AnswerAnchor with { CapturedRevisionId = "old" };
        entry.AnswerAnchor.PreviewParts!.Add(new("text", "乙"));
        if (queued.AnswerAnchor!.PreviewParts!.Count != 1) throw new Exception("Sending shared mutable source content with the composer");
        entry.AnswerAnchor.PreviewParts.RemoveAt(1);
        conversation.ReconcileSentAnnotations();
        if (conversation.Entries.Count != 0 || AiFollowUpQueue.Load(conversation).Items.Count != 1)
            throw new Exception("Interrupted queue handoff left the accepted annotation in the composer");
    }
}
