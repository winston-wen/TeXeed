using System.Net.Http;
using System.Text.Json;

namespace TeXeed.App.AI;

internal sealed record AiProfileDefaults(string Identity, string Model, string Effort);

internal sealed partial class AiConnection
{
    private static AiConnectionProfile Profile(AiCredentials saved, string id, string? kind = null)
    {
        var profile = saved.Profiles.FirstOrDefault(p => p.Id == id) ?? throw new InvalidOperationException("该连接已删除。");
        if (kind is not null && profile.Kind != kind) throw new InvalidOperationException("连接类型已改变。");
        return profile;
    }
    private static AiConnectionProfile AddProfile(AiCredentials saved, string kind)
    {
        var profile = new AiConnectionProfile { Kind = kind };
        saved.Profiles.Add(profile);
        return profile;
    }

    internal static string NormalizeMagpieUrl(string value)
    {
        if (!Uri.TryCreate(value.Trim(), UriKind.Absolute, out var uri) || uri.Host.Length == 0
            || !(uri.Scheme == Uri.UriSchemeHttps || (uri.Scheme == Uri.UriSchemeHttp && uri.IsLoopback))
            || uri.UserInfo.Length != 0 || uri.Query.Length != 0 || uri.Fragment.Length != 0)
            throw new ArgumentException("请输入 Magpie 网关的 HTTPS 地址，或本机回环 HTTP 地址。地址不能包含账号、查询或片段。");
        var path = uri.AbsolutePath.TrimEnd('/');
        if (path.Length == 0) path = "/v1";
        if (!path.EndsWith("/v1", StringComparison.Ordinal))
            throw new ArgumentException("Magpie 的 API 地址应以 /v1 结尾。");
        return uri.GetLeftPart(UriPartial.Authority) + path;
    }
    private static string GatewayKey(string value)
    {
        var key = value.Trim();
        if (key.Any(c => char.IsWhiteSpace(c) || char.IsControl(c)))
            throw new ArgumentException("网关密钥不能包含空格或换行。");
        return key;
    }
    private static Endpoint MagpieEndpoint(string baseUrl, string? key)
    {
        var address = NormalizeMagpieUrl(baseUrl);
        var bearer = GatewayKey(key ?? "");
        if (bearer.Length == 0)
        {
            if (!new Uri(address).IsLoopback) throw new ArgumentException("远程 Magpie 网关需要网关密钥。");
            bearer = "magpie-texeed";
        }
        return new(address, bearer, true);
    }
    internal async Task<List<AiModel>> CheckMagpieAsync(string baseUrl, string? gatewayKey, CancellationToken token)
    {
        var endpoint = MagpieEndpoint(baseUrl, gatewayKey);
        using var hello = new HttpRequestMessage(HttpMethod.Get, endpoint.BaseUrl[..^3] + "/api/hello");
        using var response = await ClientFor(hello).SendAsync(hello, token);
        response.EnsureSuccessStatusCode();
        using var payload = JsonDocument.Parse(await response.Content.ReadAsStreamAsync(token));
        if (!payload.RootElement.TryGetProperty("name", out var name) || name.GetString() != "magpie")
            throw new InvalidOperationException("该地址没有返回 Magpie 网关标识。");
        return await ReadModelsAsync(endpoint, token);
    }
    private static void ApplyDefaults(AiCredentials saved, AiConnectionProfile profile, AiProfileDefaults? defaults)
    {
        if (defaults is null || saved.ActiveProfileId != profile.Id || profile.Identity != defaults.Identity) return;
        saved.Model = defaults.Model;
        saved.ReasoningEffort = defaults.Effort;
    }
    internal async Task<string> SaveMagpieAsync(string? profileId, string name, string baseUrl, string? gatewayKey, CancellationToken token, AiProfileDefaults? defaults = null)
    {
        using var gate = await AiCredentials.LockAsync(token);
        var saved = AiCredentials.Load();
        var profile = profileId is null ? AddProfile(saved, AiConnectionProfile.Magpie) : Profile(saved, profileId, AiConnectionProfile.Magpie);
        var address = NormalizeMagpieUrl(baseUrl);
        if (gatewayKey is null && profile.GatewayKey.Length > 0 && profile.BaseUrl.Length > 0
            && !string.Equals(new Uri(profile.BaseUrl).GetLeftPart(UriPartial.Authority), new Uri(address).GetLeftPart(UriPartial.Authority), StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException("网关地址已改变，请重新输入网关密钥或明确清除原密钥。");
        var key = gatewayKey is null ? profile.GatewayKey : GatewayKey(gatewayKey);
        _ = MagpieEndpoint(address, key);
        if (profile.Id == saved.ActiveProfileId && (address != profile.BaseUrl || key != profile.GatewayKey))
            saved.Model = saved.ReasoningEffort = "";
        profile.Name = name.Trim();
        profile.BaseUrl = address;
        profile.GatewayKey = key;
        ApplyDefaults(saved, profile, defaults);
        saved.Save();
        return profile.Id;
    }
    internal async Task SaveLegacyApiKeyAsync(string id, string name, string? apiKey, CancellationToken token, AiProfileDefaults? defaults = null)
    {
        using var gate = await AiCredentials.LockAsync(token);
        var saved = AiCredentials.Load();
        var profile = Profile(saved, id, AiConnectionProfile.LegacyApiKey);
        profile.Name = name.Trim();
        if (!string.IsNullOrWhiteSpace(apiKey) && profile.ApiKey != apiKey.Trim())
        {
            profile.ApiKey = apiKey.Trim();
            if (saved.ActiveProfileId == id) saved.Model = saved.ReasoningEffort = "";
        }
        ApplyDefaults(saved, profile, defaults);
        saved.Save();
    }
    internal async Task RenameProfileAsync(string id, string name, CancellationToken token, AiProfileDefaults? defaults = null)
    {
        using var gate = await AiCredentials.LockAsync(token);
        var saved = AiCredentials.Load();
        var profile = Profile(saved, id);
        profile.Name = name.Trim();
        if (profile.Account is not null) profile.Account.WorkspaceName = profile.Name;
        ApplyDefaults(saved, profile, defaults);
        saved.Save();
    }
    internal async Task DeleteProfileAsync(string id, CancellationToken token)
    {
        using var gate = await AiCredentials.LockAsync(token);
        var saved = AiCredentials.Load();
        if (saved.ActiveProfileId == id) saved.SetActiveProfile(null);
        saved.Profiles.RemoveAll(p => p.Id == id);
        saved.Save();
    }
    internal async Task<AiCredentials> SetActiveProfileAsync(string? id, CancellationToken token)
    {
        using var gate = await AiCredentials.LockAsync(token);
        var saved = AiCredentials.Load();
        if (saved.ActiveProfileId != id)
        {
            saved.SetActiveProfile(id);
            saved.Save();
        }
        return saved;
    }
    internal async Task<AiCredentials> DeactivateProfileAsync(string id, CancellationToken token)
    {
        using var gate = await AiCredentials.LockAsync(token);
        var saved = AiCredentials.Load();
        if (saved.ActiveProfileId == id)
        {
            saved.SetActiveProfile(null);
            saved.Save();
        }
        return saved;
    }
}
