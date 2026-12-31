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

    internal async Task<List<AiModel>> ModelsAsync(CancellationToken token, bool requireActive)
    {
        void CheckProfile()
        {
            token.ThrowIfCancellationRequested();
            if (MacAiProfiles.Load().Get(profile.Id, requireActive) != profile)
                throw new InvalidOperationException("连接已改变，请重新选择后重试。");
        }
        for (var attempt = 0; ; attempt++)
        {
            CheckProfile();
            try
            {
                var models = await ReadModelsAsync(token);
                CheckProfile();
                return models;
            }
            catch (Exception error) when (!token.IsCancellationRequested &&
                error is HttpRequestException or OperationCanceledException)
            {
                if (attempt != 0) throw new InvalidOperationException("读取模型失败，请检查网络或稍后重试。");
                await Task.Delay(800, token);
            }
            catch (Exception error) when (error is JsonException or KeyNotFoundException or FormatException)
            {
                throw new InvalidOperationException("模型列表格式不正确，请检查连接地址。");
            }
        }
    }

    private static void CheckCatalogStatus(HttpResponseMessage response, string operation)
    {
        if (response.IsSuccessStatusCode) return;
        var status = (int)response.StatusCode;
        if (status is 408 or 500 or 502 or 503 or 504)
            throw new HttpRequestException("模型服务暂不可用。", null, response.StatusCode);
        var suggestion = status switch
        {
            401 => "请检查密钥或重新登录。",
            403 => "当前连接没有读取模型的权限。",
            404 => "请检查模型服务地址。",
            429 => "请求过于频繁，请稍后再试。",
            _ => "请检查连接设置。"
        };
        throw new InvalidOperationException($"{operation}失败（HTTP {status}）。{suggestion}");
    }

    private async Task<List<AiModel>> ReadModelsAsync(CancellationToken token)
    {
        if (profile.Kind == "magpie")
        {
            using var hello = await client.GetAsync(profile.BaseUrl[..^3] + "/api/hello", token);
            CheckCatalogStatus(hello, "Magpie 网关检测");
            using var payload = JsonDocument.Parse(await hello.Content.ReadAsStringAsync(token));
            if (!payload.RootElement.TryGetProperty("name", out var name) || name.GetString() != "magpie")
                throw new InvalidOperationException("该地址没有返回 Magpie 网关标识。");
        }
        using var request = Request(HttpMethod.Get, "/models");
        using var response = await client.SendAsync(request, token);
        CheckCatalogStatus(response, "读取模型");
        using var json = JsonDocument.Parse(await response.Content.ReadAsStringAsync(token));
        if (json.RootElement.ValueKind != JsonValueKind.Object) throw new JsonException();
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
