using System.IO;
using System.Net.Http;
using System.Text;
using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using Ellipse = System.Windows.Shapes.Ellipse;
using System.Windows.Threading;
using TeXeed.App;
using TeXeed.App.AI;
using TeXeed.App.Controls;
using TeXeed.App.Services;

internal static partial class Program
{
    private static async Task CheckTurnInputAsync(MainWindow owner, string output)
    {
        static void Check(bool pass, string message) { if (!pass) throw new InvalidOperationException(message); }
        var project = Path.Combine(output, "blocking-input.tex");
        File.WriteAllText(project, @"\documentclass{article}\begin{document}Question.\end{document}");
        var book = new AiNotebook();
        book.Active.Permission = AiPermission.ReadOnly;
        AiStorage.Save(project, book);
        await CallAsync(owner, "OpenAsync", project);
        new AiCredentials { ApiKey = "fixture-not-real", UseApiKey = true }.Save();
        var server = new RevisionFixtureServer { Permission = AiPermission.ReadOnly };
        using var panel = new AiPanel(new AiConnection(server));
        panel.CreateToolRunner = () => owner.CreateAiToolRunner(panel.Permission, panel.ShellApprovals);
        var host = new Window { Owner = owner, Content = panel, Width = 900, Height = 740, Left = -3000, Top = -3000,
            WindowStartupLocation = WindowStartupLocation.Manual, ShowInTaskbar = false, ShowActivated = false };
        host.Show();
        try
        {
            AiNotebook Active() => (AiNotebook)Field(panel, "_book")!;
            var composer = (TextBox)panel.FindName("Composer");
            var stop = (Button)panel.FindName("StopButton");
            var submit = (Button)panel.FindName("SubmitButton");
            async Task Reload()
            {
                panel.Bind(await AiWorkspaceStore.LoadAsync(project), book.Active.Id);
                var models = (ComboBox)panel.Settings.FindName("Models");
                models.ItemsSource = new[] { new AiModel("fixture", "等待输入回归") }; models.SelectedIndex = 0;
                await host.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            }
            async Task<AiTurnView> Show(string id)
            {
                Check(await panel.NavigateSameConversationTurnAsync(id), "Waiting turn is unreachable.");
                host.UpdateLayout();
                await host.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
                var view = Descendants<AiTurnView>(panel).Single(v => v.Turn.Id == id);
                await Task.WhenAll(view.Answers.Select(v => v.RenderTask));
                await host.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
                return view;
            }
            static Button ButtonOn(AiTurnView turn, string label) => Descendants<Button>(turn).Single(b => Equals(b.Content, label) && b.IsVisible);
            static void Click(Button button) => button.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            void Script(params Func<string[], JsonObject>[] steps) { server.Failure = null; server.Steps = new(steps); }
            void Done()
            {
                if (server.Failure is { } error) throw new InvalidOperationException("Fixture response failed", error);
                Check(server.Steps.Count == 0, "Expected model request missing.");
            }
            async Task Idle()
            {
                await WaitUntilAsync(() => Field(panel, "_operation") is null && server.Steps.Count == 0 || server.Failure is not null, "Waiting action did not settle.");
                Done(); await host.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            }
            AiTurnView View(string turnId) => Descendants<AiTurnView>(panel).Single(v => v.Turn.Id == turnId);
            const string waiting = "等待你确认答案";
            async Task<AiReplyStatus> AssertPhase(string? turnId, string phase)
            {
                await host.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
                host.UpdateLayout();
                var footer = turnId is null ? (AiReplyStatus)panel.FindName("LiveReplyStatus") : Descendants<AiReplyStatus>(View(turnId)).Single();
                Check(AiPanel.ShowTabIndicator(panel.Conversation, panel), $"Missing tab indicator during {phase}");
                Check(footer.IsVisible && footer.HasIndicator && footer.IsThinking == (phase != waiting),
                    $"Expected the visible status light at {turnId ?? "ordinary send"} during {phase}.");
                if (turnId is not null)
                    Check(((TextBlock)panel.FindName("StatusText")).Text != phase, "The continuation phase also appeared outside the turn.");
                var stamp = Descendants<TextBlock>(footer).Single(t => t.IsVisible && t.Inlines.OfType<InlineUIContainer>().Any());
                var visibleText = string.Concat(stamp.Inlines.OfType<Run>().Select(run => run.Text));
                Check(visibleText == phase, $"Expected '{phase}', rendered '{visibleText}' (pending: '{footer.PendingText}').");
                var lamp = Descendants<Ellipse>(stamp).Single(e => e.IsVisible);
                var ink = GlyphInk(stamp, footer).Select(g => g.Bounds).Aggregate(Rect.Empty, Rect.Union);
                var bounds = lamp.TransformToAncestor(footer).TransformBounds(new Rect(lamp.RenderSize));
                Check(stamp.FontSize == 13 && bounds.Width == 13 && bounds.Height == 13 &&
                    Math.Abs(bounds.Top + bounds.Height / 2 - ink.Top - ink.Height / 2) < .6,
                    $"The {phase} light was missing, off-size or misaligned.");
                Check(SystemParameters.ClientAreaAnimation ? lamp.HasAnimatedProperties : Field(footer, "_blinkTimer") is DispatcherTimer { IsEnabled: true },
                    $"The visible {phase} light was stationary.");
                return footer;
            }
            void CheckDark(AiReplyStatus previous, string transition)
            {
                Check((!previous.IsVisible || !previous.HasIndicator) && Field(previous, "_blinkTimer") is null &&
                    !((Ellipse)Field(previous, "_indicator")!).HasAnimatedProperties, $"{transition} retained an active lamp.");
            }
            async Task HoldResponse(Action trigger, Func<Task> observe)
            {
                var entered = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                var release = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                server.BeforeReply = token => { entered.TrySetResult(); return release.Task.WaitAsync(token); };
                try
                {
                    trigger();
                    await entered.Task.WaitAsync(TimeSpan.FromSeconds(8));
                    await observe();
                }
                finally { server.BeforeReply = null; release.TrySetResult(); }
            }
            JsonObject Ask(string[] _) => server.Call("await_user_input", new { });
            await Reload();
            server.ObserveRequest = payload => Check(payload["tools"]!.ToJsonString().Contains("await_user_input"), "Missing general wait tool in read-only mode.");
            Script(Ask, _ => server.Say("这会决定下一步的讲解。要先看什么？\n\n{{radio:path:derive:看推导}}\n\n{{radio:path:example:看例子}}"));
            composer.Text = "请按我的选择继续讲。";
            Task sending = Task.CompletedTask;
            await HoldResponse(() => sending = panel.SubmitAsync(), () => AssertPhase(null, "等待 AI 响应"));
            await sending; Done();
            var first = AiStorage.Load(project).Turns.Single();
            Check(first.IsWaitingForInput && !first.IsIncomplete && first.AnsweredAt is null, "A blocking question was marked finished or interrupted.");
            var id = first.Id;
            var shown = await Show(id);
            var confirm = ButtonOn(shown, "确认并继续");
            CheckDark((AiReplyStatus)panel.FindName("LiveReplyStatus"), "Moving the light to the waiting turn");
            await AssertPhase(id, waiting);
            Check(stop.IsVisible && !submit.IsVisible && Equals(stop.ToolTip, "停止等待并结束本轮"), "Empty waiting composer did not show Stop.");
            Capture(host, Path.Combine(output, "waiting-empty-composer.png"));
            var note = new AiEntry { Sources = [new("main.tex", 1, 1, 0, "% TODO: 核对公式", "revision")] };
            panel.AddEntry(note);
            Check(submit.IsVisible && !stop.IsVisible, "Selected TODO did not enable sending while waiting");
            note.ReferenceSelected = false;
            Check(stop.IsVisible && !submit.IsVisible, "Unchecked TODO kept the waiting composer in send mode");
            panel.RemoveAnnotation(note);
            if (!await panel.AddComposerDropAsync([project], false)) throw new Exception("Could not add file while waiting");
            var attachment = panel.AnnotationEntries.Single();
            Check(submit.IsVisible && !stop.IsVisible, "An attachment alone should allow a new question while waiting");
            attachment.AttachmentSelected = false;
            Check(stop.IsVisible && !submit.IsVisible, "An unchecked attachment should leave Stop available");
            attachment.AttachmentSelected = true;
            Check(submit.IsVisible && !stop.IsVisible, "Checking the attachment should restore Send");
            panel.RemoveAnnotation(attachment);
            Check(stop.IsVisible && !submit.IsVisible, "Removing the only attachment should restore Stop");
            var end = ButtonOn(shown, "结束本轮");
            end.ApplyTemplate();
            var outline = (Border)end.Template.FindName("Chrome", end);
            Check(!confirm.IsEnabled && outline.BorderThickness == new Thickness(1) && outline.BorderBrush is not null,
                "The unanswered question must offer a bordered end button and a disabled confirm button.");
            Descendants<RadioButton>(shown).Single(b => Equals(b.Content, "看例子")).IsChecked = true;
            Check(confirm.IsEnabled && server.Steps.Count == 0 && Active().Turns.Single().IsWaitingForInput, "Selection submitted too soon or failed to enable confirmation.");
            composer.Text = "UNRELATED-COMPOSER-DRAFT";
            Check(submit.IsVisible && !stop.IsVisible, "A new question did not restore Send while waiting.");
            await panel.SaveAsync(); await Reload();
            shown = await Show(id);
            Check(ButtonOn(shown, "确认并继续").IsEnabled && Descendants<RadioButton>(shown).Single(b => Equals(b.Content, "看例子")).IsChecked == true, "Reload lost the unconfirmed selection.");
            await AssertPhase(id, waiting);
            Capture(host, Path.Combine(output, "waiting-input.png"));
            var theme = ThemeManager.Current.Id;
            try
            {
                ThemeManager.Apply("github-light-default");
                host.Width = 520;
                await AssertPhase(id, waiting);
                Capture(host, Path.Combine(output, "waiting-input-light.png"));
            }
            finally { host.Width = 900; ThemeManager.Apply(theme); }
            static string RequestText(JsonNode? node) => node switch
            {
                JsonArray items => string.Join("\n", items.Select(RequestText)),
                JsonObject fields => string.Join("\n", fields.Select(pair => RequestText(pair.Value))),
                JsonValue value when value.TryGetValue<string>(out var text) => text,
                _ => ""
            };
            const string firstChoice = "\"radio:path\":\"example\"";
            server.ObserveRequest = payload => Check(!RequestText(payload["input"]).Contains(firstChoice), "Sending an unrelated question consumed the pending choice.");
            Script(_ => server.Say("普通练习。\n\n{{text:practice}}"));
            composer.Text = "顺便另问一个问题"; await panel.SubmitAsync(); Done();
            var extra = Active().Turns.Last();
            Check(extra.Id != id && !extra.IsWaitingForInput && Active().Turns[0].IsWaitingForInput, "An ordinary exercise started or consumed a wait.");
            var ordinary = await Show(extra.Id);
            Check(!Descendants<Button>(ordinary).Any(b => Equals(b.Content, "确认并继续") && b.IsVisible), "Ordinary exercise got a confirm button.");
            composer.Text = "UNRELATED-COMPOSER-DRAFT";
            shown = await Show(id);
            confirm = ButtonOn(shown, "确认并继续");
            var received = new List<string>();
            server.ObserveRequest = payload => received.Add(RequestText(payload["input"]));
            Script(Ask, _ => server.Say("这次要展开哪一种？\n\n{{radio:path:brief:简短}}\n\n{{radio:path:full:完整}}"));
            AiReplyStatus? resumed = null;
            await HoldResponse(() => { Click(confirm); Click(confirm); }, async () =>
            {
                resumed = await AssertPhase(id, "等待 AI 响应");
                Capture(host, Path.Combine(output, "continuing-original-turn.png"));
                RaiseFoldClick(resumed, 2);
                await SettleFoldLayoutAsync(host);
                Check(View(id).Turn.Collapsed, "Could not fold the active continuation.");
                CheckDark(resumed, "Folding");
                RaiseFoldClick(View(id).FoldTarget, 2);
                await SettleFoldLayoutAsync(host);
                resumed = await AssertPhase(id, "等待 AI 响应");
            });
            await Idle();
            await AssertPhase(id, waiting);
            var middle = AiStorage.Load(project);
            Check(middle.Turns.Count == 2 && middle.Turns[0].Id == id && middle.Turns[0].IsWaitingForInput &&
                middle.Turns[0].InputReplies.Length == 1 && composer.Text == "UNRELATED-COMPOSER-DRAFT", "Confirm lost the origin, draft or batch identity.");
            Check(received.Any(r => r.Contains(firstChoice)) && received.All(r => !r.Contains("UNRELATED-COMPOSER-DRAFT")), "Continuation received the wrong input.");
            await Reload();
            shown = await Show(id);
            var old = Descendants<RadioButton>(shown).Single(b => Equals(b.Content, "看例子"));
            var current = Descendants<RadioButton>(shown).Single(b => Equals(b.Content, "完整"));
            Check(old.IsChecked == true && !old.IsEnabled && current.IsEnabled && current.IsChecked != true && !ButtonOn(shown, "确认并继续").IsEnabled,
                "The second question reused the previous answer or unlocked it.");
            current.IsChecked = true; received.Clear();
            Script(_ => server.Say("现在按你的选择展开完整例子。"));
            Click(ButtonOn(shown, "确认并继续")); await Idle();
            await Reload();
            Check(!AiPanel.ShowTabIndicator(panel.Conversation, panel), "Completed conversation retained its tab indicator");
            var completed = Active().Turns[0];
            Check(completed.Id == id && Active().Turns.Count == 2 && !completed.IsWaitingForInput && completed.AnsweredAt.HasValue &&
                completed.Answer.Contains("完整例子") && completed.InputReplies.Length == 2 && composer.Text == "UNRELATED-COMPOSER-DRAFT" &&
                received.Any(r => r.Contains("\"radio:path\":\"full\"")) && Active().Turns[1].Id == extra.Id, "A second confirmation did not complete the original turn.");
            shown = await Show(id);
            Check(!Descendants<Button>(shown).Any(b => Equals(b.Content, "确认并继续") && b.IsVisible), "Completed turn still offers confirmation.");
            CheckDark(Descendants<AiReplyStatus>(shown).Single(), "Completion");
            Script(Ask, _ => server.Say("请给出你想先理解的符号。"));
            composer.Text = "请等我回答再讲"; await panel.SubmitAsync(); Done();
            var tail = Active().Turns.Last();
            shown = await Show(tail.Id);
            Check(Descendants<TextBox>(shown).Any(t => !t.IsReadOnly) && !ButtonOn(shown, "确认并继续").IsEnabled, "Question without form markup has no answer field.");
            var count = Active().Turns.Count;
            Descendants<TextBox>(shown).Single(t => !t.IsReadOnly).Text = "USER-ENDED-RESPONSE";
            Check(stop.IsVisible && !submit.IsVisible && ButtonOn(shown, "结束本轮").IsEnabled,
                "A draft in the question should leave both ways to end the wait available.");
            Click(stop);
            await WaitUntilAsync(() => !Active().Turns.Last().IsWaitingForInput, "Could not end the wait.");
            await panel.SaveAsync(); await Reload();
            Check(Active().Turns.Count == count && !Active().Turns.Last().IsWaitingForInput && !Active().Turns.Last().CanRetryInputReply,
                "Ending a wait created another turn or offered automatic continuation.");
            shown = await Show(tail.Id);
            Check(Descendants<TextBox>(shown).Single(t => t.Text == "USER-ENDED-RESPONSE").IsReadOnly && AiForms.Snapshot(Active().Turns.Last()) is null,
                "The ended question was still editable or could be silently submitted.");
            CheckDark(Descendants<AiReplyStatus>(shown).Single(), "Ending the wait");
            Check(submit.IsVisible && !stop.IsVisible, "The composer remained in Stop mode after the wait ended.");
            Script(Ask, _ => server.Say("先选择比较方法。\n\n{{text:compare}}"));
            composer.Text = "先等我选方法"; await panel.SubmitAsync(); Done();
            var retryId = Active().Turns.Last().Id;
            shown = await Show(retryId);
            Descendants<TextBox>(shown).Single(t => !t.IsReadOnly).Text = "method-A";
            var started = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            var delta = Encoding.UTF8.GetBytes("data: {\"type\":\"response.output_text.delta\",\"delta\":\"开始推导\"}\n\n");
            server.StreamReply = () => new StreamContent(new SteeringStalledStream(delta, started));
            Click(ButtonOn(shown, "确认并继续"));
            await started.Task.WaitAsync(TimeSpan.FromSeconds(8));
            resumed = await AssertPhase(retryId, "正在生成回复");
            Click((Button)panel.FindName("StopButton"));
            await WaitUntilAsync(() => Field(panel, "_operation") is null, "Stopping confirmed reasoning did not settle.");
            CheckDark(resumed, "Stopping");
            server.StreamReply = null; await Reload();
            var interrupted = Active().Turns.Single(t => t.Id == retryId);
            Check(interrupted.CanRetryInputReply && interrupted.InputReplies.Length == 1, "Interrupted reply lost its confirmed input.");
            received.Clear(); Script(_ => server.Say("已按所选方法继续。"));
            shown = await Show(retryId);
            var retry = Descendants<Button>(shown).Single(b => b.IsVisible && b.Content?.ToString()?.Contains("重试") == true);
            await HoldResponse(() => Click(retry), async () => { resumed = await AssertPhase(retryId, "等待 AI 响应"); });
            await Idle();
            CheckDark(resumed, "Successful retry");
            var retried = AiStorage.Load(project).Turns.Single(t => t.Id == retryId);
            Check(retried.InputReplies.Length == 1 && retried.AnsweredAt.HasValue && retried.Answer.Contains("已按所选方法继续") &&
                received.Any(r => r.Contains("method-A")), "Retry duplicated confirmation or forgot the answer.");
            // An older release let the user edit the clarification turn before it was resumed.
            var legacy = new AiTurn("旧轮次", "原说明。");
            var notebook = Active();
            notebook.Turns.Add(legacy);
            var baseline = panel.BeginRevision(legacy);
            await panel.CommitRevisionAsync(legacy.Id, baseline.Version, [baseline.Rows[0] with { Text = "已保存的说明。" }], "user");
            var currentLegacy = notebook.Turns[^1];
            var draft = panel.BeginRevision(currentLegacy);
            notebook.Turns[^1] = currentLegacy with
            {
                RevisionRequest = new AiRevisionRequest(id, Guid.NewGuid().ToString("N"), AwaitingReply: true),
                UserRevisionDraft = draft with { Rows = [draft.Rows[0] with { Text = "用户另存的整理草稿。" }] }
            };
            await panel.SaveAsync(); await Reload();
            var migrated = Active().Turns[^1];
            Check(migrated.IsWaitingForInput && !migrated.CanReviseAnswer && migrated.UserRevisionDraft?.Rows[0].Text == "用户另存的整理草稿。" &&
                AiAnswerRevision.Resolve($"请改写第{Active().Turns.Count}轮", Active().Turns, []) == null &&
                AiAnswerRevision.Resolve("请改写第1轮", Active().Turns, [])?.TargetTurnId == id,
                "Waiting state exposed the wrong revision target or lost the old draft");
            shown = await Show(legacy.Id);
            var menu = shown.Answers.First().ContextMenu!;
            menu.PlacementTarget = shown.Answers.First(); menu.IsOpen = true;
            await host.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            Check(!menu.Items.OfType<MenuItem>().Any(i => i.Header?.ToString() is "整理这一段" or "请 AI 改这一轮"), "Waiting turn exposes an editor command");
            menu.IsOpen = false;
            Active().Active.Permission = AiPermission.FullAccess;
            AiRevisionRunner Reader() => (AiRevisionRunner)Invoke(panel, "CreateRevisionRunner",
                new AiRevisionRequest(legacy.Id, Guid.NewGuid().ToString("N")), (Action<bool>)(_ => { }))!;
            try { await Reader()("read_answer_revision", """{"start_row":0,"max_rows":10}""", default); throw new Exception("Waiting question was available to a revision tool"); }
            catch (InvalidOperationException ex) when (ex.Message.Contains("找不到授权改稿的轮次")) { }
            Active().Active.Permission = AiPermission.ReadOnly;
            Descendants<TextBox>(shown).Single(t => !t.IsReadOnly).Text = "确认选择。";
            Script(_ => server.Say("新追加的续答。"));
            Click(ButtonOn(shown, "确认并继续")); await Idle(); await Reload();
            var finishedLegacy = Active().Turns[^1];
            var savedUser = finishedLegacy.RevisionHistory!.Single(r => r.Author == "user");
            Check(finishedLegacy.CanReviseAnswer && savedUser.Sources.Values.Single() == "已保存的说明。" &&
                finishedLegacy.RevisionHistory![^1].Rows[^1].Text == "新追加的续答。" &&
                finishedLegacy.UserRevisionDraft!.Rows[^1].Text == "新追加的续答。", "Continuation rewrote history or omitted appended rows from the draft");
            Active().Active.Permission = AiPermission.FullAccess;
            var resumedRead = await Reader()("read_answer_revision", """{"start_row":0,"max_rows":10}""", default);
            var reopened = AiStorage.Load(project).Turns[^1];
            Check(resumedRead.Contains("用户另存的整理草稿。") && resumedRead.Contains("新追加的续答。") && reopened.UserRevisionDraft == null &&
                reopened.Answer.Contains("clarification") && reopened.RevisionHistory![^1].Author == "user", "Finishing a legacy draft removed its question or continuation");
            await CheckInputJournalAsync(output);
            await CheckInputCompactionAsync(output);
            Console.WriteLine("WPF/HTTP: waiting, persisted selection, confirmation, non-final turn continuation, repeated field ID, draft isolation, ordinary exercises, fallback and cancellation passed.");
        }
        finally { host.Content = null; host.Close(); }
    }

