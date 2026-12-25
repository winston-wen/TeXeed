using System.IO.Pipes;
using System.Security.Cryptography;
using System.Text;
using TeXeed.App.AI;

namespace TeXeed.Mac.Bridge;

internal static partial class Program
{
    private static byte[] SteeringScope(string root, string conversation, string turn) =>
        SHA256.HashData(Encoding.UTF8.GetBytes(root + "\0" + conversation + "\0" + turn));

    // Named pipes use Unix-domain sockets on macOS. A short absolute pathname works with the system's socket limit.
    private static string SteeringPipe(string channel) => "/tmp/texeed-steer-" + channel;

    private static MacSteeringSession? StartSteering(string root, string conversation, string turn, BridgeOutput? output, CancellationToken token)
    {
        if (output is null) return null;
        try { return new(root, conversation, turn, output, token); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or PlatformNotSupportedException or ArgumentException)
        { return null; }
    }

    // The local pipe carries a scoped handshake and a wake byte. The notebook is the authority for user content.
    private sealed class MacSteeringSession : IAsyncDisposable
    {
        private readonly string root;
        private readonly string conversation;
        private readonly string turn;
        private readonly BridgeOutput output;
        private readonly byte[] scope;
        private readonly CancellationTokenSource closing;
        private readonly NamedPipeServerStream pipe;
        private readonly Task listener;

        internal string Channel { get; } = Guid.NewGuid().ToString("N");
        internal AiSteeringController Controller { get; }
        internal Action<AiStreamEvent>? Observe { get; set; }

        internal MacSteeringSession(string root, string conversation, string turn, BridgeOutput output, CancellationToken token)
        {
            this.root = root;
            this.conversation = conversation;
            this.turn = turn;
            this.output = output;
            scope = SteeringScope(root, conversation, turn);
            pipe = new NamedPipeServerStream(SteeringPipe(Channel), PipeDirection.InOut, 1, PipeTransmissionMode.Byte,
                PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
            closing = CancellationTokenSource.CreateLinkedTokenSource(token);
            Controller = new AiSteeringController(BeforeSendAsync, AfterAcceptedAsync);
            listener = ListenAsync();
        }

        private async Task ListenAsync()
        {
            var handshake = new byte[32];
            var wake = new byte[1];
            while (!closing.IsCancellationRequested)
            {
                try
                {
                    await pipe.WaitForConnectionAsync(closing.Token);
                    using var client = CancellationTokenSource.CreateLinkedTokenSource(closing.Token);
                    client.CancelAfter(TimeSpan.FromSeconds(8));
                    await pipe.ReadExactlyAsync(handshake, client.Token);
                    if (!CryptographicOperations.FixedTimeEquals(scope, handshake))
                    {
                        await pipe.WriteAsync(new byte[] { 0 }, client.Token);
                        continue;
                    }
                    await pipe.WriteAsync(new byte[] { 1 }, client.Token);
                    await pipe.ReadExactlyAsync(wake, client.Token);
                    if (wake[0] != 1) continue;
                    await ReadPendingAsync(client.Token);
                    await pipe.WriteAsync(new byte[] { 1 }, client.Token);
                }
                catch (Exception error) when (error is IOException or OperationCanceledException or InvalidDataException) { }
                finally { if (pipe.IsConnected) pipe.Disconnect(); }
            }
        }

        private async Task ReadPendingAsync(CancellationToken ct)
        {
            AiFollowUpMessage[] items;
            using (await OpenNotebookLockAsync(root, ct))
            {
                var active = FindConversation(AiStorage.Load(root), conversation);
                items = AiFollowUpQueue.Load(active).Items
                    .Where(item => item is { Kind: "steer", State: "pending" } && item.TargetTurnId == turn).ToArray();
            }
            foreach (var item in items)
            {
                var entries = item.Entries.Select(entry => MacAiAttachments.ForTransport(root, entry)).ToArray();
                Controller.TryEnqueue(new AiSteeringMessage(item.Id, item.Prompt, entries, item.ActiveSource));
            }
        }

        private async Task BeforeSendAsync(IReadOnlyList<string> ids, CancellationToken ct)
        {
            AiFollowUpMessage[] dispatching;
            using (await OpenNotebookLockAsync(root, ct))
            {
                var book = AiStorage.Load(root);
                var active = FindConversation(book, conversation);
                var queue = AiFollowUpQueue.Load(active);
                if (!queue.MarkDispatching(ids, turn)) throw new InvalidOperationException("引导消息状态已改变。");
                dispatching = queue.Items.Where(item => ids.Contains(item.Id, StringComparer.Ordinal)).ToArray();
                queue.Store(active);
                AiStorage.Save(root, book);
            }
            foreach (var item in dispatching)
            {
                output.Publish(new("steerDispatching", "", item.Id));
                Observe?.Invoke(new("steer-" + item.Id, "activity", "引导：" + (item.Prompt.Length > 0 ? item.Prompt : "引用与附件")));
            }
        }

        private async Task AfterAcceptedAsync(IReadOnlyList<string> ids, CancellationToken ct)
        {
            using (await OpenNotebookLockAsync(root, CancellationToken.None))
            {
                var book = AiStorage.Load(root);
                var active = FindConversation(book, conversation);
                var queue = AiFollowUpQueue.Load(active);
                if (!queue.Complete(ids)) throw new InvalidOperationException("无法确认引导消息。");
                var index = active.Turns.FindIndex(item => item.Id == turn && item.IsIncomplete);
                if (index < 0) throw new InvalidOperationException("引导所属轮次已改变。");
                queue.Store(active);
                active.Turns[index] = AiSteeringHistory.Attach(active.Turns[index], queue.History);
                AiStorage.Save(root, book);
            }
            foreach (var id in ids) output.Publish(new("steerAccepted", "", id));
        }

        public async ValueTask DisposeAsync()
        {
            Controller.Close();
            closing.Cancel();
            try { await listener; }
            finally { pipe.Dispose(); closing.Dispose(); }
        }
    }

