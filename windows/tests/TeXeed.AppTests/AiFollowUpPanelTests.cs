using System.IO;
using System.Net;
using System.Net.Http;
using System.Text;
using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using TeXeed.App;
using TeXeed.App.AI;
using TeXeed.App.Controls;

internal static partial class Program
{
    private sealed class FollowUpHandler : HttpMessageHandler
    {
        internal readonly List<string> Bodies = [];
        internal readonly TaskCompletionSource Entered = new(TaskCreationOptions.RunContinuationsAsynchronously);
        internal readonly TaskCompletionSource Release = new(TaskCreationOptions.RunContinuationsAsynchronously);
        internal int Requests;
        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken token)
        {
            Bodies.Add(await request.Content!.ReadAsStringAsync(token));
            var number = Interlocked.Increment(ref Requests);
            if (number == 1) { Entered.TrySetResult(); await Release.Task.WaitAsync(token); }
            return new(HttpStatusCode.OK) { Content = new StringContent("data: {\"type\":\"response.output_text.delta\",\"delta\":\"done\"}\n\ndata: {\"type\":\"response.completed\",\"response\":{\"output\":[]}}\n\n", Encoding.UTF8, "text/event-stream") };
        }
    }

    private sealed class FollowUpHandoffHandler(bool holdLaterRequests = false) : HttpMessageHandler
    {
        internal readonly TaskCompletionSource FirstEntered = new(TaskCreationOptions.RunContinuationsAsynchronously);
        internal readonly TaskCompletionSource ReleaseFirst = new(TaskCreationOptions.RunContinuationsAsynchronously);
        internal readonly TaskCompletionSource SecondEntered = new(TaskCreationOptions.RunContinuationsAsynchronously);
        internal readonly TaskCompletionSource LaterEntered = new(TaskCreationOptions.RunContinuationsAsynchronously);
        internal readonly TaskCompletionSource ReleaseLater = new(TaskCreationOptions.RunContinuationsAsynchronously);
        internal readonly TaskCompletionSource Continued = new(TaskCreationOptions.RunContinuationsAsynchronously);
        internal readonly TaskCompletionSource ReleaseContinuation = new(TaskCreationOptions.RunContinuationsAsynchronously);
        internal int Requests;
        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken token)
        {
            var number = Interlocked.Increment(ref Requests);
            if (number == 1) { FirstEntered.TrySetResult(); await ReleaseFirst.Task.WaitAsync(token); }
            else if (number == 2) { SecondEntered.TrySetResult(); await Task.Delay(Timeout.Infinite, token); }
            else if (holdLaterRequests && number == 3)
            {
                LaterEntered.TrySetResult();
                await ReleaseLater.Task.WaitAsync(token);
                return new(HttpStatusCode.OK) { Content = new StringContent(
                    "data: {\"type\":\"response.completed\",\"response\":{\"output\":[{\"type\":\"function_call\",\"name\":\"list_files\",\"call_id\":\"handoff-files\",\"arguments\":\"{}\"}]}}\n\n",
                    Encoding.UTF8, "text/event-stream") };
            }
            else if (holdLaterRequests && number == 4) { Continued.TrySetResult(); await ReleaseContinuation.Task.WaitAsync(token); }
            return new(HttpStatusCode.OK) { Content = new StringContent("data: {\"type\":\"response.output_text.delta\",\"delta\":\"done\"}\n\ndata: {\"type\":\"response.completed\",\"response\":{\"output\":[]}}\n\n", Encoding.UTF8, "text/event-stream") };
        }
    }

    private static async Task CheckAttachmentOnlyAsync(MainWindow owner, string output)
    {
        var project = Path.Combine(output, "attachments-only.tex");
        var file = Path.Combine(output, "first.txt");
        var next = Path.Combine(output, "next.txt");
        File.WriteAllText(file, "FIRST_ATTACHMENT_ONLY");
        File.WriteAllText(next, "QUEUED_ATTACHMENT_ONLY");
        using var handler = new FollowUpHandler();
        using var panel = new AiPanel(new AiConnection(handler));
        await panel.SetProjectAsync(project);
        var models = (ComboBox)panel.Settings.FindName("Models");
        models.ItemsSource = new[] { new AiModel("fixture", "测试模型") }; models.SelectedIndex = 0;
        var host = new Window { Owner = owner, Width = 820, Height = 720, Content = panel, ShowInTaskbar = false,
            WindowStartupLocation = WindowStartupLocation.Manual, Left = -3000, Top = -3000, ShowActivated = false };
        host.Show();
        try
        {
            var send = (Button)panel.FindName("SubmitButton");
            var composer = (TextBox)panel.FindName("Composer");
            panel.SetActiveSource("notes/active.md");
            if (!await panel.AddComposerDropAsync([file], false) || composer.Text != "")
                throw new Exception("Could not drop a file into the empty composer");
            var entry = panel.AnnotationEntries.Single();
            var blob = entry.Files.Single().BlobId;
            entry.AttachmentSelected = false;
            await panel.SubmitAsync();
            if (handler.Requests != 0 || panel.Conversation.Turns.Count != 0 || panel.AnnotationEntries.Single() != entry)
                throw new Exception("An unchecked attachment made the empty composer sendable");
            entry.AttachmentSelected = true;
            if (!send.IsEnabled || !send.IsVisible) throw new Exception("No send button for the selected attachment");
            send.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            await handler.Entered.Task.WaitAsync(TimeSpan.FromSeconds(10));
            if (handler.Requests != 1 || !handler.Bodies[0].Contains("FIRST_ATTACHMENT_ONLY") || panel.AnnotationEntries.Count != 0 ||
                Field(panel, "_foldingLiveTurn") is not AiTurn { Prompt: "" } live || live.SentAnnotations.Single().Files.Single().BlobId != blob)
                throw new Exception("The file-only request or the accepted snapshot was incorrect");
            host.UpdateLayout(); Capture(host, Path.Combine(output, "attachment-only-live.png"));
            panel.SetActiveSource("chapters/queued.tex");
            if (!await panel.AddComposerDropAsync([next], false)) throw new Exception("Could not add the next file");
            ((Button)panel.FindName("QueueButton")).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            await WaitUntilAsync(() => !(bool)Field(panel, "_followUpSaving")!, "Attachment queue save did not settle");
            var pending = AiFollowUpQueue.Load(panel.Conversation).Items.Single();
            if (pending.ActiveSource != "chapters/queued.tex" || !handler.Bodies[0].Contains("notes/active.md"))
                throw new Exception("Active editor missing from attachment-only send or queue");
            panel.SetActiveSource("changed.md");
            if (pending.Prompt != "" || pending.Entries.Single().Files.Single().Name != "next.txt" || panel.AnnotationEntries.Count != 0)
                throw new Exception("Wrong file-only queued snapshot or pending attachments");
            composer.Text = "保留下一条草稿";
            handler.Release.TrySetResult();
            await WaitUntilAsync(() => !panel.HasActiveOperation && panel.Conversation.Turns.Count == 2 &&
                !(bool)Field(panel, "_queueDispatching")!, "File-only queue did not settle");
            await panel.StopAndSaveAsync();
            var restored = AiStorage.Load(project);
            if (handler.Requests != 2 || !handler.Bodies[1].Contains("QUEUED_ATTACHMENT_ONLY") ||
                !handler.Bodies[1].Contains("chapters/queued.tex") || handler.Bodies[1].Contains("changed.md") ||
                restored.Turns.Last().ActiveSource != "chapters/queued.tex" ||
                restored.Turns.Count != 2 || restored.Turns.Any(t => t.Prompt != "" || t.IsIncomplete) ||
                restored.Turns[0].SentAnnotations.Single().Files.Single().BlobId != blob ||
                restored.Turns[1].SentAnnotations.Single().Files.Single().Name != "next.txt" ||
                restored.Draft != composer.Text || restored.Draft != "保留下一条草稿" || restored.Entries.Count != 0 ||
                AiFollowUpQueue.Load(restored.Active).Items.Count != 0)
                throw new Exception("Reopening changed an attachment, its turn, the queue or the unsent draft");
            Console.WriteLine("PASS: unchecked attachment rejected, file-only button send and queued send each delivered once, snapshots and draft retained on reopen.");
        }
        finally { handler.Release.TrySetResult(); host.Close(); }
    }

    private static async Task CheckAttachmentVariantsAsync(MainWindow owner, string output)
    {
        var project = Path.Combine(output, "attachment-variants.tex");
        var path = Path.Combine(output, "reference.txt");
        var folder = Directory.CreateDirectory(Path.Combine(output, "attachment-folder")).FullName;
        var steer = Path.Combine(folder, "steer.txt");
        File.WriteAllText(steer, "STEER_FILE_BODY");
        File.WriteAllText(path, "BEFORE_PATH_SEND");
        using var handler = new FollowUpHandler();
        using var panel = new AiPanel(new AiConnection(handler));
        await panel.SetProjectAsync(project);
        var models = (ComboBox)panel.Settings.FindName("Models");
        models.ItemsSource = new[] { new AiModel("fixture", "测试模型") }; models.SelectedIndex = 0;
        var host = new Window { Owner = owner, Width = 820, Height = 720, Content = panel, ShowInTaskbar = false,
            WindowStartupLocation = WindowStartupLocation.Manual, Left = -3000, Top = -3000, ShowActivated = false };
        host.Show();
        try
        {
            var composer = (TextBox)panel.FindName("Composer");
            void Click(string name)
            {
                var button = (Button)panel.FindName(name);
                if (!button.IsEnabled || !button.IsVisible || composer.Text != "") throw new Exception($"Unavailable empty-text action {name}");
                button.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            }
            async Task Sent(int count)
            {
                await WaitUntilAsync(() => !panel.HasActiveOperation && !(bool)Field(panel, "_queueDispatching")!,
                    "Attachment submission did not settle");
                if (handler.Requests != count || panel.AnnotationEntries.Count != 0 || composer.Text != "")
                    throw new Exception($"Expected {count} requests for attachment-only submissions, got {handler.Requests}");
            }
            JsonArray Parts(int index) => JsonNode.Parse(handler.Bodies[index])!["input"]!.AsArray()
                .Last(item => item?["role"]?.ToString() == "user")!["content"]!.AsArray();
            string Text(int index) => string.Join("\n", Parts(index).Select(p => p?["text"]?.ToString()));

            // Use the same PNG encoder and attachment entry as the paste handler, without touching the system clipboard.
            var image = new AiEntry { Title = "粘贴的图片", EntryKind = "attachment" };
            var bitmap = BitmapSource.Create(1, 1, 96, 96, PixelFormats.Bgra32, null, new byte[] { 40, 90, 150, 255 }, 4);
            if (!AiAnnotationImages.Add(image, bitmap, out var error) || !panel.AddEntry(image)) throw new Exception(error);
            var encoded = image.Images.Single().ImageBase64;
            Click("SubmitButton");
            await handler.Entered.Task.WaitAsync(TimeSpan.FromSeconds(10));
            if (Parts(0).Single(p => p?["type"]?.ToString() == "input_image")!["image_url"]!.ToString() != "data:image/png;base64," + encoded)
                throw new Exception("Image-only request changed the pasted PNG");
            if (!await panel.AddComposerDropAsync([steer], false)) throw new Exception("Could not attach a file for steering");
            panel.SetActiveSource("steering.md");
            Click("SteerButton");
            panel.SetActiveSource(null);
            await WaitUntilAsync(() => !(bool)Field(panel, "_followUpSaving")!, "Steering was not saved");
            handler.Release.TrySetResult();
            await Sent(2);
            if (!Text(1).Contains("steering.md") || !Text(1).Contains("STEER_FILE_BODY") || panel.Conversation.Turns.Count != 1)
                throw new Exception("File-only steering did not reach the same turn");
            if (!panel.AddFileReferences([path])) throw new Exception("Could not add a live file reference");
            File.WriteAllText(path, "CURRENT_PATH_BODY");
            Click("SubmitButton"); await Sent(3);
            if (!Text(2).Contains("CURRENT_PATH_BODY") || Text(2).Contains("BEFORE_PATH_SEND"))
                throw new Exception("A path-only send missed the current file contents");
            if (!await panel.AddComposerDropAsync([folder], false)) throw new Exception("Could not reference a folder");
            Click("SubmitButton"); await Sent(4);
            if (!Text(3).Contains("steer.txt") || Text(3).Contains("STEER_FILE_BODY"))
                throw new Exception("Folder-only request should send the directory listing");
            var png = Path.Combine(output, "picture.png");
            File.WriteAllBytes(png, Convert.FromBase64String(encoded));
            if (!await panel.AddComposerDropAsync([png], false)) throw new Exception("Could not drop a PNG");
            Click("SubmitButton"); await Sent(5);
            if (Parts(4).Single(p => p?["type"]?.ToString() == "input_image")!["image_url"]!.ToString() != "data:image/png;base64," + encoded)
                throw new Exception("Image-only request changed the PNG file");
            await panel.StopAndSaveAsync();
            var saved = AiStorage.Load(project);
            var steering = AiFollowUpQueue.Load(saved.Active).History.Single();
            var entries = saved.Turns.Select(turn => turn.SentAnnotations.Single()).ToArray();
            if (saved.Turns.Count != 4 || saved.Entries.Count != 0 || saved.Turns.Any(t => t.Prompt != "" || t.IsIncomplete) ||
                steering.Prompt != "" || steering.TargetTurnId != saved.Turns[0].Id || steering.Entries.Single().Files.Single().Name != "steer.txt" ||
                entries[0].Images.Single().ImageBase64 != encoded || entries[1].Files.Single().ReferencePath != path ||
                entries[2].Files.Single().ReferenceKind != "directory" || entries[3].Files.Single().Name != "picture.png" ||
                entries.Concat(steering.Entries).Any(e => e.Question != "") || Enumerable.Range(0, 5).Any(i => Text(i).Contains("统一问题")))
                throw new Exception("Attachment-only messages acquired a prompt or lost saved content");
            Console.WriteLine("PASS: pasted PNG, file-only steering, live file, folder and dropped PNG delivered with empty prompts. Five requests, four turns, one steering item on reopen.");
        }
        finally { handler.Release.TrySetResult(); host.Close(); }
    }

    private static async Task CheckQueueDragAsync(MainWindow owner, string output)
    {
        var project = Path.Combine(output, "followup-drag.tex");
        var book = new AiNotebook { Draft = "稍后继续编辑" };
        var queue = AiFollowUpQueue.Load(book.Active);
        string[] questions = ["说明边界条件", "比较两种定义", "给出一个反例"];
        for (var i = 0; i < questions.Length; i++)
            queue.Enqueue("queue", questions[i], [new AiEntry { Title = "附件", EntryKind = "attachment",
                Files = [new($"example{i}.txt", "text/plain", Convert.ToBase64String(Encoding.UTF8.GetBytes("SNAPSHOT_" + i)))] }]);
        queue.Pause("检查发送顺序");
        queue.Store(book.Active);
        AiStorage.Save(project, book);
        using var handler = new FollowUpHandler();
        using var panel = new AiPanel(new AiConnection(handler));
        await panel.SetProjectAsync(project);
        var models = (ComboBox)panel.Settings.FindName("Models");
        models.ItemsSource = new[] { new AiModel("fixture", "测试模型") }; models.SelectedIndex = 0;
        var host = new Window { Owner = owner, Width = 820, Height = 720, Content = panel, ShowInTaskbar = false,
            WindowStartupLocation = WindowStartupLocation.Manual, Left = -3000, Top = -3000, ShowActivated = false };
        host.Show();
        var list = (StackPanel)panel.FindName("FollowUpItems");
        DockPanel Row(int n) => (DockPanel)list.Children[n];
        TextBlock Label(int n) => Row(n).Children.OfType<TextBlock>().Single();
        async Task Drag(int from, int to, bool after = false, bool cancel = false, FrameworkElement? blocked = null)
        {
            host.UpdateLayout();
            var source = (HwndSource)PresentationSource.FromVisual(host)!;
            var start = blocked ?? Label(from);
            var end = Row(to);
            var state = new byte[256];
            if (!GetKeyboardState(state)) throw new Exception("No keyboard state for queue drag");
            async Task Input(uint message, bool down, FrameworkElement target, double y)
            {
                var keys = (byte[])state.Clone();
                keys[1] = down ? (byte)128 : (byte)0;
                SetKeyboardState(keys);
                var at = target.TranslatePoint(new Point(12, target.ActualHeight * y), (UIElement)source.RootVisual);
                if (!PostMessage(source.Handle, message, down ? 1 : 0, CaptionPoint(source.CompositionTarget.TransformToDevice.Transform(at))))
                    throw new Exception("Queue drag input failed");
                await host.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            }
            try
            {
                SetCapture(source.Handle);
                await Input(0x200, false, start, .5);
                await Input(0x201, true, start, .5);
                await Input(0x200, true, end, after ? .8 : .2);
                if (blocked is not null)
                {
                    if (Field(panel, "_draggedFollowUp") is not null || Field(panel, "_followUpLine") is not null)
                        throw new Exception("Queue drag intercepted an editor or button");
                    await Input(0x202, false, end, after ? .8 : .2);
                    return;
                }
                if (Field(panel, "_followUpLine") is not UIElement { IsVisible: true })
                    throw new Exception("No insertion line during queue drag");
                if (cancel)
                {
                    Capture(host, Path.Combine(output, "followup-drag.png"));
                    host.RaiseEvent(new KeyEventArgs(Keyboard.PrimaryDevice, source, Environment.TickCount, Key.Escape)
                        { RoutedEvent = Keyboard.PreviewKeyDownEvent });
                }
                await Input(0x202, false, end, after ? .8 : .2);
                if (Field(panel, "_draggedFollowUp") is not null || Field(panel, "_followUpLine") is not null)
                    throw new Exception("Queue drag did not release capture or insertion line");
            }
            finally { if (GetCapture() == source.Handle) ReleaseCapture(); SetKeyboardState(state); }
            if (!cancel) await WaitUntilAsync(() => !start.IsLoaded, "Dropped row did not refresh");
        }
        try
        {
            await WaitUntilAsync(() => list.Children.Count == 3, "Restored rows missing");
            var edit = Row(0).Children.OfType<Button>().Single(b => Equals(b.Content, "编辑"));
            await Drag(0, 2, blocked: edit);
            edit.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            var editor = Descendants<TextBox>(Row(0)).Single();
            editor.Text = questions[0] = "补充说明边界条件";
            await Drag(0, 2, blocked: editor);
            await Drag(2, 1, blocked: Label(2));
            if (!editor.IsLoaded || editor.Text != questions[0]) throw new Exception("Dragging lost an unfinished queue edit");
            Descendants<Button>(Row(0)).Single(b => Equals(b.Content, "保存")).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            await WaitUntilAsync(() => !editor.IsLoaded, "Edited queue did not refresh");
            await Drag(2, 0, cancel: true);
            if (!Label(0).Text.Contains(questions[0])) throw new Exception("Escape reordered the queue");
            await Drag(2, 0);
            if (!Label(0).Text.Contains(questions[2])) throw new Exception("Upward drop failed");
            await Drag(1, 2, after: true);
            await panel.SetProjectAsync(project);
            var expected = questions.Reverse().ToArray();
            if (!AiFollowUpQueue.Load(panel.Conversation).Items.Select(i => i.Prompt).SequenceEqual(expected) ||
                Enumerable.Range(0, 3).Any(i => !Label(i).Text.Contains(expected[i])) || handler.Requests != 0)
                throw new Exception("Reopened queue order or pause state changed");
            handler.Release.TrySetResult();
            ((Button)panel.FindName("ResumeQueueButton")).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            await WaitUntilAsync(() => handler.Requests >= 3 && !panel.HasActiveOperation && !(bool)Field(panel, "_queueDispatching")!,
                "Reordered messages were not dispatched");
            if (!panel.Conversation.Turns.Select(t => t.Prompt).SequenceEqual(expected) || handler.Bodies.Count != 3 ||
                ((TextBox)panel.FindName("Composer")).Text != "稍后继续编辑" || list.Children.Count != 0)
                throw new Exception("Reordered prompts, draft or dispatch count changed");
            for (var i = 0; i < expected.Length; i++)
            {
                var content = JsonNode.Parse(handler.Bodies[i])!["input"]!.AsArray()
                    .Last(item => item?["role"]?.ToString() == "user")!["content"]!.AsArray();
                var text = string.Join("\n", content.Select(p => p?["text"]?.ToString()));
                if (!text.Contains(expected[i]) || !text.Contains("SNAPSHOT_" + (2 - i)))
                    throw new Exception("Reordered request separated a prompt from its attachment");
            }
            Console.WriteLine("PASS: queue mouse drag, cancel, reopen, original draft and three reordered requests with matching attachments.");
        }
        finally { handler.Release.TrySetResult(); host.Close(); }
    }

    private static async Task CheckFollowUpPanelAsync(MainWindow owner, string output)
    {
        static void Check(bool ok, string message) { if (!ok) throw new Exception(message); }
        Window Host(AiPanel panel) => new() { Owner = owner, Width = 820, Height = 720, Content = panel,
            WindowStartupLocation = WindowStartupLocation.Manual, Left = owner.Left, Top = owner.Top, ShowActivated = owner.Left > -1000 };
        new AiCredentials { ApiKey = "fixture-not-real", UseApiKey = true }.Save();
        await CheckAttachmentOnlyAsync(owner, output);
        await CheckAttachmentVariantsAsync(owner, output);
        await CheckQueueDragAsync(owner, output);
        var crashProject = Path.Combine(output, "followup-crash-recovery.tex");
        var crashBook = new AiNotebook();
        var crashQueue = AiFollowUpQueue.Load(crashBook.Active);
        var crashSent = crashQueue.Enqueue("queue", "checkpointed dispatch", []);
        var crashWaiting = crashQueue.Enqueue("queue", "remaining dispatch", []);
        Check(crashQueue.MarkDispatching([crashSent.Id], "handoff-turn"), "Crash fixture could not mark dispatch");
        crashQueue.Store(crashBook.Active); AiStorage.Save(crashProject, crashBook);
        var crashTurn = new AiTurn("checkpointed dispatch", "[本轮未完成]") { Id = "handoff-turn", Prompt = "checkpointed dispatch", Incomplete = true };
        var crashCheckpoint = await AiTurnCheckpoint.StartAsync(crashProject, crashBook.Active.Id, crashBook.Active.Title, crashTurn, new AiStreamBuffer());
        await crashCheckpoint.StopAsync();
        var recovered = AiStorage.Load(crashProject);
        crashQueue = AiFollowUpQueue.Load(recovered.Active);
        Check(recovered.Turns.Single().Id == "handoff-turn" && crashQueue.RecoverWithoutActiveTurn(recovered.Active), "Checkpoint handoff was not recovered");
        crashQueue.Store(recovered.Active); AiStorage.Save(crashProject, recovered);
        var settled = AiStorage.Load(crashProject);
        Check(settled.Turns.Count == 1 && AiFollowUpQueue.Load(settled.Active).Items.Single().Id == crashWaiting.Id && AiFollowUpQueue.Load(settled.Active).IsPaused,
            "Checkpoint recovery duplicated or silently resent the dispatched message");
        using var handler = new FollowUpHandler();
        using var panel = new AiPanel(new AiConnection(handler));
        await panel.SetProjectAsync(Path.Combine(output, "followup-fixture.tex"));
        var models = (ComboBox)panel.Settings.FindName("Models");
        models.ItemsSource = new[] { new AiModel("fixture", "测试模型") }; models.SelectedIndex = 0;
        var host = Host(panel); host.Show();
        try
        {
            var composer = (TextBox)panel.FindName("Composer");
            composer.Text = "initial";
            var firstTurn = panel.SubmitAsync();
            await handler.Entered.Task.WaitAsync(TimeSpan.FromSeconds(10));
            for (var i = 1; i <= 2; i++)
            {
                composer.Text = "queued " + i;
                panel.AddEntry(new AiEntry { Title = "引用", Question = "comment " + i, Sources = [new("fixture.tex", 1, 1, 0, "text " + i, "revision")] });
                panel.AddEntry(new AiEntry { Title = "附件", EntryKind = "attachment", Files = [new("fixture" + i + ".txt", "text/plain", Convert.ToBase64String(Encoding.UTF8.GetBytes("file " + i)))] });
                await CallAsync(panel, "AddFollowUpAsync", "queue");
                var rows = ((StackPanel)panel.FindName("FollowUpItems")).Children.OfType<DockPanel>();
                Check(rows.All(row => row.Children.OfType<Button>().Any(b => Equals(b.Content, "转为引导")) &&
                      row.Children.OfType<Button>().All(b => b.Content is "转为引导" or "编辑" or "×") &&
                      row.Children.OfType<TextBlock>().Single().Text.StartsWith("queued ")),
                    "Active queue still shows reorder buttons or redundant waiting state");
            }
            composer.Text = "new draft";
            var book = (AiNotebook)Field(panel, "_book")!;
            Check(AiFollowUpQueue.Load(book.Active).Items.Count == 2, "Two messages should be queued");
            host.UpdateLayout(); Capture(host, Path.Combine(output, "followup-queue.png"));
            host.Width = 420; host.UpdateLayout(); Capture(host, Path.Combine(output, "followup-queue-narrow.png"));
            host.Width = 820; host.UpdateLayout();
            handler.Release.TrySetResult();
            await firstTurn.WaitAsync(TimeSpan.FromSeconds(10));
            var deadline = DateTime.UtcNow.AddSeconds(15);
            while (DateTime.UtcNow < deadline && (panel.HasActiveOperation || AiFollowUpQueue.Load(book.Active).Items.Count != 0)) await Task.Delay(30);
            Check(book.Turns.Count == 3 && book.Turns[1].Prompt == "queued 1" && book.Turns[2].Prompt == "queued 2", "Queue did not deliver both messages in order");
            Check(book.Turns.Skip(1).All(t => t.SentAnnotations.Any(e => e.Sources.Count > 0) && t.SentAnnotations.Any(e => e.Files.Count > 0)), "Queue lost reference or attachment");
            Check(composer.Text == "new draft", "Queue dispatch consumed the new draft");
            await panel.StopAndSaveAsync();
            var restored = AiStorage.Load(Path.Combine(output, "followup-fixture.tex"));
            Check(restored.Active.Draft == "new draft" && restored.Active.Turns.Count == 3 && AiFollowUpQueue.Load(restored.Active).Items.Count == 0, "Closing did not persist completed work and draft");
            Console.WriteLine("PASS: queued panel order, references, attachments, draft and close persistence.");
        }
        finally { host.Close(); }

        using var handoff = new FollowUpHandoffHandler();
        using var handoffPanel = new AiPanel(new AiConnection(handoff));
        var handoffProject = Path.Combine(output, "followup-handoff.tex");
        await handoffPanel.SetProjectAsync(handoffProject);
        models = (ComboBox)handoffPanel.Settings.FindName("Models");
        models.ItemsSource = new[] { new AiModel("fixture", "测试模型") }; models.SelectedIndex = 0;
        var handoffHost = Host(handoffPanel); handoffHost.Show();
        try
        {
            var composer = (TextBox)handoffPanel.FindName("Composer");
            composer.Text = "first";
            var first = handoffPanel.SubmitAsync();
            await handoff.FirstEntered.Task.WaitAsync(TimeSpan.FromSeconds(10));
            composer.Text = "now running"; await CallAsync(handoffPanel, "AddFollowUpAsync", "queue");
            composer.Text = "still waiting"; await CallAsync(handoffPanel, "AddFollowUpAsync", "queue");
            composer.Text = "preserved draft";
            var book = (AiNotebook)Field(handoffPanel, "_book")!;
            var currentId = AiFollowUpQueue.Load(book.Active).Items[0].Id;
            handoff.ReleaseFirst.TrySetResult();
            await first.WaitAsync(TimeSpan.FromSeconds(10));
            await handoff.SecondEntered.Task.WaitAsync(TimeSpan.FromSeconds(10));
            var queue = AiFollowUpQueue.Load(book.Active);
            Check(queue.Items.Count == 1 && queue.Items[0].Prompt == "still waiting", "A delivered message must leave the persisted pending queue");
            Check(((FrameworkElement)handoffPanel.FindName("LiveContainer")).IsVisible && ((AiTurn)Field(handoffPanel, "_foldingLiveTurn")!).Prompt == "now running", "The dispatched message must be visible as the live conversation turn");
            var pendingItems = (Panel)handoffPanel.FindName("FollowUpItems");
            var labels = Descendants<TextBlock>(pendingItems).Select(t => t.Text).ToArray();
            Check(labels.Any(t => t.Contains("still waiting")) && labels.All(t => !t.Contains("now running") && !t.Contains("发送中")), "The current turn remained in the waiting list");
            handoffHost.UpdateLayout(); Capture(handoffHost, Path.Combine(output, "followup-handoff-live.png"));
            Check(composer.Text == "preserved draft", "Dispatch changed the new draft");
            var checkpoint = AiStorage.Load(handoffProject);
            Check(checkpoint.Active.Turns.Any(t => t.Prompt == "now running") && AiFollowUpQueue.Load(checkpoint.Active).Items.All(i => i.Id != currentId), "Checkpoint recovery duplicated the dispatched message");
            ((Button)handoffPanel.FindName("StopButton")).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            await WaitUntilAsync(() => !handoffPanel.HasActiveOperation, "Queued turn did not stop");
            await WaitUntilAsync(() => !(bool)Field(handoffPanel, "_queueDispatching")!, "Queue dispatch did not settle");
            var staleQueue = AiFollowUpQueue.Load(book.Active);
            var stale = staleQueue.Enqueue("queue", "already in transcript", []);
            Check(staleQueue.MarkDispatching([stale.Id], book.Turns.Last(t => t.Prompt == "now running").Id), "Could not create a failed-save queue record");
            staleQueue.Store(book.Active);
            Invoke(handoffPanel, "RefreshFollowUps");
            labels = Descendants<TextBlock>(pendingItems).Select(t => t.Text).ToArray();
            Check(labels.Any(t => t.Contains("still waiting")) && labels.All(t => !t.Contains("already in transcript"))
                && AiFollowUpQueue.Load(book.Active).Items.Any(i => i.Id == stale.Id && i.State == "dispatching"),
                "A failed queue save showed an already-saved turn as waiting or discarded the recovery record");
            var duplicateTurn = book.Turns.Last(t => t.Prompt == "now running") with { Answer = "another turn with the same ID" };
            book.Turns.Add(duplicateTurn); Invoke(handoffPanel, "RefreshFollowUps");
            labels = Descendants<TextBlock>(pendingItems).Select(t => t.Text).ToArray();
            Check(labels.Any(t => t.Contains("already in transcript")), "An ambiguous turn ID hid a recovery record");
            book.Turns.Remove(duplicateTurn);
            staleQueue = AiFollowUpQueue.Load(book.Active);
            Check(staleQueue.Complete([stale.Id]), "Could not clean up failed-save fixture"); staleQueue.Store(book.Active);
            await handoffPanel.StopAndSaveAsync();
            var reloaded = AiStorage.Load(handoffProject).Active;
            queue = AiFollowUpQueue.Load(reloaded);
            Check(reloaded.Turns.Count(t => t.Prompt == "now running") == 1 && reloaded.Turns.Last(t => t.Prompt == "now running").IsIncomplete && queue.Items.Count == 1 && queue.Items[0].Prompt == "still waiting" && queue.IsPaused,
                "Stopping a delivered turn must preserve one transcript retry and pause the remaining queue");
            Check(handoff.Requests == 2 && reloaded.Draft == "preserved draft", "Stopping retried a message or lost the draft");
            Console.WriteLine("PASS: accepted queued turn leaves waiting list, preserves checkpoint, and is not duplicated after stopping.");
        }
        finally { handoffHost.Close(); }

        using var stalled = new FollowUpHandler();
        using var pausedPanel = new AiPanel(new AiConnection(stalled));
        var pausedProject = Path.Combine(output, "followup-paused.tex");
        await pausedPanel.SetProjectAsync(pausedProject);
        models = (ComboBox)pausedPanel.Settings.FindName("Models");
        models.ItemsSource = new[] { new AiModel("fixture", "测试模型") }; models.SelectedIndex = 0;
        var pausedHost = Host(pausedPanel); pausedHost.Show();
        try
        {
            var composer = (TextBox)pausedPanel.FindName("Composer");
            composer.Text = "interruptible";
            var initial = pausedPanel.SubmitAsync();
            await stalled.Entered.Task.WaitAsync(TimeSpan.FromSeconds(10));
            composer.Text = "pending after stop";
            await CallAsync(pausedPanel, "AddFollowUpAsync", "queue");
            composer.Text = "draft after stop";
            ((Button)pausedPanel.FindName("StopButton")).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            await initial.WaitAsync(TimeSpan.FromSeconds(10));
            var book = (AiNotebook)Field(pausedPanel, "_book")!;
            var queue = AiFollowUpQueue.Load(book.Active);
            Check(queue.IsPaused && queue.Items.Count == 1 && stalled.Requests == 1, "Cancel must pause pending messages without sending them");
            await pausedPanel.SetProjectAsync(Path.Combine(output, "another-project.tex"));
            var reloaded = AiStorage.Load(pausedProject).Active;
            queue = AiFollowUpQueue.Load(reloaded);
            Check(queue.IsPaused && queue.Items.Single().Prompt == "pending after stop" && reloaded.Draft == "draft after stop", "Project switch lost the paused queue or draft");
            Check(stalled.Requests == 1, "Project switch unexpectedly sent pending work");
            await pausedPanel.StopAndSaveAsync();
            Console.WriteLine("PASS: cancellation pauses pending messages and project switch preserves them.");
        }
        finally { pausedHost.Close(); }

        await CheckSteeringHandoffAsync(stop: false);
        await CheckSteeringHandoffAsync(stop: true);

        async Task CheckSteeringHandoffAsync(bool stop)
        {
            using var steeringHandler = new FollowUpHandoffHandler(holdLaterRequests: true);
            using var steerPanel = new AiPanel(new AiConnection(steeringHandler));
            var path = Path.Combine(output, stop ? "followup-steer-stop.tex" : "followup-convert.tex");
            await steerPanel.SetProjectAsync(path);
            var steeringModels = (ComboBox)steerPanel.Settings.FindName("Models");
            steeringModels.ItemsSource = new[] { new AiModel("fixture", "测试模型") }; steeringModels.SelectedIndex = 0;
            var steerHost = Host(steerPanel); steerHost.Show();
            try
            {
                var composer = (TextBox)steerPanel.FindName("Composer");
                var status = (TextBlock)steerPanel.FindName("StatusText");
                composer.Text = "initial";
                var run = steerPanel.SubmitAsync();
                await steeringHandler.FirstEntered.Task.WaitAsync(TimeSpan.FromSeconds(10));
                composer.Text = "";
                steerPanel.AddEntry(new AiEntry { Sources = [new("fixture.tex", 1, 1, 0, "% TODO: 排队检查", "revision")] });
                ((Button)steerPanel.FindName("QueueButton")).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                var book = (AiNotebook)Field(steerPanel, "_book")!;
                await WaitUntilAsync(() => status.Text == "消息已排队。" && Descendants<Button>(steerPanel).Any(b => Equals(b.Content, "转为引导")),
                    "Queued message has no conversion action");
                var itemToConvert = AiFollowUpQueue.Load(book.Active).Items.Single();
                Check(itemToConvert.Prompt == "" && itemToConvert.Entries.Single().Sources.Single().Text == "% TODO: 排队检查", "Queued TODO lost its source or acquired a prompt");
                var id = itemToConvert.Id;
                Descendants<Button>(steerPanel).Single(b => Equals(b.Content, "转为引导")).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                await steeringHandler.SecondEntered.Task.WaitAsync(TimeSpan.FromSeconds(10));
                Check(status.Text == "排队消息已转为引导，等待当前任务交接。", "Converted steering lost its in-flight status");
                if (stop)
                    ((Button)steerPanel.FindName("StopButton")).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                else
                {
                    steerPanel.AddEntry(new AiEntry { Sources = [new("fixture.tex", 2, 2, 10, "% TODO: 引导检查", "revision")] });
                    ((Button)steerPanel.FindName("SteerButton")).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                    await steeringHandler.LaterEntered.Task.WaitAsync(TimeSpan.FromSeconds(10));
                    Check(status.Text == "引导已保存，等待当前任务交接。" && AiFollowUpQueue.Load(book.Active).Items.Count == 2, "The next steering did not keep the in-flight status");
                    steerHost.UpdateLayout();
                    Capture(steerHost, Path.Combine(output, "followup-steer-waiting.png"));
                    steeringHandler.ReleaseLater.TrySetResult();
                    await steeringHandler.Continued.Task.WaitAsync(TimeSpan.FromSeconds(10));
                    Check(steerPanel.HasActiveOperation && status.Visibility == Visibility.Collapsed,
                        "Accepted steering kept the handoff status visible while the turn continued");
                    steeringHandler.ReleaseContinuation.TrySetResult();
                }
                await run.WaitAsync(TimeSpan.FromSeconds(10));
                var queue = AiFollowUpQueue.Load(book.Active);
                Check(!status.Text.Contains("等待当前任务交接", StringComparison.Ordinal), "The handoff status survived the end of the turn");
                if (stop)
                    Check(queue.Items.Single() is { State: "unknown" } item && item.Id == id && item.Entries.Count == 1
                        && queue.IsPaused && steeringHandler.Requests == 2, "Stopping discarded or resent the unconfirmed steering");
                else
                {
                    steerHost.UpdateLayout();
                    Check(status.Visibility == Visibility.Collapsed, "The cleared steering status still occupies space");
                    Capture(steerHost, Path.Combine(output, "followup-steer-complete.png"));
                    Check(book.Turns.Count == 1 && queue.Items.Count == 0 && queue.History.Count == 2 && queue.History[0].Id == id
                        && queue.History[0].Entries.Count == 1 && queue.History[1].Prompt == "" && queue.History[1].Entries.Single().Sources.Single().Text == "% TODO: 引导检查"
                        && steeringHandler.Requests == 4, "Handoff duplicated the turn or lost a steering payload");
                }
                await steerPanel.StopAndSaveAsync();
                Console.WriteLine(stop ? "PASS: stopped steering clears the handoff status and preserves the unconfirmed payload."
                    : "PASS: converted and direct steering clear the handoff status after both are accepted.");
            }
            finally { steeringHandler.ReleaseContinuation.TrySetResult(); steerHost.Close(); }
        }
    }
}
