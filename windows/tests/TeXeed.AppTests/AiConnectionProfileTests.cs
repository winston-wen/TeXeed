using System.IO;
using System.Net;
using System.Net.Http;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using TeXeed.App.AI;

internal static partial class Program
{
    private static void CheckProfile(bool passed, string message)
    {
        if (!passed) throw new InvalidOperationException(message);
    }

    private static async Task CheckAiConnectionProfilesAsync()
    {
        var testHome = Environment.GetEnvironmentVariable("TEXEED_HOME") ?? throw new Exception("Missing isolated test home");
        Environment.SetEnvironmentVariable("TEXEED_HOME", Path.Combine(testHome, "connections-" + Guid.NewGuid().ToString("N")));
        try { await ExerciseAiConnectionProfilesAsync(); }
        finally { Environment.SetEnvironmentVariable("TEXEED_HOME", testHome); }
    }

    private static async Task ExerciseAiConnectionProfilesAsync()
    {
        var token = CancellationToken.None;
        var legacy = """
            {"HostId":"urn:uuid:mock","ActiveClient":"c","Accounts":[
            {"ClientId":"c","Subject":"one","AccessToken":"mock-oauth","ExpiresAt":"2099-01-01T00:00:00Z","ExtraAccount":"preserved"},
            {"ClientId":"c","Subject":"two","AccessToken":"mock-other","ExpiresAt":"2099-01-01T00:00:00Z"}],
            "UseApiKey":false,"ApiKey":"mock-api","Model":"old-model","ReasoningEffort":"high","ExtraRoot":{"version":42}}
            """;
        var credentials = AiCredentials.Read(Encoding.UTF8.GetBytes(legacy));
        var emptyKey = AiCredentials.Read("""{"UseApiKey":true,"ApiKey":""}"""u8.ToArray());
        var signedOut = AiCredentials.Read("""{"ActiveClient":"old","Accounts":[{"ClientId":"old","Subject":"s","AccessToken":""}]}"""u8.ToArray());
        CheckProfile(emptyKey.Profiles.Count == 0 && emptyKey.ActiveProfileId is null && signedOut.Profiles.Count == 1
            && signedOut.ActiveProfileId is null, "Migration selected unusable credentials or invented an API key");
        var active = credentials.ActiveProfileId!;
        var reconstructed = AiCredentials.Read(Encoding.UTF8.GetBytes(legacy));
        CheckProfile(credentials.Profiles.Count == 3 && credentials.Active?.Subject == "one" && reconstructed.ActiveProfileId == active,
            "Legacy registrations or selected connection changed during migration");
        credentials.Profiles.Add(new() { Id = "future", Kind = "fixture-future", Extra = new() { ["Future"] = JsonSerializer.SerializeToElement("yes") } });
        credentials.Save();
        credentials = AiCredentials.Load();
        CheckProfile(credentials.ActiveProfileId == active && credentials.Model == "old-model" && credentials.ReasoningEffort == "high"
            && credentials.Extra?["ExtraRoot"].GetProperty("version").GetInt32() == 42
            && credentials.Active?.Extra?["ExtraAccount"].GetString() == "preserved"
            && credentials.Profiles.Last().Extra?["Future"].GetString() == "yes", "Credentials lost unknown data or legacy defaults");
        var handler = new ProfileGatewayHandler();
        using var connection = new AiConnection(handler);
        var magpie = await connection.SaveMagpieAsync(null, "本机网关", "http://127.0.0.1:3425", "mock-gateway", token);
        var second = await connection.SaveMagpieAsync(null, "同一网关", "http://127.0.0.1:3425/v1/", "mock-other", token);
        CheckProfile(magpie != second && AiCredentials.Load().ActiveProfileId == active, "Adding another profile replaced active credentials");
        await connection.SetActiveProfileAsync(magpie, token);
        var defaults = new AiProfileDefaults(connection.ConnectionIdentity, "codex/fixture", "max");
        await connection.SaveMagpieAsync(magpie, "本机网关", "http://127.0.0.1:3425", null, token, defaults);
        await connection.SetActiveProfileAsync(active, token);
        CheckProfile(AiCredentials.Load().Model == "old-model" && AiCredentials.Load().ReasoningEffort == "high", "OAuth migration lost its saved model and effort");
        await connection.SetActiveProfileAsync(magpie, token);
        CheckProfile(AiCredentials.Load().Model == "codex/fixture" && AiCredentials.Load().ReasoningEffort == "max", "Reactivating a profile lost its model or effort");
        var identity = connection.ConnectionIdentity;
        var catalog = await connection.ModelsAsync(token, identity);
        var model = catalog.Single();
        CheckProfile(model.Id == "codex/fixture" && model.Name == "Model" && model.ReasoningEfforts.SequenceEqual(["high", "max"])
            && model.ContextWindow == 32000, "Prefixed Magpie model IDs or catalog capabilities were lost");
        var preflight = await connection.CheckMagpieAsync("http://127.0.0.1:3425/v1", "mock-gateway", token);
        CheckProfile(preflight.Single().Id == model.Id, "Magpie identity probe or catalog failed");
        await connection.RenameProfileAsync(magpie, "新名称", token);
        await connection.SaveMagpieAsync(second, "另一个", "http://127.0.0.1:3425/v1", null, token);
        await connection.DeactivateProfileAsync(second, token);
        CheckProfile(connection.ConnectionIdentity == identity && AiCredentials.Load().ActiveProfileId == magpie, "Editing or deactivating another profile changed the active route");
        await new AiResponses(connection).RunAsync(model.Id, [], [], [], _ => { }, _ => { }, token, "high",
            toolRunner: (_, _, _) => Task.FromResult("host-tool-output"), connectionIdentity: identity);
        CheckProfile(handler.Posts == 2 && handler.SawToolResult, "The local TeXeed tool result did not reach the original gateway");
        using (var switched = new AiConnection(new ProfileGatewayHandler { BeforeTool = () => connection.SetActiveProfileAsync(second, token) }))
        {
            var localCalls = 0;
            try
            {
                await new AiResponses(switched).RunAsync(model.Id, [], [], [], _ => { }, _ => { }, token, "high",
                    toolRunner: (_, _, _) => { localCalls++; return Task.FromResult("host inventory"); }, connectionIdentity: identity);
                throw new Exception("An in-flight tool request survived a credential switch");
            }
            catch (InvalidOperationException ex) when (ex.Message.Contains("改变")) { }
            CheckProfile(localCalls == 1, "A model command ran locally after its connection changed");
            await connection.SetActiveProfileAsync(magpie, token);
        }
        await connection.SaveMagpieAsync(magpie, "新名称", "http://127.0.0.1:3425/v1", "mock-rotated", token, defaults);
        CheckProfile(AiCredentials.Load().Model == "" && AiCredentials.Load().ReasoningEffort == "", "A credential change applied an outdated draft model and effort");
        try { using var discarded = await connection.PostResponsesAsync("{}", identity, token); throw new Exception("Accepted a stale transport identity"); }
        catch (InvalidOperationException ex) when (ex.Message.Contains("改变")) { }
        var newIdentity = connection.ConnectionIdentity;
        await connection.SetActiveProfileAsync(active, token);
        try { await connection.ModelsAsync(token, newIdentity); throw new Exception("Read a catalog through another account"); }
        catch (InvalidOperationException ex) when (ex.Message.Contains("改变")) { }
        await connection.DeleteProfileAsync(active, token);
        var rewritten = JsonSerializer.Serialize(AiCredentials.Load());
        CheckProfile(!rewritten.Contains("mock-oauth") && !JsonNode.Parse(rewritten)!.AsObject().ContainsKey("Accounts"), "Deleted legacy credentials survived in extension data");
        CheckProfile(AiCredentials.Load().ActiveProfileId is null && !AiCredentials.Load().HasConnection, "Deleting an active profile silently activated another one");
        await connection.SetActiveProfileAsync(second, token);
        await connection.DeactivateProfileAsync(second, token);
        CheckProfile(AiCredentials.Load().ActiveProfileId is null && AiCredentials.Load().Profiles.Any(p => p.Id == second), "Disabling removed a saved profile");
        foreach (var url in new[] { "http://example.invalid/v1", "https://user:password@example.invalid/v1", "https://example.invalid/v1?query", "file:///v1" })
        {
            try { AiConnection.NormalizeMagpieUrl(url); throw new Exception("Accepted unsuitable gateway address"); }
            catch (ArgumentException) { }
        }
        await CheckOAuthNetworkConcurrencyAsync(magpie, token);
    }

