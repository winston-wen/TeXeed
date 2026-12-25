using System.Text.Json;

namespace TeXeed.App.AI;

internal static class AiSteeringHistory
{
    private const string StorageKey = "__texeed_steering_history_v1";

    internal static IReadOnlyList<AiFollowUpMessage> ForTurn(AiTurn turn, IReadOnlyList<AiFollowUpMessage> history)
    {
        List<AiFollowUpMessage> saved = [];
        if (turn.AdditionalData?.TryGetValue(StorageKey, out var raw) == true)
        {
            try { saved = raw.Deserialize<List<AiFollowUpMessage>>() ?? []; }
            catch (JsonException) { }
        }
        return saved.Concat(history).Where(item => item?.TargetTurnId == turn.Id && item.Kind == "steer" && item.State == "accepted")
            .DistinctBy(item => item.Id, StringComparer.Ordinal).ToArray();
    }

    internal static AiTurn Attach(AiTurn turn, IReadOnlyList<AiFollowUpMessage> history)
    {
        if (!history.Any(item => item.TargetTurnId == turn.Id)) return turn;
        var items = ForTurn(turn, history);
        if (items.Count == 0) return turn;
        var extra = turn.AdditionalData is null ? new Dictionary<string, JsonElement>() : new(turn.AdditionalData);
        extra[StorageKey] = JsonSerializer.SerializeToElement(items);
        return turn with { AdditionalData = extra };
    }

    internal static AiTurn WithContext(AiTurn turn, IReadOnlyList<AiFollowUpMessage> history)
    {
        var items = ForTurn(turn, history);
        if (items.Count == 0) return turn;
        return turn with
        {
            Question = turn.Question + string.Concat(items.Select(item => "\n引导：" + item.Prompt + AiResponses.HistoricalSource(item.ActiveSource))),
            SentAnnotations = turn.SentAnnotations.Concat(items.SelectMany(item => item.Entries)).Select(entry => entry.Snapshot()).ToList()
        };
    }
}
