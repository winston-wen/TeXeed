using System.Text.Json;
using TeXeed.App.AI;

namespace TeXeed.Mac.Bridge;

internal static partial class Program
{
    private const string AiInstructions = "你是 LaTeX 阅读助手。请根据用户提供的文字回答，默认用中文。此会话只提供文字问答。若有一道需要用户作答的问题，请用普通正文提问。";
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
                return request.ActivateProfile == false ? saved : saved with { ActiveProfileId = profile.Id };
            }, ct);
        }
        if (request.Command == BridgeCommand.AiActivate)
            return await MacAiProfiles.ChangeAsync(saved =>
            {
                if (request.ProfileId is { } id) _ = saved.Get(id, onlyActive: false);
                return saved with { ActiveProfileId = request.ProfileId };
            }, ct);
        if (request.Command == BridgeCommand.AiModels) return await AiModelsAsync(request, ct);

        var root = Path.GetFullPath(Required(request.Root, "root"));
        if (!Directory.Exists(root)) throw new DirectoryNotFoundException("找不到 TeXeed 项目目录。");
        if (request.Command == BridgeCommand.AiSend) return await AiSendAsync(root, request, output, ct);

        using var access = await OpenNotebookLockAsync(root, ct);
        var existed = File.Exists(AiStorage.NotebookPath(root));
        var book = AiStorage.Load(root);
        if (!existed) book.Active.Permission = AiPermission.ReadOnly;
        switch (request.Command)
        {
            case BridgeCommand.AiNotebook when request.ConversationId is { } selected:
                book.ActiveConversationId = FindConversation(book, selected).Id;
                break;
            case BridgeCommand.AiNew:
                if (existed) book.NewConversation().Permission = AiPermission.ReadOnly;
                break;
            case BridgeCommand.AiDraft:
            {
                var conversation = FindConversation(book, Required(request.ConversationId, "conversationId"));
                conversation.Draft = ValidateDraft(Required(request.Text, "text"));
                book.ActiveConversationId = conversation.Id;
                break;
            }
            case BridgeCommand.AiPreference:
            {
                var conversation = FindConversation(book, Required(request.ConversationId, "conversationId"));
                conversation.SelectedModelId = NormalizeModel(request.Model);
                // Null follows the connection, while an empty string uses the provider default.
                conversation.SelectedReasoningEffort = request.ReasoningEffort?.Trim();
                conversation.ModelPreferenceExplicit = conversation.SelectedModelId is not null || conversation.SelectedReasoningEffort is not null;
                break;
            }
        }
        if (!existed || book.RequiresSave || request.Command != BridgeCommand.AiNotebook || request.ConversationId is not null)
            AiStorage.Save(root, book);
        return NotebookSnapshot(book);
    }

    private static async Task<object> AiModelsAsync(BridgeRequest request, CancellationToken ct)
    {
        var profile = MacAiProfiles.Load().Get(request.ProfileId, onlyActive: false);
        var bearer = profile.Bearer(request.Bearer);
        using var connection = new AiConnection(profile, bearer);
        try
        {
            var models = await connection.ModelsAsync(ct);
            return models.Where(model => bearer.Length == 0 || !model.Id.Contains(bearer, StringComparison.Ordinal))
                .Select(model => new
                {
                    model.Id, Name = Redact(model.Name, bearer),
                    ReasoningEfforts = model.ReasoningEfforts.Select(effort => Redact(effort, bearer)),
                    DefaultReasoningEffort = Redact(model.DefaultReasoningEffort, bearer), model.ContextWindow
                }).ToArray();
        }
        catch (Exception error) when (error is HttpRequestException or JsonException or InvalidOperationException or OperationCanceledException && !ct.IsCancellationRequested)
        {
            throw new InvalidOperationException(Redact(error.Message, bearer));
        }
    }

    private static async Task<object> AiSendAsync(string root, BridgeRequest request, BridgeOutput? output, CancellationToken ct)
    {
        var profile = MacAiProfiles.Load().Get(request.ProfileId, onlyActive: true);
        var bearer = profile.Bearer(request.Bearer);
        var text = ValidateDraft(Required(request.Text, "text")).Trim();
        if (text.Length == 0) throw new ArgumentException("请输入要发送的问题。");
        var conversationId = Required(request.ConversationId, "conversationId");
        // Serialize sends in one conversation without blocking draft saves or other conversations.
        using var send = await MacAiProfiles.LockAsync(AiStorage.NotebookPath(root) + ".send-" + AiStorage.Hash(conversationId), ct);
        AiTurn pending;
        AiTurn[] history;
        using (await OpenNotebookLockAsync(root, ct))
        {
            var book = AiStorage.Load(root);
            var conversation = FindConversation(book, conversationId);
            var model = NormalizeModel(request.Model) ?? NormalizeModel(conversation.SelectedModelId) ?? profile.Model;
            var effort = request.ReasoningEffort?.Trim() ?? conversation.SelectedReasoningEffort?.Trim() ?? profile.ReasoningEffort;
            if (string.IsNullOrWhiteSpace(model)) throw new ArgumentException("请先选择 AI 模型。");
            if (bearer.Length > 0 && model.Contains(bearer, StringComparison.Ordinal)) throw new ArgumentException("AI 模型名称无效。");
            history = conversation.InheritedTurns.Concat(conversation.Turns)
                .Where(turn => !turn.IsIncomplete && !turn.IsWaitingForInput)
                .Select(turn => new AiTurn(turn.Question, turn.Answer)).ToArray();
            var sentAt = DateTimeOffset.UtcNow;
            pending = new AiTurn(text, "")
            {
                Prompt = text, SentAt = sentAt, Incomplete = true, Model = model,
                ReasoningEffort = effort, ConnectionProfileId = profile.Id
            };
            if (conversation.Turns.Count == 0 && conversation.Title == "新对话") conversation.Title = AiConversation.MakeTitle(text);
            conversation.LastSentAt = conversation.UpdatedAt = sentAt;
            conversation.Turns.Add(pending);
            if (conversation.Draft.Trim() == text) conversation.Draft = "";
            book.ActiveConversationId = conversation.Id;
            AiStorage.Save(root, book);
        }

        var buffer = new AiStreamBuffer();
        var progress = output is null ? null : new AiProgress(output, bearer);
        string? reason = null;
        string? failure = null;
        using var connection = new AiConnection(profile, bearer);
        var responses = new AiResponses(connection);
        try
        {
            var input = AiResponses.MakeInput([new AiEntry { Title = "问题", Question = text }], history, ct);
            await responses.RunAsync(pending.Model, [], [], [], _ => { }, _ => { }, ct,
                reasoningEffort: pending.ReasoningEffort, activity: activity =>
                {
                    buffer.Add(activity);
                    progress?.Observe(activity);
                }, instructionsOverride: AiInstructions,
                permission: AiPermission.ReadOnly, preparedInput: input);
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested) { reason = "user"; }
        catch (Exception error) when (error is InvalidOperationException or IOException or InvalidDataException
            or HttpRequestException or JsonException or OperationCanceledException or ArgumentException or FormatException or KeyNotFoundException)
        {
            reason = "program";
            failure = Redact(error.Message, bearer);
        }
        progress?.Finish();
        var segments = buffer.Snapshot().Where(segment => !segment.IsTransientStatus).ToList();
        foreach (var segment in segments)
        {
            segment.Text = Redact(segment.Text, bearer);
            segment.Details = Redact(segment.Details, bearer);
        }
        var answer = string.Join("\n\n", segments.Where(segment => segment.Kind is "text" or "final").Select(segment => segment.Text));
        if (string.IsNullOrWhiteSpace(answer) && reason is null)
        {
            reason = "program";
            failure = "服务没有返回正文。";
        }
        var finished = DateTimeOffset.UtcNow;
        if (failure is not null) segments.Add(new AiSegment { Id = "failure", Kind = "activity", Text = failure, CreatedAt = finished });
        if (reason == "user") segments.Add(new AiSegment { Id = "failure", Kind = "activity", Text = "已停止。", CreatedAt = finished });

        using var resultAccess = await OpenNotebookLockAsync(root, CancellationToken.None);
        var saved = AiStorage.Load(root);
        var current = FindConversation(saved, conversationId);
        var index = current.Turns.FindIndex(turn => turn.Id == pending.Id && turn.Incomplete == true);
        if (index < 0) throw new IOException("会话已改变，无法保存本轮回答。");
        current.Turns[index] = current.Turns[index] with
        {
            Answer = answer, Segments = segments, Incomplete = reason is not null, EndReason = reason,
            AnsweredAt = reason is null ? finished : null, EndedAt = reason is null ? null : finished
        };
        current.UpdatedAt = finished;
        AiStorage.Save(root, saved);
        ct.ThrowIfCancellationRequested();
        return NotebookSnapshot(saved);
    }

    private static Task<FileStream> OpenNotebookLockAsync(string root, CancellationToken ct) =>
        MacAiProfiles.LockAsync(AiStorage.NotebookPath(root) + ".mac-lock", ct);

    private static AiConversation FindConversation(AiNotebook book, string id) => book.Conversations.FirstOrDefault(conversation => conversation.Id == id)
        ?? throw new InvalidOperationException("找不到该 AI 会话，请重新打开会话列表。");

    private static string ValidateDraft(string text) => text.Length <= MaximumDraftLength ? text
        : throw new ArgumentException("AI 草稿最多 20 万字符。");

    private static string? NormalizeModel(string? model) => string.IsNullOrWhiteSpace(model) ? null : model.Trim();

    private static string Redact(string text, string bearer) => bearer.Length == 0 ? text
        : text.Replace(bearer, "[已隐藏凭据]", StringComparison.Ordinal);

    private static object NotebookSnapshot(AiNotebook book) => new
    {
        book.ActiveConversationId,
        Conversations = book.Conversations.Select(conversation => new
        {
            conversation.Id, conversation.Title, conversation.Draft, conversation.SelectedModelId, conversation.SelectedReasoningEffort,
            conversation.ModelPreferenceExplicit,
            Permission = "readOnly",
            Turns = conversation.Turns.Select(turn => new
            {
                turn.Id, turn.Question, turn.Answer, turn.CreatedAt, Incomplete = turn.IsIncomplete, turn.EndReason,
                Error = turn.Segments.LastOrDefault(segment => segment.Id == "failure")?.Text
            }).ToArray()
        }).ToArray()
    };
}
