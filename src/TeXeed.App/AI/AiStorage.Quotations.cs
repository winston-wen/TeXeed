using System.Text.Json;
using TeXeed.App.Controls;

namespace TeXeed.App.AI;

internal static partial class AiStorage
{
    // Cross-conversation quotations carry their own excerpt. The catalog stores their comparison
    // inputs separately from the headers so opening the project only needs the final badge lookup.
    private sealed record Quotation(string Owner, string Citing, string Entry, string? Source, int Ordinal, AiAnswerAnchor Anchor, string? Link);

    internal static bool HasChangedQuotation(string project, string owner, string? citing, string entry)
    {
        using var db = new AiNotebookDatabase(NotebookPath(project));
        return db.Read("SELECT 'yes' FROM changed_quotes WHERE owner=? AND citing=? AND entry=?", owner, citing ?? "", entry) is not null;
    }

    private static void UpdateQuotations(AiNotebookDatabase db, AiNotebook book, HashSet<string> changed)
    {
        var previous = db.Read("SELECT value FROM catalog WHERE id=2");
        var claims = previous is null ? [] : JsonSerializer.Deserialize<List<Quotation>>(previous)!;
        var existing = book.Conversations.Select(c => c.Id).ToHashSet();
        var old = claims.ToLookup(q => (q.Owner, q.Citing, q.Entry));
        claims.RemoveAll(q => changed.Contains(q.Owner) || !existing.Contains(q.Owner));
        foreach (var c in book.Conversations.Where(c => changed.Contains(c.Id)))
        {
            foreach (var turn in c.Turns)
                for (var i = 0; i < turn.SentAnnotations.Count; i++)
                {
                    var entry = turn.SentAnnotations[i];
                    if (entry.AnswerAnchor is not { } anchor) continue;
                    var hasSource = AiSessionExcerptReferences.TryRead(entry, out var reference);
                    if (!hasSource && entry.AdditionalData?.ContainsKey(AiSessionExcerptReferences.MetadataKey) == true) continue;
                    if (hasSource && reference!.SourceConversationId == c.Id) continue;
                    claims.Add(new(c.Id, turn.Id, entry.Id, reference?.SourceConversationId, i, anchor with { PreviewImageUri = null },
                        AiSessionExcerptReferences.IsBranchOrigin(c, entry) ? c.Id : null));
                }
        }
        var json = JsonSerializer.Serialize(claims);
        if (previous != json && (previous is not null || claims.Count > 0))
            db.Execute("INSERT OR REPLACE INTO catalog VALUES(2,?)", json);
        var currentKeys = claims.Select(q => (q.Owner, q.Citing, q.Entry)).ToHashSet();
        foreach (var obsolete in old.Where(group => !currentKeys.Contains(group.Key)))
            db.Execute("DELETE FROM changed_quotes WHERE owner=? AND citing=? AND entry=?", obsolete.Key.Owner, obsolete.Key.Citing, obsolete.Key.Entry);
        foreach (var claim in claims)
        {
            var prior = old[(claim.Owner, claim.Citing, claim.Entry)].FirstOrDefault();
            if (claim.Source is { } sourceId && existing.Contains(sourceId) && !changed.Contains(sourceId) && prior is not null &&
                (!changed.Contains(claim.Owner) || prior.Source == sourceId && prior.Link == claim.Link &&
                    prior.Anchor.CapturedRevisionId == claim.Anchor.CapturedRevisionId && AiAnswerAnchor.SamePayload(prior.Anchor, claim.Anchor)))
                continue;
            var candidates = book.Conversations.Where(c => (claim.Source is null || c.Id == claim.Source) && c.TurnIds.Contains(claim.Anchor.TurnId)).ToArray();
            db.Execute("DELETE FROM changed_quotes WHERE owner=? AND citing=? AND entry=?", claim.Owner, claim.Citing, claim.Entry);
            if (!candidates.Any(c => c.DeferredBody is null || c.DeferredBody.Summary.RevisedTurnIds.Contains(claim.Anchor.TurnId))) continue;
            // The write transaction can already hold an exclusive lock after a large update.
            // Read closed sources on this connection without installing them in the tab cache.
            var turns = candidates.SelectMany(c => (c.DeferredBody?.ReadInTransaction(db).Turns ?? c.Turns)
                .Where(t => t.Id == claim.Anchor.TurnId && (t.Segments.Count == 0 ? t.Id + "-answer" == claim.Anchor.SegmentId :
                    t.Segments.Any(s => s.Id == claim.Anchor.SegmentId && s.Id != "request" && !s.IsTransientStatus)))).Take(2).ToArray();
            if (turns.Length == 1 && AiPanel.ChangedQuotation(turns[0], claim.Anchor, candidates.Length == 1 && candidates[0].Id == claim.Owner ? $"turn:{claim.Citing}:{claim.Ordinal}" : claim.Link, out _).Length > 0)
                db.Execute("INSERT OR IGNORE INTO changed_quotes VALUES(?,?,?)", claim.Owner, claim.Citing, claim.Entry);
        }
    }
}
