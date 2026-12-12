using TeXeed.App.AI;

namespace TeXeed.Mac.Bridge;

internal static partial class Program
{
    private sealed record HistoryRow(string Id, string Title, string TabTitle, DateTimeOffset? LastSend, string? LastSendCaption);
    private sealed record HistoryCatalog(string? ActiveConversationId, string[] AllIds, HistoryRow[] Matches, HistoryRow[] Recent);
    private sealed record HistoryMutation(string ActiveConversationId, HistoryRow? Renamed, string[] DeletedIds);

    private static object[] ConversationRelations(AiNotebook book) =>
        book.Conversations.Select(c => new { c.Id, c.Title, c.ParentConversationId }).ToArray();

    private static async Task<object> ExecuteAiHistoryAsync(BridgeRequest request, CancellationToken ct)
    {
        var root = Path.GetFullPath(Required(request.Root, "root"));
        if (!Directory.Exists(root)) throw new DirectoryNotFoundException("找不到 TeXeed 项目目录。");
        if (request.Command == BridgeCommand.AiHistoryDelete)
            return await DeleteHistoryAsync(root, request, ct);

        using var access = await OpenNotebookLockAsync(root, ct);
        var book = AiStorage.Load(root, deferBodies: request.Command == BridgeCommand.AiRelations);
        if (request.Command == BridgeCommand.AiRelations)
            return ConversationRelations(book);
        if (request.Command == BridgeCommand.AiHistoryRename)
        {
            var title = Required(request.Text, "text").Trim();
            if (title.Length is 0 or > 200) throw new ArgumentException("会话标题须为 1 至 200 个字符。");
            var conversation = FindConversation(book, Required(request.ConversationId, "conversationId"));
            if (title != conversation.Title)
            {
                conversation.Title = title;
                AiStorage.Save(root, book);
            }
            return new HistoryMutation(book.ActiveConversationId, HistorySummary(conversation), []);
        }

        var recent = book.Conversations.Where(conversation => conversation.LastSend is not null)
            .OrderByDescending(conversation => conversation.LastSend)
            .Take(5).Select(HistorySummary).ToArray();
        var matches = request.HistoryRecentOnly ? [] :
            AiHistoryPage.Search(book, (request.Query ?? "").Trim()).Select(HistorySummary).ToArray();
        return new HistoryCatalog(string.IsNullOrEmpty(book.ActiveConversationId) ? null : book.ActiveConversationId,
            request.HistoryRecentOnly ? [] : book.Conversations.Select(conversation => conversation.Id).ToArray(), matches, recent);
    }

    private static async Task<HistoryMutation> DeleteHistoryAsync(string root, BridgeRequest request, CancellationToken ct)
    {
        var ids = Required(request.HistoryIds, "historyIds").ToHashSet(StringComparer.Ordinal);
        if (ids.Count == 0 || ids.Any(string.IsNullOrWhiteSpace)) throw new ArgumentException("请选择要删除的会话。");
        var open = Required(request.HistoryOpenIds, "historyOpenIds");
        if (ids.Overlaps(open)) throw new InvalidOperationException("会话窗口已打开，关闭后才能删除。请先关闭对应的会话标签。");

        // Send and form continuation take the conversation lock before the notebook lock.
        // Keep the same order and reject immediately when any target is busy.
        var locks = new List<FileStream>();
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(AiStorage.NotebookPath(root))!);
            foreach (var id in ids.Order(StringComparer.Ordinal))
            {
                ct.ThrowIfCancellationRequested();
                try { locks.Add(new FileStream(HistorySendLock(root, id), FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None)); }
                catch (IOException error) { throw new InvalidOperationException("会话仍在处理请求，暂时无法删除。", error); }
            }

            using var access = await OpenNotebookLockAsync(root, ct);
            var book = AiStorage.Load(root);
            var existing = book.Conversations.Select(conversation => conversation.Id).ToHashSet(StringComparer.Ordinal);
            if (!ids.IsSubsetOf(existing)) throw new InvalidOperationException("历史已更新，请刷新后重新选择要删除的会话。");
            if (AiTurnCheckpoint.HasPending(root, ids))
                throw new InvalidOperationException("会话仍有待恢复的回答。请先打开会话完成恢复，再关闭并删除。");

            book.Conversations.RemoveAll(conversation => ids.Contains(conversation.Id));
            if (book.Conversations.Count == 0) book.NewConversation().Permission = AiPermission.ReadOnly;
            var active = book.Active.Id;
            AiStorage.Save(root, book);
            foreach (var id in ids) MacReadingPosition.Remove(root, id);
            return new HistoryMutation(active, null, ids.Order(StringComparer.Ordinal).ToArray());
        }
        finally
        {
            foreach (var access in locks) access.Dispose();
        }
    }

    private static string HistorySendLock(string root, string id) => AiStorage.NotebookPath(root) + ".send-" + AiStorage.Hash(id);

    private static HistoryRow HistorySummary(AiConversation conversation)
    {
        var sent = conversation.LastSend;
        return new(conversation.Id, conversation.Title, conversation.TabTitle, sent,
            sent is { } time ? AiTimestamp.Full(time) : null);
    }
}
