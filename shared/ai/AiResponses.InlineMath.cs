using System.Text.Json;
using System.Text.Json.Nodes;

namespace TeXeed.App.AI;

internal sealed partial class AiResponses
{
    private const string InlineMathRepairInstructions = BuiltInPrompts.InlineMathRepair;
    private static readonly JsonObject InlineMathRepairFormat = JsonNode.Parse("""
        {
          "type": "json_schema",
          "name": "texeed_inline_math_repair",
          "strict": true,
          "schema": {
            "type": "object",
            "properties": {
              "repairs": {
                "type": "array",
                "items": {
                  "type": "object",
                  "properties": {"id": {"type": "string"}, "tex": {"type": "string"}},
                  "required": ["id", "tex"],
                  "additionalProperties": false
                }
              }
            },
            "required": ["repairs"],
            "additionalProperties": false
          }
        }
        """)!.AsObject();

    internal async Task<IReadOnlyDictionary<string, string>> RepairInlineMathAsync(
        string model, string effort, IReadOnlyList<AiRevisionFormulaIssue> issues, CancellationToken token, string? connectionIdentity = null)
    {
        var input = new JsonArray(new JsonObject
        {
            ["role"] = "user",
            ["content"] = JsonSerializer.Serialize(issues.Select(issue =>
                new { id = issue.Id, tex = issue.Tex, error = InlineMathDiagnostic(issue.Error) }))
        });
        var answer = new AiStreamBuffer();
        await RunAsync(model, [], [], [], _ => { }, _ => { }, token, effort, activity: answer.Add,
            instructionsOverride: InlineMathRepairInstructions, preparedInput: input, preparedResponseFormat: InlineMathRepairFormat,
            connectionIdentity: connectionIdentity);
        var response = answer.Snapshot().LastOrDefault(segment => segment.Kind == "final")?.Text ?? "";
        return ReadInlineMathRepairs(response, issues);
    }

    private static string InlineMathDiagnostic(string error)
    {
        // A compiler can prefix its diagnostic with the path of our generated document.
        var source = error.IndexOf("formula.tex:", StringComparison.OrdinalIgnoreCase);
        return source >= 0 ? error[source..] : error;
    }

    private static IReadOnlyDictionary<string, string> ReadInlineMathRepairs(string response, IReadOnlyList<AiRevisionFormulaIssue> issues)
    {
        const string invalid = "AI 没有为每个失败的行内公式返回一条有效修正。";
        try
        {
            using var json = JsonDocument.Parse(response);
            var root = json.RootElement;
            if (root.ValueKind != JsonValueKind.Object || root.EnumerateObject().Count() != 1 ||
                !root.TryGetProperty("repairs", out var repairs) || repairs.ValueKind != JsonValueKind.Array ||
                repairs.GetArrayLength() != issues.Count) throw new InvalidOperationException(invalid);
            var pending = issues.Select(issue => issue.Id).ToHashSet(StringComparer.Ordinal);
            var result = new Dictionary<string, string>(StringComparer.Ordinal);
            foreach (var item in repairs.EnumerateArray())
            {
                if (item.ValueKind != JsonValueKind.Object || item.EnumerateObject().Count() != 2 ||
                    !item.TryGetProperty("id", out var id) || id.ValueKind != JsonValueKind.String || !pending.Remove(id.GetString()!) ||
                    !item.TryGetProperty("tex", out var tex) || tex.ValueKind != JsonValueKind.String || string.IsNullOrWhiteSpace(tex.GetString()))
                    throw new InvalidOperationException(invalid);
                result.Add(id.GetString()!, tex.GetString()!);
            }
            return result;
        }
        catch (JsonException ex) { throw new InvalidOperationException(invalid, ex); }
    }
}
