using System.Text.Json;
using TeXeed.App.AI;

namespace TeXeed.Mac.Bridge;

internal static partial class Program
{
    private const string AiInstructions = BuiltInPrompts.MacAssistant;
    private const int MaximumDraftLength = 200_000;

    private static async Task<object> ExecuteAiAsync(BridgeRequest request, BridgeOutput? output, CancellationToken ct)
    {
        if (request.Command == BridgeCommand.AiProfiles) return MacAiProfiles.Load();
        if (request.Command == BridgeCommand.AiConfigure)
        {
            var profile = Required(request.AiProfile, "aiProfile").Normalize();
            return await MacAiProfiles.ChangeAsync(saved =>
            {
                var index = saved.Profiles.FindIndex(existing => existing.Id == profile.Id);
                if (index < 0) saved.Profiles.Add(profile);
                else saved.Profiles[index] = profile;
                return profile.IsAgy || request.ActivateProfile == false ? saved : saved with { ActiveProfileId = profile.Id };
            }, ct);
        }
        if (request.Command == BridgeCommand.AiActivate)
        {
            MacAiProfile? checkedAgy = null;
            if (request.ActivateProfile != false && request.ProfileId is { } profileId)
            {
                var candidate = MacAiProfiles.Load().Get(profileId, onlyActive: false);
                if (candidate.IsAgy)
                {
                    await AgyAcpClient.CatalogAsync(candidate.ExecutablePath, ct);
                    checkedAgy = candidate;
                }
            }
            return await MacAiProfiles.ChangeAsync(saved =>
            {
                if (request.ProfileId is { } id)
                {
                    var active = saved.Get(id, onlyActive: false);
                    if (request.ActivateProfile == false)
                        return saved.ActiveProfileId == id ? saved with { ActiveProfileId = null } : saved;
                    if (active.IsAgy && (checkedAgy is null || active.ExecutablePath != checkedAgy.ExecutablePath))
                        throw new InvalidOperationException("连接已改变，请重新检测后激活。");
                }
                return saved with { ActiveProfileId = request.ProfileId };
            }, ct);
        }
        if (request.Command == BridgeCommand.AiCheckAgy)
        {
            var profile = Required(request.AiProfile, "aiProfile").Normalize();
            if (!profile.IsAgy) throw new ArgumentException("请选择 Antigravity CLI (agy) 连接。");
            await AgyAcpClient.CatalogAsync(profile.ExecutablePath, ct);
            return true;
        }
        if (request.Command == BridgeCommand.AiDeleteProfile)
        {
            var id = Required(request.ProfileId, "profileId");
            return await MacAiProfiles.ChangeAsync(saved =>
            {
                saved.Profiles.RemoveAll(profile => profile.Id == id);
                return saved.ActiveProfileId == id ? saved with { ActiveProfileId = null } : saved;
            }, ct);
        }
        if (request.Command == BridgeCommand.AiModels) return await AiModelsAsync(request, ct);

        var root = Path.GetFullPath(Required(request.Root, "root"));
        if (!Directory.Exists(root)) throw new DirectoryNotFoundException("找不到 TeXeed 项目目录。");
        if (request.Command is BridgeCommand.AiSend or BridgeCommand.AiDispatchQueued) return await AiSendAsync(root, request, output, ct);
        if (request.Command == BridgeCommand.AiQueue) return await ExecuteAiQueueAsync(root, request, ct);
        if (request.Command is BridgeCommand.AiBranch or BridgeCommand.AiPermission or BridgeCommand.AiBookmarkAdd or
            BridgeCommand.AiBookmarkUpdate or BridgeCommand.AiAnnotationAdd or
            BridgeCommand.AiAnnotationUpdate or BridgeCommand.AiAnnotationRemove or BridgeCommand.AiAnnotationDetail or
            BridgeCommand.AiEntriesSelectAll or BridgeCommand.AiEntriesClearDone)
            return await ExecuteAiReferenceAsync(root, request, ct);
        if (request.Command is BridgeCommand.AiAttachmentAdd or BridgeCommand.AiAttachmentSelect or BridgeCommand.AiAttachmentRemove or BridgeCommand.AiAttachmentThumbnails)
            return await ExecuteAiAttachmentAsync(request, ct);
        if (request.Command is BridgeCommand.AiFormUpdate or BridgeCommand.AiFormUnlock or BridgeCommand.AiFormConfirm or
            BridgeCommand.AiFormRetry or BridgeCommand.AiFormCancel)
            return await ExecuteAiFormAsync(root, request, output, ct);
        if (request.Command == BridgeCommand.AiRevisionHistory) return ReadRevisionHistory(root, request);
        if (request.Command == BridgeCommand.AiRevisionReviewRelated) return await ReviewRelatedRevisionAsync(root, request, output, ct);
        if (request.Command is BridgeCommand.AiRevisionSend or BridgeCommand.AiRevisionFinish)
            return await ExecuteRevisionReceiptAsync(root, request, ct);
        if (request.Command is BridgeCommand.AiRevision or BridgeCommand.AiRevisionDraft or BridgeCommand.AiRevisionCommit
            or BridgeCommand.AiRevisionPropose or BridgeCommand.AiRevisionApply or BridgeCommand.AiRevisionJoin
            or BridgeCommand.AiRevisionDelete or BridgeCommand.AiRevisionCancel or BridgeCommand.AiRevisionUndo)
            return await ExecuteRevisionAsync(root, request, output, ct);

        if (request.Command == BridgeCommand.AiPendingDocumentAnnotations && !File.Exists(AiStorage.NotebookPath(root)))
            return new { ConversationId = (string?)null, Entries = Array.Empty<object>() };

        using var access = await OpenNotebookLockAsync(root, ct);
        var existed = File.Exists(AiStorage.NotebookPath(root));
        var book = AiStorage.Load(root, deferBodies: request.Command == BridgeCommand.AiReadViewport ||
            (request.Command == BridgeCommand.AiNotebook && request.SelectedBodyOnly == true));
        if (!existed)
        {
            var first = book.Active;
            if (request.ReuseEmptyConversation != true) first.Permission = AiPermission.ReadOnly;
        }
        switch (request.Command)
        {
            case BridgeCommand.AiPendingDocumentAnnotations: return PendingDocumentAnnotations(book.Active);
            case BridgeCommand.AiActivityRead: return ReadActivity(book, request);
            case BridgeCommand.AiFocusConversation:
            {
                var conversation = FindConversation(book, Required(request.ConversationId, "conversationId"));
                if (book.ActiveConversationId != conversation.Id || book.RequiresSave)
                {
                    book.ActiveConversationId = conversation.Id;
                    AiStorage.Save(root, book);
                }
                return true;
            }
            case BridgeCommand.AiNotebook:
            {
                var conversation = request.ConversationId is { } selected ? FindConversation(book, selected) : book.Active;
                conversation.LoadBody?.Invoke();
                if (request.InitializeConversationModel == true && InitializeComposerModel(conversation))
                    book.RequiresSave = true;
                if (request.ConversationId is not null && request.PreserveActiveConversation != true)
                    book.ActiveConversationId = conversation.Id;
                break;
            }
            case BridgeCommand.AiTurnFold:
            {
                var conversation = FindConversation(book, Required(request.ConversationId, "conversationId"));
                if (ApplyTurnFolds(conversation, Required(request.TurnFolds, "turnFolds"))) AiStorage.Save(root, book);
                return true;
            }
            case BridgeCommand.AiHeadingFold:
            {
                var conversation = FindConversation(book, Required(request.ConversationId, "conversationId"));
                if (ApplyHeadingFolds(conversation, Required(request.HeadingFolds, "headingFolds"))) AiStorage.Save(root, book);
                return true;
            }
            case BridgeCommand.AiReadViewport:
            {
                var conversation = FindConversation(book, Required(request.ConversationId, "conversationId"));
                conversation.LoadBody?.Invoke();
                var position = Required(request.ReadingPosition, "readingPosition");
                if (!double.IsFinite(position.Offset) || !double.IsFinite(position.TurnOffset) ||
                    position.Offset < 0 || position.TurnOffset < 0 ||
                    position.TurnId is { } turnId && conversation.Turns.All(turn => turn.Id != turnId))
                    throw new InvalidOperationException("阅读视口位置已失效。");
                if (conversation.ReadingTurnId != position.TurnId || conversation.ReadingOffset != position.Offset ||
                    conversation.ReadingTurnOffset != position.TurnOffset)
                {
                    new MacReadingPosition(position.Offset, position.TurnId, position.TurnOffset).Save(root, conversation.Id);
                }
                return true;
            }
            case BridgeCommand.AiRevisionTarget:
            {
                var active = FindConversation(book, Required(request.ConversationId, "conversationId"));
                var (revision, notice, references) = ResolveMacRevisionSubmission(book, active, request.Text ?? "");
                return new { TurnId = revision is { Cancelled: false } ? revision.TargetTurnId : null,
                    AnnotationIds = revision?.AnnotationIds,
                    AnnotationInstructions = revision?.AnnotationIds is { } ids ? references.Where(entry => ids.Contains(entry.Id))
                        .Select(entry => entry.Question).ToArray() : null, Notice = notice };
            }
            case BridgeCommand.AiNew:
                if (!existed)
                {
                    if (request.ReuseEmptyConversation == true) InitializeComposerModel(book.Active);
                    break;
                }
                var reusable = request.ReuseEmptyConversation == true
                    ? book.Conversations.FirstOrDefault(item => book.IsEmptyNewConversation(item) &&
                        !(request.ExcludedConversationIds?.Contains(item.Id, StringComparer.Ordinal) ?? false))
                    : null;
                if (reusable is null)
                {
                    var conversation = book.NewConversation();
                    if (request.ReuseEmptyConversation != true) conversation.Permission = AiPermission.ReadOnly;
                }
                else book.ActiveConversationId = reusable.Id;
                if (request.ReuseEmptyConversation == true) InitializeComposerModel(book.Active);
                break;
            case BridgeCommand.AiDraft:
            {
                var conversation = FindConversation(book, Required(request.ConversationId, "conversationId"));
                var draft = ValidateDraft(Required(request.Text, "text"));
                if (request.ExpectedDraft != null && conversation.Draft != request.ExpectedDraft && conversation.Draft != draft)
                {
                    RecoverComposer(book, conversation, request, draft);
                    break;
                }
                conversation.Draft = draft;
                UpdateDraftMentions(conversation, conversation.Draft);
                if (request.PreserveActiveConversation != true) book.ActiveConversationId = conversation.Id;
                break;
            }
            case BridgeCommand.AiPreference:
            {
                var conversation = FindConversation(book, Required(request.ConversationId, "conversationId"));
                if (request.InitializeConversationModel == true) InitializeComposerModel(conversation, request.ProfileId);
                else
                {
                    conversation.SelectedModelId = NormalizeModel(request.Model);
                    // Null follows the connection, while an empty string uses the provider default.
                    conversation.SelectedReasoningEffort = request.ReasoningEffort?.Trim();
                    conversation.ModelPreferenceExplicit = conversation.SelectedModelId is not null || conversation.SelectedReasoningEffort is not null;
                }
                break;
            }
        }
        if (!existed || book.RequiresSave || request.Command != BridgeCommand.AiNotebook ||
            (request.ConversationId is not null && request.PreserveActiveConversation != true))
            AiStorage.Save(root, book);
        // A single conversation already carries its own relationship metadata.
        return NotebookSnapshot(book, request.ConversationId,
            selectedBodyOnly: request.SelectedBodyOnly == true && book.Conversations.Count > 1);
    }

