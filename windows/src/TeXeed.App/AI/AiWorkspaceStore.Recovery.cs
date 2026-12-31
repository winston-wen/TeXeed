using System.IO;
using System.Text.Json;
using TeXeed.App.Services;

namespace TeXeed.App.AI;

internal sealed partial class AiWorkspaceStore
{
    // Keep a copy of headers only. A closed conversation must stay lazy.
    private static Dictionary<string, AiConversation> SavedHeaders(AiNotebook snapshot) =>
        snapshot.Conversations.ToDictionary(c => c.Id, c => c.Header());

    private Dictionary<string, AiConversation> _saved = book.Conversations.ToDictionary(c => c.Id, c => c.Header().Snapshot());
    private readonly Dictionary<string, string> _recovered = new();

    private static string Metadata(AiConversation c)
    {
        var header = c.Header();
        header.UpdatedAt = default;
        header.Draft = "";
        header.Entries = [];
        header.ReadingOffset = header.ReadingTurnOffset = 0;
        header.ReadingTurnId = null;
        if (!header.ModelPreferenceExplicit) header.SelectedModelId = header.SelectedReasoningEffort = null;
        return JsonSerializer.Serialize(header);
    }

    internal async Task<int> RecoverDraftsAsync()
    {
        if (!ProjectIdentity.IsWorkspace(Project)) throw new AiRevisionConflict();
        await _gate.WaitAsync();
        try
        {
            var snapshot = Book.Snapshot();
            return await Task.Run(() => RecoverDrafts(snapshot));
        }
        finally { _gate.Release(); }
    }

    private int RecoverDrafts(AiNotebook local)
    {
        if (_saved.Keys.Except(local.Conversations.Select(c => c.Id)).Any()) throw new AiRevisionConflict();
        var latest = AiStorage.Load(Project, lazy: true);
        var added = new Dictionary<string, string>();
        foreach (var c in local.Conversations)
        {
            var known = _saved.TryGetValue(c.Id, out var before);
            before ??= new AiConversation { Id = c.Id };
            if (Metadata(c) != Metadata(before) || c.PendingRecovery.Count != 0) throw new AiRevisionConflict();
            if (c.DeferredBody is null)
            {
                var digest = before.SourceDigest ?? c.SourceDigest;
                if (digest is null ? c.Turns.Count + c.InheritedTurns.Count != 0 :
                    AiStorage.Hash(JsonSerializer.Serialize(new AiTurnBody(c.Turns, c.InheritedTurns))) != digest)
                    throw new AiRevisionConflict();
            }
            var entries = JsonSerializer.Serialize(c.Entries);
            bool Matches(AiConversation other) => other.Draft == c.Draft && JsonSerializer.Serialize(other.Entries) == entries;
            if ((known && Matches(before)) || c.Draft.Length == 0 && c.Entries.Count == 0 ||
                latest.Conversations.Any(other => other.Id == c.Id && Matches(other))) continue;
            if (c.Entries.Any(e => !e.CanRemoveReference || e.AttachmentFormOrigin.Length != 0 ||
                e.State != "待提交" || e.SentReferencePart.HasValue || e.SentAttachmentPart.HasValue ||
                e.HasUnresolvedAttachmentMetadata)) throw new AiRevisionConflict();

            var key = AiStorage.Hash(JsonSerializer.Serialize(new { c.Id, c.Draft, c.Entries }));
            if (_recovered.TryGetValue(key, out var existing) && latest.Conversations.Any(item => item.Id == existing)) continue;
            var copy = new AiConversation
            {
                Title = "草稿副本 · " + c.Title, Draft = c.Draft, Permission = AiPermission.ReadOnly,
                Entries = c.Entries.Select(e =>
                {
                    var item = e.Snapshot();
                    item.Id = Guid.NewGuid().ToString("N");
                    item.Selected = item.ReferenceSelected = item.AttachmentSelected = false;
                    return item;
                }).ToList()
            };
            latest.Conversations.Add(copy);
            added[key] = copy.Id;
        }
        if (added.Count > 0)
        {
            AiStorage.Save(Project, latest);
            foreach (var pair in added) _recovered[pair.Key] = pair.Value;
        }
        return added.Count;
    }
}