    private static async Task CheckOAuthNetworkConcurrencyAsync(string alternate, CancellationToken token)
    {
        foreach (var scenario in new[] { "switch", "delete", "revoke" })
        {
            var saved = AiCredentials.Load();
            var profile = new AiConnectionProfile { Kind = AiConnectionProfile.ChatGpt, Account = new()
                { ClientId = "test-client", Subject = "fixture", AccessToken = "expired", RefreshToken = "before", Scope = "chatgpt.tokens.use.direct" } };
            saved.Profiles.Add(profile);
            saved.SetActiveProfile(profile.Id);
            saved.Save();
            var handler = new DelayedOAuthHandler();
            using var connection = new AiConnection(handler);
            Task pending = scenario == "revoke" ? connection.LogoutProfileAsync(profile.Id, token)
                : connection.ModelsAsync(token, saved.ConnectionIdentity);
            await handler.Entered.Task.WaitAsync(TimeSpan.FromSeconds(3));
            try
            {
                await connection.SetActiveProfileAsync(alternate, token).WaitAsync(TimeSpan.FromSeconds(3));
                if (scenario == "delete") await connection.DeleteProfileAsync(profile.Id, token).WaitAsync(TimeSpan.FromSeconds(3));
                else await connection.RenameProfileAsync(profile.Id, "edited while waiting", token).WaitAsync(TimeSpan.FromSeconds(3));
            }
            finally { handler.Resume.TrySetResult(); }
            try
            {
                await pending.WaitAsync(TimeSpan.FromSeconds(3));
                CheckProfile(scenario == "revoke", "An inactive or deleted OAuth profile allowed a catalog request");
            }
            catch (InvalidOperationException ex) when (scenario != "revoke" && (ex.Message.Contains("改变") || ex.Message.Contains("删除"))) { }
            saved = AiCredentials.Load();
            var current = saved.Profiles.SingleOrDefault(p => p.Id == profile.Id);
            CheckProfile(saved.ActiveProfileId == alternate && (scenario switch
            {
                "delete" => current is null,
                "revoke" => current?.Name == "edited while waiting" && current.Account?.RefreshToken == "",
                _ => current?.Name == "edited while waiting" && current.Account?.RefreshToken == "rotated"
            }), "Slow OAuth exchange overwrote a newer edit or a credential rotation");
        }
    }

