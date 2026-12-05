using TeXeed.App.AI;

namespace TeXeed.Mac.Bridge;

internal static partial class Program
{
    private sealed record TurnFoldState(bool Collapsed, string? Group);
    private sealed record TurnFoldEdit(string TurnId, TurnFoldState Before, TurnFoldState After);

    private static bool ApplyTurnFolds(AiConversation conversation, TurnFoldEdit[] edits)
    {
        var turns = conversation.Turns.ToDictionary(turn => turn.Id, StringComparer.Ordinal);
        var seen = new HashSet<string>(StringComparer.Ordinal);
        var changes = new List<(AiTurn Turn, TurnFoldState State)>();
        // Check the entire group before changing any row.
        foreach (var edit in edits)
        {
            if (edit is null || string.IsNullOrEmpty(edit.TurnId) || !seen.Add(edit.TurnId) ||
                edit.Before is null || edit.After is null || edit.After.Group is { Length: 0 } or { Length: > 128 } ||
                !edit.After.Collapsed && edit.After.Group is not null)
                throw new ArgumentException("轮次折叠数据不完整。");
            if (!turns.TryGetValue(edit.TurnId, out var turn))
                throw new InvalidOperationException("轮次已改变，请重新操作折叠。");
            var state = new TurnFoldState(turn.Collapsed, turn.FoldGroup);
            if (state == edit.After) continue;
            if (state != edit.Before)
                throw new InvalidOperationException("折叠状态已改变，请重新操作。");
            changes.Add((turn, edit.After));
        }
        foreach (var (turn, state) in changes)
        {
            turn.Collapsed = state.Collapsed;
            turn.FoldGroup = state.Group;
        }
        return changes.Count != 0;
    }
}
