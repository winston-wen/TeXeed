using System.Text.Json;
using System.Text.RegularExpressions;
using Markdig;
using Markdig.Syntax;
using Markdig.Syntax.Inlines;
using TeXeed.App.AI;
using TeXeed.App.Controls;

namespace TeXeed.Mac.Bridge;

internal static partial class Program
{
    private sealed record MacFormEdit(string SegmentId, string Type, string Id, string? Value = null);
    private sealed record MacFormField(string Type, string Id, string Token, string? Label, string? Option, int? Start = null);
    private sealed record MacFormFiles(string[] Paths, string Description = "", int PreviousCount = 0);

    private static async Task<object> ExecuteAiFormAsync(string root, BridgeRequest request, BridgeOutput? output, CancellationToken ct)
    {
        var conversationId = Required(request.ConversationId, "conversationId");
        var turnId = Required(request.TurnId, "turnId");
        if (request.Command is BridgeCommand.AiFormConfirm or BridgeCommand.AiFormRetry)
            return await ContinueAiFormAsync(root, request, conversationId, turnId, output, ct);

        using var access = await OpenNotebookLockAsync(root, ct);
        var book = AiStorage.Load(root);
        var conversation = FindConversation(book, conversationId);
        var turn = FindFormTurn(conversation, turnId);
        switch (request.Command)
        {
            case BridgeCommand.AiFormUpdate:
            {
                var edit = Required(request.FormEdit, "formEdit");
                var fields = EditableFormFields(conversation, turn, edit);
                var value = Required(edit.Value, "value");
                if (edit.Type is "text" && value.IndexOfAny(['\r', '\n']) >= 0 || value.Length > 80000 ||
                    edit.Type is "file" || edit.Type is "checkbox" && value is not ("true" or "false") ||
                    edit.Type is "radio" && !fields.Any(field => field.Option == value))
                    throw new ArgumentException("这条作答不符合控件要求。");
                AiForms.SetDraft(turn, edit.Type, edit.Id, value);
                break;
            }
            case BridgeCommand.AiFormUnlock:
            {
                if (turn.IsWaitingForInput || !AiForms.Reopen(conversation, turnId))
                    throw new InvalidOperationException("题目已不处于可解锁的状态。");
                if (conversation.AdditionalData?.ContainsKey(AiFollowUpQueue.StorageKey) == true)
                {
                    var queue = AiFollowUpQueue.Load(conversation);
                    if (queue.PausePendingQueue("题目已解锁，请填写后决定是否继续排队。")) queue.Store(conversation);
                }
                break;
            }
            case BridgeCommand.AiFormCancel:
                if (!turn.IsWaitingForInput || turn.RevisionRequest is { AwaitingReply: true } && !UsesRevisionTools(turn))
                    throw new InvalidOperationException("题目已结束或不接受在此处结束。");
                conversation.Turns[conversation.Turns.IndexOf(turn)] = turn with
                {
                    EndReason = "user", EndedAt = DateTimeOffset.UtcNow,
                    RevisionRequest = turn.RevisionRequest is { } task ? task with { AwaitingReply = false, Cancelled = true } : null
                };
                break;
        }
        ct.ThrowIfCancellationRequested();
        conversation.UpdatedAt = DateTimeOffset.UtcNow;
        AiStorage.Save(root, book);
        return NotebookSnapshot(book, conversation.Id);
    }

