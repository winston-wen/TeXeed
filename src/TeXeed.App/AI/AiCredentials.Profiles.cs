using System.Text.Json;
using System.Text.Json.Serialization;

namespace TeXeed.App.AI;

internal sealed class AiConnectionProfile
{
    internal const string ChatGpt = "chatgpt";
    internal const string Magpie = "magpie";
    internal const string LegacyApiKey = "api-key";
    internal const string DefaultMagpieBaseUrl = "http://127.0.0.1:3425/v1";

    public string Id { get; set; } = Guid.NewGuid().ToString("N");
    public string Kind { get; set; } = "";
    public string Name { get; set; } = "";
    public AiAccount? Account { get; set; }
    public string BaseUrl { get; set; } = "";
    public string GatewayKey { get; set; } = "";
    public string ApiKey { get; set; } = "";
    public string Model { get; set; } = "";
    public string ReasoningEffort { get; set; } = "";
    [JsonExtensionData] public Dictionary<string, JsonElement>? Extra { get; set; }

    internal string KindLabel => Kind switch { ChatGpt => "ChatGPT OAuth", Magpie => "Magpie", LegacyApiKey => "API Key", _ => Kind };
    internal string DisplayName => string.IsNullOrWhiteSpace(Name) ? KindLabel : Name;
    internal bool IsReady => Kind switch
    {
        ChatGpt => Account?.AccessToken.Length > 0,
        Magpie => !string.IsNullOrWhiteSpace(BaseUrl),
        LegacyApiKey => !string.IsNullOrWhiteSpace(ApiKey),
        _ => false
    };

    // Keep a running turn on its original account and endpoint, including when a profile is edited.
    // OAuth refresh and cosmetic renaming preserve the identity.
    internal string Identity => Kind switch
    {
        ChatGpt => $"{Id}:chatgpt:{Account?.ClientId}:{Account?.Subject}",
        Magpie => $"{Id}:magpie:{AiStorage.Hash(BaseUrl + "\n" + GatewayKey)}",
        LegacyApiKey => $"{Id}:key:{AiStorage.Hash(ApiKey)}",
        _ => $"{Id}:unavailable"
    };
}

internal sealed partial class AiCredentials
{
    // Older files contain one API key and ChatGPT registrations selected by client ID.
    // Deterministic migrated IDs also identify profiles before their first write to disk.
    internal static AiCredentials Read(ReadOnlyMemory<byte> data)
    {
        using var doc = JsonDocument.Parse(data);
        var root = doc.RootElement;
        var saved = root.Deserialize<AiCredentials>() ?? throw new JsonException("连接设置为空。");
        if (root.TryGetProperty(nameof(Profiles), out _)) return saved;
        if (root.TryGetProperty(nameof(ActiveClient), out var client)) saved.ActiveClient = client.GetString();
        if (root.TryGetProperty(nameof(Accounts), out var accounts)) saved.Accounts = accounts.Deserialize<List<AiAccount>>() ?? [];
        if (root.TryGetProperty(nameof(ApiKey), out var key)) saved.ApiKey = key.GetString() ?? "";
        if (root.TryGetProperty(nameof(UseApiKey), out var use) && use.ValueKind == JsonValueKind.True)
            saved.ActiveProfileId = saved.Profiles.FirstOrDefault(p => p.Kind == AiConnectionProfile.LegacyApiKey && p.IsReady)?.Id;
        if (!saved.HasConnection) saved.ActiveProfileId = null;
        saved.StoreActiveDefaults();
        foreach (var oldField in new[] { nameof(ActiveClient), nameof(Accounts), nameof(ApiKey), nameof(UseApiKey) })
            saved.Extra?.Remove(oldField);
        return saved;
    }

    // Compatibility for callers that still construct credentials using the old settings fields.
    private string? _legacyClient;
    [JsonIgnore] public string? ActiveClient
    {
        get => Active?.ClientId ?? _legacyClient;
        set
        {
            _legacyClient = value;
            if (!UseApiKey) ActiveProfileId = Profiles.FirstOrDefault(p => p.Kind == AiConnectionProfile.ChatGpt && p.Account?.ClientId == value)?.Id;
        }
    }
    [JsonIgnore] public AiAccount? Active => ActiveProfile?.Account;
    [JsonIgnore] public List<AiAccount> Accounts
    {
        get => Profiles.Where(p => p.Kind == AiConnectionProfile.ChatGpt && p.Account is not null).Select(p => p.Account!).ToList();
        set
        {
            Profiles.RemoveAll(p => p.Kind == AiConnectionProfile.ChatGpt);
            for (int i = 0; i < value.Count; i++)
            {
                var a = value[i];
                var label = a.WorkspaceName;
                if (string.IsNullOrWhiteSpace(label)) label = value.Count == 1 ? "未命名工作区" : $"未命名工作区 {i + 1}";
                Profiles.Add(new() { Id = "oauth-" + AiStorage.Hash($"{i}:{a.ClientId}:{a.Subject}"),
                    Kind = AiConnectionProfile.ChatGpt, Name = label, Account = a });
            }
            ActiveClient = _legacyClient;
        }
    }
    [JsonIgnore] public bool UseApiKey
    {
        get => ActiveProfile?.Kind == AiConnectionProfile.LegacyApiKey;
        set
        {
            if (value)
            {
                _legacyClient = ActiveClient;
                ActiveProfileId = LegacyKeyProfile().Id;
            }
            else if (UseApiKey) ActiveProfileId = Profiles.FirstOrDefault(p => p.Account?.ClientId == _legacyClient && p.Kind == AiConnectionProfile.ChatGpt)?.Id;
        }
    }
    [JsonIgnore] public string ApiKey
    {
        get => Profiles.FirstOrDefault(p => p.Kind == AiConnectionProfile.LegacyApiKey)?.ApiKey ?? "";
        set
        {
            if (value.Length != 0 || Profiles.Any(p => p.Kind == AiConnectionProfile.LegacyApiKey))
                LegacyKeyProfile().ApiKey = value;
        }
    }
    private AiConnectionProfile LegacyKeyProfile()
    {
        var profile = Profiles.FirstOrDefault(p => p.Kind == AiConnectionProfile.LegacyApiKey);
        if (profile is not null) return profile;
        profile = new() { Id = "legacy-api-key", Kind = AiConnectionProfile.LegacyApiKey, Name = "API Key" };
        Profiles.Add(profile);
        return profile;
    }
}
