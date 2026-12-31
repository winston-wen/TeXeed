using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using TeXeed.App.Services;

namespace TeXeed.App.AI;

public sealed class AiConversation
{
    [JsonExtensionData] public Dictionary<string, JsonElement>? AdditionalData { get; set; }
    public string Id { get; set; } = Guid.NewGuid().ToString("N");
    public string Title { get; set; } = "新对话";
    public DateTimeOffset UpdatedAt { get; set; } = DateTimeOffset.UtcNow;
    public DateTimeOffset? LastSentAt { get; set; }
    [JsonIgnore] public DateTimeOffset? LastSend => DeferredBody is { } body ? body.Summary.LastSend : Turns.Select(t => (DateTimeOffset?)(t.SentAt ?? t.CreatedAt)).Append(LastSentAt).Max();
    [JsonIgnore] public string TabTitle
    {
        get
        {
            var elements = System.Globalization.StringInfo.GetTextElementEnumerator(Title);
            var text = new StringBuilder(); var count = 0;
            while (elements.MoveNext()) { if (count++ == 15) return text + "…"; text.Append(elements.GetTextElement()); }
            return text.ToString();
        }
    }
    public List<AiEntry> Entries { get; set; } = [];
    private List<AiTurn> _turns = [], _inheritedTurns = [];
    internal List<string> PendingRecovery { get; set; } = [];
    internal string? SourceDigest { get; set; }
    internal AiDeferredBody? DeferredBody { get; set; }
    internal IEnumerable<string> TurnIds => DeferredBody?.Summary.TurnIds ?? _turns.Select(t => t.Id);
    internal long SentPdfBytes => DeferredBody?.Summary.SentPdfBytes ?? _turns.Sum(t => t.SentAnnotations.Sum(e => e.PdfBlocks.Sum(b => (long)b.ImageBase64.Length)));
    public List<AiTurn> Turns { get { Materialize(); return _turns; } set => _turns = value; }
    internal void Materialize()
    {
        if (DeferredBody is not { } source) return;
        InstallBody(source.Read());
    }
    internal bool InstallBody(AiTurnBody body)
    {
        SourceDigest = body.SourceDigest;
        _turns = body.Turns;
        _inheritedTurns = body.InheritedTurns;
        DeferredBody = null;
        AiTurnCheckpoint.RecoverDeferred(this);
        return ReconcileSentAnnotations() | AiTurnInput.Restore(this);
    }
    internal void ReleaseBody(string project)
    {
        if (DeferredBody is not null) return;
        DeferredBody = new(AiStorage.NotebookPath(project), Id, DescribeBody());
        _turns = []; _inheritedTurns = [];
    }
    internal AiBodySummary DescribeBody() => DeferredBody?.Summary ?? new(
        Turns.Select(t => t.Id).ToArray(), Turns.Where(t => t.RevisionHistory is { Count: > 1 }).Select(t => t.Id).ToArray(), InheritedTurns.Count, LastSend, SentPdfBytes);
    internal async Task PrepareBodyAsync()
    {
        if (DeferredBody is not { } source) return;
        var body = await Task.Run(source.Read);
        if (ReferenceEquals(DeferredBody, source)) InstallBody(body);
    }
    internal AiConversation Header()
    {
        var header = (AiConversation)MemberwiseClone();
        header.DeferredBody = null;
        header._turns = []; header._inheritedTurns = [];
        return header;
    }
    public string Draft { get; set; } = "";
    public string? ParentConversationId { get; set; }
    public AiAnswerAnchor? BranchAnchor { get; set; }
    public string? BranchContextBefore { get; set; }
    public string? BranchContextAfter { get; set; }
    public List<AiTurn> InheritedTurns { get { Materialize(); return _inheritedTurns; } set => _inheritedTurns = value; }
    public AiPermission Permission { get; set; } = AiPermission.FullAccess;
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? SelectedModelId { get; set; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? SelectedReasoningEffort { get; set; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public bool ModelPreferenceExplicit { get; set; }
    public AiContextUsage? ContextUsage { get; set; }
    public AiContextMemory? ContextMemory { get; set; }
    public bool HeaderPinned { get; set; }
    public double ReadingOffset { get; set; }
    public string? ReadingTurnId { get; set; }
    public double ReadingTurnOffset { get; set; }
    internal AiReadingText? ReadingText { get; set; }
    public List<AiUserBookmark> Bookmarks { get; set; } = [];
    public string BookmarkSort { get; set; } = "document";
    public double? BookmarkBallX { get; set; }
    public double? BookmarkBallY { get; set; }
    [JsonIgnore] internal HashSet<string> ShellApprovals { get; } = [];

    internal static string CleanQuestion(string text) => Regex.Replace(text, @"(?m)^\[[a-fA-F0-9]{8}\]\s*", "");
    internal static string MakeTitle(string question)
    {
        var text = CleanQuestion(question).Replace('\r', ' ').Replace('\n', ' ').Trim();
        return text.Length == 0 ? "新对话" : string.Concat(text.EnumerateRunes().Take(20));
    }
    internal bool ReconcileSentAnnotations()
    {
        var changed = false;
        for (var i = 0; i < Turns.Count; i++)
        {
            var turn = Turns[i];
            if (turn.Prompt is not null || turn.SentAnnotations.Count > 0) continue;
            // Legacy turns embedded the complete submitted question. A matching
            // title alone must not consume a draft edited since that submission.
            var prompt = "\n" + turn.Question + "\n";
            var entries = Entries.Where(e => e.State is "已完成" or "提交中" or "未完成，可重试" or "上次提交未完成，可重试")
                .Where(e => new[] { e.DisplayTitle, e.Title }.Any(label => prompt.Contains("\n" + label + "：" + e.Question + "\n", StringComparison.Ordinal))).ToArray();
            if (entries.Length == 0) continue;
            foreach (var entry in entries)
                foreach (var label in new[] { entry.DisplayTitle, entry.Title })
                    prompt = prompt.Replace("\n" + label + "：" + entry.Question + "\n", "\n", StringComparison.Ordinal);
            Turns[i] = turn with { Prompt = prompt.Trim('\n'), SentAnnotations = entries.Select((e, n) => e.Snapshot(n + 1)).ToList() };
            changed = true;
        }
        if (Entries.Count == 0) return changed;
        IEnumerable<AiEntry> accepted = Turns.SelectMany(turn => turn.SentAnnotations);
        if (AdditionalData?.ContainsKey(AiFollowUpQueue.StorageKey) == true)
        {
            // A crash can occur after the queue is durable and before its composer cleanup is saved.
            try
            {
                var queue = AiFollowUpQueue.Load(this);
                accepted = accepted.Concat(queue.StoredAnnotations);
            }
            catch (InvalidDataException) { /* Preserve an unreadable queue for its own recovery UI. */ }
        }
        var sent = accepted.ToLookup(entry => entry.Id, StringComparer.Ordinal);
        foreach (var entry in Entries.ToArray())
        {
            foreach (var snapshot in sent[entry.Id])
            {
                var parts = AiAnnotationSubmission.AcceptedParts(entry, snapshot);
                if (AiAnnotationSubmission.Consume(this, entry, parts.Reference, parts.Attachment)) changed = true;
                if (!Entries.Contains(entry)) break;
            }
        }
        return changed;
    }
    internal AiConversation Snapshot() => new()
    {
        SourceDigest = SourceDigest, ReadingText = ReadingText,
        Id = Id, Title = Title, UpdatedAt = UpdatedAt, LastSentAt = LastSentAt, Draft = Draft, HeaderPinned = HeaderPinned, ReadingOffset = ReadingOffset, ReadingTurnId = ReadingTurnId, ReadingTurnOffset = ReadingTurnOffset, BookmarkBallX = BookmarkBallX, BookmarkBallY = BookmarkBallY, BookmarkSort = BookmarkSort, Bookmarks = Bookmarks.Select(b => b with { FoldKeys = [.. b.FoldKeys] }).ToList(), Turns = _turns.Select(t => t.Snapshot()).ToList(), DeferredBody = DeferredBody, PendingRecovery = [.. PendingRecovery], Permission = Permission, ContextUsage = ContextUsage, ContextMemory = ContextMemory,
        Entries = Entries.Select(e => e.Snapshot()).ToList(), ParentConversationId = ParentConversationId, BranchAnchor = BranchAnchor, BranchContextBefore = BranchContextBefore, BranchContextAfter = BranchContextAfter,
        SelectedModelId = SelectedModelId, SelectedReasoningEffort = SelectedReasoningEffort, ModelPreferenceExplicit = ModelPreferenceExplicit,
        InheritedTurns = _inheritedTurns.Select(t => t.Snapshot()).ToList(), AdditionalData = AdditionalData is null ? null : new(AdditionalData)
    };
}

public sealed class AiNotebook
{
    [JsonExtensionData] public Dictionary<string, JsonElement>? AdditionalData { get; set; }
    internal bool RequiresSave { get; set; }
    internal string? StorageRevision { get; set; }
    public List<AiConversation> Conversations { get; set; } = [];
    public string ActiveConversationId { get; set; } = "";
    [JsonIgnore] public AiConversation Active
    {
        get
        {
            var active = Conversations.FirstOrDefault(c => c.Id == ActiveConversationId) ?? Conversations.FirstOrDefault();
            if (active is null) active = NewConversation();
            ActiveConversationId = active.Id;
            return active;
        }
    }
    [JsonIgnore] public List<AiEntry> Entries { get => Active.Entries; set => Active.Entries = value; }
    [JsonIgnore] public List<AiTurn> Turns { get => Active.Turns; set => Active.Turns = value; }
    [JsonIgnore] public string Draft { get => Active.Draft; set => Active.Draft = value; }

    private static bool HasEmptyNewConversationContent(AiConversation c) =>
        c.PendingRecovery.Count == 0 && c.Title == "新对话" && c.Draft is { Length: 0 } && (c.DeferredBody?.Summary.TurnIds.Length ?? c.Turns.Count) == 0 && c.Entries is { Count: 0 } &&
        c.Bookmarks is { Count: 0 } && c.LastSentAt is null && c.ParentConversationId is null && c.BranchAnchor is null &&
        c.BranchContextBefore is null && c.BranchContextAfter is null && (c.DeferredBody?.Summary.InheritedCount ?? c.InheritedTurns.Count) == 0 &&
        c.ContextUsage is null && c.ContextMemory is null && !c.HeaderPinned && c.ReadingOffset == 0 &&
        c.ReadingTurnId is null && c.ReadingTurnOffset == 0 && c.BookmarkBallX is null && c.BookmarkBallY is null &&
        c.BookmarkSort == "document" && c.Permission == AiPermission.FullAccess && !c.ModelPreferenceExplicit && c.ShellApprovals.Count == 0 &&
        (c.AdditionalData is null || c.AdditionalData.Count == 0);

    internal bool IsEmptyNewConversation(AiConversation c) => HasEmptyNewConversationContent(c) &&
        !Conversations.Any(other => other.ParentConversationId == c.Id);

    internal IReadOnlyList<AiConversation> EmptyNewConversations()
    {
        var parents = Conversations.Select(c => c.ParentConversationId).Where(id => id is not null).ToHashSet();
        return Conversations.Where(c => HasEmptyNewConversationContent(c) && !parents.Contains(c.Id)).ToArray();
    }

    internal bool PruneEmptyNewConversations()
    {
        var empty = EmptyNewConversations();
        if (empty.Count <= 1) return false;
        var keep = empty.FirstOrDefault(c => c.Id == ActiveConversationId) ?? empty[0];
        var remove = empty.Where(c => c != keep).ToHashSet();
        return Conversations.RemoveAll(remove.Contains) > 0;
    }

    internal AiConversation NewConversation()
    {
        var conversation = new AiConversation();
        Conversations.Add(conversation);
        ActiveConversationId = conversation.Id;
        return conversation;
    }
    internal bool RemoveConversation(string id)
    {
        if (Conversations.RemoveAll(c => c.Id == id) == 0) return false;
        _ = Active;
        return true;
    }
    internal AiNotebook Snapshot() => new()
    { StorageRevision = StorageRevision, ActiveConversationId = Active.Id, Conversations = Conversations.Select(c => c.Snapshot()).ToList(), AdditionalData = AdditionalData is null ? null : new(AdditionalData) };
}
internal static partial class AiStorage
{
    internal static string Home => Path.Combine(Environment.GetEnvironmentVariable("TEXEED_HOME") ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "TeXeed"), "ai");
    internal static string Hash(string text) => Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(text)));
    internal static string LegacyPath(string project) => Path.Combine(Home, "projects", ProjectIdentity.StorageId(project) + ".json");
    private static AiNotebook LoadLegacy(string project, string path)
    {
        var text = AtomicFile.ReadTextIfPresent(path);
        if (text is null) return Restore(new AiNotebook());
        var json = JsonNode.Parse(text)?.AsObject();
        if (json?.ContainsKey(nameof(AiNotebook.Conversations)) == true)
        {
            var book = json.Deserialize<AiNotebook>() ?? new();
            _ = book.Active;
            return Restore(book);
        }
        // Version 0.3.0/0.3.1 stored a single flat conversation. Preserve it in the new history.
        var previous = JsonSerializer.Deserialize<AiConversation>(text) ?? new();
        if (previous.Turns.Count > 0) previous.Title = AiConversation.MakeTitle(previous.Turns[0].Question);
        var migrated = new AiNotebook { Conversations = [previous], ActiveConversationId = previous.Id };
        return Restore(migrated);

        AiNotebook Restore(AiNotebook book)
        {
            AiTurnCheckpoint.Recover(project, book);
            foreach (var conversation in book.Conversations)
            {
                if (conversation.ReconcileSentAnnotations()) book.RequiresSave = true;
                if (AiTurnInput.Restore(conversation)) book.RequiresSave = true;
            }
            return book;
        }
    }
}