    private static async Task<NamedPipeClientStream> OpenSteeringWakeAsync(string root, string conversation, string turn, string channel,
        CancellationToken ct)
    {
        if (!Guid.TryParseExact(channel, "N", out _)) throw new ArgumentException("引导通道无效。");
        var pipe = new NamedPipeClientStream(".", SteeringPipe(channel), PipeDirection.InOut,
            PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
        try
        {
            using var deadline = CancellationTokenSource.CreateLinkedTokenSource(ct);
            deadline.CancelAfter(TimeSpan.FromSeconds(2));
            await pipe.ConnectAsync(deadline.Token);
            await pipe.WriteAsync(SteeringScope(root, conversation, turn), deadline.Token);
            var ready = new byte[1];
            await pipe.ReadExactlyAsync(ready, deadline.Token);
            if (ready[0] != 1) throw new InvalidOperationException("引导通道与当前会话或轮次不符。");
            return pipe;
        }
        catch (Exception error) when (error is IOException or TimeoutException || error is OperationCanceledException && !ct.IsCancellationRequested)
        {
            pipe.Dispose();
            throw new InvalidOperationException("原轮次已结束，草稿或排队消息仍保留。", error);
        }
        catch { pipe.Dispose(); throw; }
    }

    private static async Task WakeSteeringAsync(NamedPipeClientStream pipe)
    {
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(3));
        try
        {
            await pipe.WriteAsync(new byte[] { 1 }, deadline.Token);
            await pipe.ReadExactlyAsync(new byte[1], deadline.Token);
        }
        catch (Exception error) when (error is IOException or OperationCanceledException)
        { /* The saved item remains pending or is reconciled with the owning turn. */ }
    }

    private static async Task<object> ExecuteSteeringChangeAsync(string root, string conversationId, string action, BridgeRequest request,
        CancellationToken ct)
    {
        var turn = Required(request.TurnId, "turnId");
        var channel = Required(request.SteeringChannel, "steeringChannel");
        await using var pipe = await OpenSteeringWakeAsync(root, conversationId, turn, channel, ct);
        using (await OpenNotebookLockAsync(root, ct))
        {
            var book = AiStorage.Load(root);
            var conversation = FindConversation(book, conversationId);
            var target = conversation.Turns.FirstOrDefault(item => item.Id == turn);
            if (target is null || !target.IsIncomplete || target.IsWaitingForInput || (target.EndReason is not null && target.InputAttemptId is null))
                throw new InvalidOperationException("原轮次已结束，草稿或排队消息仍保留。");
            var queue = AiFollowUpQueue.Load(conversation);
            if (action == "steer") EnqueueDraft(root, conversation, queue, Required(request.Text, "text"), ct, turn, request.ActiveSource);
            else if (queue.ConvertToSteer(Required(request.QueueItemId, "queueItemId"), turn) is null)
                throw new InvalidOperationException("排队消息已改变，请重新选择。");
            queue.Store(conversation);
            AiStorage.Save(root, book);
        }
        // Wake only after the save. A crash here preserves the untaken message for the usual recovery flow.
        await WakeSteeringAsync(pipe);
        using var access = await OpenNotebookLockAsync(root, CancellationToken.None);
        return NotebookSnapshot(AiStorage.Load(root), conversationId);
    }

    private static AiTurn FinishSteering(AiConversation conversation, AiTurn turn, bool succeeded)
    {
        if (conversation.AdditionalData?.ContainsKey(AiFollowUpQueue.StorageKey) != true) return turn;
        try
        {
            var queue = AiFollowUpQueue.Load(conversation);
            var inFlight = queue.Items.Where(item => item is { Kind: "steer", State: "dispatching" } && item.TargetTurnId == turn.Id)
                .Select(item => item.Id).ToArray();
            if (inFlight.Length > 0) queue.MarkUnknown(inFlight, "引导发送结果未知，请检查会话后决定是否重试。");
            var changed = queue.MarkUnsubmittedSteers(turn.Id) || inFlight.Length > 0;
            if (!succeeded && queue.Items.Count > 0 && !queue.IsPaused) { queue.Pause(QueuePausedAfterFailure); changed = true; }
            if (changed) queue.Store(conversation);
            return AiSteeringHistory.Attach(turn, queue.History);
        }
        catch (InvalidDataException) { return turn; }
    }

    private static IReadOnlyList<AiFollowUpMessage> SteeringHistory(AiConversation active)
    {
        try { return AiFollowUpQueue.Load(active).History; }
        catch (InvalidDataException) { return []; }
    }
}