    private static bool InitializeComposerModel(AiConversation conversation, string? expectedProfile = null)
    {
        if (conversation.ModelPreferenceExplicit || conversation.SelectedReasoningEffort is not null) return false;
        MacAiProfiles profiles;
        try { profiles = MacAiProfiles.Load(); }
        catch (Exception ex) when (ex is IOException or JsonException or UnauthorizedAccessException) { return false; }
        var active = profiles.Profiles.FirstOrDefault(profile => profile.Id == profiles.ActiveProfileId);
        if (expectedProfile is not null && active?.Id != expectedProfile) return false;
        var defaultModel = NormalizeModel(active?.Model);
        if (conversation.SelectedModelId is null && defaultModel is null) return false;
        conversation.SelectedModelId ??= defaultModel;
        conversation.SelectedReasoningEffort = conversation.SelectedModelId == defaultModel ? active?.ReasoningEffort ?? "" : "";
        return true;
    }

    private static async Task<object> AiModelsAsync(BridgeRequest request, CancellationToken ct)
    {
        var synchronizeDefaults = request.SyncActiveModelDefaults == true;
        var profile = MacAiProfiles.Load().Get(request.ProfileId, onlyActive: synchronizeDefaults);
        var bearer = profile.Bearer(request.Bearer);
        try
        {
            AiModel[] models;
            if (profile.IsAgy)
                models = await AgyModelsAsync(profile, ct);
            else
            {
                using var connection = new AiConnection(profile, bearer);
                models = (await connection.ModelsAsync(ct)).Where(model => bearer.Length == 0 || !model.Id.Contains(bearer, StringComparison.Ordinal)).ToArray();
            }
            var visible = models.Select(model => new
                {
                    model.Id, Name = Redact(model.Name, bearer),
                    ReasoningEfforts = model.ReasoningEfforts.Select(effort => Redact(effort, bearer)),
                    EffortChoices = AiEffort.Choices(model).Select(choice => new
                    {
                        Value = Redact(choice.Value, bearer), Name = Redact(choice.Name, bearer)
                    }).ToArray(),
                    DefaultReasoningEffort = Redact(model.DefaultReasoningEffort, bearer), model.ContextWindow
                }).ToArray();
            if (!synchronizeDefaults) return visible;
            var updated = await SyncDefaultModelAsync(profile, models, ct);
            return new { Profile = updated, Models = visible };
        }
        catch (Exception error) when (error is HttpRequestException or JsonException or InvalidOperationException or OperationCanceledException && !ct.IsCancellationRequested)
        {
            throw new InvalidOperationException(Redact(error.Message, bearer));
        }
    }