    private static object? FormSnapshot(AiConversation conversation, AiTurn turn)
    {
        if (!AiForms.SupportsForms(turn) || !turn.Answer.Contains("{{", StringComparison.Ordinal) &&
            !turn.Segments.Any(segment => segment.Text.Contains("{{", StringComparison.Ordinal))) return null;
        var submitted = AiForms.SubmittedFor(conversation, turn.Id);
        var draft = AiForms.Draft(turn);
        var types = AiForms.FieldTypes(turn);
        var previous = submitted is null && types.Values.Any(kinds => kinds.Contains("file"))
            ? new Lazy<AiForms.Submission?>(() => conversation.Turns.AsEnumerable().Reverse()
                .SelectMany(owningTurn => AiForms.AllFromTurn(owningTurn).Reverse()).FirstOrDefault(item => item.TurnId == turn.Id))
            : null;
        var blocks = new List<object>();
        foreach (var segment in AnswerSegments(turn))
        {
            if (!segment.Text.Contains("{{", StringComparison.Ordinal)) continue;
            var reply = turn.InputReplies.LastOrDefault(input => input.SegmentIds.Contains(segment.Id, StringComparer.Ordinal));
            var isQuestionSegment = turn.PendingInputSegmentIds?.Contains(segment.Id, StringComparer.Ordinal) == true;
            var openQuestion = turn.IsWaitingForInput && isQuestionSegment;
            var locked = reply is not null || submitted is not null || turn.IsIncomplete ||
                (turn.IsWaitingForInput || isQuestionSegment) && !openQuestion;
            var values = reply?.Values ?? submitted?.Values ?? draft;
            var fields = FormFields(segment.Id, segment.Text).Select(field =>
            {
                var allowLegacy = reply is not null || AiForms.AllowLegacy(types, field.Id);
                var grade = reply is null ? AiFormGrading.GradeFor(conversation, turn, field.Type, field.Id, types) : null;
                var files = field.Type == "file" ? FormFiles(conversation, turn, field.Id, reply, submitted, previous, allowLegacy, locked) : null;
                return new
                {
                    field.Type, field.Id, field.Token, field.Label, field.Option, field.Start,
                    Value = AiForms.Value(values, field.Type, field.Id, allowLegacy),
                    Locked = locked, Attachments = files?.Paths ?? [], AttachmentDescription = files?.Description,
                    PreviousAttachmentCount = files?.PreviousCount, Grade = grade?.Result, Feedback = grade?.Comment
                };
            }).ToArray();
            if (fields.Length > 0) blocks.Add(new { SegmentId = segment.Id, Fields = fields });
        }
        if (blocks.Count == 0) return null;
        var waiting = turn.IsWaitingForInput && (turn.RevisionRequest is not { AwaitingReply: true } || UsesRevisionTools(turn));
        return new
        {
            State = waiting ? "waiting" : turn.CanRetryInputReply ? "retry"
                : turn.InputReplies.Length > 0 || turn.PendingInputSegmentIds is not null ? "finished" : "practice",
            CanConfirm = waiting && PendingInputSubmission(conversation, turn, out _) is not null,
            CanUnlock = submitted is not null && !turn.IsIncomplete && !turn.IsWaitingForInput,
            CanSubmit = submitted is null && !turn.IsIncomplete && !turn.IsWaitingForInput &&
                (AiForms.HasResponse(turn, AiForms.Snapshot(turn)) ||
                    PendingFormFiles(conversation, turn).Any(entry => !BelongsToBlockingForm(conversation, entry))),
            Blocks = blocks
        };
    }

    private static MacFormFiles FormFiles(AiConversation conversation, AiTurn turn, string fieldId, AiInputReply? reply,
        AiForms.Submission? submitted, Lazy<AiForms.Submission?>? previous, bool allowLegacy, bool locked)
    {
        if (reply is not null)
        {
            var paths = reply.Attachments?.GetValueOrDefault(fieldId) ?? [];
            return new(paths, paths.Length == 0 ? "未提交附件" : string.Join("\n", paths));
        }
        if (submitted is not null)
        {
            if (submitted.Attachments is null && !allowLegacy && submitted.Values.TryGetValue(fieldId, out var unresolved))
                return new([], "旧值同时对应多种控件，无法确定附件归属，请核对原始记录：\n" + unresolved);
            var paths = AiFormAttachmentOrigins.ReadSelection(submitted, fieldId, submitted.Attachments is not null || allowLegacy);
            var description = paths.Length == 0 ? "未提交附件" : "本次提交：\n" + string.Join("\n", paths);
            if (submitted.AmbiguousLegacy?.TryGetValue(fieldId, out var old) == true)
                description += "\n旧值同时对应多种控件，无法确定归属，请核对原始记录：\n" + old;
            return new(paths, description);
        }
        if (locked) return new([], "未提交附件");

        var entries = FormFilesForTurn(conversation, turn, fieldId).ToArray();
        var selected = entries.Where(entry => entry.AttachmentSelected)
            .SelectMany(entry => entry.AttachmentItems).Select(item => item.DisplayPath).ToArray();
        var lines = entries.SelectMany(entry => entry.AttachmentItems.Select(item =>
            (entry.AttachmentSelected ? "待发送：" : "未勾选：") + item.DisplayPath));
        var saved = previous?.Value;
        var earlier = saved is null ? [] : AiFormAttachmentOrigins.ReadSelection(saved, fieldId, saved.Attachments is not null || allowLegacy);
        if (earlier.Length > 0) lines = new[] { "上次提交（不会自动再次上传）：" }.Concat(earlier).Concat(lines);
        return new(selected, string.Join("\n", lines), earlier.Length);
    }

