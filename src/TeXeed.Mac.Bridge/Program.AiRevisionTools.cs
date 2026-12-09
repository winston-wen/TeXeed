using System.Text.Json;
using TeXeed.App.AI;
using TeXeed.App.Controls;

namespace TeXeed.Mac.Bridge;

internal static partial class Program
{
    private const string RevisionToolsKey = "TeXeedMacRevisionTools";

    private static bool UsesRevisionTools(AiTurn turn) => turn.AdditionalData?.ContainsKey(RevisionToolsKey) == true;

    private static (AiRevisionRequest? Revision, string? Notice) ResolveSentRevision(AiNotebook book, AiConversation conversation,
        string prompt, IReadOnlyList<AiForms.Submission> forms, IReadOnlyList<AiEntry> entries)
    {
        var previous = book.ActiveConversationId;
        try
        {
            book.ActiveConversationId = conversation.Id;
            var normalized = entries.Select(entry => NormalizeMacRevisionReference(book, entry)).ToArray();
            return AiAnswerRevision.ResolveSubmission(prompt, conversation.Turns, forms, normalized, book);
        }
        finally { book.ActiveConversationId = previous; }
    }

    private static RevisionTools? OpenRevisionTools(string root, string conversationId, AiTurn turn, BridgeRequest request,
        BridgeOutput? output, AiPermission permission, string bearer) =>
        turn.RevisionRequest is { Cancelled: false } && UsesRevisionTools(turn) && permission != AiPermission.ReadOnly
            ? new(root, conversationId, turn, request,
                MacHostMailbox.Open(request.RevisionToolMailbox ?? request.ProjectToolMailbox, output), output, permission, bearer)
            : null;

    private static async Task SaveRevisionDraftBeforeSendAsync(string root, BridgeRequest request, string conversationId,
        string text, CancellationToken token)
    {
        BridgeRequest commit;
        string? fingerprint;
        using (await OpenNotebookLockAsync(root, token))
        {
            var book = AiStorage.Load(root);
            var conversation = FindConversation(book, conversationId);
            if (conversation.Permission == AiPermission.ReadOnly || !conversation.Turns.Any(turn => turn.UserRevisionDraft is not null)) return;

            AiRevisionRequest? revision;
            if (request.TurnId is { } existing)
            {
                var turn = conversation.Turns.FirstOrDefault(item => item.Id == existing);
                if (turn is null || !UsesRevisionTools(turn) ||
                    turn.ConnectionProfileId is { } original && original != request.ProfileId) return;
                revision = turn.RevisionRequest;
            }
            else
            {
                List<AiEntry> entries;
                if (request.Command == BridgeCommand.AiDispatchQueued)
                {
                    var item = AiFollowUpQueue.Load(conversation).NextQueued();
                    if (item is null || item.Id != request.QueueItemId || conversation.Turns.Any(turn => turn.IsWaitingForInput)) return;
                    entries = item.Entries;
                    text = item.Prompt;
                }
                else entries = SnapshotSelectedEntries(root, conversation, token);
                var forms = PendingPracticeSubmissions(conversation, entries);
                ValidateSendBatch(text, entries, forms, string.IsNullOrWhiteSpace(text) && HasPracticeResponse(conversation, forms));
                (revision, _) = ResolveSentRevision(book, conversation, text, forms, entries);
            }
            if (revision is not { Cancelled: false } ||
                conversation.Turns.FirstOrDefault(turn => turn.Id == revision.TargetTurnId) is not { UserRevisionDraft: not null } source) return;
            var target = request with { ConversationId = conversationId, TurnId = source.Id };
            var current = ReadRevisionTarget(book, target);
            fingerprint = DraftToken(source.UserRevisionDraft);
            commit = target with { Command = BridgeCommand.AiRevisionCommit, RevisionVersion = current.Baseline.Version };
        }
        await CommitRevisionAsync(root, commit, token, current =>
        {
            if (current.Conversation.Permission == AiPermission.ReadOnly || DraftToken(current.Turn.UserRevisionDraft) != fingerprint)
                throw new InvalidOperationException("改稿权限或手动整理稿已经变化。最新草稿仍保留，请重新发送。");
        });
    }

