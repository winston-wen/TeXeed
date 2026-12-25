using System.Globalization;
using System.Windows;
using System.Windows.Controls;

namespace TeXeed.App.Controls;

internal static class AiAnnotationMenu
{
    internal static MenuItem Add(ContextMenu menu, string fallback, Func<IReadOnlyList<AiPanel>> targets,
        Func<bool> canAnnotate, Action<AiPanel?> annotate, Action<AiPanel?>? annotateTable = null)
    {
        var single = Item(fallback, null);
        menu.Items.Add(single);
        var whole = annotateTable == null ? null : Item("AI 圈点整表", null, annotateTable);
        if (whole != null) menu.Items.Add(whole);
        var added = new List<MenuItem>();
        (string Id, string Title)[] previous = [];
        menu.Opened += (_, _) =>
        {
            var panels = targets();
            var enabled = canAnnotate();
            single.Visibility = panels.Count > 1 ? Visibility.Collapsed : Visibility.Visible;
            single.IsEnabled = enabled;
            single.Tag = panels.Count == 1 ? panels[0].ConversationId : null;
            if (whole != null)
            {
                whole.Tag = single.Tag;
                whole.IsEnabled = enabled;
            }
            if (MatchesPrevious(panels))
            {
                foreach (var item in added) item.IsEnabled = enabled;
                return;
            }

            foreach (var item in added) menu.Items.Remove(item);
            added.Clear();
            whole?.Items.Clear();
            previous = panels.Count > 1 ? panels.Select(panel => (panel.ConversationId, panel.Conversation.Title)).ToArray() : [];
            if (previous.Length == 0) return;

            var names = previous.Select(target => ShortTitle(target.Title)).ToArray();
            var repeated = names.GroupBy(name => name).Where(group => group.Count() > 1).Select(group => group.Key).ToHashSet();
            var duplicateNumbers = new Dictionary<string, int>();
            MenuItem? overflow = null;
            var insertAt = menu.Items.IndexOf(single) + 1;
            for (var i = 0; i < panels.Count; i++)
            {
                var title = names[i];
                var suffix = "";
                if (repeated.Contains(title))
                {
                    var number = duplicateNumbers.GetValueOrDefault(title) + 1;
                    duplicateNumbers[title] = number;
                    suffix = $"（{number}）";
                }
                var item = Item(i < 3 ? $"批注到会话“{title}”{suffix}" : title + suffix, previous[i].Id);
                item.ToolTip = previous[i].Title;
                if (whole != null)
                {
                    var destination = Item(title + suffix, previous[i].Id, annotateTable);
                    destination.ToolTip = previous[i].Title;
                    whole.Items.Add(destination);
                }
                if (i < 3) Insert(item);
                else
                {
                    if (overflow is null)
                    {
                        overflow = new MenuItem { Header = "批注到会话" };
                        Insert(overflow);
                    }
                    overflow.Items.Add(item);
                }
            }

            void Insert(MenuItem item)
            {
                item.IsEnabled = enabled;
                menu.Items.Insert(insertAt++, item);
                added.Add(item);
            }
        };

        return single;

        bool MatchesPrevious(IReadOnlyList<AiPanel> panels)
        {
            if (panels.Count <= 1) return previous.Length == 0;
            if (previous.Length != panels.Count) return false;
            for (var i = 0; i < panels.Count; i++)
                if (previous[i].Id != panels[i].ConversationId || previous[i].Title != panels[i].Conversation.Title) return false;
            return true;
        }

        MenuItem Item(string header, string? conversationId, Action<AiPanel?>? action = null)
        {
            // MenuItem treats underscores as access-key markers.
            var item = new MenuItem { Header = header.Replace("_", "__", StringComparison.Ordinal), Tag = conversationId };
            item.Click += (_, e) =>
            {
                if (e.OriginalSource != item || item.HasItems || !canAnnotate()) return;
                var collect = action ?? annotate;
                if (item.Tag is not string id) collect(null);
                else if (targets().FirstOrDefault(panel => panel.ConversationId == id) is { } target) collect(target);
            };
            return item;
        }
    }

    private static string ShortTitle(string title)
    {
        title = title.Trim();
        if (title.Length == 0) return "新对话";
        var starts = StringInfo.ParseCombiningCharacters(title);
        return starts.Length > 5 ? title[..starts[5]] : title;
    }
}