    private sealed class DelayedOAuthHandler : HttpMessageHandler
    {
        internal readonly TaskCompletionSource Entered = new(TaskCreationOptions.RunContinuationsAsynchronously);
        internal readonly TaskCompletionSource Resume = new(TaskCreationOptions.RunContinuationsAsynchronously);
        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken token)
        {
            Entered.TrySetResult();
            await Resume.Task.WaitAsync(token);
            if (request.RequestUri?.Host != "auth.openai.com") throw new InvalidOperationException("Unintended model request after changing connection");
            var body = request.RequestUri.AbsolutePath switch
            {
                "/api/accounts/oauth/token" => """{"access_token":"renewed","refresh_token":"rotated","expires_in":3600}""",
                "/.well-known/openid-configuration" => """{"revocation_endpoint":"https://auth.openai.com/test-revoke"}""",
                "/test-revoke" => "{}",
                _ => throw new InvalidOperationException("Unexpected OAuth fixture route")
            };
            return new(HttpStatusCode.OK) { Content = new StringContent(body) };
        }
    }

    private sealed class ProfileGatewayHandler : HttpMessageHandler
    {
        public int Posts;
        public bool SawToolResult;
        internal Func<Task>? BeforeTool;
        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken token)
        {
            CheckProfile(request.RequestUri!.Authority == "127.0.0.1:3425", "Magpie credentials sent outside the mock gateway");
            if (request.RequestUri.AbsolutePath == "/api/hello")
            {
                CheckProfile(request.Headers.Authorization is null, "Identity probe carried a credential");
                return new(HttpStatusCode.OK) { Content = new StringContent("""{"name":"magpie","version":"fixture"}""") };
            }
            CheckProfile(request.Headers.Authorization?.Parameter == "mock-gateway", "Incorrect gateway credential");
            if (request.RequestUri.AbsolutePath == "/v1/models")
                return new(HttpStatusCode.OK) { Content = new StringContent("""{"data":[{"id":"codex/fixture","display_name":"Model","supported_reasoning_levels":[{"effort":"high"},"max"],"context_window":32000}]}""") };
            CheckProfile(request.RequestUri.AbsolutePath == "/v1/responses", "Wrong Responses endpoint");
            var body = JsonNode.Parse(await request.Content!.ReadAsStringAsync(token))!;
            CheckProfile(body["model"]?.ToString() == "codex/fixture" && body["reasoning"]?["effort"]?.ToString() == "high", "Model or reasoning tier changed on the wire");
            Posts++;
            string evt;
            if (Posts == 1)
            {
                if (BeforeTool is not null) await BeforeTool();
                evt = """{"type":"response.completed","response":{"output":[{"type":"function_call","name":"list_files","call_id":"fixture","arguments":"{}"}]}}""";
            }
            else
            {
                SawToolResult = body["input"]!.AsArray().Any(n => n?["type"]?.ToString() == "function_call_output" && n["output"]?.ToString() == "host-tool-output");
                evt = """{"type":"response.completed","response":{"output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"完成"}]}]}}""";
            }
            return new(HttpStatusCode.OK) { Content = new StringContent("data: " + evt + "\n\n", Encoding.UTF8, "text/event-stream") };
        }
    }
}