    private static async Task<MacAiProfile> SyncDefaultModelAsync(MacAiProfile profile, AiModel[] models, CancellationToken ct)
    {
        var state = await MacAiProfiles.ChangeAsync(current =>
        {
            var active = current.Get(profile.Id, onlyActive: true);
            if (active.BaseUrl != profile.BaseUrl || active.Kind != profile.Kind || active.ExecutablePath != profile.ExecutablePath)
                throw new InvalidOperationException("连接已改变，请重新读取模型列表。");
            if (active.IsAgy && active.Model.Length != 0) return current;
            var model = models.FirstOrDefault(item => item.Id == active.Model) ?? models.FirstOrDefault();
            if (model is null) return current;
            var effort = AiEffort.Choices(model).Any(choice => choice.Value == active.ReasoningEffort) ? active.ReasoningEffort : "";
            if (active.Model == model.Id && active.ReasoningEffort == effort) return current;
            var updated = active with { Model = model.Id, ReasoningEffort = effort };
            return current with { Profiles = current.Profiles.Select(item => item.Id == updated.Id ? updated : item).ToList() };
        }, ct, skipUnchanged: true);
        return state.Get(profile.Id, onlyActive: true);
    }

    private static async Task<object> AiSendAsync(string root, BridgeRequest request, BridgeOutput? output, CancellationToken ct)
    {
        var profiles = MacAiProfiles.Load();
        var profile = profiles.Get(request.ProfileId, onlyActive: true);
        var bearer = profile.Bearer(request.Bearer);
        var text = ValidateDraft(request.Text ?? "").Trim();
        var conversationId = Required(request.ConversationId, "conversationId");
        // Serialize sends in one conversation without blocking draft saves or other conversations.
        using var send = await MacAiProfiles.LockAsync(HistorySendLock(root, conversationId), ct);
        if (!profile.IsAgy) await SaveRevisionDraftBeforeSendAsync(root, request, conversationId, text, ct);
        AiTurn pending;
        AiTurnContext context;
        MacProjectToolSession? projectTools;
        AiTurn[] history;
        List<AiEntry> batch;
        string? revisionNotice = null;
        var sendPermission = AiPermission.ReadOnly;
        string? agyPrompt = null;
        var retrying = request.TurnId is not null;
        var retryingInPlace = retrying && profile.IsAgy;
        var replaying = retrying && !retryingInPlace;
        var dispatching = request.Command == BridgeCommand.AiDispatchQueued;
        BridgeOutput.QuestionCheckpoint? questionCheckpoint = null;
        object? acceptedRevision = null;
        IReadOnlyDictionary<string, object>? acceptedPractice = null;
        if (dispatching && retrying) throw new ArgumentException("排队发送使用消息标识。");
        using (await OpenNotebookLockAsync(root, ct))
        {
            var book = AiStorage.Load(root);
            var conversation = FindConversation(book, conversationId);
            if (!retrying && !dispatching)
            {
                if (request.ExpectedDraft != null && conversation.Draft != request.ExpectedDraft)
                    throw new IOException("另一窗口已更改草稿，请核对后再发送。");
                CheckEntryVersions(conversation, request, all: true);
            }
            sendPermission = conversation.Permission;
            AiFollowUpQueue? queue = null;
            AiFollowUpMessage? queued = null;
            if (dispatching)
            {
                queue = AiFollowUpQueue.Load(conversation);
                if (conversation.Turns.Any(turn => turn.IsWaitingForInput)) return NotebookSnapshot(book, conversation.Id);
                queued = queue.NextQueued();
                if (queued is null || queued.Id != Required(request.QueueItemId, "queueItemId")) return NotebookSnapshot(book, conversation.Id);
                text = queued.Prompt;
            }
            projectTools = profile.IsAgy ? null :
                MacProjectToolSession.Open(root, conversation.Id, conversation.Permission, request.ProjectToolMailbox, output);
            var model = NormalizeModel(request.Model) ?? NormalizeModel(conversation.SelectedModelId) ?? profile.Model;
            var effort = request.ReasoningEffort?.Trim() ?? conversation.SelectedReasoningEffort?.Trim() ?? profile.ReasoningEffort;
            if (!profile.IsAgy && string.IsNullOrWhiteSpace(model)) throw new ArgumentException("请先选择 AI 模型。");
            if (bearer.Length > 0 && model.Contains(bearer, StringComparison.Ordinal)) throw new ArgumentException("AI 模型名称无效。");
            var retry = retrying ? conversation.Turns.LastOrDefault() : null;
            if (retrying && (retry is null || retry.Id != request.TurnId || !retry.IsIncomplete || retry.IsWaitingForInput || retry.CanRetryInputReply))
                throw new InvalidOperationException("只能重试会话最后一轮未完成的回答。");
            if (replaying && retry?.ConnectionProfileId is { } original && original != profile.Id &&
                profiles.Profiles.FirstOrDefault(candidate => candidate.Id == original)?.IsAgy != true)
                throw new InvalidOperationException("请在 AI 设置中重新激活本轮原先的连接后继续。");
            var steeringHistory = SteeringHistory(conversation);
            var priorTurns = conversation.InheritedTurns.Concat(conversation.Turns);
            if (profile.IsAgy)
                priorTurns = priorTurns.Where(turn => turn.Id != retry?.Id &&
                    (!turn.IsIncomplete && !turn.IsWaitingForInput || turn.ContextEntries.Any(entry => entry.HasAttachments)));
            history = priorTurns.Select(turn =>
            {
                var answer = profile.IsAgy && (turn.IsIncomplete || turn.IsWaitingForInput) ? ""
                    : turn.IsIncomplete ? IncompleteHistoryAnswer(turn) : CurrentAnswer(turn);
                return AiSteeringHistory.WithContext(turn with { Answer = answer }, steeringHistory);
            }).ToArray();
            var submitted = queued?.Entries ?? (retry is null ? SnapshotSelectedEntries(root, conversation, ct)
                : retry.SentAnnotations.Select(item => item.Snapshot()).ToList());
            var forms = retry is null ? PendingPracticeSubmissions(conversation, submitted, profile.IsAgy) : AiForms.AllFromTurn(retry);
            if (retry is not null) text = retry.Prompt ?? (submitted.Count == 0 ? retry.DisplayQuestion : "");
            ValidateSendBatch(text, submitted, forms, string.IsNullOrWhiteSpace(text) && HasPracticeResponse(conversation, forms));
            if (profile.IsAgy) ValidateAgySubmission(submitted, retry, steeringHistory);
            AiRevisionRequest? revision = retry?.RevisionRequest;
            if (!profile.IsAgy && retry is null)
            {
                (revision, revisionNotice) = ResolveSentRevision(book, conversation, text, forms, submitted);
                if (revision is { Cancelled: false } && sendPermission == AiPermission.ReadOnly)
                    revisionNotice = "当前会话为只读。可以讨论改稿内容，原回答尚未写回。";
            }
            batch = submitted.Select(item => item.Snapshot()).ToList();
            if (text.Length > 0) batch.Insert(0, new AiEntry { Title = "统一问题", Question = text });
            if (retryingInPlace && retry is not null)
                foreach (var steer in AiSteeringHistory.ForTurn(retry, steeringHistory))
                {
                    batch.Add(new AiEntry { Title = "先前引导", Question = steer.Prompt + AiResponses.HistoricalSource(steer.ActiveSource) });
                    batch.AddRange(steer.Entries);
                }
            var question = string.Join("\n", batch.Select(item => item.Title == "统一问题" ? item.Question :
                item.DisplayTitle + "：" + (item.HasReference && string.IsNullOrWhiteSpace(item.Question) ? CitationSummary(item) : item.Question)));
            if (question.Length == 0 && forms.Count > 0) question = "提交填写的答案";
            var sentAt = DateTimeOffset.UtcNow;
            if (retryingInPlace && retry is not null)
            {
                pending = AiForms.WithSubmissions(retry with { Model = model, ReasoningEffort = effort, ConnectionProfileId = profile.Id, EndReason = null }, forms);
                conversation.Turns[^1] = pending;
                conversation.UpdatedAt = sentAt;
            }
            else
            {
                Dictionary<string, JsonElement>? extra = null;
                if (queued is not null) extra = new() { [QueueDispatchKey] = JsonSerializer.SerializeToElement(queued.Id) };
                if (revision is not null && (retry is null || UsesRevisionTools(retry)))
                    (extra ??= new())[RevisionToolsKey] = JsonSerializer.SerializeToElement(true);
                pending = AiForms.WithSubmissions(new AiTurn(question, "")
                {
                    ActiveSource = retry is not null ? retry.ActiveSource : queued is null ? request.ActiveSource : queued.ActiveSource,
                    Prompt = text, CreatedAt = sentAt, SentAt = sentAt, Incomplete = true, Model = model, SentAnnotations = submitted,
                    ReasoningEffort = effort, ConnectionProfileId = profile.Id, RevisionRequest = revision,
                    AdditionalData = extra
                }, forms);
                if (conversation.Turns.Count == 0 && conversation.Title == "新对话") conversation.Title = AiConversation.MakeTitle(question);
                conversation.LastSentAt = conversation.UpdatedAt = sentAt;
                conversation.Turns.Add(pending);
                foreach (var form in forms) AiForms.Lock(conversation, form);
                if (queued is not null)
                {
                    // The durable turn replaces its queue row in one atomic notebook save before any network request.
                    if (!queue!.MarkDispatching([queued.Id], pending.Id) || !queue.Complete([queued.Id]))
                        throw new InvalidOperationException("排队消息状态已改变。");
                    queue.Store(conversation);
                }
                else if (!replaying)
                {
                    ConsumeSubmission(conversation, pending.SentAnnotations);
                    if (conversation.Draft.Trim() == text) ClearSubmittedDraft(conversation);
                }
            }
            foreach (var form in forms)
                batch.Add(new AiEntry { Title = "用户填写的控件", Question = "本次提交消息标识：" + pending.Id + "\n" + AiForms.Describe(form) });
            if (profile.IsAgy) agyPrompt = BuildAgyPrompt(batch, history, pending.ActiveSource);
            if (request.PreserveActiveConversation != true) book.ActiveConversationId = conversation.Id;
            context = new(ModelContextWindow(request, pending.Model), conversation.ContextMemory, conversation.ParentConversationId is not null);
            ct.ThrowIfCancellationRequested();
            AiStorage.Save(root, book);
            if (!retryingInPlace && output is not null)
            {
                var sentQuestion = SentQuestion(pending);
                var references = sentQuestion is null ? null : pending.SentAnnotations
                    .Select((entry, index) => (entry, index)).Where(item => item.entry.HasReference || item.entry.HasAttachments)
                    .Select(item => ReferenceSnapshot(book, conversation, item.entry, $"turn:{pending.Id}:{item.index}")).ToArray();
                // Only direct sends consume the composer. Queue dispatch and retries use frozen entries.
                var consumed = !replaying && queued is null && submitted.Count > 0 && !UsesRevisionTools(pending);
                questionCheckpoint = new(QuestionText(pending), sentQuestion is not null, sentQuestion, references, pending.SentTime,
                    consumed ? PendingReferences(book, conversation).ToArray() : null,
                    consumed ? AttachmentSnapshot(conversation) : null);
                // A plain question is already in the live reader. Update the full notebook here only
                // when accepting the send also changes the visible pending entries or practice controls.
                if (UsesRevisionTools(pending) && (submitted.Count > 0 || forms.Count > 0))
                    acceptedRevision = NotebookSnapshot(book, conversationId);
                else if (forms.Count > 0)
                {
                    var submittedTurnIds = forms.Select(form => form.TurnId).ToHashSet(StringComparer.Ordinal);
                    acceptedPractice = conversation.Turns.Where(turn => submittedTurnIds.Contains(turn.Id))
                        .Select(turn => (turn.Id, Form: FormSnapshot(conversation, turn)))
                        .Where(item => item.Form is not null).ToDictionary(item => item.Id, item => item.Form!);
                }
            }
        }

        FormResponse result;
        var revisionTools = OpenRevisionTools(root, conversationId, pending, request, output, sendPermission, bearer);
        await using (var steering = profile.IsAgy ? null : StartSteering(root, conversationId, pending.Id, output, ct))
        {
            output?.Publish(new("accepted", "", pending.Id, Question: questionCheckpoint, Notebook: acceptedRevision,
                PracticeForms: acceptedPractice));
            if (steering is not null) output?.Publish(new("steeringReady", steering.Channel, pending.Id));
            result = await ReceiveFormResponseAsync(root, profile, bearer, pending, batch, history, context, output, ct, retrying,
                projectTools, steering, agyPrompt, revisionTools, revisionNotice, sendPermission);
        }
        var segments = result.Segments;
        var answer = FormAnswer(segments);
        if (string.IsNullOrWhiteSpace(answer) && retryingInPlace && result.Reason is not null && !string.IsNullOrWhiteSpace(pending.Answer))
        {
            segments.InsertRange(0, pending.Segments.Where(segment => segment.Id != "failure" && !segment.IsTransientStatus));
            answer = pending.Answer;
        }

        using var resultAccess = await OpenNotebookLockAsync(root, CancellationToken.None);
        var saved = AiStorage.Load(root);
        var current = FindConversation(saved, conversationId);
        var index = current.Turns.FindIndex(turn => turn.Id == pending.Id && turn.Incomplete == true);
        if (index < 0) throw new IOException("会话已改变，无法保存本轮回答。");
        var finished = current.Turns[index] with
        {
            Answer = answer, Segments = segments, Incomplete = result.Reason is not null, EndReason = result.Reason,
            AnsweredAt = result.Reason is null ? result.Finished : null, EndedAt = result.Reason is null ? null : result.Finished
        };
        finished = FinishSteering(current, finished, result.Reason is null);
        if (revisionTools is not null && finished.RevisionRequest is { } task)
            finished = finished with { RevisionRequest = task with { AwaitingReply = result.Waiting && result.Reason is null } };
        current.Turns[index] = result.Waiting && result.Reason is null ? AiTurnInput.WithQuestion(finished, segments) : finished;
        SaveFormGrade(current, current.Turns[index], result.GradingSources);
        SaveRequestContext(current, context, result);
        if (profile.IsAgy) current.ContextUsage = null;
        current.UpdatedAt = result.Finished;
        AiStorage.Save(root, saved);
        ct.ThrowIfCancellationRequested();
        return NotebookSnapshot(saved, current.Id);
    }

