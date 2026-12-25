using System.Text.Json;
using System.Text.Json.Serialization;
using System.IO;
using TeXeed.App.AI;

internal static partial class Program
{
    private sealed class LegacyConversation
    {
        public string Id { get; set; } = "";
        public string Draft { get; set; } = "";
        [JsonExtensionData] public Dictionary<string, JsonElement>? AdditionalData { get; set; }
    }

    private static void CheckAiFollowUpQueue()
    {
        static void Assert(bool value, string message) { if (!value) throw new Exception(message); }
        var conversation = new AiConversation { Draft = "keep draft" };
        conversation.AdditionalData = new() { ["other-version-data"] = JsonSerializer.SerializeToElement("preserve") };
        var entry = new AiEntry { Title = "reference", Question = "original", Files = [new("file.tex", "text/plain", "data")] };
        var queue = AiFollowUpQueue.Load(conversation);
        var first = queue.Enqueue("queue", "first", [entry]);
        entry.Question = "changed";
        entry.Files.Clear();
        var second = queue.Enqueue("queue", "second", []);
        Assert(queue.Items[0].Entries[0].Question == "original" && queue.Items[0].Entries[0].Files.Count == 1, "Queued references must be snapshots");
        queue.Store(conversation);
        Assert(conversation.Draft == "keep draft" && conversation.AdditionalData!.ContainsKey("other-version-data"), "Storing must preserve draft and extensions");
        var legacy = JsonSerializer.Deserialize<LegacyConversation>(JsonSerializer.Serialize(conversation))!;
        var restored = JsonSerializer.Deserialize<AiConversation>(JsonSerializer.Serialize(legacy))!;
        queue = AiFollowUpQueue.Load(restored);
        Assert(queue.Items.Count == 2 && queue.Items[0].Id == first.Id && restored.Draft == "keep draft", "Older round trip lost queued messages");
        Assert(queue.Move(second.Id, -1) && queue.NextQueued()!.Id == second.Id, "Queue ordering failed");
        Assert(queue.Edit(second.Id, "edited", []), "Pending edit failed");
        Assert(queue.MarkDispatching([second.Id], "turn"), "Dispatch transition failed");
        Assert(!queue.Remove(second.Id) && queue.NextQueued() is null, "In-flight work must not be removed or skipped");
        queue.Store(restored);
        var afterCrash = JsonSerializer.Deserialize<AiConversation>(JsonSerializer.Serialize(restored))!;
        queue = AiFollowUpQueue.Load(afterCrash);
        Assert(queue.RecoverInterrupted() && queue.IsPaused && queue.Items[0].State == "unknown", "Interrupted work must be unknown and paused");
        queue.Resume();
        Assert(queue.NextQueued() is null, "Unknown work must never be resent automatically");
        Assert(queue.Retry(second.Id) && queue.NextQueued()!.Id == second.Id, "Explicit retry failed");
        Assert(queue.MarkDispatching([second.Id], "turn2") && queue.MarkFailed([second.Id], "failed") && queue.IsPaused, "Failure must pause");
        queue.Resume();
        Assert(queue.NextQueued() is null, "Failed work must block following messages");
        Assert(queue.Retry(second.Id) && queue.MarkDispatching([second.Id], "turn3") && queue.Complete([second.Id]), "Queue completion failed");
        Assert(queue.NextQueued()!.Id == first.Id, "Queue must continue in order");
        var steer = queue.Enqueue("steer", "clarify", [], "turn3");
        Assert(!queue.Remove(steer.Id), "A steering message awaiting handoff cannot be deleted while the controller may send it");
        Assert(queue.MarkDispatching([steer.Id], "turn3") && queue.Complete([steer.Id]), "Steering completion failed");
        Assert(queue.History.Single().Prompt == "clarify" && queue.History[0].TargetTurnId == "turn3", "Accepted steering history must survive");
        queue.Store(afterCrash);
        Assert(AiFollowUpQueue.Load(JsonSerializer.Deserialize<AiConversation>(JsonSerializer.Serialize(afterCrash))!).History.Count == 1, "Accepted steering history must persist");
        var ordered = AiFollowUpQueue.Load(new AiConversation());
        var a = ordered.Enqueue("queue", "a", []);
        var history = ordered.Enqueue("steer", "history", [], "turn");
        var b = ordered.Enqueue("queue", "b", []);
        Assert(ordered.MarkDispatching([history.Id], "turn") && ordered.Complete([history.Id]), "Fixture history setup failed");
        Assert(ordered.Move(b.Id, -1) && ordered.NextQueued()!.Id == b.Id, "Moving a queued item must skip invisible accepted history");
        Assert(ordered.MarkDispatching([a.Id], "turn") && !ordered.Move(b.Id, 1), "Moving must not cross an in-flight message");
        var c = ordered.Enqueue("queue", "c", []);
        var d = ordered.Enqueue("queue", "d", []);
        var e = ordered.Enqueue("queue", "e", []);
        Assert(!ordered.MoveRelative(b.Id, e.Id, true) && !ordered.MoveRelative(a.Id, c.Id, true), "Dragging crossed a dispatch");
        Assert(ordered.MarkUnknown([a.Id], "unknown") && !ordered.MoveRelative(c.Id, b.Id, false), "Dragging crossed an unknown result");
        Assert(ordered.Retry(a.Id) && ordered.MarkDispatching([a.Id], "turn") && ordered.MarkFailed([a.Id], "failed") &&
            !ordered.MoveRelative(b.Id, d.Id, false), "Dragging crossed a failure");
        Assert(ordered.MoveRelative(e.Id, c.Id, false) && ordered.MoveRelative(c.Id, d.Id, true), "Multi-row move failed");
        Assert(!ordered.MoveRelative(e.Id, "stale", true) && !ordered.MoveRelative("stale", b.Id, false) &&
            !ordered.MoveRelative(d.Id, d.Id, true) && !ordered.MoveRelative(c.Id, d.Id, true), "Invalid drop changed the queue");
        Assert(ordered.Items.Select(i => i.Id).SequenceEqual([b.Id, a.Id, e.Id, d.Id, c.Id]) && ordered.IsPaused &&
            ordered.History.Single().Id == history.Id, "Reordering corrupted the queue, pause or accepted steering history");
        var different = new AiConversation();
        Assert(AiFollowUpQueue.Load(different).Items.Count == 0, "Queues must be conversation isolated");
        try { queue.Store(different); throw new Exception("Writing to another conversation was allowed"); }
        catch (InvalidOperationException) { }
        var empty = new AiConversation();
        var emptyQueue = AiFollowUpQueue.Load(empty);
        var pending = emptyQueue.Enqueue("queue", "keep", []);
        emptyQueue.Store(empty);
        var notebook = new AiNotebook { Conversations = [empty] };
        Assert(!notebook.IsEmptyNewConversation(empty), "A queued message must protect a new conversation");
        Assert(emptyQueue.Remove(pending.Id), "Pending removal failed");
        emptyQueue.Store(empty);
        Assert(notebook.IsEmptyNewConversation(empty), "A cleared queue must not protect a blank conversation");
        var interrupted = new AiConversation();
        var inFlight = AiFollowUpQueue.Load(interrupted);
        var sent = inFlight.Enqueue("queue", "already in transcript", []);
        var waiting = inFlight.Enqueue("queue", "still waiting", []);
        Assert(inFlight.MarkDispatching([sent.Id], "persisted-turn"), "Unable to mark recovered dispatch");
        inFlight.Store(interrupted);
        interrupted.Turns.Add(new AiTurn("already in transcript", "[本轮未完成]") { Id = "persisted-turn", Incomplete = true });
        inFlight = AiFollowUpQueue.Load(interrupted);
        Assert(inFlight.RecoverWithoutActiveTurn(interrupted) && inFlight.Items.Count == 1 && inFlight.Items[0].Id == waiting.Id && inFlight.IsPaused,
            "A recovered incomplete turn must replace its queue record without resending it");
        inFlight.Store(interrupted);
        var unknownConversation = new AiConversation();
        var unknown = AiFollowUpQueue.Load(unknownConversation);
        var noTurn = unknown.Enqueue("queue", "not safely accepted", []);
        Assert(unknown.MarkDispatching([noTurn.Id], "missing-turn"), "Unable to mark unconfirmed dispatch");
        unknown.Store(unknownConversation);
        unknown = AiFollowUpQueue.Load(unknownConversation);
        Assert(unknown.RecoverWithoutActiveTurn(unknownConversation) && unknown.Items.Single().State == "unknown" && unknown.IsPaused,
            "A dispatch without its turn must remain available for manual recovery");
        var legacyQueueConversation = new AiConversation();
        var legacyQueue = AiFollowUpQueue.Load(legacyQueueConversation);
        var legacyItem = legacyQueue.Enqueue("queue", "legacy item", []);
        Assert(legacyQueue.MarkDispatching([legacyItem.Id], null), "Unable to mark legacy dispatch");
        legacyQueue.Store(legacyQueueConversation);
        legacyQueueConversation.Turns.Add(new AiTurn("legacy item", "[本轮未完成]") { Incomplete = true });
        legacyQueue = AiFollowUpQueue.Load(legacyQueueConversation);
        Assert(legacyQueue.RecoverWithoutActiveTurn(legacyQueueConversation) && legacyQueue.Items.Single().State == "unknown",
            "Legacy records without a turn identifier must not be matched by message text");
        var intermittent = new AiConversation();
        var intermittentQueue = AiFollowUpQueue.Load(intermittent);
        var interruptedRemoval = intermittentQueue.Enqueue("queue", "delivered", []);
        Assert(intermittentQueue.MarkDispatching([interruptedRemoval.Id], "saved-turn"), "Unable to prepare interrupted removal");
        intermittentQueue.Store(intermittent);
        var savedBeforeRemoval = JsonSerializer.Serialize(intermittent);
        Assert(intermittentQueue.Complete([interruptedRemoval.Id]), "Unable to prepare removal");
        // A failed save rolls the queue record back, while the conversation turn may already be durable.
        intermittent = JsonSerializer.Deserialize<AiConversation>(savedBeforeRemoval)!;
        intermittent.Turns.Add(new AiTurn("delivered", "finished") { Id = "saved-turn", AnsweredAt = DateTimeOffset.UtcNow });
        intermittentQueue = AiFollowUpQueue.Load(intermittent);
        Assert(intermittentQueue.ResolveDispatch(interruptedRemoval.Id, intermittent, "unknown", out var needsReview) && !needsReview && intermittentQueue.Items.Count == 0,
            "A saved turn must not reappear as unknown after a queue-removal save failure");
        var missing = new AiConversation();
        var missingQueue = AiFollowUpQueue.Load(missing);
        var uncertain = missingQueue.Enqueue("queue", "uncertain", []);
        Assert(missingQueue.MarkDispatching([uncertain.Id], "not-saved") && missingQueue.ResolveDispatch(uncertain.Id, missing, "unknown", out needsReview)
            && needsReview && missingQueue.Items.Single().State == "unknown", "An unconfirmed dispatch must remain available for review");
        var ambiguous = new AiConversation();
        var ambiguousQueue = AiFollowUpQueue.Load(ambiguous);
        var ambiguousItem = ambiguousQueue.Enqueue("queue", "ambiguous", []);
        Assert(ambiguousQueue.MarkDispatching([ambiguousItem.Id], "duplicate-id"), "Could not mark ambiguous dispatch");
        ambiguousQueue.Store(ambiguous);
        ambiguous.Turns.Add(new AiTurn("first", "answer") { Id = "duplicate-id" });
        ambiguous.Turns.Add(new AiTurn("second", "[本轮未完成]") { Id = "duplicate-id", Incomplete = true });
        Assert(ambiguousQueue.ResolveDispatch(ambiguousItem.Id, ambiguous, "ambiguous", out needsReview) && needsReview && ambiguousQueue.Items.Single().State == "unknown",
            "Duplicate turn IDs must not cause the queue record to be removed");
        ambiguousQueue = AiFollowUpQueue.Load(ambiguous);
        Assert(ambiguousQueue.RecoverWithoutActiveTurn(ambiguous) && ambiguousQueue.Items.Single().State == "unknown",
            "Duplicate turn IDs must stay unknown during recovery");
        var bad = new AiConversation { AdditionalData = new() { [AiFollowUpQueue.StorageKey] = JsonSerializer.SerializeToElement("broken") } };
        try { AiFollowUpQueue.Load(bad); throw new Exception("Broken data must fail safely"); }
        catch (InvalidDataException) { }
        Assert(bad.AdditionalData[AiFollowUpQueue.StorageKey].GetString() == "broken", "Broken data must remain intact");
    }
}
