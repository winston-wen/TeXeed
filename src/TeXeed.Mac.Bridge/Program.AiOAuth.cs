using System.Net;
using System.Security.Cryptography;
using System.Text.Json;
using TeXeed.App.AI;
using TeXeed.App.Services;

namespace TeXeed.Mac.Bridge;

internal static partial class Program
{
    private static async Task<object> ExecuteAiOAuthAsync(BridgeRequest request, BridgeOutput? output, CancellationToken token)
    {
        using var client = new HttpClient(new HttpClientHandler { AllowAutoRedirect = false })
        { Timeout = TimeSpan.FromSeconds(45), MaxResponseContentBufferSize = 1_048_576 };
        try
        {
            if (request.Command == BridgeCommand.AiOAuthLogin)
            {
                if (output is null) throw new InvalidOperationException("登录需要 macOS 应用打开授权地址。");
                // The URL (including state and any reauthentication hint) travels only over the private bridge pipe.
                var host = await OAuthHostAsync(token);
                return await MacChatGptOAuth.LoginAsync(client, host, request.OAuthAccount,
                    url => output.Publish(new("oauthAuthorize", url.AbsoluteUri)), token);
            }
            var profile = MacAiProfiles.Load().Get(Required(request.ProfileId, "profileId"), onlyActive: false);
            if (profile.Kind != "chatgpt") throw new InvalidOperationException("所选连接不使用 ChatGPT 登录。");
            var account = Required(request.OAuthAccount, "oauthAccount");
            using var competingRefresh = await MacAiProfiles.LockAsync(Path.Combine(AiStorage.Home,
                "oauth-refresh-" + AiStorage.Hash(profile.Id) + ".lock"), token);
            if (request.Command == BridgeCommand.AiOAuthRevoke)
            {
                using var deadline = CancellationTokenSource.CreateLinkedTokenSource(token);
                deadline.CancelAfter(TimeSpan.FromSeconds(12));
                return await MacChatGptOAuth.RevokeAsync(client, account, deadline.Token);
            }
            return await MacChatGptOAuth.RefreshAsync(client, account, token);
        }
        catch (OperationCanceledException) when (!token.IsCancellationRequested)
        { throw new InvalidOperationException("ChatGPT 授权或请求超时，请重新登录。"); }
        catch (Exception error) when (error is HttpRequestException or HttpListenerException or CryptographicException or
            JsonException or FormatException or KeyNotFoundException)
        { throw new InvalidOperationException("无法完成 ChatGPT 授权，请检查网络或重新登录。"); }
    }

    private static async Task<string> OAuthHostAsync(CancellationToken token)
    {
        var path = Path.Combine(AiStorage.Home, "oauth-host-id");
        using var access = await MacAiProfiles.LockAsync(path + ".lock", token);
        var previous = AtomicFile.ReadTextIfPresent(path);
        if (previous is not null)
        {
            if (!Guid.TryParseExact(previous.Trim(), "D", out var saved))
                throw new InvalidOperationException("本机 ChatGPT 注册标识无法读取。");
            return "urn:uuid:" + saved;
        }
        var host = Guid.NewGuid().ToString();
        var temporary = path + "." + Guid.NewGuid().ToString("N");
        try
        {
            await File.WriteAllTextAsync(temporary, host, token);
            AtomicFile.Replace(temporary, path);
            return "urn:uuid:" + host;
        }
        finally { File.Delete(temporary); }
    }
}
