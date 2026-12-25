using System.IO;
using TeXeed.Core;

namespace TeXeed.App.AI;

internal static partial class AiStorage
{
    internal static string DirectoryKey(string entry) => Services.ProjectIdentity.ForEntry(entry);

    internal static void ImportDirectory(string entry)
    {
        var key = DirectoryKey(entry);
        if (File.Exists(NotebookPath(key))) return;
        var storage = Path.GetDirectoryName(NotebookPath(key))!;
        if (!Directory.Exists(storage)) return;

        // The old filenames are one-way hashes. Only inspect direct children, never nested projects.
        var keys = Directory.EnumerateFiles(storage).Select(Path.GetFileName)
            .Where(name => name is { Length: > 64 } && (name[64..] is ".db" or ".json" || name[64..].StartsWith(".json.pending", StringComparison.Ordinal)))
            .Select(name => name![..64]).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var sources = Directory.EnumerateFiles(Path.GetDirectoryName(key)!)
            .Where(file => ProjectFile.IsMarkdownPath(file) || Path.GetExtension(file).Equals(".tex", StringComparison.OrdinalIgnoreCase))
            .Where(file => keys.Contains(Path.GetFileNameWithoutExtension(NotebookPath(file))))
            .OrderByDescending(file => File.GetLastWriteTimeUtc(NotebookPath(file)))
            .ThenBy(file => file, StringComparer.OrdinalIgnoreCase);
        var merged = new AiNotebook();
        var ids = new HashSet<string>();
        foreach (var file in sources)
        {
            var old = Load(file);
            if (old.AdditionalData is not null)
            {
                merged.AdditionalData ??= new();
                foreach (var pair in old.AdditionalData) merged.AdditionalData.TryAdd(pair.Key, pair.Value);
            }
            foreach (var conversation in old.Conversations)
            {
                // Earlier renames could leave two snapshots with the same conversation ID.
                if (!ids.Add(conversation.Id))
                {
                    conversation.Id = Guid.NewGuid().ToString("N");
                    ids.Add(conversation.Id);
                }
                merged.Conversations.Add(conversation);
                if (conversation.Id == old.ActiveConversationId && !old.IsEmptyNewConversation(conversation)
                    && merged.ActiveConversationId.Length == 0) merged.ActiveConversationId = conversation.Id;
            }
        }
        if (merged.Conversations.Count == 0) return;
        _ = merged.Active;
        Save(key, merged);
    }
}
