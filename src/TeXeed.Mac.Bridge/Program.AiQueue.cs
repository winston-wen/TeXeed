using System.Text.Json;
using TeXeed.App.AI;

namespace TeXeed.Mac.Bridge;

internal static partial class Program
{
    private const string QueueDispatchKey = "__texeed_queued_message_v1";
    private const string QueuePausedAfterFailure = "上一轮未完成，排队已暂停。";

    private sealed record FollowUpRow(string Id, string Kind, string Prompt, string State, int EntryCount, string? Error);
    private sealed record FollowUpState(bool Paused, string? PauseReason, bool CanDispatch, FollowUpRow[] Items, string? Error = null);
    private static readonly FollowUpState EmptyFollowUps = new(false, null, false, []);

    private static async Task<object> ExecuteAiQueueAsync(string root, BridgeRequest request, CancellationToken ct)
    {
        var conversationId = Required(request.ConversationId, "conversationId");
        var action = Required(request.QueueAction, "queueAction");
        // Acquiring this lock before the notebook lock distinguishes an interrupted dispatch from a live one.
        using var send = action is "recover" or "resume" ? TryQueueRecoveryLock(root, conversationId) : null;
        using var access = await OpenNotebookLockAsync(root, ct);
        var book = AiStorage.Load(root);
        var conversation = FindConversation(book, conversationId);
        var queue = AiFollowUpQueue.Load(conversation);
        var recovered = send is not null && queue.RecoverWithoutActiveTurn(conversation);
        var changed = action switch
        {
            "list" or "recover" => false,
            "enqueue" => EnqueueDraft(root, conversation, queue, Required(request.Text, "text"), ct),
            "edit" => EditQueuedPrompt(queue, Required(request.QueueItemId, "queueItemId"), Required(request.Text, "text")),
            "remove" => queue.Remove(Required(request.QueueItemId, "queueItemId")),
            "move" => queue.Move(Required(request.QueueItemId, "queueItemId"), request.QueueMove),
            "retry" => RetryQueued(queue, Required(request.QueueItemId, "queueItemId")),
            "resume" => ResumeQueue(queue),
            _ => throw new ArgumentException("未知的排队操作。")
        };
        if (changed || recovered) queue.Store(conversation);
        if (changed || recovered || book.RequiresSave) AiStorage.Save(root, book);
        return NotebookSnapshot(book, conversation.Id);
    }

    private static FileStream? TryQueueRecoveryLock(string root, string conversationId)
    {
        var path = HistorySendLock(root, conversationId);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        try { return new FileStream(path, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None); }
        catch (IOException) { return null; }
    }

    private static bool EnqueueDraft(string root, AiConversation conversation, AiFollowUpQueue queue, string draft, CancellationToken ct)
    {
        if (!string.Equals(conversation.Draft, draft, StringComparison.Ordinal))
            throw new InvalidOperationException("草稿已改变，请确认后重新排队。");
        var prompt = ValidateDraft(draft).Trim();
        var entries = SnapshotSelectedEntries(root, conversation, ct);
        if (prompt.Length == 0 && entries.Count == 0) throw new ArgumentException("请输入消息，或选择引用及附件。");
        ValidateSendBatch(prompt, entries, []);
        queue.Enqueue("queue", prompt, entries);
        // The queue, consumed reference/attachment parts and cleared draft are saved as one notebook snapshot.
        ConsumeSubmission(conversation, entries);
        ClearSubmittedDraft(conversation);
        return true;
    }

    private static bool EditQueuedPrompt(AiFollowUpQueue queue, string id, string prompt)
    {
        var item = queue.Items.FirstOrDefault(item => item.Id == id);
        if (item is not { Kind: "queue", State: "pending" or "failed" }) return false;
        ValidateSendBatch(ValidateDraft(prompt), item.Entries, []);
        return queue.Edit(id, prompt, item.Entries);
    }

    private static bool RetryQueued(AiFollowUpQueue queue, string id) =>
        queue.Items.FirstOrDefault(item => item.Id == id)?.Kind == "steer" ? queue.RetryAsQueue(id) : queue.Retry(id);

    private static bool ResumeQueue(AiFollowUpQueue queue)
    {
        if (!queue.IsPaused) return false;
        queue.Resume();
        return true;
    }

    private static void PauseQueueAfterSend(AiConversation conversation)
    {
        if (conversation.AdditionalData?.ContainsKey(AiFollowUpQueue.StorageKey) != true) return;
        try
        {
            var queue = AiFollowUpQueue.Load(conversation);
            if (queue.Items.Count == 0) return;
            queue.Pause(QueuePausedAfterFailure);
            queue.Store(conversation);
        }
        catch (InvalidDataException) { /* Preserve unrecognized queue data while saving the turn. */ }
    }

    private static FollowUpState FollowUpSnapshot(AiConversation conversation)
    {
        if (conversation.AdditionalData?.ContainsKey(AiFollowUpQueue.StorageKey) != true) return EmptyFollowUps;
        try
        {
            var queue = AiFollowUpQueue.Load(conversation);
            var items = queue.Items;
            var matched = items.Any(item => item.DispatchTurnId is not null)
                ? conversation.Turns.GroupBy(turn => turn.Id, StringComparer.Ordinal).Where(group => group.Count() == 1)
                    .Select(group => group.Key).ToHashSet(StringComparer.Ordinal)
                : null;
            var visible = items.Where(item => item.Kind != "queue" || item.State is not ("dispatching" or "unknown" or "failed") ||
                item.DispatchTurnId is not { } id || matched?.Contains(id) != true);
            return new(queue.IsPaused, queue.PauseReason,
                !conversation.Turns.Any(turn => turn.IsWaitingForInput) && queue.NextQueued() is not null,
                visible.Select(item => new FollowUpRow(item.Id, item.Kind, item.Prompt, item.State, item.Entries.Count, item.Error)).ToArray());
        }
        catch (InvalidDataException error) { return new(false, null, false, [], error.Message); }
    }

    private static void ClearSubmittedDraft(AiConversation conversation)
    {
        conversation.Draft = "";
        foreach (var remaining in conversation.Entries.Where(entry => EntryMention(entry) is not null))
            remaining.AdditionalData!.Remove(AiEntry.MentionTokenKey);
    }

    private static void ValidateSendBatch(string text, IReadOnlyList<AiEntry> submitted, IReadOnlyList<AiForms.Submission> forms)
    {
        if (submitted.Any(entry => entry.HasUnresolvedAttachmentMetadata))
            throw new InvalidOperationException("旧版附件元数据无法安全匹配。原数据已保留。");
        if (forms.Count == 0 && string.IsNullOrWhiteSpace(text) &&
            (submitted.Count == 0 || submitted.Any(item => string.IsNullOrWhiteSpace(item.Question))))
            throw new ArgumentException("请在编辑栏描述要问的问题。");
        if (submitted.Count > 20 || submitted.Sum(item => (long)item.Question.Length + (item.AnswerAnchor?.Quote.Length ?? 0) +
                item.Sources.Sum(source => (long)source.Text.Length)) + text.Length + forms.Sum(form => (long)AiForms.Describe(form).Length + 100) > 80_000 ||
            submitted.Sum(item => item.PdfBlocks.Sum(block => (long)block.ImageBase64.Length)) > 24_000_000)
            throw new ArgumentException("每批最多 20 个问题、8 万字符和约 18 MB 截图，请分批提交。");
    }
}