    private static MacFormField DecodeFormField(Match match)
    {
        var values = match.Groups;
        if (values["tid"].Success) return new(values["text"].Value, values["tid"].Value, match.Value, null, null);
        if (values["rid"].Success) return new("radio", values["rid"].Value, match.Value, values["rlabel"].Value, values["value"].Value);
        if (values["cid"].Success) return new("checkbox", values["cid"].Value, match.Value, values["clabel"].Value, null);
        return new("file", values["fid"].Value, match.Value, values["flabel"].Value, null);
    }

    private static MacFormField[] FormFields(string segmentId, string text)
    {
        var fields = AiForms.Tokens(new AiTurn("", "") { Segments = [new AiSegment { Id = segmentId, Kind = "final", Text = text }] })
            .Select(DecodeFormField).ToArray();
        if (fields.Length == 0) return fields;

        var markdown = Markdown.Parse(text, ChatMarkdown.ReadingPipeline);
        var excluded = markdown.Descendants<CodeBlock>().Select(block => block.Span)
            .Concat(markdown.Descendants<CodeInline>().Select(inline => inline.Span))
            .Concat(markdown.Descendants<LinkInline>().SelectMany(link => new[] { link.UrlSpan, link.TitleSpan }))
            .Concat(ReadingMath(text).Select(token => new SourceSpan(token.OriginalOffset, token.OriginalOffset + token.OriginalLength - 1)))
            .Where(span => span.End >= span.Start).ToArray();
        var positions = AiForms.Token.Matches(text)
            .Where(match => !excluded.Any(span => span.Start < match.Index + match.Length && span.End >= match.Index)).ToArray();
        // The shared Markdown parser owns recognition. Expose raw positions only when
        // every recognized control maps one-to-one, including duplicate radio options.
        return fields.Select(field => field.Token).SequenceEqual(positions.Select(match => match.Value))
            ? fields.Select((field, index) => field with { Start = positions[index].Index }).ToArray()
            : fields;
    }

    private static AiTurn FindFormTurn(AiConversation conversation, string turnId) =>
        conversation.Turns.FirstOrDefault(turn => turn.Id == turnId && AiForms.SupportsForms(turn))
        ?? throw new InvalidOperationException("本会话中没有这个练习。");

    private static MacFormField[] EditableFormFields(AiConversation conversation, AiTurn turn, MacFormEdit edit)
    {
        if (turn.IsIncomplete || AiForms.SubmittedFor(conversation, turn.Id) is not null ||
            turn.InputReplies.Any(reply => reply.SegmentIds.Contains(edit.SegmentId, StringComparer.Ordinal)) ||
            (turn.IsWaitingForInput != (turn.PendingInputSegmentIds?.Contains(edit.SegmentId, StringComparer.Ordinal) == true)))
            throw new InvalidOperationException("这个控件已经锁定，或题目已经改变。");
        var segment = AnswerSegments(turn).FirstOrDefault(item => item.Id == edit.SegmentId)
            ?? throw new InvalidOperationException("题目已经改变，请重新打开。");
        var fields = FormFields(segment.Id, segment.Text).Where(field => field.Type == edit.Type && field.Id == edit.Id).ToArray();
        return fields.Length > 0 ? fields : throw new ArgumentException("未找到相符的回答控件。");
    }

