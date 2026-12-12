using System.Text.Json;
using System.Text.Json.Nodes;

namespace TeXeed.App.AI;

internal static class MacNotebookReader
{
    // Keep the original JSON arrays until a tab, a journal or a cross-session reference needs them.
    internal static AiNotebook Read(JsonObject json)
    {
        var bodies = new List<(JsonNode? Turns, JsonNode? Inherited)>();
        foreach (var node in json[nameof(AiNotebook.Conversations)]!.AsArray())
        {
            var header = node!.AsObject();
            header.Remove(nameof(AiConversation.Turns), out var turns);
            header.Remove(nameof(AiConversation.InheritedTurns), out var inherited);
            bodies.Add((turns, inherited));
        }
        var book = json.Deserialize<AiNotebook>()!;
        for (var i = 0; i < bodies.Count; i++)
        {
            var conversation = book.Conversations[i];
            var body = bodies[i];
            conversation.LoadBody = () =>
            {
                conversation.Turns = body.Turns?.Deserialize<List<AiTurn>>() ?? [];
                conversation.InheritedTurns = body.Inherited?.Deserialize<List<AiTurn>>() ?? [];
                conversation.LoadBody = null;
            };
        }
        return book;
    }
}