    // Recover the WPF history text for a stopped reply saved by Mac without the unfinished marker.
    private static string IncompleteHistoryAnswer(AiTurn turn)
    {
        const string incomplete = "[本轮未完成]";
        if (turn.Answer.StartsWith(incomplete, StringComparison.Ordinal) ||
            turn.Segments.Any(segment => segment.Kind == "final"))
            return turn.Answer;
        var content = string.Join("\n", turn.Segments.Where(segment => segment.Kind == "text" || segment.Id == "failure")
            .Select(segment => segment.Text));
        if (string.IsNullOrWhiteSpace(content)) content = turn.Answer;
        return content.Length == 0 ? incomplete : incomplete + "\n" + content;
    }

    private static List<AiEntry> SnapshotSelectedEntries(string root, AiConversation conversation, CancellationToken ct)
    {
        var attachments = PrepareAiAttachments(root, conversation, ct).ToDictionary(entry => entry.Id, StringComparer.Ordinal);
        var submitted = new List<AiEntry>();
        foreach (var entry in conversation.Entries)
        {
            if (BelongsToBlockingForm(conversation, entry)) continue;
            var reference = entry.HasReference && entry.ReferenceSelected &&
                AiSessionExcerptReferences.IsPendingReference(conversation, entry);
            var attachment = attachments.TryGetValue(entry.Id, out var prepared);
            if (!reference && !attachment) continue;
            if (entry.HasUnresolvedAttachmentMetadata)
                throw new InvalidOperationException("旧版附件元数据无法安全匹配。原数据已保留。");
            var snapshot = MakeSubmissionSnapshot(entry, reference, attachment, submitted.Count + 1);
            if (prepared is not null)
            {
                snapshot.Files = [.. prepared.Files];
                if (entry.HasAttachmentImages) snapshot.Images = new(prepared.Images);
            }
            submitted.Add(snapshot);
        }
        return submitted;
    }

