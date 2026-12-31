using System.Runtime.InteropServices;
using System.Text.Json;
using System.Text.Json.Serialization;
using TeXeed.Core;
using TeXeed.App.AI;

namespace TeXeed.Mac.Bridge;

internal static partial class Program
{
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web)
    {
        Converters = { new JsonStringEnumConverter(JsonNamingPolicy.CamelCase, allowIntegerValues: false) }
    };
    [DllImport("libSystem.B.dylib", EntryPoint = "getppid")]
    private static extern int ParentId();

    // The app closes stdin immediately after writing one request. EOF is not
    // a cancellation signal. Watch the original parent only for native streams.
    private static bool LostStreamHost() => OperatingSystem.IsMacOS() &&
        int.TryParse(Environment.GetEnvironmentVariable("TEXEED_STREAM_HOST"), out var pid) && pid > 1 && ParentId() != pid;

    public static async Task Main()
    {
        using var cancellation = new CancellationTokenSource();
        // A cancelled Swift request terminates the bridge. Give the Core time to
        // kill its TeX subprocess tree and discard an interrupted compilation.
        using var terminate = OperatingSystem.IsMacOS() || OperatingSystem.IsLinux()
            ? PosixSignalRegistration.Create(PosixSignal.SIGTERM, context =>
            {
                context.Cancel = true;
                cancellation.Cancel();
            }) : null;
        BridgeResponse response;
        BridgeOutput? output = null;
        try
        {
            var request = await JsonSerializer.DeserializeAsync<BridgeRequest>(Console.OpenStandardInput(), Json, cancellation.Token)
                ?? throw new ArgumentException("缺少 TeXeed 请求。");
            if (request.Stream) output = new BridgeOutput(Json);
            if (request.Stream && LostStreamHost()) throw new OperationCanceledException();
            await using var host = request.Stream && Environment.GetEnvironmentVariable("TEXEED_STREAM_HOST") != null
                ? new Timer(_ => { if (LostStreamHost()) cancellation.Cancel(); }, null, 1000, 1000)
                : null;
            response = new(true, await ExecuteAsync(request, output, cancellation.Token), null);
        }
        catch (OperationCanceledException)
        {
            response = new(false, null, "操作已取消。");
        }
        catch (Exception error) when (error is IOException or InvalidDataException or UnauthorizedAccessException or ArgumentException or JsonException or InvalidOperationException or NotSupportedException)
        {
            response = new(false, null, error.Message);
        }
        if (output is null) await JsonSerializer.SerializeAsync(Console.OpenStandardOutput(), response, Json);
        else await output.CompleteAsync(new { Event = "result", response.Ok, response.Result, response.Error });
    }

    private static async Task<object?> ExecuteAsync(BridgeRequest request, BridgeOutput? output, CancellationToken ct)
    {
        if (request.DirectoryIdentity != null)
            MacWorkspaceIdentity.Bind(Required(request.Root, "root"), request.DirectoryIdentity);
        // Serialize the disk read, comparison and replacement across Mac windows.
        // AI sends acquire their own notebook lock and dispatch file operations separately.
        using var mutation = request.Root is { } root && request.Command is BridgeCommand.Save
            or BridgeCommand.RenameProjectFile or BridgeCommand.SetProjectName or BridgeCommand.AiProjectCreate
            or BridgeCommand.Compile
            ? await MacAiProfiles.LockAsync(Path.Combine(AiStorage.Home, "directories",
                AiStorage.Hash(MacWorkspaceIdentity.DirectoryIdentity(root) ?? Path.GetFullPath(root)) + ".write-lock"), ct)
            : null;
        MacWorkspaceIdentity.Check();
        if (request.Command == BridgeCommand.Detect) return CompileService.DetectTools();
        if (request.Command == BridgeCommand.SourceMatches) return FindSourceMatches(request, ct);
        if (request.Command == BridgeCommand.Format) return new { text = LatexFormatter.Format(Required(request.Text, "text")) };
        if (request.Command == BridgeCommand.Markdown) return MarkdownPreview.Render(Required(request.Text, "text"));
        if (request.Command == BridgeCommand.MarkdownTableCell)
        {
            var source = Required(request.Text, "text");
            var value = Required(request.TableValue, "tableValue");
            return request.TableKind is null or "table"
                ? MarkdownPreview.EditCell(source, request.TableRow, request.TableColumn, value)
                : MarkdownPreview.EditText(source, request.TableKind, value);
        }
        if (request.Command == BridgeCommand.MarkdownLayout)
            return ReadMarkdownLayout(Required(request.Text, "text"));
        if (request.Command == BridgeCommand.AiProjectInspect) return await InspectAiProjectAsync(request, ct);
        if (request.Command == BridgeCommand.AiProjectRunShell)
            return await MacPowerShell.RunAsync(Required(request.Root, "root"), Required(request.ProjectShell, "projectShell"), ct);
        if (request.Command == BridgeCommand.AiProjectCreate)
            return await MacProjectToolSession.CreateSourceAsync(Required(request.Root, "root"), Required(request.Path, "path"),
                Required(request.Text, "text"), ct);
        if (request.Command is BridgeCommand.AiHistory or BridgeCommand.AiHistoryRename or BridgeCommand.AiHistoryDelete or BridgeCommand.AiRelations)
            return await ExecuteAiHistoryAsync(request, ct);
        if (request.Command == BridgeCommand.AiMathAssets) return await RenderAiMathAsync(Required(request.MathSpecs, "mathSpecs"), ct);
        if (request.Command is BridgeCommand.AiOAuthLogin or BridgeCommand.AiOAuthRefresh or BridgeCommand.AiOAuthRevoke)
            return await ExecuteAiOAuthAsync(request, output, ct);
        if (request.Command == BridgeCommand.PdfCropBands)
        {
            var path = Required(request.PdfPath, "pdfPath");
            return new { Pages = await PdfCropBands.ReadAsync(path, Required(request.Text, "text"), ct), Layouts = TexPageLayout.Read(path) };
        }
        if (request.Command == BridgeCommand.PageLayouts) return TexPageLayout.Read(Required(request.PdfPath, "pdfPath"));
        if (request.Command == BridgeCommand.ValidateProjectFileRename) return ValidateProjectFileRename(request);
        if (request.Command == BridgeCommand.RenameProjectFile) return await RenameProjectFileAsync(request, ct);
        if (request.Command == BridgeCommand.ProjectDocumentTitle)
            return new { DocumentTitle = TexProject.TitleFromSource(Required(request.Text, "text")) };
        if (request.Command is BridgeCommand.AiProfiles or BridgeCommand.AiConfigure or BridgeCommand.AiActivate or BridgeCommand.AiDeleteProfile
            or BridgeCommand.AiModels or BridgeCommand.AiCheckAgy or BridgeCommand.AiNotebook or BridgeCommand.AiPendingDocumentAnnotations or BridgeCommand.AiFocusConversation or BridgeCommand.AiDraft or BridgeCommand.AiNew
            or BridgeCommand.AiPreference or BridgeCommand.AiSend or BridgeCommand.AiQueue or BridgeCommand.AiDispatchQueued
            or BridgeCommand.AiTurnFold or BridgeCommand.AiHeadingFold or BridgeCommand.AiReadViewport or BridgeCommand.AiActivityRead or BridgeCommand.AiBranch or BridgeCommand.AiPermission
            or BridgeCommand.AiBookmarkAdd or BridgeCommand.AiBookmarkUpdate or BridgeCommand.AiEntriesSelectAll or BridgeCommand.AiEntriesClearDone
            or BridgeCommand.AiAnnotationAdd or BridgeCommand.AiAnnotationUpdate or BridgeCommand.AiAnnotationRemove or BridgeCommand.AiAnnotationDetail
            or BridgeCommand.AiAttachmentAdd or BridgeCommand.AiAttachmentSelect or BridgeCommand.AiAttachmentRemove or BridgeCommand.AiAttachmentThumbnails
            or BridgeCommand.AiFormUpdate or BridgeCommand.AiFormUnlock or BridgeCommand.AiFormConfirm or BridgeCommand.AiFormRetry or BridgeCommand.AiFormCancel
            or BridgeCommand.AiRevision or BridgeCommand.AiRevisionHistory or BridgeCommand.AiRevisionDraft or BridgeCommand.AiRevisionCommit
            or BridgeCommand.AiRevisionPropose or BridgeCommand.AiRevisionApply or BridgeCommand.AiRevisionReviewRelated or BridgeCommand.AiRevisionTarget or BridgeCommand.AiRevisionJoin
            or BridgeCommand.AiRevisionDelete or BridgeCommand.AiRevisionCancel or BridgeCommand.AiRevisionUndo
            or BridgeCommand.AiRevisionSend or BridgeCommand.AiRevisionFinish)
            return await ExecuteAiAsync(request, output, ct);

        var projectService = new ProjectService();
        if (request.Command == BridgeCommand.Read)
            return await projectService.ReadEditableFileAsync(Required(request.Root, "root"), Required(request.Path, "path"), ct);
        if (request.Command == BridgeCommand.ReadProjectFileSelection)
            return await projectService.ReadProjectFileSelectionAsync(Required(request.Root, "root"), Required(request.Path, "path"), ct);
        var mainPath = Required(request.MainPath, "mainPath");
        if (request.AiCompileEntry is not null && request.Command is BridgeCommand.Open or BridgeCommand.Compile)
        {
            var workspaceRoot = Required(request.Root, "root");
            var canonicalRoot = MacAiAttachments.ProjectRoot(workspaceRoot);
            var validated = MacProjectToolSession.ValidateCompileEntry(canonicalRoot, request.AiCompileEntry);
            mainPath = Path.Combine(workspaceRoot, validated.Relative);
        }
        var project = (await projectService.LoadAsync(mainPath, ct, request.Root)) with
        {
            IsolateEntryOutputs = request.IsolateEntryOutputs
        };
        MacWorkspaceIdentity.Check();
        if (request.Command == BridgeCommand.Open) MacWorkspaceIdentity.Index(project.Root);
        var settings = request.Settings ?? new AppSettings();
        var changeContents = request.Contents;
        var retained = request.RetainedPaths ?? [];
        return request.Command switch
        {
            BridgeCommand.Open => Snapshot(await KeepFilesAsync(projectService, project, retained, ct)),
            BridgeCommand.Save => Snapshot(await SaveAsync(projectService, project, Required(request.Changes, "changes"), retained, ct)),
            BridgeCommand.SetProjectName => await SetProjectNameAsync(projectService, project, Required(request.Text, "text")),
            BridgeCommand.Index => DocumentIndex(WithDrafts(await KeepFilesAsync(projectService, project, retained, ct), changeContents)),
            BridgeCommand.Search => LatexIndexer.Search(WithDrafts(await KeepFilesAsync(projectService, project, retained, ct), changeContents).Files, Required(request.Query, "query")),
            BridgeCommand.Compile => await CompileAsync(project, settings, ct),
            BridgeCommand.CachedPreview => await new CompileService().GetCachedPreviewAsync(project, settings, ct),
            BridgeCommand.Forward => await ForwardAsync(WithDrafts(project, changeContents), request, settings, ct),
            BridgeCommand.Inverse => await new SyncTexService().InverseAsync(project, Required(request.PdfPath, "pdfPath"), Required(request.Point, "point"), settings, ct),
            _ => throw new ArgumentException("未知的 TeXeed 请求。")
        };
    }

    private static T Required<T>(T? value, string field) where T : class => value ?? throw new ArgumentException($"缺少字段 {field}。");

    private static object Snapshot(TexProject project) => new
    {
        project.Root, DirectoryIdentity = MacWorkspaceIdentity.DirectoryIdentity(project.Root), project.MainPath, project.Name, project.ConfiguredName, project.DocumentTitle, project.IsMarkdown,
        project.IsolateEntryOutputs, project.Warnings, project.Files, Index = DocumentIndex(project)
    };

    private static async Task<object> SetProjectNameAsync(ProjectService service, TexProject project, string name)
    {
        var renamed = await service.SetNameAsync(project, name);
        return new { renamed.Name, renamed.ConfiguredName };
    }

    private static TexProject WithDrafts(TexProject project, Dictionary<string, string>? drafts) => drafts is null ? project : project with
    {
        Files = project.Files.Select(file => file.IsEditable && drafts.TryGetValue(file.Path, out var text) && text is not null
            ? file with { Content = text } : file).ToArray()
    };

    private static async Task<TexProject> KeepFilesAsync(ProjectService service, TexProject project, IEnumerable<string> paths, CancellationToken ct)
    {
        var files = project.Files.ToList();
        var known = files.Select(file => file.Path).ToHashSet(StringComparer.Ordinal);
        foreach (var path in paths)
        {
            ct.ThrowIfCancellationRequested();
            try
            {
                var fullPath = Path.GetFullPath(path, project.Root);
                if (known.Add(fullPath)) files.Add(await service.ReadEditableFileAsync(project.Root, fullPath, ct));
            }
            catch (Exception error) when (error is IOException or InvalidDataException or UnauthorizedAccessException or InvalidOperationException or ArgumentException)
            {
                // A retained tab may have been deleted or changed into a resource.
                // Any change sent with a save is checked separately below.
            }
        }
        return project with { Files = files };
    }

    private static async Task<TexProject> SaveAsync(ProjectService service, TexProject project, Dictionary<string, DraftChange> drafts,
        IEnumerable<string> retainedPaths, CancellationToken ct)
    {
        var knownFiles = project.Files.ToDictionary(file => file.Path, StringComparer.Ordinal);
        var detached = new List<ProjectFile>();
        var changes = new Dictionary<string, string>(StringComparer.Ordinal);
        foreach (var (path, change) in drafts)
        {
            var fullPath = Path.GetFullPath(path, project.Root);
            if (!knownFiles.TryGetValue(fullPath, out var file))
            {
                file = await service.ReadEditableFileAsync(project.Root, fullPath, ct);
                detached.Add(file);
            }
            if (!file.IsEditable)
                throw new UnauthorizedAccessException($"不允许写入尚未载入的文件或资源：{path}");
            if (change is null || change.Original != file.Content)
                throw new IOException($"文件已被其他程序修改。请先重新载入，避免覆盖更改：{file.RelativePath}");
            changes.Add(fullPath, Required(change.Content, "content"));
        }
        MacWorkspaceIdentity.Check();
        var saved = await service.SaveAsync(project with { Files = project.Files.Concat(detached).ToArray() }, changes, ct);
        return await KeepFilesAsync(service, saved, retainedPaths.Concat(changes.Keys), ct);
    }

    private static async Task<object> CompileAsync(TexProject project, AppSettings settings, CancellationToken ct)
    {
        if (project.IsMarkdown) throw new ArgumentException("请选择 LaTeX 文件进行排版。");
        var result = await new CompileService().CompileAsync(project, settings, ct);
        ct.ThrowIfCancellationRequested();
        return new
        {
            result.Success, result.PdfPath, result.Log, result.Diagnostics,
            DurationMilliseconds = result.Duration.TotalMilliseconds, result.Engine, result.SynctexAvailable, result.InputsCurrent
        };
    }

    private static Task<PdfLocation?> ForwardAsync(TexProject project, BridgeRequest request, AppSettings settings, CancellationToken ct)
    {
        var sync = new SyncTexService();
        var pdfPath = Required(request.PdfPath, "pdfPath");
        var source = Required(request.Source, "source");
        return request.Viewport
            ? sync.ForwardViewportAsync(project, pdfPath, source, settings, ct)
            : sync.ForwardAsync(project, pdfPath, source, settings, ct);
    }

    private enum BridgeCommand
    {
        Open, Read, ReadProjectFileSelection, Save, Index, Search, SourceMatches, Format, Markdown, MarkdownLayout, MarkdownTableCell, Detect, Compile, CachedPreview, PageLayouts, PdfCropBands, Forward, Inverse, AiMathAssets, AiProjectCreate, AiProjectInspect, AiProjectRunShell, ValidateProjectFileRename, RenameProjectFile, ProjectDocumentTitle, SetProjectName,
        AiProfiles, AiConfigure, AiActivate, AiDeleteProfile, AiModels, AiCheckAgy, AiOAuthLogin, AiOAuthRefresh, AiOAuthRevoke,
        AiNotebook, AiPendingDocumentAnnotations, AiFocusConversation, AiDraft, AiNew, AiPreference, AiSend, AiQueue, AiDispatchQueued, AiTurnFold, AiHeadingFold, AiReadViewport, AiActivityRead,
        AiBranch, AiPermission, AiBookmarkAdd, AiBookmarkUpdate, AiAnnotationAdd, AiAnnotationUpdate, AiAnnotationRemove, AiAnnotationDetail,
        AiEntriesSelectAll, AiEntriesClearDone,
        AiAttachmentAdd, AiAttachmentSelect, AiAttachmentRemove, AiAttachmentThumbnails,
        AiFormUpdate, AiFormUnlock, AiFormConfirm, AiFormRetry, AiFormCancel,
        AiRevision, AiRevisionHistory, AiRevisionDraft, AiRevisionCommit, AiRevisionPropose, AiRevisionApply, AiRevisionReviewRelated, AiRevisionTarget, AiRevisionJoin,
        AiRevisionDelete, AiRevisionCancel, AiRevisionUndo, AiRevisionSend, AiRevisionFinish,
        AiHistory, AiHistoryRename, AiHistoryDelete, AiRelations
    }
    private sealed record DraftChange(string Original, string Content);
    private sealed record ReadingViewport(string? TurnId, double Offset, double TurnOffset);
    private sealed record BridgeResponse(bool Ok, object? Result, string? Error);

    private sealed record BridgeRequest
    {
        public required BridgeCommand Command { get; init; }
        public string? MainPath { get; init; }
        public string? Root { get; init; }
        public string? DirectoryIdentity { get; init; }
        public string? ExpectedDraft { get; init; }
        public string? RecoverDraftId { get; init; }
        public Dictionary<string, string>? ExpectedEntries { get; init; }
        public string? Path { get; init; }
        public string[]? RetainedPaths { get; init; }
        public bool IsolateEntryOutputs { get; init; }
        public AppSettings? Settings { get; init; }
        public Dictionary<string, DraftChange>? Changes { get; init; }
        public Dictionary<string, string>? Contents { get; init; }
        public string? Query { get; init; }
        public string? Text { get; init; }
        public string? ActiveSource { get; init; }
        public SourceSearchOptions? SourceSearchOptions { get; init; }
        public string? SourceSearchReplacement { get; init; }
        public int? TableRow { get; init; }
        public int? TableColumn { get; init; }
        public string? TableValue { get; init; }
        public string? TableKind { get; init; }
        public MacMathSpec[]? MathSpecs { get; init; }
        public string? PdfPath { get; init; }
        public SourceLocation? Source { get; init; }
        public PdfLocation? Point { get; init; }
        public bool Viewport { get; init; }
        public MacAiProfile? AiProfile { get; init; }
        public string? ProfileId { get; init; }
        public string? Bearer { get; init; }
        public MacChatGptCredential? OAuthAccount { get; init; }
        public MacPowerShell.Request? ProjectShell { get; init; }
        public string? ConversationId { get; init; }
        public TurnFoldEdit[]? TurnFolds { get; init; }
        public HeadingFoldEdit[]? HeadingFolds { get; init; }
        public ReadingViewport? ReadingPosition { get; init; }
        public bool HistoryRecentOnly { get; init; }
        public string[]? HistoryIds { get; init; }
        public string[]? HistoryOpenIds { get; init; }
        public string? Model { get; init; }
        public Dictionary<string, long>? ModelContextWindows { get; init; }
        public string? ReasoningEffort { get; init; }
        public bool? ActivateProfile { get; init; }
        public bool? ReuseEmptyConversation { get; init; }
        public bool? SelectedBodyOnly { get; init; }
        public bool? PreserveActiveConversation { get; init; }
        public bool? InitializeConversationModel { get; init; }
        public bool? SyncActiveModelDefaults { get; init; }
        public string[]? ExcludedConversationIds { get; init; }
        public bool Stream { get; init; }
        public TeXeed.App.AI.AiPermission? Permission { get; init; }
        public MacAnswerSelection? AnswerSelection { get; init; }
        public MacAnnotation? Annotation { get; init; }
        public MacInlineReferenceDraft[]? ReferenceDrafts { get; init; }
        public string? ReferenceId { get; init; }
        public string? BookmarkId { get; init; }
        public string? BookmarkSort { get; init; }
        public MacBookmarkPosition? BookmarkPosition { get; init; }
        public bool? ReferenceSelected { get; init; }
        public MacAiAttachmentRequest[]? Attachments { get; init; }
        public string? AttachmentId { get; init; }
        public string? AttachmentItemId { get; init; }
        public bool? AttachmentSelected { get; init; }
        public bool CombineFileAttachments { get; init; }
        public bool SkipInvalidAttachmentFiles { get; init; }
        public string[]? AttachmentPreviewIds { get; init; }
        public MacFormEdit? FormEdit { get; init; }
        public string? TurnId { get; init; }
        public string? ActivityId { get; init; }
        public string? QueueAction { get; init; }
        public string? QueueItemId { get; init; }
        public int QueueMove { get; init; }
        public string? SteeringChannel { get; init; }
        public string? RevisionVersion { get; init; }
        public string? RevisionHistoryVersion { get; init; }
        public string? RevisionHistoryRow { get; init; }
        public JsonElement? RevisionChanges { get; init; }
        public JsonElement? RevisionBeforeStructure { get; init; }
        public string? RevisionUndoState { get; init; }
        public string? RevisionDraftFingerprint { get; init; }
        public bool RevisionApproved { get; init; }
        public bool RevisionRequireApproval { get; init; }
        public string? RevisionOperationId { get; init; }
        public string? RevisionTaskId { get; init; }
        public string[]? RevisionAnnotationIds { get; init; }
        public string? RevisionReceiptId { get; init; }
        public string? RevisionReceiptEndReason { get; init; }
        public MacRevisionApprovalNote[]? RevisionApprovalFeedback { get; init; }
        public MacRevisionDecisionNote[]? RevisionDecisionNotes { get; init; }
        public string? RevisionJoinRowId { get; init; }
        public bool RevisionJoinKeepRight { get; init; }
        public string[]? RevisionDeleteRowIds { get; init; }
        public string? ProjectToolMailbox { get; init; }
        public string? RevisionToolMailbox { get; init; }
        public string? AiCompileEntry { get; init; }
        public string? ProjectToolOperation { get; init; }
        public int ProjectToolDepth { get; init; }
        public int ProjectToolOffset { get; init; }
    }
}