    private static bool BelongsToBlockingForm(AiConversation conversation, AiEntry entry) =>
        AiFormAttachmentOrigins.TryGet(entry, out var source) && source!.ConversationId == conversation.Id &&
        conversation.Turns.Any(turn => turn.Id == source.TurnId && (source.InputSegmentId is not null || turn.IsWaitingForInput));

    private static IEnumerable<AiEntry> PendingFormFiles(AiConversation conversation, AiTurn turn) =>
        FormFilesForTurn(conversation, turn).Where(entry => entry.AttachmentSelected);

    private static IEnumerable<AiEntry> FormFilesForTurn(AiConversation conversation, AiTurn turn, string? fieldId = null) =>
        conversation.Entries.Where(entry => entry.HasAttachments &&
            AiFormAttachmentOrigins.TryGet(entry, out var origin) && origin!.ConversationId == conversation.Id &&
            origin.TurnId == turn.Id && (fieldId is null || origin.FieldId == fieldId) &&
            (origin.InputSegmentId is null ? !turn.IsWaitingForInput || turn.InputReplies.Length == 0
                : turn.PendingInputSegmentIds?.Contains(origin.InputSegmentId, StringComparer.Ordinal) == true));

    private static AiForms.Submission? PendingInputSubmission(AiConversation conversation, AiTurn turn, out AiEntry[] files)
    {
        files = [];
        if (!turn.IsWaitingForInput || turn.PendingInputSegmentIds is not { Length: > 0 } || AiForms.Snapshot(turn) is not { } submission) return null;
        if (submission.Attachments is not null)
        {
            files = PendingFormFiles(conversation, turn).ToArray();
            AiFormAttachmentOrigins.RecordSelected(submission, files);
        }
        return AiForms.HasCompleteInput(turn, submission) ? submission : null;
    }

    private static AiForms.Submission[] PendingPracticeSubmissions(AiConversation conversation, IReadOnlyList<AiEntry> attachments,
        bool isAgy = false)
    {
        var result = new List<AiForms.Submission>();
        foreach (var source in conversation.Turns.Where(turn => !turn.IsWaitingForInput &&
                     (isAgy ? !turn.IsIncomplete : !turn.CanRetryInputReply)))
        {
            if (!AiForms.SupportsForms(source) || AiForms.SubmittedFor(conversation, source.Id) is not null || AiForms.Snapshot(source) is not { } submission)
                continue;
            AiFormAttachmentOrigins.RecordSelected(submission, attachments);
            if (!isAgy || HasPracticeResponse(source, submission))
                result.Add(submission);
        }
        return result.ToArray();
    }

    private static bool HasPracticeResponse(AiTurn source, AiForms.Submission submission) =>
        AiForms.HasResponse(source, submission) || submission.Attachments?.Values.Any(paths => paths.Length > 0) == true;

    private static bool HasPracticeResponse(AiConversation conversation, IReadOnlyList<AiForms.Submission> forms) =>
        forms.Any(form => conversation.Turns.FirstOrDefault(turn => turn.Id == form.TurnId) is { } source && HasPracticeResponse(source, form));

