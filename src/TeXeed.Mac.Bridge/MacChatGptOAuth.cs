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
}
