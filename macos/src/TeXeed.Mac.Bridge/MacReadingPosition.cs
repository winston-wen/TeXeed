using System.Text.Json;
using TeXeed.App.Services;

namespace TeXeed.App.AI;

// Match the Windows position payload. Keep the suffix on the actual notebook path.
internal sealed record MacReadingPosition(double Offset, string? TurnId, double TurnOffset)
{
    internal static string PathFor(string root, string id) =>
        AiStorage.NotebookPath(root) + "." + AiStorage.Hash(id) + ".position";

    internal void Save(string root, string id)
    {
        var destination = PathFor(root, id);
        var temporary = destination + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            using (var stream = File.Create(temporary))
            {
                JsonSerializer.Serialize(stream, this);
                stream.Flush(true);
            }
            AtomicFile.Replace(temporary, destination);
        }
        finally { File.Delete(temporary); }
    }

    internal static void Restore(string root, AiConversation conversation)
    {
        // A missing or damaged position must not prevent opening the conversation or its draft.
        try
        {
            var path = PathFor(root, conversation.Id);
            if (!File.Exists(path) || AtomicFile.ReadTextIfPresent(path) is not { } text) return;
            var saved = JsonSerializer.Deserialize<MacReadingPosition>(text);
            if (saved is null || !double.IsFinite(saved.Offset) || saved.Offset < 0 ||
                !double.IsFinite(saved.TurnOffset) || saved.TurnOffset < 0 ||
                saved.TurnId is { } id && conversation.Turns.All(t => t.Id != id)) return;
            conversation.ReadingTurnId = saved.TurnId;
            conversation.ReadingOffset = saved.Offset;
            conversation.ReadingTurnOffset = saved.TurnOffset;
        }
        catch (Exception e) when (e is JsonException or IOException or UnauthorizedAccessException) { }
    }

    internal static void Remove(string root, string id)
    {
        try { File.Delete(PathFor(root, id)); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }
}