    private static Task<FileStream> OpenNotebookLockAsync(string root, CancellationToken ct) =>
        MacAiProfiles.LockAsync(AiStorage.NotebookPath(root) + ".mac-lock", ct);

    private static AiConversation FindConversation(AiNotebook book, string id) => book.Conversations.FirstOrDefault(conversation => conversation.Id == id)
        ?? throw new InvalidOperationException("找不到该 AI 会话，请重新打开会话列表。");

    // The token covers the original quotation, selection, images and opaque
    // attachment metadata. No attachment bytes are sent back to the UI.
    private static string EntryVersion(AiEntry entry) => AiStorage.Hash(JsonSerializer.Serialize(entry));

    private static void CheckEntryVersions(AiConversation conversation, BridgeRequest request, bool all)
    {
        if (request.ExpectedEntries is not { } versions) return;
        if ((all && versions.Count != conversation.Entries.Count) ||
            versions.Any(pair => conversation.Entries.FirstOrDefault(item => item.Id == pair.Key) is not { } entry ||
                EntryVersion(entry) != pair.Value))
            throw new IOException("另一窗口已修改引用或附件。请保留当前窗口并核对内容。");
    }

    // Called with the notebook lock held. Never replay a stale notebook or
    // copy transcript, queue, branch or practice state into a recovery draft.
    private static void RecoverComposer(AiNotebook book, AiConversation source, BridgeRequest request, string text)
    {
        if (!Guid.TryParse(request.RecoverDraftId, out var id))
            throw new IOException("另一窗口已更改草稿。本窗口的内容仍在编辑框中，关闭时将保留草稿副本。");
        var key = id.ToString("N");
        var previous = book.Conversations.FirstOrDefault(c => c.Id == key);
        if (previous != null)
        {
            if (previous.Draft == text && previous.Permission == AiPermission.ReadOnly) return;
            throw new IOException("草稿副本已更改，请保留窗口并核对两个版本。");
        }
        CheckEntryVersions(source, request, all: false);
        var requested = request.ExpectedEntries ?? new();
        var entries = source.Entries.Where(e => requested.ContainsKey(e.Id)).ToList();
        if (entries.Count != requested.Count || entries.Any(e => !e.CanRemoveReference ||
            e.AttachmentFormOrigin.Length != 0 || e.State != "待提交" || e.SentReferencePart.HasValue ||
            e.SentAttachmentPart.HasValue || e.HasUnresolvedAttachmentMetadata))
            throw new IOException("引用或表单已变化，无法单独保存草稿。请保留窗口并核对内容。");
        if (text.Length == 0 && entries.Count == 0) return;
        var copy = new AiConversation
        {
            Id = key, Title = "草稿副本 · " + source.Title, Permission = AiPermission.ReadOnly, Draft = text
        };
        foreach (var entry in entries)
        {
            var item = entry.Snapshot();
            item.Id = Guid.NewGuid().ToString("N");
            item.Selected = item.ReferenceSelected = item.AttachmentSelected = false;
            copy.Entries.Add(item);
        }
        book.Conversations.Add(copy);
    }

