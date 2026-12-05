using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using TeXeed.App.AI;
using TeXeed.Mac.Bridge;

const string Host = "urn:uuid:1d50bff2-74df-4837-be7d-8833e7880fc4";
using var simulatedIssuer = new LocalIssuer();
using var issuerClient = new HttpClient(simulatedIssuer) { Timeout = TimeSpan.FromSeconds(5) };
using var callbackClient = new HttpClient(new HttpClientHandler { UseProxy = false }) { Timeout = TimeSpan.FromSeconds(5) };
using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(30));

var login = await SignInAsync(null, checkState: true);
Check(login is { ClientId: LocalIssuer.Client, Subject: LocalIssuer.Subject, Email: "fixture@example.invalid",
      AccessToken: "simulated-access", RefreshToken: "simulated-refresh" }, "Signed result did not materialize as a credential");
Check(login.ExpiresAt > DateTimeOffset.UtcNow.ToUnixTimeSeconds(), "Initial expiry is missing");
Check(!login.ToString().Contains(login.RefreshToken, StringComparison.Ordinal), "Diagnostic display included a credential");
var fresh = await MacChatGptOAuth.RefreshAsync(issuerClient, login, deadline.Token);
Check(ReferenceEquals(fresh, login) && simulatedIssuer.Exchanges == 1, "A current account unnecessarily refreshed");

var expired = login with { ExpiresAt = 1 };
var refreshed = await MacChatGptOAuth.RefreshAsync(issuerClient, expired, deadline.Token);
Check(refreshed is { ClientId: LocalIssuer.Client, Subject: LocalIssuer.Subject,
      AccessToken: "rotated-access", RefreshToken: "rotated-refresh" }, "An expired account did not refresh correctly");
Check(simulatedIssuer.Exchanges == 2 && refreshed.ExpiresAt > expired.ExpiresAt, "Expected one exchange and extended expiration");

simulatedIssuer.OtherSubject = true;
await RejectAsync<InvalidOperationException>(() => MacChatGptOAuth.RefreshAsync(issuerClient, expired, deadline.Token),
    "Signed refresh for a different subject");
await RejectAsync<InvalidOperationException>(() => SignInAsync(login), "Relogin with the wrong account");
simulatedIssuer.OtherSubject = false;

simulatedIssuer.BadNonce = true;
await RejectAsync<CryptographicException>(() => SignInAsync(null), "Wrong nonce on a signed identity");
simulatedIssuer.BadNonce = false;
simulatedIssuer.BadSignature = true;
await RejectAsync<CryptographicException>(() => SignInAsync(null), "Incorrect identity signature");
simulatedIssuer.BadSignature = false;
simulatedIssuer.NoScope = true;
await RejectAsync<InvalidOperationException>(() => SignInAsync(null), "Missing service-use scope");
simulatedIssuer.NoScope = false;

simulatedIssuer.FailRevocation = true;
Check(await MacChatGptOAuth.RevokeAsync(issuerClient, refreshed, deadline.Token) is false &&
      simulatedIssuer.Revocations == 2, "Revocation did not retry once after a remote error");
simulatedIssuer.FailRevocation = false;
Check(await MacChatGptOAuth.RevokeAsync(issuerClient, refreshed, deadline.Token) &&
      simulatedIssuer.Revocations == 3, "Revocation did not use the signed registration and current refresh token");
simulatedIssuer.RevocationEndpoint = "https://auth.openai.com.example.invalid/revoke";
Check(await MacChatGptOAuth.RevokeAsync(issuerClient, refreshed, deadline.Token) is false &&
      simulatedIssuer.Revocations == 3, "Revocation transmitted a credential to an unrelated issuer");

var cancelled = new TaskCompletionSource<Uri>(TaskCreationOptions.RunContinuationsAsynchronously);
using (var stop = CancellationTokenSource.CreateLinkedTokenSource(deadline.Token))
{
    var stillWaiting = MacChatGptOAuth.LoginAsync(issuerClient, Host, null, uri => cancelled.TrySetResult(uri), stop.Token);
    var announced = await cancelled.Task.WaitAsync(deadline.Token);
    Check(announced.AbsolutePath == "/api/accounts/authorize", "Browser was not offered the authorization URL");
    var attempted = simulatedIssuer.Exchanges;
    stop.Cancel();
    await RejectAsync<OperationCanceledException>(() => stillWaiting, "Cancelled wait on a real loopback listener");
    Check(simulatedIssuer.Exchanges == attempted, "Cancellation made a token request");
}
Console.WriteLine("PASS: local callback, PKCE, signed identity, refresh, issuer-bound revocation with retry, and cancellation.");

