using System.Diagnostics;
using System.Globalization;
using System.Text.Json;

namespace TeXeed.Mac.Bridge;

internal static class MacModelDecision
{
    private sealed record Choice(string Label, string Description);
    private sealed record Request(string Root, string ConversationId, string Question, Choice[] Options);
    private sealed record Reply(bool Ok, string? Text, string? Error, string? Feedback);

    // Charge the model and host work, not the time the user spends in a decision window.
    internal sealed class ActiveDeadline
    {
        private readonly CancellationTokenSource limit;
        private TimeSpan remaining;
        private long start = Stopwatch.GetTimestamp();

        internal ActiveDeadline(CancellationTokenSource limit, TimeSpan budget)
        {
            this.limit = limit;
            remaining = budget;
            limit.CancelAfter(budget);
        }

        internal async Task<T> WhileUserDecides<T>(Func<Task<T>> ask)
        {
            remaining -= Stopwatch.GetElapsedTime(start);
            limit.CancelAfter(Timeout.InfiniteTimeSpan);
            try { return await ask(); }
            finally
            {
                start = Stopwatch.GetTimestamp();
                limit.CancelAfter(remaining > TimeSpan.Zero ? remaining : TimeSpan.Zero);
            }
        }
    }

    internal static async Task<string> AskRevisionAsync(MacHostMailbox mailbox, string root, string conversation,
        string arguments, string bearer, ActiveDeadline deadline, CancellationToken token)
    {
        if (bearer.Length > 0 && arguments.Contains(bearer, StringComparison.Ordinal))
            throw new InvalidOperationException("AI 返回了不应出现在改稿中的连接凭据。");
        using var json = JsonDocument.Parse(arguments);
        var choice = await deadline.WhileUserDecides(() => AskAsync(mailbox, root, conversation, json.RootElement, token));
        if (bearer.Length > 0 && choice.Contains(bearer, StringComparison.Ordinal))
            throw new InvalidOperationException("意见中含有连接凭据，未提交给模型。");
        return choice;
    }

    internal static async Task<string> AskAsync(MacHostMailbox mailbox, string root, string conversation,
        JsonElement arguments, CancellationToken token)
    {
        var question = arguments.GetProperty("question").GetString() ?? "请选择下一步";
        var options = arguments.GetProperty("options").EnumerateArray()
            .Select(option => new Choice(option.GetProperty("label").GetString() ?? "", option.GetProperty("description").GetString() ?? ""))
            .ToArray();
        if (options is not { Length: >= 2 and <= 4 } || options.Any(option => string.IsNullOrWhiteSpace(option.Label)))
            throw new InvalidOperationException("请提供 2–4 个有明确标签的决策选项。");
        var reply = await mailbox.RequestAsync<Reply>("projectDecision", new Request(root, conversation, question, options),
            Timeout.InfiniteTimeSpan, token);
        token.ThrowIfCancellationRequested();
        if (!reply.Ok) throw new InvalidOperationException(reply.Error ?? "尚未取得用户的决定。");
        if (reply.Text == "feedback" && !string.IsNullOrWhiteSpace(reply.Feedback)) return "用户意见：" + reply.Feedback.Trim();
        if (reply.Text == "denied") return "用户关闭了询问，未作决定；不要擅自代选。";
        if (reply.Text?.StartsWith("option-", StringComparison.Ordinal) == true &&
            int.TryParse(reply.Text.AsSpan(7), NumberStyles.None, CultureInfo.InvariantCulture, out var index) && index < options.Length)
            return "用户选择：" + options[index].Label;
        throw new InvalidOperationException("编辑器没有返回有效的用户选择，请勿代选。");
    }
}
