using System.Text.Json;
using TeXeed.App.AI;

namespace TeXeed.Mac.Bridge;

internal static partial class Program
{
    private const string RevisionTaskVersionKey = "TeXeedMacRevisionVersion";
    private const string RevisionQuestionKey = "TeXeedMacRevisionQuestion";
    private const string RevisionAnnotationsKey = "TeXeedMacRevisionAnnotations";
    private const string PreparedRevisionReplyKey = "TeXeedMacPreparedRevisionReply";
    private const string CompletedRevisionOperationKey = "TeXeedMacCompletedRevisionOperation";
    private sealed record PreparedRevisionReply(string OperationId, string Reply, string ChangesFingerprint);

    private static AiTurn? PendingRevisionTurn(AiConversation conversation, string? targetId = null, string? taskId = null)
    {
        var observed = new HashSet<string>(StringComparer.Ordinal);
        return conversation.Turns.AsEnumerable().Reverse().FirstOrDefault(turn =>
            turn.RevisionRequest is { } task && (taskId is null || task.TaskId == taskId) && observed.Add(task.TaskId) &&
            task.AwaitingReply && !task.Cancelled && (targetId is null || task.TargetTurnId == targetId) && !turn.IsIncomplete);
    }

    private static object? PendingRevisionClarification(AiConversation conversation, string? targetId = null)
    {
        if (PendingRevisionTurn(conversation, targetId) is not { RevisionRequest: { } task } pending || UsesRevisionTools(pending)) return null;
        return new { task.TaskId, TurnId = task.TargetTurnId, Question = RevisionQuestion(pending) };
    }

    private static string RevisionQuestion(AiTurn turn) =>
        turn.AdditionalData?.TryGetValue(RevisionQuestionKey, out var question) == true ? question.GetString() ?? turn.Answer :
            string.Join("\n\n", turn.DisplaySegments.Where(segment => segment.Kind == "final" && segment.Text != "{{textarea:clarification}}")
                .Select(segment => segment.Text));

    private static RevisionAnnotation[] ReadRevisionAnnotations(AiTurn? waiting) =>
        waiting?.AdditionalData?.TryGetValue(RevisionAnnotationsKey, out var snapshot) == true
            ? snapshot.Deserialize<RevisionAnnotation[]>(Json) ?? [] : [];

    private static void StoreRevisionAnnotations(AiTurn turn, RevisionAnnotation[] annotations) =>
        turn.AdditionalData![RevisionAnnotationsKey] = JsonSerializer.SerializeToElement(annotations, Json);

    private static AiTurn RequirePendingRevision(RevisionTarget target, string taskId)
    {
        if (PendingRevisionTurn(target.Conversation, target.Turn.Id, taskId) is not { } pending)
            throw new InvalidOperationException("找不到此轮正在等待答复的改稿任务，或改稿已经完成。");
        if (pending.AdditionalData?.TryGetValue(RevisionTaskVersionKey, out var stored) == true && stored.GetString() != target.Baseline.Version)
            throw new InvalidOperationException("等待澄清期间原回答或引用发生变化。请重新确认要修改的内容；原澄清记录仍保留。");
        return pending;
    }

    private static void RequireSamePendingRevision(RevisionTarget target, AiTurn? pending)
    {
        if (pending?.RevisionRequest is not { } task) return;
        if (RequirePendingRevision(target, task.TaskId).Id != pending.Id)
            throw new InvalidOperationException("改稿已收到更新的澄清问题，请回答最新问题。");
    }

    private static object[] RevisionClarificationHistory(AiConversation conversation, AiTurn? waiting)
    {
        if (waiting?.RevisionRequest is not { } task) return [];
        return conversation.Turns.Where(turn => turn.RevisionRequest?.TaskId == task.TaskId)
            .Select(turn => (object)new { Instruction = turn.Prompt ?? turn.Question, Question = RevisionQuestion(turn) }).ToArray();
    }

    private static AiTurn RevisionTaskTurn(RevisionTarget target, string taskId, string prompt, string answer, bool waiting, AiTurn? receipt = null)
    {
        var now = DateTimeOffset.UtcNow;
        var turn = (receipt ?? new AiTurn(prompt, answer)) with
        {
            Prompt = prompt, Answer = answer, CreatedAt = receipt?.CreatedAt ?? now, SentAt = receipt?.SentAt ?? now,
            AnsweredAt = now, Incomplete = false,
            RevisionRequest = (receipt?.RevisionRequest ?? new(target.Turn.Id, taskId)) with { AwaitingReply = waiting },
            AdditionalData = receipt?.AdditionalData is { } extra ? new(extra) : new()
        };
        turn.AdditionalData[RevisionTaskVersionKey] = JsonSerializer.SerializeToElement(target.Baseline.Version);
        if (!waiting) return turn;
        turn.AdditionalData![RevisionQuestionKey] = JsonSerializer.SerializeToElement(answer);
        return AiTurnInput.WithQuestion(turn, turn.DisplaySegments);
    }