async Task<MacChatGptCredential> SignInAsync(MacChatGptCredential? previous, bool checkState = false)
{
    var announced = new TaskCompletionSource<Uri>(TaskCreationOptions.RunContinuationsAsynchronously);
    var pending = MacChatGptOAuth.LoginAsync(issuerClient, Host, previous, uri => announced.TrySetResult(uri), deadline.Token);
    var url = await announced.Task.WaitAsync(deadline.Token);
    Check(url.Scheme == "https" && url.Host == "auth.openai.com" && url.IsDefaultPort &&
          url.AbsolutePath == "/api/accounts/authorize", "Authorization did not use the fixed HTTPS issuer");
    var query = LocalIssuer.Values(url.Query);
    Check(query["ext_agent_host_id"] == Host && query["resource"] == ChatGptLogin.Resource &&
          query["code_challenge_method"] == "S256" && query["response_type"] == "code", "Missing PKCE or host metadata");
    Check(query["scope"] == ChatGptLogin.Scopes && query["state"] != query["nonce"], "Scopes or correlation fields are invalid");
    var callback = new Uri(query["redirect_uri"]);
    Check(callback.Host == "127.0.0.1" && callback.AbsolutePath == "/auth/callback", "Code callback is not bound to local IPv4");
    if (previous is not null)
        Check(query["client_id"] == previous.ClientId && query["id_token_hint"] == previous.IdToken &&
              query["login_hint"] == previous.Email, "Relogin did not retain the selected registration");
    else
        Check(query["client_id"] == "dynamic_agent_client" && query["agent_name_hint"] == "TeXeed",
              "First login did not announce the TeXeed host");
    simulatedIssuer.Authorization = query;
    if (checkState)
    {
        using var wrong = await callbackClient.GetAsync(callback + "?state=incorrect&code=untrusted", deadline.Token);
        Check(wrong.StatusCode == HttpStatusCode.BadRequest && simulatedIssuer.Exchanges == 0 && !pending.IsCompleted,
              "Wrong-state callback advanced the authorization flow");
    }
    using var received = await callbackClient.GetAsync(callback + "?state=" + Uri.EscapeDataString(query["state"]) +
        "&client_id=" + LocalIssuer.Client + "&code=one-time-fixture-code", deadline.Token);
    Check(received.IsSuccessStatusCode && received.Headers.CacheControl?.NoStore == true &&
          received.Headers.Contains("Content-Security-Policy"), "Browser result did not restrict caching and page content");
    return await pending.WaitAsync(deadline.Token);
}

static void Check(bool condition, string message)
{
    if (!condition) throw new InvalidOperationException(message);
}

static async Task RejectAsync<T>(Func<Task> run, string purpose) where T : Exception
{
    try { await run(); }
    catch (T) { return; }
    throw new InvalidOperationException(purpose + " was not rejected");
}

