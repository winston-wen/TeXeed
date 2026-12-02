using System.Net.Http;
using System.Net.Http.Headers;
using System.Text.Json;

namespace TeXeed.App.AI;

internal sealed partial class AiConnection : IDisposable
{
    internal readonly HttpClient Http;
    private readonly HttpClient _loopbackHttp;
    internal string ConnectionIdentity => AiCredentials.Load().ConnectionIdentity;
    internal void CheckIdentity(string identity)
    {
        if (ConnectionIdentity != identity) throw new InvalidOperationException("连接账号已在其他窗口改变，本次提交已停止，请确认账号后重试。");
    }
    internal AiConnection(HttpMessageHandler? handler = null)
    {
        Http = new HttpClient(handler ?? new HttpClientHandler { AllowAutoRedirect = false }) { Timeout = TimeSpan.FromMinutes(10) };
        _loopbackHttp = handler is null
            ? new HttpClient(new HttpClientHandler { UseProxy = false, AllowAutoRedirect = false }) { Timeout = Http.Timeout } : Http;
    }
    private sealed record Endpoint(string BaseUrl, string Bearer, bool Magpie)
    {
        internal HttpRequestMessage Request(HttpMethod method, string path)
        {
            var request = new HttpRequestMessage(method, BaseUrl + path);
            request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", Bearer);
            if (Magpie) request.Headers.UserAgent.ParseAdd("TeXeed");
            return request;
        }
    }
    private async Task<Endpoint> EndpointAsync(CancellationToken token, string? expectedIdentity)
    {
        token.ThrowIfCancellationRequested();
        var settings = AiCredentials.Load();
        if (expectedIdentity is not null && settings.ConnectionIdentity != expectedIdentity) throw new InvalidOperationException("连接账号已在其他窗口改变，本次提交已停止，请确认账号后重试。");
        if (!settings.HasConnection) throw new InvalidOperationException("请先在 AI 设置中启用可用的连接。");
        var profile = settings.ActiveProfile!;
        if (profile.Kind == AiConnectionProfile.Magpie) return MagpieEndpoint(profile.BaseUrl, profile.GatewayKey);
        if (profile.Kind == AiConnectionProfile.LegacyApiKey) return new(ChatGptLogin.Resource, profile.ApiKey, false);
        var account = profile.Account!;
        if (account.ExpiresAt > DateTimeOffset.UtcNow.AddMinutes(2)) return new(ChatGptLogin.Resource, account.AccessToken, false);

        // Only competing refreshes or revocation of this registration wait for its OAuth exchange.
        var identity = profile.Identity;
        using var refreshGate = await AiCredentials.LockOAuthAsync(profile.Id, token);
        settings = AiCredentials.Load();
        if (settings.ConnectionIdentity != identity) throw new InvalidOperationException("刷新期间连接已改变。");
        account = settings.ActiveProfile!.Account!;
        if (account.ExpiresAt > DateTimeOffset.UtcNow.AddMinutes(2)) return new(ChatGptLogin.Resource, account.AccessToken, false);
        if (account.RefreshToken.Length == 0) throw new InvalidOperationException("登录已过期，请重新登录。");
        var json = await new ChatGptLogin(Http).TokenAsync(new() { ["grant_type"] = "refresh_token", ["client_id"] = account.ClientId,
            ["refresh_token"] = account.RefreshToken, ["resource"] = ChatGptLogin.Resource }, token);
        if (json.TryGetProperty("id_token", out var id))
        {
            using var keys = JsonDocument.Parse(await Http.GetStringAsync(ChatGptLogin.Issuer + "/.well-known/jwks.json", token));
            if (ChatGptLogin.ValidateIdentity(id.GetString()!, account.ClientId, null, keys.RootElement).Subject != account.Subject) throw new InvalidOperationException("刷新令牌的账号不匹配，请重新登录。");
        }
        using var gate = await AiCredentials.LockAsync(CancellationToken.None);
        settings = AiCredentials.Load();
        var target = Profile(settings, profile.Id, AiConnectionProfile.ChatGpt);
        if (target.Identity != identity || target.Account?.RefreshToken != account.RefreshToken)
            throw new InvalidOperationException("刷新期间该连接的授权已改变。");
        ChatGptLogin.ApplyTokens(target.Account!, json);
        settings.Save();
        if (settings.ConnectionIdentity != identity) throw new InvalidOperationException("刷新期间连接已改变。");
        token.ThrowIfCancellationRequested();
        return new(ChatGptLogin.Resource, target.Account!.AccessToken, false);
    }
    internal async Task<string> SaveOAuthAsync(string? profileId, string? name, CancellationToken token)
    {
        AiCredentials saved;
        using (await AiCredentials.LockAsync(token)) { saved = AiCredentials.Load(); saved.Save(); }
        var previous = profileId is null ? null : Profile(saved, profileId, AiConnectionProfile.ChatGpt);
        var account = await new ChatGptLogin(Http).LoginAsync(saved.HostId, previous?.Account, token);
        using var refreshGate = profileId is null ? null : await AiCredentials.LockOAuthAsync(profileId, token);
        using (await AiCredentials.LockAsync(token))
        {
            saved = AiCredentials.Load();
            var profile = profileId is null ? AddProfile(saved, AiConnectionProfile.ChatGpt) : Profile(saved, profileId, AiConnectionProfile.ChatGpt);
            if (profile.Account?.RefreshToken != previous?.Account?.RefreshToken)
                throw new InvalidOperationException("该连接的登录信息已改变，请重新登录。");
            account.Extra = profile.Account?.Extra;
            profile.Account = account;
            profile.Name = account.WorkspaceName = name?.Trim() ?? profile.Name;
            saved.Save();
            return profile.Id;
        }
    }
    internal async Task<string> LogoutProfileAsync(string profileId, CancellationToken token)
    {
        using var refreshGate = await AiCredentials.LockOAuthAsync(profileId, token);
        string clientId, refreshToken;
        using (await AiCredentials.LockAsync(token))
        {
            var saved = AiCredentials.Load();
            var profile = Profile(saved, profileId, AiConnectionProfile.ChatGpt);
            if (profile.Account is not { } account) return "尚未登录";
            clientId = account.ClientId;
            refreshToken = account.RefreshToken;
            account.AccessToken = account.RefreshToken = account.IdToken = "";
            if (saved.ActiveProfileId == profileId) saved.SetActiveProfile(null);
            saved.Save();
        }
        var revoked = false;
        try
        {
            using var discovery = JsonDocument.Parse(await Http.GetStringAsync(ChatGptLogin.Issuer + "/.well-known/openid-configuration", token));
            var endpoint = new Uri(discovery.RootElement.GetProperty("revocation_endpoint").GetString()!);
            if (endpoint.Scheme != "https" || endpoint.Host != "auth.openai.com") throw new InvalidOperationException("无效的撤销端点。");
            for (var attempt = 0; attempt < 2 && !revoked; attempt++)
            {
                using var response = await Http.PostAsync(endpoint, new FormUrlEncodedContent(new Dictionary<string, string> { ["token"] = refreshToken, ["token_type_hint"] = "refresh_token", ["client_id"] = clientId }), token);
                revoked = response.IsSuccessStatusCode;
                if (!revoked && attempt == 0) await Task.Delay(500, token);
            }
        }
        catch (Exception ex) when (ex is HttpRequestException or OperationCanceledException or JsonException or InvalidOperationException) { }
        return revoked ? "已退出 ChatGPT" : "已清除本机登录；远端撤销未确认，可在 ChatGPT 设置中断开 TeXeed。";
    }
    internal async Task<List<AiModel>> ModelsAsync(CancellationToken token, string? expectedIdentity = null)
    {
        var endpoint = await EndpointAsync(token, expectedIdentity);
        return await ReadModelsAsync(endpoint, token);
    }
    private async Task<List<AiModel>> ReadModelsAsync(Endpoint endpoint, CancellationToken token)
    {
        using var request = endpoint.Request(HttpMethod.Get, "/models");
        using var response = await ClientFor(request).SendAsync(request, token);
        if (!response.IsSuccessStatusCode) throw new InvalidOperationException($"读取模型失败（HTTP {(int)response.StatusCode}）。请检查登录、网络或 API Key。");
        using var json = JsonDocument.Parse(await response.Content.ReadAsStringAsync(token)); var root = json.RootElement;
        if (endpoint.Magpie)
            return root.GetProperty("data").EnumerateArray().Where(m => m.TryGetProperty("id", out var id)
                && id.ValueKind == JsonValueKind.String && !string.IsNullOrWhiteSpace(id.GetString()))
                .Select(AiModel.FromMagpie).DistinctBy(model => model.Id).ToList();
        if (root.TryGetProperty("models", out var models)) return models.EnumerateArray().Where(m => m.TryGetProperty("visibility", out var v) && v.GetString() == "list")
            .Select(AiModel.FromCatalog).ToList();
        return root.GetProperty("data").EnumerateArray().Select(m => m.GetProperty("id").GetString()!).Where(id => id.StartsWith("gpt-") && !id.Contains("audio") && !id.Contains("realtime") && !id.Contains("image"))
            .OrderDescending().Select(id => new AiModel(id, id) { ReasoningEfforts = AiModel.DocumentedEfforts(id) }).ToList();
    }
    private HttpClient ClientFor(HttpRequestMessage request) => request.RequestUri!.IsLoopback ? _loopbackHttp : Http;

    internal async Task<HttpResponseMessage> PostResponsesAsync(string body, string identity, CancellationToken token)
    {
        var endpoint = await EndpointAsync(token, identity);
        using var request = endpoint.Request(HttpMethod.Post, "/responses");
        request.Content = new StringContent(body, System.Text.Encoding.UTF8, "application/json");
        return await ClientFor(request).SendAsync(request, HttpCompletionOption.ResponseHeadersRead, token);
    }
    public void Dispose()
    {
        if (_loopbackHttp != Http) _loopbackHttp.Dispose();
        Http.Dispose();
    }
}