    private static async Task CheckInputCompactionAsync(string output)
    {
        var project = Path.Combine(output, "input-compression.tex");
        var book = new AiNotebook();
        for (var i = 0; i < 6; i++) book.Turns.Add(new AiTurn("旧问题" + i, new string('甲', 3200)) { Collapsed = true });
        var prompt = new AiSegment { Kind = "final", Text = "选哪条？{{text:path}}" };
        var question = AiTurnInput.WithQuestion(new AiTurn("请继续解释", prompt.Text) { Segments = [prompt] }, [prompt]);
        AiForms.SetDraft(question, "text", "path", "method-B");
        book.Turns.Add(question);
        AiStorage.Save(project, book);
        var server = new CompactionHandler();
        using var panel = new AiPanel(new AiConnection(server));
        var models = (ComboBox)panel.Settings.FindName("Models");
        models.ItemsSource = new[] { new AiModel("fixture", "续答压缩") { ContextWindow = 32768 } };
        models.SelectedIndex = 0;
        var store = await AiWorkspaceStore.LoadAsync(project);
        panel.Bind(store, book.Active.Id);
        await panel.ConfirmTurnInputAsync(store.View(book.Active.Id).Turns.Last());
        var saved = AiStorage.Load(project);
        if (saved.Active.ContextMemory is not { TurnIds.Length: > 0 } memory || memory.TurnIds.Contains(question.Id) ||
            server.Summaries == 0 || !server.LastInput.Contains("method-B") || saved.Turns.Last().AnsweredAt is null)
            throw new InvalidOperationException("Confirmation did not cache the stable history independently of the resumed answer.");
        var summaries = server.Summaries;
        panel.Bind(await AiWorkspaceStore.LoadAsync(project), book.Active.Id);
        ((TextBox)panel.FindName("Composer")).Text = "继续";
        await panel.SubmitAsync();
        if (server.Summaries != summaries || !server.LastInput.Contains("保留正文") || !server.LastInput.Contains("method-B") ||
            !server.LastInput.Contains("继续工作。") || server.NormalRequests != 2)
            throw new InvalidOperationException("Reopening after confirmation lost the latest turn or repeated compression.");
    }
}