    private static async Task<object> ContinueAiFormAsync(string root, BridgeRequest request, string conversationId, string turnId,
        BridgeOutput? output, CancellationToken ct)
    {
        var profile = MacAiProfiles.Load().Get(request.ProfileId, onlyActive: true);
        profile.RequireResponses();
        var bearer = profile.Bearer(request.Bearer);
        using var send = await MacAiProfiles.LockAsync(AiStorage.NotebookPath(root) + ".send-" + AiStorage.Hash(conversationId), ct);
        await SaveRevisionDraftBeforeSendAsync(root, request, conversationId, "", ct);
        var confirm = request.Command == BridgeCommand.AiFormConfirm;
        AiTurn running;
        AiTurnContext context;
        MacProjectToolSession? projectTools;
        AiTurn[] history;
        AiInputReply reply;
        AiPermission sendPermission;
        using (await OpenNotebookLockAsync(root, ct))
        {
            var book = AiStorage.Load(root);
            var conversation = FindConversation(book, conversationId);
            sendPermission = conversation.Permission;
            var turn = FindFormTurn(conversation, turnId);
            if (turn.ConnectionProfileId is { } original && original != profile.Id)
                throw new InvalidOperationException("请在 AI 设置中重新激活本轮原先的连接后继续。");
            if (turn.RevisionRequest is not null && !UsesRevisionTools(turn))
                throw new InvalidOperationException("请在当前会话的改稿任务中回复。");
            AiEntry[] files = [];
            if (confirm)
            {
                var submission = PendingInputSubmission(conversation, turn, out files)
                    ?? throw new InvalidOperationException("请完成本轮的所有必填作答后再确认。");
                if (files.Length > 20 || files.Any(file => file.HasUnresolvedAttachmentMetadata) ||
                    submission.Values.Sum(item => (long)item.Value.Length) > 80_000)
                    throw new ArgumentException("回答或附件过长，或附件资料不完整。");
                reply = new AiInputReply(turn.PendingInputSegmentIds!, submission.Values, submission.Attachments, DateTimeOffset.UtcNow)
                {
                    Files = files.Select((entry, index) => MakeSubmissionSnapshot(entry, false, true, index + 1)).ToList()
                };
            }
            else
            {
                if (!turn.CanRetryInputReply) throw new InvalidOperationException("这个回答没有可重试的继续请求。");
                reply = turn.InputReplies[^1];
            }
            var model = NormalizeModel(request.Model) ?? NormalizeModel(conversation.SelectedModelId) ?? NormalizeModel(turn.Model) ?? profile.Model;
            if (string.IsNullOrWhiteSpace(model) || bearer.Length > 0 && model.Contains(bearer, StringComparison.Ordinal))
                throw new ArgumentException("请先选择 AI 模型。");
            projectTools = MacProjectToolSession.Open(root, conversation.Id, conversation.Permission, request.ProjectToolMailbox, output);
            var data = turn.AdditionalData is null ? null : new Dictionary<string, JsonElement>(turn.AdditionalData);
            data?.Remove(AiForms.DraftKey);
            // The accepted reply is retryable if this process stops before the provider answers.
            // Use a durable attempt ID while the conversation send lock is held.
            running = turn with
            {
                ConnectionProfileId = profile.Id, Model = model, ReasoningEffort = request.ReasoningEffort ?? conversation.SelectedReasoningEffort ?? profile.ReasoningEffort,
                InputAttemptId = Guid.NewGuid().ToString("N"), EndReason = "program", Incomplete = true,
                EndedAt = null, AnsweredAt = null, PendingInputSegmentIds = null,
                InputReplies = confirm ? [.. turn.InputReplies, reply] : turn.InputReplies, AdditionalData = data
            };
            conversation.Turns[conversation.Turns.IndexOf(turn)] = running;
            foreach (var file in files) conversation.Entries.Remove(file);
            var steeringHistory = SteeringHistory(conversation);
            // Keep earlier stopped replies and unanswered questions for a same-turn continuation.
            history = conversation.InheritedTurns.Concat(conversation.Turns.TakeWhile(item => item.Id != turnId))
                .Select(item => item with { Answer = item.IsIncomplete ? IncompleteHistoryAnswer(item) : CurrentAnswer(item) })
                .Append(running)
                .Select(item => AiSteeringHistory.WithContext(item, steeringHistory)).ToArray();
            context = new(ModelContextWindow(request, running.Model), conversation.ContextMemory, conversation.ParentConversationId is not null);
            conversation.UpdatedAt = DateTimeOffset.UtcNow;
            AiStorage.Save(root, book);
        }

        var question = string.Join("\n", running.Segments.Where(segment => reply.SegmentIds.Contains(segment.Id)).Select(segment => segment.Text));
        var selection = new AiForms.Submission(turnId, reply.Values) { Attachments = reply.Attachments };
        var batch = new List<AiEntry>
        {
            new() { Title = "统一问题", Question = "继续本轮原任务。以下是已显示的题面（助手原文，仅供定位）：\n" + question + "\n用户确认的作答：\n" + AiForms.Describe(selection) }
        };
        batch.AddRange(reply.Files);
        FormResponse result;
        var revisionTools = OpenRevisionTools(root, conversationId, running, request, output, sendPermission, bearer);
        await using (var steering = StartSteering(root, conversationId, running.Id, output, ct))
        {
            output?.Publish(new("accepted", "", running.Id));
            if (steering is not null) output?.Publish(new("steeringReady", steering.Channel, running.Id));
            result = await ReceiveFormResponseAsync(root, profile, bearer, running, batch, history, context, output, ct,
                retrying: !confirm, projectTools: projectTools, steering: steering, revisionTools: revisionTools,
                sendPermission: sendPermission);
        }

        using var savedAccess = await OpenNotebookLockAsync(root, CancellationToken.None);
        var saved = AiStorage.Load(root);
        var current = FindConversation(saved, conversationId);
        var index = current.Turns.FindIndex(turn => turn.Id == turnId && turn.InputAttemptId == running.InputAttemptId);
        if (index < 0) throw new IOException("题目在 AI 返回前已经改变。确认的作答仍保存在历史中。");
        var fresh = result.Segments.ToArray();
        foreach (var segment in fresh)
        {
            if (segment.Id == "failure" && result.Reason == "user") segment.Text = "已停止继续本轮。";
            segment.Id = running.InputAttemptId + "-" + segment.Id;
        }
        var combined = running.Segments.Concat(fresh).ToList();
        var authoritative = current.Turns[index];
        var finishedAt = result.Finished.ToLocalTime();
        var next = authoritative with
        {
            InputAttemptId = null, Segments = combined, Answer = FormAnswer(combined),
            EndReason = result.Reason, EndedAt = finishedAt, AnsweredAt = result.Reason is null ? finishedAt : null,
            Incomplete = result.Reason is not null
        };
        next = FinishSteering(current, next, result.Reason is null);
        if (UsesRevisionTools(next) && next.RevisionRequest is { } task)
            next = next with { RevisionRequest = task with { AwaitingReply = result.Waiting && result.Reason is null } };
        if (result.Waiting && result.Reason is null) next = AiTurnInput.WithQuestion(next, fresh);
        current.Turns[index] = AiTurnInput.AppendToRevisions(current, authoritative, next);
        SaveFormGrade(current, current.Turns[index], result.GradingSources);
        SaveRequestContext(current, context, result);
        current.UpdatedAt = result.Finished;
        AiStorage.Save(root, saved);
        ct.ThrowIfCancellationRequested();
        return NotebookSnapshot(saved, conversationId);
    }

