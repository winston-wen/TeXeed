using System.Text.Json;
using TeXeed.App.AI;

namespace TeXeed.Mac.Bridge;

internal sealed record MacChatGptCredential(string ClientId, string Subject, string Email, string AccessToken,
    string RefreshToken, string IdToken, string Scope, long ExpiresAt)
{
    internal static MacChatGptCredential FromAccount(AiAccount account)
    {
        var result = new MacChatGptCredential(account.ClientId, account.Subject, account.Email, account.AccessToken,
            account.RefreshToken, account.IdToken, account.Scope, account.ExpiresAt.ToUnixTimeSeconds());
        result.Validate();
        return result;
    }

    internal AiAccount ToAccount()
    {
        Validate();
        return new AiAccount
        {
            ClientId = ClientId, Subject = Subject, Email = Email, AccessToken = AccessToken, Scope = Scope,
            RefreshToken = RefreshToken, IdToken = IdToken, ExpiresAt = DateTimeOffset.FromUnixTimeSeconds(ExpiresAt)
        };
    }

    private void Validate()
    {
        static bool BoundedToken(string? value, int limit) => value is { } && value.Length <= limit &&
            !value.Any(character => char.IsControl(character) || char.IsWhiteSpace(character));
        if (!BoundedToken(ClientId, 512) || string.IsNullOrEmpty(ClientId) || ClientId == "dynamic_agent_client" ||
            !BoundedToken(Subject, 512) || string.IsNullOrEmpty(Subject) || Email is null || Email.Length > 512 ||
            !BoundedToken(AccessToken, 65_536) || string.IsNullOrEmpty(AccessToken) ||
            !BoundedToken(RefreshToken, 65_536) || !BoundedToken(IdToken, 65_536) ||
            Scope is null || Scope.Length > 8192 ||
            !Scope.Split(' ', StringSplitOptions.RemoveEmptyEntries).Contains("chatgpt.tokens.use.direct", StringComparer.Ordinal) ||
            ExpiresAt is <= 0 or > 253_402_300_799)
            throw new InvalidOperationException("ChatGPT 凭据无效，请重新登录。");
    }

    public override string ToString() => nameof(MacChatGptCredential);
}

internal static class MacChatGptOAuth
{
    internal static async Task<MacChatGptCredential> LoginAsync(HttpClient client, string host, MacChatGptCredential? previous,
        Action<Uri> authorize, CancellationToken token)
    {
        var saved = await new ChatGptLogin(client).LoginAsync(host, previous?.ToAccount(), authorize, token);
        return MacChatGptCredential.FromAccount(saved);
    }

    internal static async Task<MacChatGptCredential> RefreshAsync(HttpClient client, MacChatGptCredential credential, CancellationToken token)
    {
        var account = credential.ToAccount();
        if (account.ExpiresAt > DateTimeOffset.UtcNow.AddMinutes(2)) return credential;
        var response = await new ChatGptLogin(client).RefreshTokensAsync(account, token);
        ChatGptLogin.ApplyTokens(account, response);
        return MacChatGptCredential.FromAccount(account);
    }

    internal static async Task<bool> RevokeAsync(HttpClient client, MacChatGptCredential credential, CancellationToken token)
    {
        var account = credential.ToAccount();
        if (account.RefreshToken.Length == 0) return false;
        try
        {
            using var metadata = JsonDocument.Parse(await client.GetStringAsync(
                ChatGptLogin.Issuer + "/.well-known/openid-configuration", token));
            if (!metadata.RootElement.TryGetProperty("revocation_endpoint", out var address) ||
                address.ValueKind != JsonValueKind.String ||
                !Uri.TryCreate(address.GetString(), UriKind.Absolute, out var endpoint) ||
                endpoint.Scheme != Uri.UriSchemeHttps || endpoint.Host != "auth.openai.com" ||
                !endpoint.IsDefaultPort || endpoint.UserInfo.Length > 0 || endpoint.Fragment.Length > 0)
                return false;

            for (var attempt = 0; attempt < 2; attempt++)
            {
                if (attempt > 0) await Task.Delay(500, token);
                using var form = new FormUrlEncodedContent(new Dictionary<string, string>
                {
                    ["token"] = account.RefreshToken,
                    ["token_type_hint"] = "refresh_token",
                    ["client_id"] = account.ClientId
                });
                using var result = await client.PostAsync(endpoint, form, token);
                if (result.IsSuccessStatusCode) return true;
            }
        }
        catch (Exception error) when (error is HttpRequestException or JsonException or InvalidOperationException or OperationCanceledException)
        { }
        return false;
    }
}