    private sealed class RevisionTools(string root, string conversationId, AiTurn pending, BridgeRequest connection,
        MacHostMailbox? mailbox, BridgeOutput? output, AiPermission sendPermission, string bearer)
    {
        private readonly AiRevisionRequest task = pending.RevisionRequest!;
        private readonly Dictionary<string, AiRelatedRevision> candidates = new(StringComparer.Ordinal);
        private readonly Dictionary<string, string> reviewed = new(StringComparer.Ordinal);
        private bool restored;
        private bool denied;
        internal bool WaitingForReply { get; private set; }

        internal async Task<string> ExecuteAsync(string name, string arguments, CancellationToken token)
        {
            if (denied) return "用户已拒绝本次改稿，未执行后续写入。";
            if (bearer.Length > 0 && arguments.Contains(bearer, StringComparison.Ordinal))
                throw new InvalidOperationException("AI 返回了不应出现在改稿中的连接凭据。");

            using var document = JsonDocument.Parse(arguments);
            var args = document.RootElement;
            var readingPrimary = name == "read_answer_revision";
            var reading = readingPrimary || name == "read_related_answer_revision";
            var waiting = name == "await_revision_reply";
            var id = readingPrimary || waiting ? task.TargetTurnId : Required(args.GetProperty("target").GetString(), "target");
            var request = connection with { ConversationId = conversationId, TurnId = id };

            RevisionTarget target;
            using (await OpenNotebookLockAsync(root, token))
            {
                target = ReadRevisionTarget(root, request);
                CheckTask(target);
                RestoreCandidates(target.Conversation, token);
                if (!readingPrimary && !waiting && id != task.TargetTurnId && !candidates.ContainsKey(id))
                    throw new InvalidOperationException("提交目标与用户选定的轮次不符。");
            }
            if (waiting)
            {
                WaitingForReply = true;
                return "已保留改稿任务，请在本轮答复中给出澄清问题。";
            }
            if (reading) return await ReadAsync(target, request, args.GetProperty("start_row").GetInt32(),
                args.GetProperty("max_rows").GetInt32(), token);
            if (name != "apply_answer_revision") throw new InvalidOperationException("未知改稿工具。");
            return await ApplyAsync(target, request, args, token);
        }

        private void CheckTask(RevisionTarget target)
        {
            if (target.Conversation.Permission == AiPermission.ReadOnly)
                throw new UnauthorizedAccessException("当前会话为只读，AI 无权改写正文。");
            var running = target.Conversation.Turns.FirstOrDefault(turn => turn.Id == pending.Id);
            if (running is null || !running.IsIncomplete || running.RevisionRequest?.TaskId != task.TaskId ||
                running.ConnectionProfileId != pending.ConnectionProfileId)
                throw new InvalidOperationException("本轮改稿任务已结束或已改变。");
        }

        private bool IsTaskRevision(AiTurnRevision revision) =>
            revision.OperationId?.StartsWith(task.TaskId + "/", StringComparison.Ordinal) == true;

        private void RestoreCandidates(AiConversation conversation, CancellationToken token)
        {
            if (restored) return;
            foreach (var turn in conversation.Turns.Where(turn => turn.RevisionHistory is { Count: > 1 }))
            {
                var history = turn.RevisionHistory!;
                var start = history.FindIndex(IsTaskRevision);
                if (start > 0) Discover(conversation, AiRevisionImpact.AtVersion(turn, history[start - 1]), turn, token);
            }
            restored = true;
        }

        private void Discover(AiConversation conversation, AiTurn before, AiTurn after, CancellationToken token)
        {
            foreach (var related in AiRevisionImpact.Scan(conversation.Turns, before, after, token))
                if (related.Target != task.TargetTurnId && related.Target != pending.Id) candidates[related.Target] = related;
        }

        private async Task<string> ReadAsync(RevisionTarget target, BridgeRequest request, int start, int size, CancellationToken token)
        {
            if (size is < 1 or > 40 || start < 0 || start > target.Baseline.Rows.Count)
                throw new InvalidOperationException("start_row 从 0 开始，max_rows 介于 1 与 40 之间。");
            var fingerprint = DraftToken(target.Turn.UserRevisionDraft);
            if (fingerprint is not null && start < target.Baseline.Rows.Count)
            {
                await CommitRevisionAsync(root, request with { Command = BridgeCommand.AiRevisionCommit,
                    RevisionVersion = target.Baseline.Version }, token, current =>
                {
                    CheckTask(current);
                    if (DraftToken(current.Turn.UserRevisionDraft) != fingerprint)
                        throw new InvalidOperationException("用户刚刚更新了手动整理稿，最新整理稿仍保留。请重新读取该轮。");
                });
            }

            using var access = await OpenNotebookLockAsync(root, token);
            target = ReadRevisionTarget(root, request);
            CheckTask(target);
            if (start > target.Baseline.Rows.Count) throw new InvalidOperationException("目标段落已改变，请重新读取。");
            if (start < target.Baseline.Rows.Count) reviewed[target.Turn.Id] = target.Baseline.Version;
            var taskHistory = start == 0 ? ReadTaskHistory(target) : [];
            var total = target.Baseline.Rows.Count;
            return JsonSerializer.Serialize(new
            {
                target = target.Turn.Id, turn = target.Conversation.Turns.IndexOf(target.Turn) + 1, version = target.Baseline.Version,
                total_rows = total, next_row = start + size < total ? (int?)(start + size) : null,
                potentially_affected = OrderedCandidates(), task_history = taskHistory,
                rows = target.Baseline.Rows.Skip(start).Take(size).Select(row => MacRevisionText.Describe(row, RevisionMathScope.All))
            }, Json);
        }

        private object[] ReadTaskHistory(RevisionTarget target)
        {
            var turns = target.Conversation.Turns.Where(turn => turn.RevisionRequest?.TaskId == task.TaskId);
            var bound = task.AnnotationIds ?? [];
            var primary = target.Conversation.Turns.First(turn => turn.Id == task.TargetTurnId);
            return turns.Select(turn => (object)new
            {
                instruction = turn.Prompt,
                annotations = turn.SentAnnotations.Where(entry => bound.Contains(entry.Id)).Select(entry =>
                {
                    var normalized = NormalizeMacRevisionReference(target.Book, entry);
                    var anchor = normalized.AnswerAnchor!;
                    AiAnnotationRevision.MatchesSelection(normalized, primary, out var currentNumber);
                    return (object)new { instruction = entry.Question, snapshot_quote = anchor.Quote, segment = anchor.SegmentId,
                        formula_source = anchor.PreviewSource, original_number = anchor.PreviewNumber, current_number = currentNumber,
                        table_source = anchor.PreviewTableMarkdown, before = anchor.PreviewBefore, after = anchor.PreviewAfter };
                }),
                clarification = turn.RevisionRequest?.AwaitingReply == true ? turn.Answer : null,
                replies = AiForms.AllFromTurn(turn).Select(form => form.Values).Concat(turn.InputReplies.Select(reply => reply.Values))
            }).ToArray();
        }

        private async Task<string> ApplyAsync(RevisionTarget target, BridgeRequest request, JsonElement args, CancellationToken token)
        {
            var id = target.Turn.Id;
            var version = args.GetProperty("version").GetString();
            var changes = args.GetProperty("changes");
            var operation = task.TaskId + "/" + AiStorage.Hash(id + "\n" + version + "\n" + FingerprintChanges(changes));
            if (target.Turn.RevisionHistory?.Any(revision => revision.OperationId == operation) == true) return Saved(target);
            if (!reviewed.TryGetValue(id, out var readVersion) || readVersion != version)
                throw new InvalidOperationException("写入前请先读取本任务中目标轮次的最新稿。");
            RequireModelRevision(target, approving: false, approved: false);
            RequireRevisionVersion(target, version);
            CheckAnnotationBindings(target);
            var approved = false;
            if (sendPermission == AiPermission.AskBeforeShell || target.Conversation.Permission == AiPermission.AskBeforeShell)
            {
                if (mailbox is null) throw new UnauthorizedAccessException("请在编辑器中确认本次改稿。");
                var rows = AiRevisionText.Normalize(target.Baseline,
                    MacRevisionText.ApplyChanges(target.Baseline, changes, RevisionMathScope.All), RevisionMathScope.All);
                var approval = new RelatedRevisionApproval(root, conversationId, task.TargetTurnId, task.TaskId, id,
                    target.Conversation.Turns.IndexOf(target.Turn) + 1, candidates.GetValueOrDefault(id)?.Reasons ?? [], AiRevisionText.Source(rows));
                var reply = await mailbox.RequestAsync<RelatedRevisionApprovalReply>("revisionApproval", approval, Timeout.InfiniteTimeSpan, token);
                if (!reply.Ok) throw new InvalidOperationException(reply.Error ?? "编辑器没有确认本轮改稿。");
                if (reply.Text == "feedback")
                {
                    var opinion = ValidateDraft(Required(reply.Feedback, "feedback")).Trim();
                    if (opinion.Length == 0 || bearer.Length > 0 && opinion.Contains(bearer, StringComparison.Ordinal))
                        throw new InvalidOperationException("审批意见为空或包含连接凭据，尚未写回原回答。");
                    return "尚未保存。请根据用户的意见调整后重新提交：" + opinion;
                }
                approved = reply.Text == "approved";
                if (!approved)
                {
                    denied = true;
                    return "用户已拒绝本次改稿，原文已保留。";
                }
            }

            await CommitRevisionAsync(root, request with { Command = BridgeCommand.AiRevisionApply, RevisionVersion = version,
                RevisionChanges = changes, RevisionOperationId = operation, RevisionApproved = approved }, token, current =>
            {
                CheckTask(current);
                CheckAnnotationBindings(current);
            }, fromRunningRevision: true);
            using var access = await OpenNotebookLockAsync(root, token);
            var updated = ReadRevisionTarget(root, request);
            if (updated.Turn.RevisionHistory?.Any(revision => revision.OperationId == operation) != true)
                return "本轮正文已经符合此次提交，无需修改。";
            Discover(updated.Conversation, target.Turn, updated.Turn, token);
            candidates.Remove(id);
            reviewed.Remove(id);
            output?.Publish(new("revisionCommitted", "", pending.Id, Notebook: NotebookSnapshot(updated.Book, conversationId)));
            return Saved(updated);
        }

        private void CheckAnnotationBindings(RevisionTarget target)
        {
            if (target.Turn.Id != task.TargetTurnId || task.AnnotationIds is not { Length: > 0 } ids ||
                target.Turn.RevisionHistory?.Any(IsTaskRevision) == true) return;
            var entries = target.Conversation.Turns.Where(turn => turn.RevisionRequest?.TaskId == task.TaskId)
                .SelectMany(turn => turn.SentAnnotations).Where(entry => ids.Contains(entry.Id)).DistinctBy(entry => entry.Id)
                .Select(entry => NormalizeMacRevisionReference(target.Book, entry)).ToArray();
            if (entries.Length != ids.Length || entries.Any(entry => !AiAnnotationRevision.MatchesSelection(entry, target.Turn, out _)))
                throw new InvalidOperationException(AiAnnotationRevision.StaleNotice);
        }

        private AiRelatedRevision[] OrderedCandidates() => candidates.Values.OrderBy(item => item.Turn).ToArray();

        private string Saved(RevisionTarget target)
        {
            var branches = AiRevisionImpact.Branches(target.Book.Conversations, target.Conversation, target.Turn.Id);
            var result = $"已保存到第 {target.Conversation.Turns.IndexOf(target.Turn) + 1} 轮。已扫描本会话其他已完成轮次。\n" +
                (candidates.Count == 0 ? "未发现需要复核的引用或相关段落。" :
                    "请逐项复核以下相关轮次，仅在需要时连带修改。\n" + JsonSerializer.Serialize(OrderedCandidates(), Json));
            return branches.Length == 0 ? result : result + "\n下游会话保留追问时的引文，可提醒用户复核：" + JsonSerializer.Serialize(branches, Json);
        }
    }
}