    private static string FormAnswer(IEnumerable<AiSegment> segments) =>
        string.Join("\n\n", segments.Where(segment => segment.Kind is "text" or "final").Select(segment => segment.Text));

    private static void SaveFormGrade(AiConversation conversation, AiTurn finished, IReadOnlySet<string> sources)
    {
        if (finished.AnsweredAt is null || !AiFormGrading.HasCandidate(finished.Answer) ||
            !AiFormGrading.Apply(conversation, finished, sources, out _)) return;
        var queue = AiFollowUpQueue.Load(conversation);
        if (queue.PausePendingQueue("表单已重新开放，请检查答案后决定是否继续排队。")) queue.Store(conversation);
    }

    private sealed record AiTurnContext(long? Window, AiContextMemory? Memory, bool IsBranch);

    private sealed record FormResponse(List<AiSegment> Segments, bool Waiting, string? Reason, DateTimeOffset Finished,
        IReadOnlySet<string> GradingSources, AiContextUsage? Usage, AiContextMemory? Memory);

    private static void SaveRequestContext(AiConversation conversation, AiTurnContext started, FormResponse result)
    {
        if (result.Usage is { } usage) conversation.ContextUsage = usage;
        if (result.Memory is { } memory && conversation.ContextMemory?.Fingerprint == started.Memory?.Fingerprint)
            conversation.ContextMemory = memory;
    }

