using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using TeXeed.Mac.Bridge;

namespace TeXeed.App.AI;

internal sealed class AiConnection(MacAiProfile profile, string bearer, IReadOnlySet<string>? toolNames = null,
    Func<bool>? steeringHasFiles = null) : IDisposable
{
    private readonly HttpClient client = new(new HttpClientHandler
    {
        AllowAutoRedirect = false,
        UseProxy = UsesProxy(profile)
    }) { Timeout = TimeSpan.FromMinutes(10), MaxResponseContentBufferSize = 8_000_000 };

    internal string ConnectionIdentity => profile.Id;

    internal void CheckIdentity(string identity)
    {
        if (identity != ConnectionIdentity) throw new InvalidOperationException("连接已改变，请重新选择后重试。");
    }

    internal async Task<HttpResponseMessage> PostResponsesAsync(string body, string identity, CancellationToken token)
    {
        CheckIdentity(identity);
        if (toolNames is not null && JsonNode.Parse(body) is JsonObject payload && payload["tools"] is JsonArray tools)
        {
            for (var i = tools.Count - 1; i >= 0; i--)
            {
                var name = tools[i]?["name"]?.GetValue<string>();
                if (name == "project" && tools[i]?["tools"] is JsonArray project)
                {
                    for (var j = project.Count - 1; j >= 0; j--)
                        if (project[j]?["name"]?.GetValue<string>() is not { } member || !toolNames.Contains(member)) project.RemoveAt(j);
                    if (project.Count == 0) tools.RemoveAt(i);
                }
                else if (name is null || !toolNames.Contains(name) && (name != "attachments" || steeringHasFiles?.Invoke() != true))
                    tools.RemoveAt(i);
            }
            body = payload.ToJsonString();
        }
        using var request = Request(HttpMethod.Post, "/responses");
        request.Content = new StringContent(body, Encoding.UTF8, "application/json");
        return await client.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, token);
    }

    internal async Task<List<AiModel>> ModelsAsync(CancellationToken token)
    {
        if (profile.Kind == "magpie")
        {
            using var hello = await client.GetAsync(profile.BaseUrl[..^3] + "/api/hello", token);
            if (!hello.IsSuccessStatusCode) throw new InvalidOperationException($"Magpie 网关检测失败（HTTP {(int)hello.StatusCode}）。");
            using var payload = JsonDocument.Parse(await hello.Content.ReadAsStringAsync(token));
            if (!payload.RootElement.TryGetProperty("name", out var name) || name.GetString() != "magpie")
                throw new InvalidOperationException("该地址没有返回 Magpie 网关标识。");
        }
        using var request = Request(HttpMethod.Get, "/models");
        using var response = await client.SendAsync(request, token);
        if (!response.IsSuccessStatusCode) throw new InvalidOperationException($"读取模型失败（HTTP {(int)response.StatusCode}）。");
        using var json = JsonDocument.Parse(await response.Content.ReadAsStringAsync(token));
        if (profile.Kind == "chatgpt") return ChatGptModels(json.RootElement);
        if (!json.RootElement.TryGetProperty("data", out var data) || data.ValueKind != JsonValueKind.Array)
            throw new InvalidOperationException("服务没有返回可读取的模型列表。");
        return data.EnumerateArray().Where(model => model.ValueKind == JsonValueKind.Object && model.TryGetProperty("id", out var id)
                && id.ValueKind == JsonValueKind.String && !string.IsNullOrWhiteSpace(id.GetString()))
            .Select(AiModel.FromMagpie).DistinctBy(model => model.Id).ToList();
    }

    private static List<AiModel> ChatGptModels(JsonElement root)
    {
        if (root.TryGetProperty("models", out var catalog) && catalog.ValueKind == JsonValueKind.Array)
            return catalog.EnumerateArray().Where(model => model.ValueKind == JsonValueKind.Object &&
                    model.TryGetProperty("visibility", out var visibility) && visibility.GetString() == "list")
                .Select(AiModel.FromCatalog).DistinctBy(model => model.Id).ToList();
        if (!root.TryGetProperty("data", out var data) || data.ValueKind != JsonValueKind.Array)
            throw new InvalidOperationException("服务没有返回可读取的 ChatGPT 模型列表。");
        return data.EnumerateArray().Where(model => model.ValueKind == JsonValueKind.Object &&
                model.TryGetProperty("id", out var id) && id.ValueKind == JsonValueKind.String)
            .Select(model => model.GetProperty("id").GetString()!)
            .Where(id => id.StartsWith("gpt-", StringComparison.Ordinal) && !id.Contains("audio", StringComparison.Ordinal) &&
                !id.Contains("realtime", StringComparison.Ordinal) && !id.Contains("image", StringComparison.Ordinal))
            .Distinct(StringComparer.Ordinal).OrderDescending(StringComparer.Ordinal)
            .Select(id => new AiModel(id, id) { ReasoningEfforts = AiModel.DocumentedEfforts(id) }).ToList();
    }

    private HttpRequestMessage Request(HttpMethod method, string path)
    {
        var request = new HttpRequestMessage(method, profile.BaseUrl + path);
        if (bearer.Length > 0) request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", bearer);
        if (profile.Kind == "magpie") request.Headers.UserAgent.ParseAdd("TeXeed");
        return request;
    }

    private static bool UsesProxy(MacAiProfile profile)
    {
        profile.RequireResponses();
        return !new Uri(profile.BaseUrl).IsLoopback;
    }

    public void Dispose() => client.Dispose();
}
