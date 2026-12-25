using TeXeed.App.AI;

namespace TeXeed.Mac.Bridge;

internal static partial class Program
{
    private sealed record HeadingFoldEdit(string TurnId, string Key, string Revision, bool Before, bool After);

    private static bool ApplyHeadingFolds(AiConversation conversation, HeadingFoldEdit[] edits)
    {
        var turns = conversation.Turns.ToDictionary(turn => turn.Id, StringComparer.Ordinal);
        var headings = new Dictionary<string, (string Revision, HashSet<string> Keys)>(StringComparer.Ordinal);
        var seen = new HashSet<(string TurnId, string Key)>();
        var changes = new List<(AiTurn Turn, HeadingFoldEdit Edit)>();
        foreach (var edit in edits)
        {
            if (edit is null || string.IsNullOrEmpty(edit.TurnId) || string.IsNullOrEmpty(edit.Key) || string.IsNullOrEmpty(edit.Revision) ||
                !seen.Add((edit.TurnId, edit.Key)))
                throw new ArgumentException("标题折叠数据不完整。");
            if (!turns.TryGetValue(edit.TurnId, out var turn))
                throw new InvalidOperationException("标题所在轮次已改变，请重新操作。");
            if (!headings.TryGetValue(turn.Id, out var layout))
            {
                var segments = AnswerSegments(turn);
                var keys = segments.SelectMany(ReadingHeadings).Select(heading => heading.Key).ToHashSet(StringComparer.Ordinal);
                layout = (segments.FirstOrDefault()?.Revision ?? "", keys);
                headings.Add(turn.Id, layout);
            }
            if (layout.Revision != edit.Revision || !layout.Keys.Contains(edit.Key))
                throw new InvalidOperationException("标题已改变，请重新操作。");
            var current = turn.CollapsedSections.GetValueOrDefault(edit.Key);
            if (current == edit.After && turn.CollapsedSections.ContainsKey(edit.Key)) continue;
            if (current != edit.Before) throw new InvalidOperationException("标题折叠状态已改变，请重新操作。");
            changes.Add((turn, edit));
        }
        foreach (var (turn, edit) in changes) turn.CollapsedSections[edit.Key] = edit.After;
        return changes.Count != 0;
    }
}
