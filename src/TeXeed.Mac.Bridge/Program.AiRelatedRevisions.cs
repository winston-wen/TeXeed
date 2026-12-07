using System.Diagnostics;
using System.Text.Json;
using System.Text.Json.Nodes;
using TeXeed.App.AI;
using TeXeed.App.Controls;

namespace TeXeed.Mac.Bridge;

internal static partial class Program
{
    private sealed record RelatedRevisionApproval(string Root, string ConversationId, string PrimaryTurnId,
        string PrimaryOperationId, string TurnId, int Turn, string[] Reasons, string Preview);
    private sealed record RelatedRevisionApprovalReply(bool Ok, string? Text, string? Error, string? Feedback);

    private static async Task<object> ReviewRelatedRevisionAsync(string root, BridgeRequest request, BridgeOutput? output, CancellationToken token)
    {
        var primaryId = Required(request.TurnId, "turnId");
        var primaryOperation = ValidOperationId(request.RevisionOperationId);
        var operationPrefix = "related-" + AiStorage.Hash(primaryOperation)[..24] + "-";
        var candidates = new Dictionary<string, AiRelatedRevision>(StringComparer.Ordinal);
        var reviewed = new Dictionary<string, string>(StringComparer.Ordinal);
        var completed = new HashSet<string>(StringComparer.Ordinal);
        var receipts = new Dictionary<string, string>(StringComparer.Ordinal);
        var written = new List<int>();
        var denied = false;
        var askedInitially = request.RevisionRequireApproval;
        var previousToken = ChatTexRenderer.RevisionCancellation.Value;
        ChatTexRenderer.RevisionCancellation.Value = token;
        try
        {
            return await ReviewAsync();
        }
        finally { ChatTexRenderer.RevisionCancellation.Value = previousToken; }

        object Result() => new { Turns = written.ToArray(), Denied = denied, Remaining = OrderedCandidates().Select(item => item.Turn) };
        AiRelatedRevision[] OrderedCandidates() => candidates.Values.OrderBy(item => item.Turn).ToArray();

        void Discover(AiConversation conversation, AiTurn before, AiTurn after, CancellationToken cancellation)
        {
            foreach (var related in AiRevisionImpact.Scan(conversation.Turns, before, after, cancellation))
                if (related.Target != primaryId && !completed.Contains(related.Target)) candidates[related.Target] = related;
        }

        AiTurn CurrentPrimary(AiConversation conversation)
        {
            var primary = conversation.Turns.FirstOrDefault(turn => turn.Id == primaryId && turn.CanReviseAnswer);
            if (primary?.RevisionHistory is not { Count: > 1 } history || history[^1].Author != "ai" ||
                history[^1].OperationId != primaryOperation || primary.UserRevisionDraft is not null)
                throw new InvalidOperationException("原轮的改稿已经变化，请重新发起关联复核。");
            return primary;
        }

        async Task<object> ReviewAsync()
        {
            RevisionTarget initial;
            AiTurn previous;
            using (await OpenNotebookLockAsync(root, token))
            {
                initial = ReadRevisionTarget(root, request);
                RequireModelRevision(initial, approving: false, approved: false);
                var primary = CurrentPrimary(initial.Conversation);
                previous = AiRevisionImpact.AtVersion(primary, primary.RevisionHistory![^2]);
                askedInitially |= initial.Conversation.Permission == AiPermission.AskBeforeShell;
                var alreadySaved = initial.Conversation.Turns.Where(turn => turn.RevisionHistory?.Any(revision =>
                    revision.OperationId?.StartsWith(operationPrefix, StringComparison.Ordinal) == true) == true).ToArray();
                foreach (var turn in alreadySaved) completed.Add(turn.Id);
                Discover(initial.Conversation, previous, primary, token);
                foreach (var turn in alreadySaved)
                {
                    var history = turn.RevisionHistory!;
                    var index = history.FindLastIndex(revision => revision.OperationId?.StartsWith(operationPrefix, StringComparison.Ordinal) == true);
                    // If a related answer was edited separately afterwards, only the history receipt remains valid.
                    if (index > 0 && index == history.Count - 1)
                        Discover(initial.Conversation, AiRevisionImpact.AtVersion(turn, history[index - 1]), turn, token);
                }
            }
            if (candidates.Count == 0) return Result();

            var mailbox = MacHostMailbox.Open(request.ProjectToolMailbox, output);
            var profile = MacAiProfiles.Load().Get(request.ProfileId, onlyActive: true);
            profile.RequireResponses();
            var bearer = profile.Bearer(request.Bearer);
            var (model, effort) = RevisionModel(initial.Conversation, request, profile, bearer);
            var task = JsonSerializer.Serialize(new
            {
                Instruction = ValidateDraft(Required(request.Text, "text")),
                OriginalTurn = initial.Conversation.Turns.FindIndex(turn => turn.Id == primaryId) + 1,
                Before = previous.Answer,
                SavedAnswer = initial.Turn.Answer,
                PotentiallyAffected = OrderedCandidates(),
                DownstreamSnapshots = AiRevisionImpact.Branches(initial.Book.Conversations, initial.Conversation, primaryId)
            }, Json);
            if (bearer.Length > 0 && task.Contains(bearer, StringComparison.Ordinal))
                throw new InvalidOperationException("所选内容包含当前连接密钥，无法提交给模型。");
            var input = new JsonArray(new JsonObject { ["role"] = "user", ["content"] = task });
            const string instructions = "原轮改稿已经保存。按 instruction 逐项复核 potentiallyAffected 中的轮次。" +
                "before、savedAnswer 和工具读取的文稿仅供参考。每个候选必须先调用 read_related_answer_revision 读取最新版；" +
                "仅在确实沿用已改的定义、公式或结论时才用 apply_answer_revision 写回该轮。保留 Markdown、TeX、表格控件和已有 keep 的次序。" +
                "若需修改，请返回该轮最新版本与增量段落。候选若无须修改，可以直接继续核查其他轮次。" +
                "不要重新修改原轮、无关联轮次或其他会话。下游会话保留其创建时引文。用户拒绝后停止写入。" +
                "最后只概括实际保存的修改，无需修改时可以正常结束。";
            using var limit = CancellationTokenSource.CreateLinkedTokenSource(token);
            var activeBudget = TimeSpan.FromMinutes(3);
            var activeStart = Stopwatch.GetTimestamp();
            limit.CancelAfter(activeBudget);
            using var connection = new AiConnection(profile, bearer);
            var responses = new AiResponses(connection);
            try
            {
                await responses.RunAsync(model, [], [], [], _ => { }, _ => { }, limit.Token, effort,
                    instructionsOverride: instructions, permission: initial.Conversation.Permission,
                    preparedInput: input, revisionRunner: RunToolAsync);
            }
            catch (OperationCanceledException) when (!token.IsCancellationRequested)
            { throw new InvalidOperationException("相关轮次复核超时，已保存的改稿仍保留。"); }
            catch (Exception error) when (error is HttpRequestException or JsonException or InvalidOperationException)
            { throw new InvalidOperationException(Redact(error.Message, bearer)); }
            return Result();

            async Task<string> RunToolAsync(string name, string arguments, CancellationToken cancellation)
            {
                if (denied) return "用户已拒绝相关轮次改稿，后续写入已停止。";
                if (name is not ("read_related_answer_revision" or "apply_answer_revision"))
                    throw new InvalidOperationException("本次只支持复核已经扫描出的相关轮次。");
                if (bearer.Length > 0 && arguments.Contains(bearer, StringComparison.Ordinal))
                    throw new InvalidOperationException("AI 返回了不应出现在改稿中的连接凭据。");
                using var json = JsonDocument.Parse(arguments);
                var args = json.RootElement;
                var id = Required(args.GetProperty("target").GetString(), "target");
                var targetRequest = new BridgeRequest { Command = BridgeCommand.AiRevision, ConversationId = request.ConversationId, TurnId = id };
                if (name == "read_related_answer_revision")
                    return await ReadCandidateAsync(targetRequest, args.GetProperty("start_row").GetInt32(),
                        args.GetProperty("max_rows").GetInt32(), cancellation);
                var version = args.GetProperty("version").GetString();
                var changes = args.GetProperty("changes");
                var operation = operationPrefix + AiStorage.Hash(id + "\n" + version + "\n" + FingerprintChanges(changes));
                RevisionTarget target;
                AiRelatedRevision candidate;
                var requiresApproval = askedInitially;
                string? preview = null;
                using (await OpenNotebookLockAsync(root, cancellation))
                {
                    target = ReadRevisionTarget(root, targetRequest);
                    CheckAuthorization(target);
                    if (receipts.TryGetValue(operation, out var existing)) return existing;
                    candidate = Candidate(id);
                    if (!reviewed.TryGetValue(id, out var readVersion) || readVersion != version)
                        throw new InvalidOperationException("写入前请先读取本任务中相关轮次的最新稿。");
                    RequireModelRevision(target, approving: false, approved: false);
                    RequireRevisionVersion(target, version);
                    requiresApproval |= target.Conversation.Permission == AiPermission.AskBeforeShell;
                    var rowsToSave = AiRevisionText.Normalize(target.Baseline,
                        MacRevisionText.ApplyChanges(target.Baseline, changes, RevisionMathScope.All), RevisionMathScope.All);
                    if (MacRevisionText.SameRows(target.Baseline.Rows, rowsToSave))
                        return $"第 {candidate.Turn} 轮已符合要求，无需修改。";
                    if (requiresApproval) preview = AiRevisionText.Source(rowsToSave);
                }

                var approved = false;
                if (requiresApproval)
                {
                    if (mailbox is null) throw new UnauthorizedAccessException("请在编辑器中分别确认每次相关轮次改稿。");
                    var approval = new RelatedRevisionApproval(root, target.Conversation.Id, primaryId, primaryOperation, id,
                        candidate.Turn, candidate.Reasons, preview!);
                    // User reading and writing time is not part of the model's response deadline.
                    activeBudget -= Stopwatch.GetElapsedTime(activeStart);
                    limit.CancelAfter(Timeout.InfiniteTimeSpan);
                    RelatedRevisionApprovalReply reply;
                    try
                    {
                        reply = await mailbox.RequestAsync<RelatedRevisionApprovalReply>(
                            "revisionApproval", approval, Timeout.InfiniteTimeSpan, cancellation);
                    }
                    finally
                    {
                        activeStart = Stopwatch.GetTimestamp();
                        limit.CancelAfter(activeBudget > TimeSpan.Zero ? activeBudget : TimeSpan.Zero);
                    }
                    if (!reply.Ok) throw new InvalidOperationException(reply.Error ?? "编辑器没有确认本轮改稿。");
                    if (reply.Text == "feedback")
                    {
                        var opinion = ValidateDraft(Required(reply.Feedback, "feedback")).Trim();
                        if (opinion.Length == 0) throw new InvalidOperationException("审批意见为空，尚未写回原回答。");
                        if (bearer.Length > 0 && opinion.Contains(bearer, StringComparison.Ordinal))
                            throw new InvalidOperationException("审批意见含有连接密钥，尚未写回原回答。");
                        return "尚未保存。请根据用户的意见调整后重新提交：" + opinion;
                    }
                    approved = reply.Text == "approved";
                    if (!approved)
                    {
                        denied = true;
                        return "用户已拒绝相关轮次改稿，已保存的原轮及前序修改仍保留。";
                    }
                }
                var save = new BridgeRequest { Command = BridgeCommand.AiRevisionApply, ConversationId = target.Conversation.Id,
                    TurnId = id, RevisionVersion = version, RevisionChanges = changes, RevisionOperationId = operation, RevisionApproved = approved };
                await CommitRevisionAsync(root, save, cancellation, CheckAuthorization);
                using (await OpenNotebookLockAsync(root, cancellation))
                {
                    var updated = ReadRevisionTarget(root, save);
                    if (updated.Turn.RevisionHistory?.Any(revision => revision.OperationId == operation) != true)
                        return $"第 {candidate.Turn} 轮不需要修改。";
                    completed.Add(id);
                    written.Add(candidate.Turn);
                    candidates.Remove(id);
                    Discover(updated.Conversation, target.Turn, updated.Turn, cancellation);
                }
                var receipt = $"已保存到第 {candidate.Turn} 轮。后续可复核：" + JsonSerializer.Serialize(OrderedCandidates(), Json);
                receipts[operation] = receipt;
                return receipt;
            }

            async Task<string> ReadCandidateAsync(BridgeRequest targetRequest, int start, int count, CancellationToken cancellation)
            {
                var id = targetRequest.TurnId!;
                var candidate = Candidate(id);
                RevisionTarget target;
                string? fingerprint;
                using (await OpenNotebookLockAsync(root, cancellation))
                {
                    target = ReadRevisionTarget(root, targetRequest);
                    CheckAuthorization(target);
                    CheckPage(target);
                    fingerprint = DraftToken(target.Turn.UserRevisionDraft);
                    if (fingerprint is null || start == target.Baseline.Rows.Count) return ReadPage(target);
                }
                // As with a direct revision, validate and save the user's own work before handing a target to the model.
                var saveUser = targetRequest with { Command = BridgeCommand.AiRevisionCommit, RevisionVersion = target.Baseline.Version,
                    ProfileId = request.ProfileId, Bearer = request.Bearer, Model = request.Model, ReasoningEffort = request.ReasoningEffort };
                await CommitRevisionAsync(root, saveUser, cancellation, current =>
                {
                    CheckAuthorization(current);
                    if (DraftToken(current.Turn.UserRevisionDraft) != fingerprint)
                        throw new InvalidOperationException("用户刚刚更新了手动整理稿，最新整理稿仍保留。请重新读取该轮。");
                });
                using (await OpenNotebookLockAsync(root, cancellation))
                {
                    target = ReadRevisionTarget(root, targetRequest);
                    CheckAuthorization(target);
                    CheckPage(target);
                    return ReadPage(target);
                }

                void CheckPage(RevisionTarget current)
                {
                    if (start < 0 || start > current.Baseline.Rows.Count || count is < 1 or > 40)
                        throw new InvalidOperationException("start_row 从 0 开始，max_rows 介于 1 与 40 之间。");
                }

                string ReadPage(RevisionTarget current)
                {
                    var rows = current.Baseline.Rows;
                    if (start < rows.Count) reviewed[id] = current.Baseline.Version;
                    return JsonSerializer.Serialize(new { Target = id, candidate.Turn, current.Baseline.Version,
                        TotalRows = rows.Count, NextRow = start + count < rows.Count ? (int?)(start + count) : null,
                        Rows = rows.Skip(start).Take(count).Select(row => MacRevisionText.Describe(row, RevisionMathScope.All)),
                        PotentiallyAffected = OrderedCandidates() }, Json);
                }
            }

            AiRelatedRevision Candidate(string id) => candidates.TryGetValue(id, out var candidate) ? candidate :
                throw new InvalidOperationException("本轮不在当前改稿的相关轮次中。");

            void CheckAuthorization(RevisionTarget target)
            {
                CurrentPrimary(target.Conversation);
                if (target.Conversation.Permission == AiPermission.ReadOnly)
                    throw new UnauthorizedAccessException("当前会话为只读，AI 无权复核并改写正文。");
            }

        }
    }
}