    private static string ValidateDraft(string text) => text.Length <= MaximumDraftLength ? text
        : throw new ArgumentException("AI 草稿最多 20 万字符。");

    private static string? NormalizeModel(string? model) => string.IsNullOrWhiteSpace(model) ? null : model.Trim();

    private static string Redact(string text, string bearer) => bearer.Length == 0 ? text
        : text.Replace(bearer, "[已隐藏凭据]", StringComparison.Ordinal);

    private static long? ModelContextWindow(BridgeRequest request, string model) =>
        request.ModelContextWindows?.TryGetValue(model, out var capacity) == true && capacity > 0 ? capacity : null;

    private static object ContextUsageSnapshot(AiContextUsage usage) =>
        new { usage.Model, usage.Display, usage.Description };

    private static IEnumerable<object> PendingReferences(AiNotebook book, AiConversation conversation) =>
        conversation.Entries.Select((entry, index) => (entry, number: index + 1))
                .Where(item => item.entry.HasReference && AiSessionExcerptReferences.IsPendingReference(conversation, item.entry))
                .Select(item => ReferenceSnapshot(book, conversation, item.entry,
                    entryNumber: item.number,
                    readingNumber: (item.entry.AnswerAnchor is not null || item.entry.PdfBlocks.Count > 0 || item.entry.Sources.Count > 0) &&
                        item.entry.State is not ("已完成" or "提交中") ? item.number : null));

