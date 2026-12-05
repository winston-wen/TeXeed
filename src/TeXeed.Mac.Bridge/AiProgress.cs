using TeXeed.App.AI;

namespace TeXeed.Mac.Bridge;

internal sealed class AiProgress(BridgeOutput output, string bearer, DateTimeOffset sentAt)
{
    private readonly Dictionary<string, string> pending = new(StringComparer.Ordinal);
    private readonly int[] longestPrefixes = FindPrefixes(bearer);
    private string? status;

    internal void Observe(AiStreamEvent activity)
    {
        if (activity.Kind == "status")
        {
            var value = Scrub(activity.Text);
            if (value == status) return;
            status = value;
            output.Publish(new("status", value));
            return;
        }
        if (activity.Kind == "activity")
        {
            if (activity.Id == "request" || activity.Id.StartsWith("request-state-", StringComparison.Ordinal) ||
                activity.Text is "已连接 AI" or "正在连接 AI" or "正在准备请求") return;
            pending.Remove(activity.Id);
            output.Publish(new("activity", Scrub(activity.Text), activity.Id, activity.Append, activity.Reset,
                Scrub(activity.Details), AiTimestamp.Activity(DateTimeOffset.Now, sentAt)));
            return;
        }
        if (activity.Kind != "text") return;
        if (activity.Reset)
        {
            pending.Remove(activity.Id);
            output.Publish(new("delta", "", activity.Id, false, true));
            return;
        }

        pending.Remove(activity.Id, out var prefix);
        var safe = Scrub((activity.Append ? prefix : null) + activity.Text);
        // Hold a possible password prefix between events. A server may split
        // the same token into several deltas at any UTF-16 position.
        var withheld = WithheldLength(safe);
        if (withheld > 0) pending[activity.Id] = safe[^withheld..];
        var visible = safe[..(safe.Length - withheld)];
        if (visible.Length > 0 || !activity.Append) output.Publish(new("delta", visible, activity.Id, activity.Append, false));
    }

    internal void Finish()
    {
        foreach (var (id, prefix) in pending) output.Publish(new("delta", prefix, id, true, false));
        pending.Clear();
    }

    private string Scrub(string value) => bearer.Length == 0 ? value : value.Replace(bearer, "[已隐藏凭据]", StringComparison.Ordinal);

    private int WithheldLength(string value)
    {
        if (bearer.Length < 2) return 0;
        var matched = 0;
        foreach (var character in value.AsSpan(Math.Max(0, value.Length - bearer.Length + 1)))
        {
            while (matched > 0 && character != bearer[matched]) matched = longestPrefixes[matched - 1];
            if (character == bearer[matched]) matched++;
        }
        return matched;
    }

    private static int[] FindPrefixes(string value)
    {
        var lengths = new int[value.Length];
        var matched = 0;
        for (var i = 1; i < value.Length; i++)
        {
            while (matched > 0 && value[i] != value[matched]) matched = lengths[matched - 1];
            if (value[i] == value[matched]) matched++;
            lengths[i] = matched;
        }
        return lengths;
    }
}
