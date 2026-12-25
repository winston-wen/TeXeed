using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using TeXeed.App.Services;

namespace TeXeed.App.AI;

public sealed record AiSourceBlock(string File, int StartLine, int EndLine, int Offset, string Text, string Revision);
public sealed record AiPdfBlock(int Page, double X, double Y, double Width, double Height, string ImageBase64)
{
    public double? PointX { get; init; }
    public double? PointY { get; init; }
}
public sealed record AiPastedImage(string ImageBase64);
public sealed record AiAttachedFile(string Name, string MimeType, string Base64)
{
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? FolderPath { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? ReferenceKind { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? ReferencePath { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? BlobId { get; init; }
}
public sealed record AiAttachmentItem(string DisplayPath, bool IsFolder, IReadOnlyList<AiAttachedFile> Files)
{
    public string DisplayStem => IsFolder ? DisplayPath[..^1] : DisplayPath;
    public string DisplayTerminator => IsFolder ? DisplayPath[^1..] : "";
    private int LastSeparator => DisplayStem.LastIndexOfAny(['/', '\\']);
    [JsonIgnore] public string DisplayPrefix
    {
        get
        {
            var previous = LastSeparator;
            return previous >= 0 ? DisplayPath[..previous] : IsFolder ? "" : DisplayPath;
        }
    }
    [JsonIgnore] public string DisplayMiddleSeparator
    {
        get
        {
            var previous = LastSeparator;
            return previous >= 0 ? DisplayPath[previous..(previous + 1)] : "";
        }
    }
    [JsonIgnore] public string DisplayTail => IsFolder || LastSeparator >= 0 ? DisplayPath[(DisplayPrefix.Length + DisplayMiddleSeparator.Length)..] : "";
    [JsonIgnore] public string DisplayLeaf => IsFolder ? DisplayTail[..^1] : DisplayTail;
}
public sealed record AiSelectionPart(string Kind, string Text)
{
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public bool? Display { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? CopyTex { get; init; }
}
public sealed record AiAnswerAnchor(string TurnId, string SegmentId, int Offset, int Length, string Quote, string Revision)
{
    // Semantic text offset survives responsive columns changing the FlowDocument structure.
    public int TextOffset { get; init; } = -1;
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? CapturedRevisionId { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? PreviewKind { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? PreviewSource { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? PreviewImageUri { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? PreviewTableMarkdown { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public List<AiSelectionPart>? PreviewParts { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? PreviewNumber { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? PreviewBefore { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? PreviewAfter { get; init; }

    internal static bool SamePayload(AiAnswerAnchor? left, AiAnswerAnchor? right) =>
        ReferenceEquals(left, right) || left is not null && right is not null &&
        left.TurnId == right.TurnId && left.SegmentId == right.SegmentId && left.Offset == right.Offset && left.Length == right.Length &&
        left.Quote == right.Quote && left.Revision == right.Revision && left.TextOffset == right.TextOffset &&
        left.PreviewKind == right.PreviewKind && left.PreviewSource == right.PreviewSource && left.PreviewImageUri == right.PreviewImageUri &&
        left.PreviewTableMarkdown == right.PreviewTableMarkdown && left.PreviewNumber == right.PreviewNumber &&
        left.PreviewBefore == right.PreviewBefore && left.PreviewAfter == right.PreviewAfter &&
        (left.PreviewParts is null ? right.PreviewParts is null : right.PreviewParts is not null && left.PreviewParts.SequenceEqual(right.PreviewParts));
}

public sealed record AiUserBookmark
{
    public string Id { get; init; } = Guid.NewGuid().ToString("N");
    public string Label { get; init; } = "";
    public AiAnswerAnchor? Anchor { get; init; }
    public List<string> FoldKeys { get; init; } = [];
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? ContextBefore { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? ContextAfter { get; init; }
}

public sealed class AiEntry : System.ComponentModel.INotifyPropertyChanged, IJsonOnDeserializing, IJsonOnDeserialized
{
    internal const string MentionTokenKey = "__texeed_mention_token_v1";
    [JsonIgnore] public Dictionary<string, JsonElement>? AdditionalData { get; set; }
    private bool _readingJson;
    [JsonExtensionData] public Dictionary<string, JsonElement>? SerializationExtensions
    {
        get => _readingJson ? AdditionalData : AiAttachmentMetadataCompatibility.Prepare(Files, AdditionalData);
        set => AdditionalData = value;
    }
    void IJsonOnDeserializing.OnDeserializing() => _readingJson = true;
    void IJsonOnDeserialized.OnDeserialized() { _readingJson = false; AiAttachmentMetadataCompatibility.Restore(this); }
    [JsonIgnore] internal bool HasUnresolvedAttachmentMetadata => AdditionalData?.ContainsKey(AiAttachmentMetadataCompatibility.Key) == true;
    public string Id { get; set; } = Guid.NewGuid().ToString("N");
    public string Title { get; set; } = "问题";
    private string _question = "";
    public string Question { get => _question; set { if (_question == value) return; _question = value; PropertyChanged?.Invoke(this, new(nameof(Question))); } }
    public event System.ComponentModel.PropertyChangedEventHandler? PropertyChanged;
    public int Number { get; set; }
    public AiAnswerAnchor? AnswerAnchor { get; set; }
    [JsonIgnore] public string DisplayTitle => Number > 0 ? $"#{Number} · {Title}" : Title;
    private bool _selected = true;
    public bool Selected { get => _selected; set { if (_selected == value) return; _selected = value; PropertyChanged?.Invoke(this, new(nameof(Selected))); } }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public bool? ReferenceSelection { get; set; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public bool? AttachmentSelection { get; set; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public bool? SentReferencePart { get; set; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public bool? SentAttachmentPart { get; set; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? EntryKind { get; set; }
    [JsonIgnore] public bool ReferenceSelected { get => ReferenceSelection ?? Selected; set { ReferenceSelection = value; PropertyChanged?.Invoke(this, new(nameof(ReferenceSelected))); } }
    [JsonIgnore] public bool AttachmentSelected { get => AttachmentSelection ?? Selected; set { AttachmentSelection = value; PropertyChanged?.Invoke(this, new(nameof(AttachmentSelected))); } }
    public string State { get; set; } = "待提交";
    public List<AiSourceBlock> Sources { get; set; } = [];
    public List<AiPdfBlock> PdfBlocks { get; set; } = [];
    public System.Collections.ObjectModel.ObservableCollection<AiPastedImage> Images { get; set; } = [];
    public List<AiAttachedFile> Files { get; set; } = [];
    [JsonIgnore] public bool HasAttachmentImages => Images.Count > 0 && (EntryKind == "attachment" ||
        EntryKind is null && Title == "粘贴的图片" && AnswerAnchor is null && Sources.Count == 0 && PdfBlocks.Count == 0);
    [JsonIgnore] public bool HasAttachments => Files.Count > 0 || HasAttachmentImages;
    [JsonIgnore] public bool HasReference => AnswerAnchor is not null || Sources.Count > 0 || PdfBlocks.Count > 0 ||
        EntryKind != "attachment" && (!HasAttachments || !string.IsNullOrWhiteSpace(Question));
    [JsonIgnore] public bool CanRemoveReference => !AiSessionExcerptReferences.IsProtected(this);
    [JsonIgnore] public string AttachmentFormOrigin => AiFormAttachmentOrigins.Display(this);
    [JsonIgnore] public IReadOnlyList<AiAttachmentItem> AttachmentItems
    {
        get
        {
            var items = new List<AiAttachmentItem>();
            var groups = new Dictionary<string, List<AiAttachedFile>>(StringComparer.OrdinalIgnoreCase);
            foreach (var file in Files)
            {
                var folder = file.FolderPath;
                if (string.IsNullOrWhiteSpace(folder) && file.ReferenceKind != "file")
                {
                    // Earlier versions saved directory attachments as relative paths.
                    var slash = file.Name.IndexOfAny(['/', '\\']);
                    if (slash > 0 && !Path.IsPathRooted(file.Name)) folder = file.Name[..(slash + 1)];
                }
                if (string.IsNullOrWhiteSpace(folder)) { items.Add(new(file.Name, false, [file])); continue; }
                folder = folder.TrimEnd('/', '\\') + (folder.Contains('\\') ? "\\" : "/");
                if (!groups.TryGetValue(folder, out var files))
                {
                    groups.Add(folder, files = []);
                    items.Add(new(folder, true, files));
                }
                files.Add(file);
            }
            return items;
        }
    }
    public string PdfRevision { get; set; } = "";
    public AiEntry Snapshot(int? number = null) => new() { Id = Id, Number = number ?? Number, Title = Title, Question = Question, Selected = Selected, ReferenceSelection = ReferenceSelection, AttachmentSelection = AttachmentSelection, SentReferencePart = SentReferencePart, SentAttachmentPart = SentAttachmentPart, EntryKind = EntryKind, State = State, AnswerAnchor = AnswerAnchor is { PreviewParts: { } parts } anchor ? anchor with { PreviewParts = [.. parts] } : AnswerAnchor, Sources = [.. Sources], PdfBlocks = [.. PdfBlocks], Images = new(Images), Files = [.. Files], PdfRevision = PdfRevision, IsPoint = IsPoint, AdditionalData = AdditionalData is null ? null : new(AdditionalData) };
    public bool IsPoint { get; set; }
}
public sealed record AiTurn(string Question, string Answer)
{
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? ActiveSource { get; init; }
    // WPF keys its virtualized size cache by item. Draft and fold changes must preserve that key.
    public override int GetHashCode() => Id?.GetHashCode(StringComparison.Ordinal) ?? 0;
    [JsonExtensionData] public Dictionary<string, JsonElement>? AdditionalData { get; set; }
    public string Id { get; init; } = Guid.NewGuid().ToString("N");
    public DateTimeOffset CreatedAt { get; init; } = DateTimeOffset.UtcNow;
    public DateTimeOffset? SentAt { get; init; }
    public DateTimeOffset? AnsweredAt { get; init; }
    public DateTimeOffset? EndedAt { get; init; }
    public bool? Incomplete { get; init; }
    public string? EndReason { get; init; }
    public string? Prompt { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? ConnectionProfileId { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string[]? PendingInputSegmentIds { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? InputAttemptId { get; init; }
    public AiInputReply[] InputReplies { get; init; } = [];
    [JsonIgnore] public bool IsWaitingForInput => EndReason == "input";
    [JsonIgnore] internal bool CanReviseAnswer => !IsIncomplete && !IsWaitingForInput;
    [JsonIgnore] public bool CanRetryInputReply => IsIncomplete && InputReplies.Length > 0;
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public AiRevisionRequest? RevisionRequest { get; init; }
    public List<AiEntry> SentAnnotations { get; init; } = [];
    [JsonIgnore] internal IEnumerable<AiEntry> ContextEntries => InputReplies.Length == 0 ? SentAnnotations : SentAnnotations.Concat(InputReplies.SelectMany(r => r.Files));
    public bool Collapsed { get; set; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? FoldGroup { get; set; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public Dictionary<string, string>? EquationReferenceTurns { get; set; }
    // A pre-existing numerical reference may follow a different displayed number after an insertion.
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public Dictionary<string, string>? EquationReferenceAliases { get; set; }
    public Dictionary<string, bool> CollapsedSections { get; init; } = [];
    public string Model { get; init; } = "";
    public string ReasoningEffort { get; init; } = "";
    public List<AiSegment> Segments { get; init; } = [];
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public List<AiTurnRevision>? RevisionHistory { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public AiRevisionDraft? UserRevisionDraft { get; set; }
    internal AiTurn Snapshot() => this with
    {
        InputReplies = InputReplies.Select(r => r with { SegmentIds = [.. r.SegmentIds], Values = new(r.Values),
            Attachments = r.Attachments?.ToDictionary(p => p.Key, p => p.Value.ToArray()), Files = r.Files.Select(e => e.Snapshot()).ToList() }).ToArray(),
        SentAnnotations = SentAnnotations.Select(entry => entry.Snapshot()).ToList(),
        Segments = Segments.Select(segment => segment.Snapshot()).ToList(),
        CollapsedSections = new(CollapsedSections),
        EquationReferenceTurns = EquationReferenceTurns is null ? null : new(EquationReferenceTurns),
        EquationReferenceAliases = EquationReferenceAliases is null ? null : new(EquationReferenceAliases),
        RevisionHistory = RevisionHistory?.Select(revision => revision with
            { Rows = AiRevisionText.Clone(revision.Rows), Sources = new(revision.Sources),
              EquationPreviews = revision.EquationPreviews is null ? null : new(revision.EquationPreviews) }).ToList(),
        UserRevisionDraft = UserRevisionDraft is { } draft ? draft with { Rows = AiRevisionText.Clone(draft.Rows) } : null
    };
    [JsonIgnore] public IReadOnlyList<AiSegment> DisplaySegments
    {
        get
        {
            var segments = Segments.Count > 0 ? Segments.Where(s => s.Id != "request" && !s.IsTransientStatus).Select(s =>
            {
                if (SentAt is not null) return s;
                var legacy = s.Snapshot(); legacy.CreatedAt = legacy.CreatedAt.ToLocalTime(); return legacy;
            }).ToList() : [new AiSegment { Id = Id + "-answer", Kind = "final", Text = DisplayAnswer, CreatedAt = CreatedAt.ToLocalTime() }];
            foreach (var segment in segments) segment.ReferenceTime = SentAt ?? CreatedAt.ToLocalTime();
            return segments;
        }
    }
    [JsonIgnore] public string DisplayQuestion => AiConversation.CleanQuestion(Question);
    [JsonIgnore] public string DisplayAnswer => string.IsNullOrWhiteSpace(Answer) && RevisionHistory is not { Count: > 0 } ? "此旧记录未保存回答，可删除或重新提问。" : Answer;
    [JsonIgnore] public string DisplayTime => AiTimestamp.Full(SentAt ?? CreatedAt.ToLocalTime());
    [JsonIgnore] public string SentTime => DisplayTime + " 发送";
    [JsonIgnore] public bool IsIncomplete => Incomplete ?? (AnsweredAt is null && (string.IsNullOrWhiteSpace(Answer) || Answer.StartsWith("[本轮未完成]") || FailureSegment is not null));
    private AiSegment? FailureSegment => Segments.LastOrDefault(s => s.Kind == "activity" && (s.Id == "failure" || s.Text.StartsWith("已停止。") || s.Text.StartsWith("本轮未完成：")));
    [JsonIgnore] public string AnswerTime
    {
        get
        {
            if (IsWaitingForInput) return "等待你确认答案";
            if (EndReason == "input-resuming") return "AI 正在继续本轮";
            if (EndReason == "user" && !IsIncomplete && EndedAt is { } ended)
                return AiTimestamp.Full(ended) + " 用户结束本轮";
            var end = IsIncomplete ? EndedAt ?? FailureSegment?.CreatedAt : AnsweredAt;
            var stoppedByUser = EndReason == "user" || EndReason is null && FailureSegment?.Text.StartsWith("已停止。") == true;
            var status = IsIncomplete ? stoppedByUser ? "用户中止" : "程序中止" : "答复";
            return (end is { } time ? AiTimestamp.Full(time) : "未记录") + " " + status;
        }
    }
}

public sealed record AiContextMemory(string Summary, string[] TurnIds, string Fingerprint);