    private static async Task<FormResponse> ReceiveFormResponseAsync(string root, MacAiProfile profile, string bearer, AiTurn pending,
        IReadOnlyList<AiEntry> batch, IReadOnlyList<AiTurn> history, AiTurnContext context, BridgeOutput? output, CancellationToken ct,
        bool retrying = false, MacProjectToolSession? projectTools = null, MacSteeringSession? steering = null,
        string? agyPrompt = null, RevisionTools? revisionTools = null, string? revisionNotice = null,
        AiPermission sendPermission = AiPermission.ReadOnly)
    {
        var buffer = new AiStreamBuffer();
        var progress = output is null ? null : new AiProgress(output, bearer, pending.SentAt ?? pending.CreatedAt.ToLocalTime());
        var waiting = false;
        var grading = (IReadOnlySet<string>)new HashSet<string>(StringComparer.Ordinal);
        string? reason = null;
        string? failure = null;
        var advice = "";
        AiContextUsage? usage = null;
        AiContextMemory? memory = null;
        void ObserveUsage(AiContextUsage measured)
        {
            usage = measured;
            output?.Publish(new("contextUsage", JsonSerializer.Serialize(ContextUsageSnapshot(measured), Json), pending.Id));
        }
        void Observe(AiStreamEvent activity)
        {
            buffer.Add(activity);
            progress?.Observe(activity);
        }
        if (steering is not null) steering.Observe = Observe;
        try
        {
            if (agyPrompt is not null)
                await RunAgyDiscussionAsync(root, profile, pending, agyPrompt, Observe, ct);
            else
                await RunAiResponseWithAttachmentsAsync(root, profile, bearer, pending, batch, history, Observe,
                    context, ct, retrying, waitForInput: () => waiting = true, gradingAvailable: sources => grading = sources,
                    projectTools: projectTools, steering: steering?.Controller, usage: ObserveUsage, compacted: summary =>
                    {
                        // Resuming a form appends to the current turn, invalidating a summary that includes it.
                        if (summary.TurnIds.Length < history.Count || history.LastOrDefault()?.Id != pending.Id)
                            memory = summary;
                    },
                    revisionTools: revisionTools, revisionNotice: revisionNotice, sendPermission: sendPermission);
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested)
        {
            var interrupted = LostStreamHost();
            reason = interrupted ? "program" : "user";
            failure = interrupted ? "本轮未完成：应用已退出。" : "已停止。";
        }
        catch (Exception error) when (error is InvalidOperationException or IOException or InvalidDataException
            or UnauthorizedAccessException or NotSupportedException or HttpRequestException or JsonException
            or OperationCanceledException or ArgumentException or FormatException or KeyNotFoundException)
        {
            reason = "program";
            var notice = AiFailureNotice.Record(error);
            failure = notice.Text;
            advice = notice.Details;
        }
        progress?.Finish();
        var segments = buffer.Snapshot().Where(segment => !segment.IsTransientStatus).ToList();
        foreach (var segment in segments)
        {
            segment.Text = Redact(segment.Text, bearer);
            segment.Details = Redact(segment.Details, bearer);
        }
        if (string.IsNullOrWhiteSpace(FormAnswer(segments)) && reason is null)
        {
            reason = "program";
            failure = "服务没有返回正文。";
        }
        var now = DateTimeOffset.UtcNow;
        if (failure is not null) segments.Add(new AiSegment { Id = "failure", Kind = "activity", Text = failure, Details = advice, CreatedAt = now });
        return new FormResponse(segments, waiting || revisionTools?.WaitingForReply == true, reason, now, grading, usage, memory);
    }
}
