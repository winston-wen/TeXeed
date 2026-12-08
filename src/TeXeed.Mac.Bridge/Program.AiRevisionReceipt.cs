using System.Text.Json;
using TeXeed.App.AI;

namespace TeXeed.Mac.Bridge;

internal static partial class Program
{
    private const string RevisionReceiptKey = "TeXeedMacRevisionReceipt";
    private const string RevisionReceiptOperationKey = "TeXeedMacRevisionReceiptOperation";

    private static bool IsRevisionReceipt(AiTurn turn) => turn.AdditionalData?.ContainsKey(RevisionReceiptKey) == true;

    private static bool IsReceiptForRevision(AiTurn turn, string operation) => IsRevisionReceipt(turn) &&
        (turn.AdditionalData!.TryGetValue(RevisionReceiptOperationKey, out var applied) && applied.GetString() == operation ||
            operation.StartsWith(turn.Id + "/", StringComparison.Ordinal));

    private static AiTurn? FindRevisionReceipt(RevisionTarget target, string? id) => id is null ? null :
        target.Conversation.Turns.FirstOrDefault(turn => turn.Id == id && IsRevisionReceipt(turn) &&
            turn.RevisionRequest?.TargetTurnId == target.Turn.Id)
        ?? throw new InvalidOperationException("找不到本次发送的改稿回执。");

    private static async Task<object> ExecuteRevisionReceiptAsync(string root, BridgeRequest request, CancellationToken token)
    {
        using var access = await OpenNotebookLockAsync(root, token);
        var book = AiStorage.Load(root);
        var conversation = FindConversation(book, Required(request.ConversationId, "conversationId"));
        if (request.Command == BridgeCommand.AiRevisionFinish)
        {
            var receipt = conversation.Turns.FirstOrDefault(turn => turn.Id == request.RevisionReceiptId && IsRevisionReceipt(turn));
            if (receipt is not null && receipt.RevisionRequest?.AwaitingReply != true &&
                (receipt.IsIncomplete || request.RevisionReceiptEndReason is null && request.Text?.Length > 0))
            {
                var end = request.RevisionReceiptEndReason;
                if (end is not (null or "user" or "program")) throw new ArgumentException("改稿回执状态无效。");
                var text = ValidateDraft(request.Text ?? "");
                var answer = receipt.IsIncomplete || receipt.Answer.Length == 0 ? text
                    : receipt.Answer.EndsWith(text, StringComparison.Ordinal) ? receipt.Answer : receipt.Answer + "\n\n" + text;
                WriteRevisionReceipt(conversation, receipt, answer, end);
                AiStorage.Save(root, book);
            }
            return NotebookSnapshot(book, conversation.Id);
        }

        if (!Guid.TryParseExact(request.RevisionReceiptId, "D", out _)) throw new ArgumentException("改稿发送标识无效。");
        var target = ReadRevisionTarget(book, request);
        RequireModelRevision(target, approving: false, approved: false);
        var prompt = ValidateDraft(request.Text ?? "").Trim();
        var profile = MacAiProfiles.Load().Get(request.ProfileId, onlyActive: true);
        profile.RequireResponses();
        var existing = conversation.Turns.FirstOrDefault(turn => turn.Id == request.RevisionReceiptId);
        if (existing is not null)
        {
            if (!IsRevisionReceipt(existing) || existing.RevisionRequest?.TargetTurnId != target.Turn.Id ||
                existing.Prompt != prompt || !existing.IsIncomplete || existing.ConnectionProfileId != profile.Id)
                throw new InvalidOperationException("本次改稿发送已改变，请检查原轮或连接。");
            WriteRevisionReceipt(conversation, existing, "", endReason: null, pending: true);
        }
        else
        {
            RequireRevisionVersion(target, request.RevisionVersion);
            var ids = Required(request.RevisionAnnotationIds, "revisionAnnotationIds");
            _ = ResolveRevisionAnnotations(target, prompt, ids);
            var submitted = conversation.Entries.Where(entry => entry.HasReference && entry.ReferenceSelected &&
                !BelongsToBlockingForm(conversation, entry) && AiSessionExcerptReferences.IsPendingReference(conversation, entry))
                .Select((entry, index) => MakeSubmissionSnapshot(entry, reference: true, attachment: false, index + 1)).ToList();
            if (ids.Any(id => submitted.All(entry => entry.Id != id))) throw new InvalidOperationException(AiAnnotationRevision.StaleNotice);
            var now = DateTimeOffset.UtcNow;
            var question = prompt.Length == 0 ? string.Join("\n", submitted.Select(item => item.DisplayTitle + "：" + item.Question)) : prompt;
            conversation.Turns.Add(new AiTurn(question, "")
            {
                Id = request.RevisionReceiptId!, Prompt = prompt, CreatedAt = now, SentAt = now, Incomplete = true,
                SentAnnotations = submitted, ConnectionProfileId = profile.Id,
                RevisionRequest = new(target.Turn.Id, request.RevisionReceiptId!) { AnnotationIds = ids },
                AdditionalData = new() { [RevisionReceiptKey] = JsonSerializer.SerializeToElement(true) }
            });
            ConsumeSubmission(conversation, submitted);
            if (conversation.Draft.Trim() == prompt) ClearSubmittedDraft(conversation);
            conversation.UpdatedAt = now;
            conversation.LastSentAt = now;
        }
        var version = MacRevisionText.Begin(book, conversation, target.Turn).Version;
        token.ThrowIfCancellationRequested();
        AiStorage.Save(root, book);
        return new { Version = version, Notebook = NotebookSnapshot(book, conversation.Id) };
    }

    private static void WriteRevisionReceipt(AiConversation conversation, AiTurn receipt, string answer, string? endReason, bool pending = false)
    {
        var now = DateTimeOffset.UtcNow;
        var index = conversation.Turns.FindIndex(turn => turn.Id == receipt.Id);
        conversation.Turns[index] = receipt with
        {
            Answer = answer,
            Segments = answer.Length == 0 ? [] : [new AiSegment { Id = receipt.Id + "-answer", Kind = "final", Text = answer, CreatedAt = now }],
            Incomplete = pending || endReason is not null, EndReason = endReason,
            AnsweredAt = pending || endReason is not null ? null : now, EndedAt = endReason is null ? null : now
        };
        conversation.UpdatedAt = now;
    }

    private static string RevisionReceiptResult(RevisionTarget target, AiTurn receipt, bool changed)
    {
        var turnNumber = target.Conversation.Turns.FindIndex(turn => turn.Id == target.Turn.Id) + 1;
        if (!changed) return $"第 {turnNumber} 轮不需要修改。";
        var annotations = receipt.SentAnnotations.Where(entry => receipt.RevisionRequest?.AnnotationIds?.Contains(entry.Id) == true);
        var labels = annotations.SelectMany(entry => AiEquationIndex.Read(entry.AnswerAnchor!.Quote))
            .Where(formula => formula.Label is not null).Select(formula => formula.Label!).Distinct().ToArray();
        var updated = AiRevisionText.Segments(target.Turn).SelectMany(segment => AiEquationIndex.Read(segment.Text)).Where(formula => formula.Display).ToArray();
        var links = labels.Where(label => updated.Count(formula => formula.Label == label) == 1)
            .Select(label => $@"\eqref{{{turnNumber}:{label}}}").ToArray();
        return $"已保存到第 {turnNumber} 轮。" + (links.Length == 0 ? "" : "见公式 " + string.Join("、", links) + "。");
    }
}