    private static object NotebookSnapshot(AiNotebook book, string? renderedConversationId = null,
        string? branchConversationId = null, string? attachmentNotice = null, bool selectedBodyOnly = false) => new
    {
        book.ActiveConversationId,
        BranchConversationId = branchConversationId,
        AttachmentNotice = attachmentNotice,
        // A tab needs the whole relationship graph but only its own transcript and draft.
        Relations = selectedBodyOnly ? ConversationRelations(book) : null,
        Conversations = book.Conversations.Where(c => !selectedBodyOnly ||
            c.Id == (renderedConversationId ?? book.ActiveConversationId)).Select(conversation => new
        {
            conversation.Id, conversation.Title, conversation.Draft, conversation.SelectedModelId, conversation.SelectedReasoningEffort,
            conversation.ModelPreferenceExplicit, conversation.Permission, conversation.ParentConversationId, conversation.BranchAnchor, conversation.LastSentAt,
            BranchTablePreview = conversation.Id == (renderedConversationId ?? book.ActiveConversationId) ||
                conversation.Id == branchConversationId ? DraftBranchTablePreview(conversation) : null,
            conversation.Bookmarks, conversation.BookmarkSort, conversation.BookmarkBallX, conversation.BookmarkBallY,
            ReadingPosition = new ReadingViewport(conversation.ReadingTurnId, conversation.ReadingOffset, conversation.ReadingTurnOffset),
            ContextUsage = conversation.ContextUsage is { } usage ? ContextUsageSnapshot(usage) : null,
            PendingRevision = PendingRevisionClarification(conversation),
            Children = BranchLinks(book, conversation),
            References = PendingReferences(book, conversation),
            Attachments = AttachmentSnapshot(conversation),
            EntryVersions = conversation.Entries.ToDictionary(e => e.Id, EntryVersion),
            FollowUps = FollowUpSnapshot(conversation),
            Turns = conversation.Turns.Select(turn => TurnSnapshot(book, conversation, turn,
                conversation.Id == (renderedConversationId ?? book.ActiveConversationId))).ToArray()
        }).ToArray()
    };

