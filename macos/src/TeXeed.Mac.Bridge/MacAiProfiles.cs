using System.Text.Json;
using TeXeed.App.AI;
using TeXeed.App.Services;

namespace TeXeed.Mac.Bridge;

internal sealed record MacAiProfile(string Id, string Name, string BaseUrl, string Model, string ReasoningEffort, string Kind,
    [property: System.Text.Json.Serialization.JsonIgnore(Condition = System.Text.Json.Serialization.JsonIgnoreCondition.WhenWritingNull)]
    string? ExecutablePath = null)
{
    internal bool IsAgy => Kind == "agy";

    internal MacAiProfile Normalize()
    {
        if (string.IsNullOrWhiteSpace(Id) || Id.Length > 128 || Id.Any(c => !char.IsAsciiLetterOrDigit(c) && c is not ('-' or '_')))
            throw new ArgumentException("连接 ID 无效。");
        if (string.IsNullOrWhiteSpace(Name) || Name.Length > 200) throw new ArgumentException("请填写 1–200 字的连接名称。");
        if (Kind is not ("responses" or "magpie" or "chatgpt" or "agy")) throw new ArgumentException("请选择有效的 AI 连接类型。");
        if (IsAgy)
        {
            var executable = ExecutablePath?.Trim();
            if (!string.IsNullOrEmpty(executable) && (!Path.IsPathFullyQualified(executable) || executable.Any(char.IsControl)))
                throw new ArgumentException("请输入 agy 可执行文件的绝对路径，或留空让 TeXeed 自动查找。");
            return this with
            {
                Name = Name.Trim(), BaseUrl = "", ExecutablePath = string.IsNullOrEmpty(executable) ? null : Path.GetFullPath(executable),
                Model = Model?.Trim() ?? "", ReasoningEffort = ReasoningEffort?.Trim() ?? ""
            };
        }
        if (Kind == "chatgpt")
        {
            if (!string.IsNullOrWhiteSpace(BaseUrl) &&
                !string.Equals(BaseUrl.Trim().TrimEnd('/'), ChatGptLogin.Resource, StringComparison.OrdinalIgnoreCase))
                throw new ArgumentException("ChatGPT 登录的 API 地址由服务固定。");
            return this with
            {
                Name = Name.Trim(), BaseUrl = ChatGptLogin.Resource, ExecutablePath = null,
                Model = Model?.Trim() ?? "", ReasoningEffort = ReasoningEffort?.Trim() ?? ""
            };
        }
        if (!Uri.TryCreate(BaseUrl?.Trim(), UriKind.Absolute, out var uri) || string.IsNullOrWhiteSpace(uri.Host)
            || !(uri.Scheme == Uri.UriSchemeHttps || uri.Scheme == Uri.UriSchemeHttp && uri.IsLoopback)
            || uri.UserInfo.Length != 0 || uri.Query.Length != 0 || uri.Fragment.Length != 0)
            throw new ArgumentException("请输入 HTTPS 地址或本机回环 HTTP 地址。地址不能包含账号、查询或片段。");
        var path = uri.AbsolutePath.TrimEnd('/');
        if (path.Length == 0) path = "/v1";
        if (Kind == "magpie" && !path.EndsWith("/v1", StringComparison.Ordinal))
            throw new ArgumentException("Magpie 的 API 地址应以 /v1 结尾。");
        return this with
        {
            Name = Name.Trim(), BaseUrl = uri.GetLeftPart(UriPartial.Authority) + path, ExecutablePath = null,
            Model = Model?.Trim() ?? "", ReasoningEffort = ReasoningEffort?.Trim() ?? ""
        };
    }

    internal string Bearer(string? input)
    {
        if (IsAgy) return "";
        var key = input?.Trim() ?? "";
        if (key.Any(c => char.IsWhiteSpace(c) || char.IsControl(c))) throw new ArgumentException("密钥不能包含空格或换行。");
        if (key.Length > 0) return key;
        if (Kind == "chatgpt") throw new InvalidOperationException("请在 AI 设置中登录所选的 ChatGPT 账号。");
        if (!new Uri(BaseUrl).IsLoopback) throw new InvalidOperationException("请在 AI 设置中填写该连接的密钥。");
        return Kind == "magpie" ? "magpie-texeed" : "";
    }

    internal void RequireResponses()
    {
        if (IsAgy)
            throw new InvalidOperationException("Antigravity CLI (agy) 当前仅用于讨论。此操作需要 ChatGPT、Responses 或 Magpie 连接。");
    }
}

internal sealed record MacAiProfiles(List<MacAiProfile> Profiles, string? ActiveProfileId)
{
    private static string Location => Path.Combine(AiStorage.Home, "mac-profiles.json");

    internal static MacAiProfiles Load()
    {
        var json = AtomicFile.ReadTextIfPresent(Location);
        return json is null ? new([], null) : JsonSerializer.Deserialize<MacAiProfiles>(json)
            ?? throw new InvalidDataException("AI 连接设置为空。");
    }

    internal MacAiProfile Get(string? profileId, bool onlyActive)
    {
        var id = profileId ?? ActiveProfileId;
        if (id is null || onlyActive && id != ActiveProfileId) throw new InvalidOperationException("请先在 AI 设置中激活连接。");
        return Profiles.FirstOrDefault(profile => profile.Id == id)?.Normalize()
            ?? throw new InvalidOperationException("AI 连接已删除。");
    }

    internal static async Task<MacAiProfiles> ChangeAsync(Func<MacAiProfiles, MacAiProfiles> mutation, CancellationToken ct, bool skipUnchanged = false)
    {
        using var access = await LockAsync(Location + ".lock", ct);
        var previous = Load();
        var saved = mutation(previous);
        if (skipUnchanged && ReferenceEquals(previous, saved)) return saved;
        ct.ThrowIfCancellationRequested();
        var temporary = Location + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            using (var file = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                JsonSerializer.Serialize(file, saved);
                file.Flush(flushToDisk: true);
            }
            AtomicFile.Replace(temporary, Location);
            return saved;
        }
        finally { File.Delete(temporary); }
    }

    internal static async Task<FileStream> LockAsync(string path, CancellationToken ct)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var elapsed = System.Diagnostics.Stopwatch.StartNew();
        while (true)
        {
            ct.ThrowIfCancellationRequested();
            try { return new FileStream(path, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None); }
            catch (IOException) when (elapsed.Elapsed < TimeSpan.FromSeconds(5)) { await Task.Delay(80, ct); }
        }
    }
}