sealed class LocalIssuer : HttpMessageHandler
{
    internal const string Client = "fixture-registration";
    internal const string Subject = "fixture-account";
    private const string Key = "local-rsa";
    private readonly RSA signing = RSA.Create(2048);
    internal Dictionary<string, string>? Authorization { get; set; }
    internal int Exchanges { get; private set; }
    internal bool OtherSubject { get; set; }
    internal bool BadNonce { get; set; }
    internal bool BadSignature { get; set; }
    internal bool NoScope { get; set; }
    internal bool FailRevocation { get; set; }
    internal string RevocationEndpoint { get; set; } = "https://auth.openai.com/test-revoke";
    internal int Revocations { get; private set; }

    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
    {
        var address = request.RequestUri!;
        if (address.Scheme != "https" || address.Host != "auth.openai.com" || !address.IsDefaultPort)
            throw new InvalidOperationException("Unexpected authentication origin");
        if (request.Method == HttpMethod.Get && address.AbsolutePath == "/.well-known/openid-configuration")
            return Json(new { revocation_endpoint = RevocationEndpoint });
        if (request.Method == HttpMethod.Post && address.AbsolutePath == "/test-revoke")
        {
            var form = Values(await request.Content!.ReadAsStringAsync(ct));
            if (form["client_id"] != Client || form["token"] != "rotated-refresh" ||
                form["token_type_hint"] != "refresh_token" || form.Count != 3)
                throw new InvalidOperationException("The revocation request did not bind the refresh token");
            Revocations++;
            return FailRevocation ? new HttpResponseMessage(HttpStatusCode.ServiceUnavailable) : Json(new { });
        }
        if (request.Method == HttpMethod.Get && address.AbsolutePath == "/.well-known/jwks.json")
        {
            var rsa = signing.ExportParameters(false);
            return Json(new { keys = new[] { new { kid = Key, kty = "RSA", n = Encode(rsa.Modulus!), e = Encode(rsa.Exponent!) } } });
        }
        if (request.Method != HttpMethod.Post || address.AbsolutePath != "/api/accounts/oauth/token")
            throw new InvalidOperationException("Unexpected authentication path");
        Exchanges++;
        var fields = Values(await request.Content!.ReadAsStringAsync(ct));
        if (fields["client_id"] != Client || fields["resource"] != ChatGptLogin.Resource)
            throw new InvalidOperationException("Missing bound client or resource");
        var refresh = fields["grant_type"] == "refresh_token";
        if (refresh)
        {
            if (fields["refresh_token"] != "simulated-refresh")
                throw new InvalidOperationException("Refresh used an unrelated rotating token");
        }
        else
        {
            var authorization = Authorization ?? throw new InvalidOperationException("Token exchange unexpectedly preceded authorization");
            if (fields["grant_type"] != "authorization_code" || fields["code"] != "one-time-fixture-code" ||
                fields["redirect_uri"] != authorization["redirect_uri"] ||
                Encode(SHA256.HashData(Encoding.ASCII.GetBytes(fields["code_verifier"]))) != authorization["code_challenge"])
                throw new InvalidOperationException("Token request did not verify the announced PKCE challenge");
        }
        return Json(new
        {
            token_type = "Bearer",
            scope = NoScope ? "openid" : ChatGptLogin.Scopes,
            access_token = refresh ? "rotated-access" : "simulated-access",
            refresh_token = refresh ? "rotated-refresh" : "simulated-refresh",
            id_token = Identity(refresh),
            expires_in = 3600
        });
    }

    private string Identity(bool refreshing)
    {
        var now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
        var payload = new Dictionary<string, object>
        {
            ["iss"] = ChatGptLogin.Issuer, ["aud"] = new[] { Client }, ["exp"] = now + 3600, ["iat"] = now,
            ["sub"] = OtherSubject ? "different-account" : Subject, ["email"] = "fixture@example.invalid"
        };
        if (!refreshing) payload["nonce"] = BadNonce ? "unrelated-nonce" : Authorization!["nonce"];
        var signingInput = Encode(JsonSerializer.SerializeToUtf8Bytes(new { alg = "RS256", kid = Key })) + "." +
                           Encode(JsonSerializer.SerializeToUtf8Bytes(payload));
        var data = Encoding.ASCII.GetBytes(signingInput);
        if (BadSignature) data[^1] ^= 1;
        return signingInput + "." + Encode(signing.SignData(data, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1));
    }

    private static string Encode(byte[] value) => ChatGptLogin.Base64Url(value);

    private static HttpResponseMessage Json<T>(T value) => new(HttpStatusCode.OK)
    {
        Content = new StringContent(JsonSerializer.Serialize(value), Encoding.UTF8, "application/json")
    };

    internal static Dictionary<string, string> Values(string query) => query.TrimStart('?').Split('&')
        .Select(value => value.Split('=', 2)).ToDictionary(part => WebUtility.UrlDecode(part[0]), part => WebUtility.UrlDecode(part[1]), StringComparer.Ordinal);

    protected override void Dispose(bool disposing)
    {
        if (disposing) signing.Dispose();
        base.Dispose(disposing);
    }
}