    private static object TurnSnapshot(AiNotebook book, AiConversation conversation, AiTurn turn, bool render)
    {
        var segments = render ? RenderAnswerSegments(conversation, turn) : AnswerSegments(turn);
        return new
        {
            turn.Id, turn.Question, turn.Prompt, Answer = CurrentAnswer(turn), turn.CreatedAt, Incomplete = turn.IsIncomplete,
            turn.Collapsed, turn.FoldGroup, turn.CollapsedSections, turn.EndReason, turn.SentTime, turn.AnswerTime,
            turn.ConnectionProfileId,
            CanRetry = turn.IsIncomplete && !turn.IsWaitingForInput && !turn.CanRetryInputReply,
            RevisionReceiptTarget = IsRevisionReceipt(turn) ? turn.RevisionRequest?.TargetTurnId : null,
            RevisionReceiptPrompt = IsRevisionReceipt(turn) ? turn.Prompt : null,
            HasStoppedAnswer = HasStoppedAnswer(turn),
            Segments = segments,
            Activities = ActivitySummaries(turn, segments),
            Form = FormSnapshot(conversation, turn),
            HasRevisions = turn.RevisionHistory is { Count: > 0 }, HasRevisionDraft = turn.UserRevisionDraft is not null,
            QuestionText = render ? QuestionText(turn) : null,
            SentQuestion = render ? SentQuestion(turn) : null,
            References = turn.SentAnnotations.Select((entry, index) => (entry, index)).Where(item => item.entry.HasReference || item.entry.HasAttachments)
                .Select(item => ReferenceSnapshot(book, conversation, item.entry, $"turn:{turn.Id}:{item.index}", includeHistory: render)),
            AttachmentNames = turn.SentAnnotations.SelectMany(entry => entry.AttachmentItems).Select(item => item.DisplayPath),
            Error = turn.Segments.LastOrDefault(segment => segment.Id == "failure")?.Text
        };
    }

}