    private static void AppendRevisionTaskTurn(RevisionTarget target, AiTurn turn)
    {
        if (turn.RevisionRequest is { } task && PendingRevisionTurn(target.Conversation, target.Turn.Id, task.TaskId) is { } pending)
        {
            var index = target.Conversation.Turns.FindIndex(item => item.Id == pending.Id);
            target.Conversation.Turns[index] = pending with
            {
                RevisionRequest = pending.RevisionRequest! with { AwaitingReply = false },
                EndReason = null, AnsweredAt = turn.CreatedAt, PendingInputSegmentIds = null
            };
        }
        target.Conversation.Turns.Add(turn);
        target.Conversation.UpdatedAt = turn.CreatedAt;
        target.Conversation.LastSentAt = turn.SentAt;
    }

    private static string FingerprintChanges(JsonElement changes)
    {
        // A Swift round trip may reorder JSON object keys. Fingerprint the fields
        // according to their original schema, keeping the order of rows and parts.
        var canonical = changes.EnumerateArray().Select(edit => new
        {
            Row = edit.GetProperty("row").GetString(), Position = edit.GetProperty("position").GetString(),
            Paragraphs = edit.GetProperty("paragraphs").EnumerateArray().Select(paragraph => new
            {
                Level = paragraph.GetProperty("level").GetInt32(),
                Parts = paragraph.GetProperty("parts").EnumerateArray().Select(part => new
                {
                    Kind = part.GetProperty("kind").GetString(), Value = part.GetProperty("value").GetString()
                })
            })
        });
        return AiStorage.Hash(JsonSerializer.Serialize(canonical));
    }

    private static string? RequirePreparedRevisionReply(RevisionTarget target, string operationId, JsonElement changes)
    {
        var separator = operationId.IndexOf('/');
        if (separator < 0) return null;
        var taskId = operationId[..separator];
        var pending = RequirePendingRevision(target, taskId);
        if (pending.AdditionalData?.TryGetValue(PreparedRevisionReplyKey, out var stored) != true ||
            stored.Deserialize<PreparedRevisionReply>(Json) is not { } prepared || prepared.OperationId != operationId ||
            prepared.ChangesFingerprint != FingerprintChanges(changes))
            throw new InvalidOperationException("这次拟稿与最新的答复或已预览的内容不符，请重新生成拟稿。");
        return prepared.Reply;
    }

    private static string PrepareRevisionReply(string root, RevisionTarget target, AiTurn waiting, string reply, JsonElement changes)
    {
        var taskId = waiting.RevisionRequest!.TaskId;
        var current = RequirePendingRevision(target, taskId);
        var operationId = taskId + "/" + Guid.NewGuid().ToString("N");
        var prepared = new PreparedRevisionReply(operationId, reply, FingerprintChanges(changes));
        (current.AdditionalData ??= [])[PreparedRevisionReplyKey] = JsonSerializer.SerializeToElement(prepared, Json);
        AiStorage.Save(root, target.Book);
        return operationId;
    }

    private static bool HasAppliedRevision(RevisionTarget target, string operationId) =>
        target.Turn.RevisionHistory?.Any(revision => revision.OperationId == operationId) == true ||
        target.Conversation.Turns.Any(turn => turn.RevisionRequest?.TargetTurnId == target.Turn.Id &&
            turn.AdditionalData?.TryGetValue(CompletedRevisionOperationKey, out var saved) == true && saved.GetString() == operationId);

    private static void CompleteRevisionReply(RevisionTarget target, string operationId, string reply, bool changed)
    {
        var taskId = operationId[..operationId.IndexOf('/')];
        var number = target.Conversation.Turns.FindIndex(turn => turn.Id == target.Turn.Id) + 1;
        var status = changed ? $"已保存到第 {number} 轮。" : $"第 {number} 轮不需要修改。";
        var turn = RevisionTaskTurn(target, taskId, reply, status, waiting: false);
        turn.AdditionalData![CompletedRevisionOperationKey] = JsonSerializer.SerializeToElement(operationId);
        AppendRevisionTaskTurn(target, turn);
    }

    private static object ResolveRevisionWithoutChanges(string root, RevisionTarget target, string taskId, string reply,
        bool cancelled, CancellationToken token)
    {
        var number = target.Conversation.Turns.FindIndex(turn => turn.Id == target.Turn.Id) + 1;
        var notice = cancelled ? "已取消改稿，原回答仍保留。" : $"第 {number} 轮不需要修改。";
        var turn = RevisionTaskTurn(target, taskId, reply, notice, waiting: false);
        if (cancelled) turn = turn with { RevisionRequest = turn.RevisionRequest! with { Cancelled = true } };
        AppendRevisionTaskTurn(target, turn);
        token.ThrowIfCancellationRequested();
        AiStorage.Save(root, target.Book);
        return new
        {
            TurnId = target.Turn.Id, Version = target.Baseline.Version, Changes = Array.Empty<object>(), Preview = target.Turn.Answer,
            RequiresApproval = false, OperationId = taskId, AwaitingReply = false, Question = (string?)null,
            RevisionTaskId = taskId, Notice = notice
        };
    }
}
