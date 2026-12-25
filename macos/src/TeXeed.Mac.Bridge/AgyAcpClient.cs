using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;

namespace TeXeed.Mac.Bridge;

internal sealed record AgyAcpOption(string Id, string Name);
internal sealed record AgyAcpCatalog(IReadOnlyList<AgyAcpOption> Models, string? DefaultModel,
    IReadOnlyList<AgyAcpOption> Efforts, string? DefaultEffort);

internal static class AgyAcpClient
{
    private const string Sandbox = "/usr/bin/sandbox-exec";
    private const string BaseSandbox = """
        (version 1)
        (allow default)
        (deny file-read-data (require-not (require-any
            (literal "/")
            (literal (param "TEXEED_AGY_EXECUTABLE"))
            (subpath (param "TEXEED_AGY_BUNDLE"))
            (subpath (param "TEXEED_AGY_RUNTIME"))
            (subpath (param "TEXEED_AGY_STATE"))
            (subpath "/System")
            (subpath "/usr/lib")
            (subpath "/usr/libexec")
            (subpath "/usr/share")
            (subpath "/usr/bin")
            (subpath "/usr/sbin")
            (subpath "/bin")
            (subpath "/sbin")
            (subpath "/dev")
            (subpath "/private/etc/ssl")
            (literal "/private/etc/hosts")
            (literal "/private/etc/resolv.conf")
            (subpath "/Library/Apple")
            (subpath "/Library/Developer/CommandLineTools"))))
        (deny file-read-data (subpath "/System/Volumes/Data"))
        (deny file-write* (require-not (require-any (literal "/dev/null")
            (subpath (param "TEXEED_AGY_RUNTIME"))
            (literal (param "TEXEED_AGY_DATA_PARENT"))
            (subpath (param "TEXEED_AGY_STATE")))))
        """;
    private const string ProjectSandbox = "\n" + """
        (deny file-read* file-write* (subpath (param "TEXEED_AGY_PROJECT")))
        """;
    private static readonly TimeSpan StartupTimeout = TimeSpan.FromSeconds(30);
    private static readonly TimeSpan PromptTimeout = TimeSpan.FromMinutes(15);
    private static readonly UTF8Encoding Utf8 = new(encoderShouldEmitUTF8Identifier: false, throwOnInvalidBytes: true);

