using TeXeed.App.AI;

namespace TeXeed.Mac.Bridge;

internal static partial class Program
{
    private sealed record MacActivity(string Id, string Text, string DisplayTime, bool HasDetails, string? BeforeSegmentId);

    private static MacActivity[] ActivitySummaries(AiTurn turn, IReadOnlyList<MacAnswerSegment> answers)
    {
        if (!turn.Segments.Any(segment => segment.Kind == "activity")) return [];
        var order = turn.DisplaySegments;
        var visible = answers.Select(segment => segment.Id).ToHashSet(StringComparer.Ordinal);
        var activities = new List<MacActivity>();
        string? next = null;
        for (var i = order.Count - 1; i >= 0; i--)
        {
            var segment = order[i];
            if (segment.Kind == "activity")
                activities.Add(new(segment.Id, segment.Text, segment.DisplayTime, ActivityDetails(segment) is not null, next));
            else if (visible.Contains(segment.Id))
                next = segment.Id;
        }
        activities.Reverse();
        return [.. activities];
    }

    private static string? ActivityDetails(AiSegment segment)
    {
        var details = string.IsNullOrEmpty(segment.Details) ? segment.Text : segment.Details;
        return details != segment.Text || details.AsSpan().ContainsAny('\n', '\r') ? details : null;
    }

    private static object ReadActivity(AiNotebook book, BridgeRequest request)
    {
        var conversation = FindConversation(book, Required(request.ConversationId, "conversationId"));
        var turnId = Required(request.TurnId, "turnId");
        var activityId = Required(request.ActivityId, "activityId");
        var turn = conversation.Turns.FirstOrDefault(item => item.Id == turnId);
        var activity = turn?.DisplaySegments.FirstOrDefault(segment => segment.Kind == "activity" && segment.Id == activityId)
            ?? throw new InvalidOperationException("找不到此条过程记录。");
        return new { Details = ActivityDetails(activity) };
    }
}