    internal static string ResolveExecutable(string? executablePath)
    {
        if (!OperatingSystem.IsMacOS())
            throw new NotSupportedException("此版本的 Antigravity（agy）连接只在 macOS 上提供。");

        if (executablePath?.Trim() is { Length: > 0 } path)
        {
            if (path.StartsWith("~/", StringComparison.Ordinal))
                path = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), path[2..]);
            if (!Path.IsPathFullyQualified(path) || !IsExecutable(path))
                throw new ArgumentException("请填写可执行的 agy 文件的绝对路径，或留空自动查找。");
            return Path.GetFullPath(path);
        }

        var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var standard = new[] { Path.Combine(home, ".local", "bin"), "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin" };
        var pathEntries = (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator,
            StringSplitOptions.RemoveEmptyEntries);
        foreach (var directory in standard.Concat(pathEntries).Distinct(StringComparer.Ordinal))
        {
            // Finder does not load shell rc files. Ignore entries relative to the current directory.
            if (!Path.IsPathFullyQualified(directory)) continue;
            var candidate = Path.Combine(directory, "agy");
            if (IsExecutable(candidate)) return candidate;
        }
        foreach (var applications in new[] { "/Applications", Path.Combine(home, "Applications") })
        {
            foreach (var app in new[] { "Gemini.app", "Antigravity.app" })
            {
                var candidate = Path.Combine(applications, app, "Contents", "Helpers", "agy");
                if (IsExecutable(candidate)) return candidate;
            }
        }
        throw new InvalidOperationException("找不到 Antigravity CLI（agy）。请安装支持 ACP 的官方 CLI，或在连接设置中填写 agy 的绝对路径。");
    }

    internal static async Task<AgyAcpCatalog> CatalogAsync(string? executablePath, CancellationToken ct)
    {
        ct.ThrowIfCancellationRequested();
        await using var client = Connection.Start(ResolveExecutable(executablePath), protectedProjectRoot: null);
        using var startup = CancellationTokenSource.CreateLinkedTokenSource(ct);
        startup.CancelAfter(StartupTimeout);
        try
        {
            var config = await client.SetupAsync(startup.Token);
            return config.ToCatalog();
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested)
        {
            throw new IOException("Antigravity 连接超时。请检查 agy 的登录状态和网络后重试。");
        }
    }

    internal static async Task<string> PromptAsync(string? executablePath, string? protectedProjectRoot, string? model,
        string? effort, string prompt, Func<string, Task> onText, CancellationToken ct)
    {
        ct.ThrowIfCancellationRequested();
        await using var client = Connection.Start(ResolveExecutable(executablePath), protectedProjectRoot);
        using var startup = CancellationTokenSource.CreateLinkedTokenSource(ct);
        startup.CancelAfter(StartupTimeout);
        try
        {
            var config = await client.SetupAsync(startup.Token);
            await client.ConfigureAsync(config, model, effort, startup.Token);
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested)
        {
            throw new IOException("Antigravity 连接超时。请检查 agy 的登录状态和网络后重试。");
        }

        using var response = CancellationTokenSource.CreateLinkedTokenSource(ct);
        response.CancelAfter(PromptTimeout);
        try
        {
            return await client.PromptAsync(prompt, onText, response.Token);
        }
        catch (OperationCanceledException) when (response.IsCancellationRequested && !ct.IsCancellationRequested)
        {
            throw new IOException("Antigravity 本轮等待超时，已停止生成。请稍后重试。");
        }
    }

    private static bool IsExecutable(string path)
    {
        if (!File.Exists(path) || OperatingSystem.IsWindows()) return false;
        try
        {
            return (File.GetUnixFileMode(path) & (UnixFileMode.UserExecute | UnixFileMode.GroupExecute
                | UnixFileMode.OtherExecute)) != 0;
        }
        catch (IOException) { return false; }
        catch (UnauthorizedAccessException) { return false; }
    }

    private static string Canonical(string path)
    {
        var resolved = RealPath(path, IntPtr.Zero);
        if (resolved == IntPtr.Zero)
            throw new IOException("无法确认 Antigravity 沙盒所需的目录路径。");
        try { return Marshal.PtrToStringUTF8(resolved)!; }
        finally { Free(resolved); }
    }

    [DllImport("/usr/lib/libSystem.B.dylib", EntryPoint = "realpath")]
    private static extern IntPtr RealPath([MarshalAs(UnmanagedType.LPUTF8Str)] string path, IntPtr output);

    [DllImport("/usr/lib/libSystem.B.dylib", EntryPoint = "free")]
    private static extern void Free(IntPtr value);

    private sealed record Choices(string Id, string? Current, IReadOnlyList<AgyAcpOption> Options, string? LegacyMethod = null)
    {
        internal static Choices? Parse(JsonElement source, string category, string[] ids)
        {
            var candidates = Items(source, "configOptions").ToArray();
            var item = candidates.FirstOrDefault(entry => Value(entry, "category") == category && Value(entry, "type") == "select");
            if (item.ValueKind is JsonValueKind.Undefined)
                item = candidates.FirstOrDefault(entry => ids.Contains(Value(entry, "id"), StringComparer.Ordinal)
                    && Value(entry, "type") == "select");
            if (Value(item, "id") is not { Length: > 0 } id) return null;
            var options = Items(item, "options").SelectMany(option => Value(option, "value") is not null
                ? new[] { option } : Items(option, "options"));
            return new(id, Value(item, "currentValue"), ReadOptions(options, "value"));
        }

        internal static Choices? Legacy(JsonElement source, string key, string current, string available, string id, string method)
        {
            var node = Property(source, key);
            return node.ValueKind == JsonValueKind.Object
                ? new(id, Value(node, current), ReadOptions(Items(node, available), id), method)
                : null;
        }

        private static IReadOnlyList<AgyAcpOption> ReadOptions(IEnumerable<JsonElement> values, string idKey) => values
            .Select(option => (Id: Value(option, idKey), Name: Value(option, "name")))
            .Where(option => !string.IsNullOrWhiteSpace(option.Id))
            .Select(option => new AgyAcpOption(option.Id!, string.IsNullOrWhiteSpace(option.Name) ? option.Id! : option.Name))
            .DistinctBy(option => option.Id, StringComparer.Ordinal).ToArray();
    }

    private sealed record Configuration(Choices? Model, Choices? Effort, Choices? Mode)
    {
        internal static Configuration Parse(JsonElement source, Configuration? prior = null)
        {
            var model = Choices.Parse(source, "model", ["model"])
                ?? Choices.Legacy(source, "models", "currentModelId", "availableModels", "modelId", "session/set_model");
            var effort = Choices.Parse(source, "thought_level",
                ["thought_level", "thinking", "thinking_level", "thinkingLevel", "effort", "reasoning_effort"]);
            var mode = Choices.Parse(source, "mode", ["mode"])
                ?? Choices.Legacy(source, "modes", "currentModeId", "availableModes", "id", "session/set_mode");
            return Property(source, "configOptions").ValueKind == JsonValueKind.Array
                ? new(model, effort, mode)
                : new(model ?? prior?.Model, effort ?? prior?.Effort, mode ?? prior?.Mode);
        }

        internal AgyAcpCatalog ToCatalog() =>
            new(Model?.Options ?? [], Model?.Current, Effort?.Options ?? [], Effort?.Current);
    }

    private sealed class Connection : IAsyncDisposable
    {
        private readonly Process process;
        private readonly DirectoryInfo temporary;
        private readonly string cwd;
        private readonly string executable;
        private readonly Task drainErrors;
        private readonly CancellationTokenSource drainCancellation = new();
        private int nextId;
        private string? sessionId;
        private bool canClose;

        private Connection(Process process, DirectoryInfo temporary, string cwd, string executable)
        {
            this.process = process;
            this.temporary = temporary;
            this.cwd = cwd;
            this.executable = executable;
            drainErrors = process.StandardError.BaseStream.CopyToAsync(Stream.Null, drainCancellation.Token);
        }

        internal static Connection Start(string executable, string? protectedProjectRoot)
        {
            if (!File.Exists(Sandbox))
                throw new NotSupportedException("此 Mac 不支持 Antigravity 所需的进程沙盒；未启动 agy。");
            var temporary = Directory.CreateTempSubdirectory("texeed-agy-");
            try
            {
                var runtime = Canonical(temporary.FullName);
                var cwd = Directory.CreateDirectory(Path.Combine(runtime, "workspace")).FullName;
                var scratch = Directory.CreateDirectory(Path.Combine(runtime, "tmp")).FullName;
                var project = string.IsNullOrWhiteSpace(protectedProjectRoot) ? null : Canonical(protectedProjectRoot);
                var home = Canonical(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile));
                var gemini = Path.Combine(home, ".gemini");
                if (Directory.Exists(gemini)) gemini = Canonical(gemini);
                var state = Path.Combine(gemini, "antigravity-cli");
                if (Directory.Exists(state)) state = Canonical(state);
                var executableFile = Canonical(executable);
                if (project is not null && IsAtOrBelow(executableFile, project))
                    throw new ArgumentException("不能运行项目目录里的 agy；请使用项目以外的官方 CLI。");
                var bundle = BundledResources(executableFile) ?? executableFile;

                var start = new ProcessStartInfo(Sandbox)
                {
                    WorkingDirectory = cwd,
                    UseShellExecute = false,
                    RedirectStandardInput = true,
                    RedirectStandardOutput = true,
                    RedirectStandardError = true,
                    StandardInputEncoding = Utf8,
                    StandardOutputEncoding = Utf8,
                    CreateNoWindow = true
                };
                string[] arguments = ["-DTEXEED_AGY_RUNTIME=" + runtime, "-DTEXEED_AGY_DATA_PARENT=" + gemini,
                    "-DTEXEED_AGY_STATE=" + state, "-DTEXEED_AGY_EXECUTABLE=" + executableFile,
                    "-DTEXEED_AGY_BUNDLE=" + bundle];
                foreach (var argument in arguments) start.ArgumentList.Add(argument);
                if (project is not null) start.ArgumentList.Add("-DTEXEED_AGY_PROJECT=" + project);
                foreach (var argument in new[] { "-p", BaseSandbox + (project is null ? "" : ProjectSandbox), executableFile,
                    "acp", "--sandbox", "--disable-telemetry", "--include-default-customizations=false" })
                    start.ArgumentList.Add(argument);

                // Keep the CLI's own login, but don't forward the editor's process secrets.
                start.Environment.Clear();
                start.Environment["HOME"] = home;
                start.Environment["TMPDIR"] = scratch;
                start.Environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin";
                start.Environment["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true";
                foreach (var key in new[] { "USER", "LOGNAME", "LANG", "LC_ALL", "LC_CTYPE", "TZ" })
                    if (Environment.GetEnvironmentVariable(key) is { } value) start.Environment[key] = value;

                var process = Process.Start(start) ?? throw new IOException("无法启动 Antigravity CLI（agy）。");
                return new(process, temporary, cwd, executable);
            }
            catch (Win32Exception error)
            {
                RemoveTemporary(temporary);
                throw new IOException("无法在 macOS 沙盒中启动 Antigravity CLI（agy）。", error);
            }
            catch
            {
                RemoveTemporary(temporary);
                throw;
            }
        }

        internal async Task<Configuration> SetupAsync(CancellationToken ct)
        {
            var result = await CallAsync("initialize", new
            {
                protocolVersion = 1,
                clientCapabilities = new { },
                clientInfo = new { name = "texeed", title = "TeXeed", version = typeof(AgyAcpClient).Assembly.GetName().Version?.ToString(3) ?? "0.0.0" }
            }, ct);
            if (Number(result, "protocolVersion") != 1)
                throw new InvalidDataException("此版本的 agy 不支持 TeXeed 所需的 ACP 协议版本 1。");

            var capabilities = Property(result, "agentCapabilities");
            canClose = Property(Property(capabilities, "sessionCapabilities"), "close").ValueKind == JsonValueKind.Object;
            var session = await CallAsync("session/new", new { cwd, mcpServers = Array.Empty<object>() }, ct);
            sessionId = Value(session, "sessionId");
            if (string.IsNullOrWhiteSpace(sessionId))
                throw new InvalidDataException("Antigravity 没有创建有效的 ACP 会话。");
            return Configuration.Parse(session);
        }

        internal async Task ConfigureAsync(Configuration config, string? model, string? effort, CancellationToken ct)
        {
            // Prefer AGY's review mode to its more autonomous defaults.
            var review = config.Mode?.Options.FirstOrDefault(option => option.Id is "default" or "request-review");
            if (review is not null && review.Id != config.Mode?.Current)
                config = Configuration.Parse(await SelectAsync(config.Mode!, review.Id, ct), config);

            if (!string.IsNullOrWhiteSpace(model) && model != config.Model?.Current)
            {
                if (config.Model is not { } choices || !choices.Options.Any(option => option.Id == model))
                    throw new InvalidOperationException("当前 Antigravity 连接不提供此会话选定的模型，请在会话中改选或使用连接默认模型。");
                config = Configuration.Parse(await SelectAsync(choices, model, ct), config);
            }
            if (!string.IsNullOrWhiteSpace(effort) && effort != config.Effort?.Current)
            {
                if (config.Effort is not { } choices || !choices.Options.Any(option => option.Id == effort))
                    throw new InvalidOperationException("当前 Antigravity 模型不提供此会话选定的推理强度，请在会话中改选或使用连接默认值。");
                await SelectAsync(choices, effort, ct);
            }
        }

        private Task<JsonElement> SelectAsync(Choices choices, string value, CancellationToken ct)
        {
            if (choices.LegacyMethod == "session/set_model")
                return CallAsync(choices.LegacyMethod, new { sessionId, modelId = value }, ct);
            if (choices.LegacyMethod == "session/set_mode")
                return CallAsync(choices.LegacyMethod, new { sessionId, modeId = value }, ct);
            return CallAsync("session/set_config_option", new { sessionId, configId = choices.Id, value }, ct);
        }

        internal async Task<string> PromptAsync(string prompt, Func<string, Task> onText, CancellationToken ct)
        {
            var answer = new StringBuilder();
            try
            {
                var result = await CallAsync("session/prompt",
                    new { sessionId, prompt = new[] { new { type = "text", text = prompt } } }, ct, async update =>
                    {
                        if (Value(update, "sessionUpdate") != "agent_message_chunk") return;
                        var content = Property(update, "content");
                        if (Value(content, "type") != "text" || Value(content, "text") is not { Length: > 0 } delta) return;
                        answer.Append(delta);
                        await onText(delta);
                    });
                var stop = Value(result, "stopReason");
                if (stop == "cancelled") throw new OperationCanceledException(ct);
                if (stop == "refusal" && answer.Length == 0)
                    throw new InvalidOperationException("Antigravity 拒绝继续此轮。");
                if (stop is "max_tokens" or "max_turn_requests")
                    throw new InvalidOperationException("Antigravity 达到本轮生成限制，回复尚未完成。");
                if (stop is not ("end_turn" or "refusal"))
                    throw new InvalidDataException("Antigravity 未返回有效的 ACP 结束原因。");
                if (string.IsNullOrWhiteSpace(answer.ToString()))
                    throw new InvalidDataException("Antigravity 没有返回可显示的文本回复。");
                return answer.ToString();
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                using var deadline = new CancellationTokenSource(TimeSpan.FromMilliseconds(500));
                try
                {
                    await WriteAsync(new { jsonrpc = "2.0", method = "session/cancel", @params = new { sessionId } },
                        deadline.Token);
                }
                catch (Exception error) when (error is IOException or InvalidOperationException or OperationCanceledException) { }
                throw;
            }
        }

        private async Task<JsonElement> CallAsync(string method, object parameters, CancellationToken ct,
            Func<JsonElement, Task>? onUpdate = null)
        {
            var id = ++nextId;
            await WriteAsync(new { jsonrpc = "2.0", id, method, @params = parameters }, ct);
            while (true)
            {
                string? line;
                try { line = await process.StandardOutput.ReadLineAsync(ct); }
                catch (DecoderFallbackException decodingError)
                { throw new InvalidDataException("Antigravity 输出不是有效的 UTF-8 文本。", decodingError); }
                if (line is null)
                    throw new IOException("Antigravity ACP 进程已退出。请确认 CLI 支持 `agy acp`，且 macOS 允许启动进程沙盒。");
                if (line.Length == 0) continue;
                if (line.Length > 4 * 1024 * 1024)
                    throw new InvalidDataException("Antigravity 返回的单条 ACP 消息超出读取限制。");
                using var document = ParseLine(line);
                var message = document.RootElement;
                if (Value(message, "jsonrpc") != "2.0")
                    throw new InvalidDataException("Antigravity 返回了无效的 ACP 消息。");
                if (Value(message, "method") is { } incomingMethod)
                {
                    var incomingParameters = Property(message, "params");
                    var incomingId = Property(message, "id");
                    if (incomingId.ValueKind is JsonValueKind.Number or JsonValueKind.String)
                        await RespondAsync(incomingMethod, incomingId, incomingParameters, ct);
                    else if (incomingMethod == "session/update" && onUpdate is not null &&
                             Value(incomingParameters, "sessionId") == sessionId)
                        await onUpdate(Property(incomingParameters, "update"));
                    continue;
                }
                if (Number(message, "id") != id) continue;
                if (Property(message, "error") is { ValueKind: JsonValueKind.Object } error)
                    throw ProtocolError(method, error);
                var result = Property(message, "result");
                if (result.ValueKind != JsonValueKind.Object)
                    throw new InvalidDataException("Antigravity 返回了缺少结果的 ACP 响应。");
                return result.Clone();
            }
        }

        private Task RespondAsync(string method, JsonElement id, JsonElement parameters, CancellationToken ct)
        {
            if (method == "session/request_permission")
            {
                var reject = Value(parameters, "sessionId") == sessionId ? Items(parameters, "options")
                    .FirstOrDefault(option => Value(option, "kind") == "reject_once") : default;
                object outcome = Value(reject, "optionId") is { Length: > 0 } optionId
                    ? new { outcome = "selected", optionId }
                    : new { outcome = "cancelled" };
                return WriteAsync(new { jsonrpc = "2.0", id, result = new { outcome } }, ct);
            }
            return WriteAsync(new { jsonrpc = "2.0", id, error = new { code = -32601, message = "Method not supported" } }, ct);
        }

        private async Task WriteAsync(object message, CancellationToken ct)
        {
            await process.StandardInput.WriteLineAsync(JsonSerializer.Serialize(message).AsMemory(), ct);
            await process.StandardInput.FlushAsync(ct);
        }

        private Exception ProtocolError(string method, JsonElement error)
        {
            var message = Value(error, "message") ?? "";
            var code = Number(error, "code");
            if (code == -32000 || message.Contains("authentication required", StringComparison.OrdinalIgnoreCase))
                return new UnauthorizedAccessException("Antigravity 尚未登录。请在终端运行 " +
                    $"'{executable.Replace("'", "'\\''")}' acp --login" +
                    "，完成 Google 登录后重试。");
            if (message.Contains("rate limit", StringComparison.OrdinalIgnoreCase) ||
                message.Contains("resource_exhausted", StringComparison.OrdinalIgnoreCase) ||
                message.Contains("quota", StringComparison.OrdinalIgnoreCase))
                return new InvalidOperationException("Antigravity 达到速率或额度限制，请稍后重试。");
            if (message.Contains("unavailable", StringComparison.OrdinalIgnoreCase) ||
                message.Contains("deadline", StringComparison.OrdinalIgnoreCase) ||
                message.Contains("timeout", StringComparison.OrdinalIgnoreCase) ||
                message.Contains("bind: operation not permitted", StringComparison.OrdinalIgnoreCase))
                return new IOException("Antigravity 暂时无法连接。请检查 agy 与网络后重试。");
            return new InvalidOperationException($"Antigravity 未能完成 {method}（ACP 错误 {code?.ToString() ?? "未知"}）。请核对连接设置并更新 agy。");
        }

        public async ValueTask DisposeAsync()
        {
            using var grace = new CancellationTokenSource(TimeSpan.FromMilliseconds(500));
            if (canClose && sessionId is not null && !process.HasExited)
            {
                try { await CallAsync("session/close", new { sessionId }, grace.Token); }
                catch (Exception error) when (error is IOException or InvalidDataException or InvalidOperationException
                                              or OperationCanceledException or UnauthorizedAccessException) { }
            }
            try
            {
                if (!process.HasExited) process.Kill(entireProcessTree: true);
                using var killDeadline = new CancellationTokenSource(TimeSpan.FromSeconds(1));
                await process.WaitForExitAsync(killDeadline.Token);
            }
            catch (Exception error) when (error is InvalidOperationException or Win32Exception or OperationCanceledException) { }
            finally
            {
                drainCancellation.Cancel();
                process.Dispose();
                try { await drainErrors.WaitAsync(TimeSpan.FromMilliseconds(250)); }
                catch (Exception error) when (error is IOException or OperationCanceledException or
                                              ObjectDisposedException or TimeoutException) { }
                drainCancellation.Dispose();
                RemoveTemporary(temporary);
            }
        }
    }

    private static bool IsAtOrBelow(string path, string directory) =>
        path.Equals(directory, StringComparison.OrdinalIgnoreCase) ||
        path.StartsWith(directory.TrimEnd('/') + "/", StringComparison.OrdinalIgnoreCase);

    private static string? BundledResources(string executable)
    {
        var helpers = new FileInfo(executable).Directory;
        if (helpers is not { Name: "Helpers", Parent: { Name: "Contents" } contents }) return null;
        return contents.Parent?.Name.EndsWith(".app", StringComparison.OrdinalIgnoreCase) == true
            ? contents.FullName : null;
    }

    private static void RemoveTemporary(DirectoryInfo temporary)
    {
        try { temporary.Delete(recursive: true); }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }

    private static JsonDocument ParseLine(string line)
    {
        try { return JsonDocument.Parse(line); }
        catch (JsonException error) { throw new InvalidDataException("Antigravity 输出不是有效的 ACP 消息。", error); }
    }

    private static JsonElement Property(JsonElement source, string name) =>
        source.ValueKind == JsonValueKind.Object && source.TryGetProperty(name, out var property) ? property : default;

    private static string? Value(JsonElement source, string name) =>
        Property(source, name) is { ValueKind: JsonValueKind.String } property ? property.GetString() : null;

    private static int? Number(JsonElement source, string name) =>
        Property(source, name) is { ValueKind: JsonValueKind.Number } property && property.TryGetInt32(out var value)
            ? value : null;

    private static IEnumerable<JsonElement> Items(JsonElement source, string name) =>
        Property(source, name) is { ValueKind: JsonValueKind.Array } property ? property.EnumerateArray() : [];
}
