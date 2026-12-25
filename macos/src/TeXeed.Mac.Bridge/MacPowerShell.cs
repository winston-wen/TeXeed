using TeXeed.App.AI;

namespace TeXeed.Mac.Bridge;

internal static class MacPowerShell
{
    internal static string? Discover()
    {
        if (!OperatingSystem.IsMacOS()) return null;
        // Resolve an installed runtime from host-owned paths, never from a project's PATH.
        var configured = Environment.GetEnvironmentVariable("TEXEED_PWSH");
        var privateRuntime = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
            "Library", "Application Support", "TeXeed", "PowerShell", "pwsh");
        string?[] candidates = [configured, privateRuntime, "/opt/homebrew/bin/pwsh", "/usr/local/bin/pwsh",
            "/usr/local/microsoft/powershell/7/pwsh", "/opt/microsoft/powershell/7/pwsh"];
        foreach (var candidate in candidates)
        {
            if (string.IsNullOrWhiteSpace(candidate) || !Path.IsPathFullyQualified(candidate) || !File.Exists(candidate)) continue;
            try
            {
                var file = new FileInfo(candidate);
                var resolved = file.ResolveLinkTarget(returnFinalTarget: true)?.FullName ?? file.FullName;
                if ((File.GetUnixFileMode(resolved) & UnixFileMode.UserExecute) != 0) return resolved;
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
        }
        return null;
    }

    internal sealed record Request(string NotebookRoot, string ConversationId, string Command, string WorkingDirectory,
        string Intent, string Impact, int TimeoutSeconds, string GrantKey);

    internal static Request Prepare(string root, string notebookRoot, string conversation, string command, string directory,
        string intent, string impact, int timeout)
    {
        if (string.IsNullOrWhiteSpace(command) || command.Length > 100_000 || command.Contains('\0'))
            throw new InvalidOperationException("Shell 命令应为非空文本，最多 10 万字符。");
        if (intent.Length > 4_000 || impact.Length > 4_000)
            throw new InvalidOperationException("请分开说明命令的目的和影响范围，单项不超过 4 千字。");
        var working = MacAiAttachments.ProjectRoot(string.IsNullOrWhiteSpace(directory) ? root : Path.Combine(root, directory));
        return new(notebookRoot, conversation, command, working, intent, impact, Math.Clamp(timeout, 1, 600),
            AiShellConsent.Key(command, working));
    }

    internal static async Task<string> RunAsync(string root, Request request, CancellationToken token)
    {
        if (!string.Equals(MacAiAttachments.ProjectRoot(root), MacAiAttachments.ProjectRoot(request.NotebookRoot), StringComparison.Ordinal))
            throw new UnauthorizedAccessException("项目已切换，Shell 未执行。");
        var target = AiStorage.Load(request.NotebookRoot).Conversations.FirstOrDefault(conversation => conversation.Id == request.ConversationId);
        if (target?.Permission is not (AiPermission.FullAccess or AiPermission.AskBeforeShell))
            throw new UnauthorizedAccessException("会话已变为只读或已经关闭，Shell 未执行。");
        var checkedRequest = Prepare(root, request.NotebookRoot, request.ConversationId, request.Command, request.WorkingDirectory,
            request.Intent, request.Impact, request.TimeoutSeconds);
        if (request.WorkingDirectory != checkedRequest.WorkingDirectory || request.GrantKey != checkedRequest.GrantKey)
            throw new InvalidOperationException("工作目录已变化，Shell 未执行。");
        var executable = Discover() ?? throw new InvalidOperationException("找不到可执行的 PowerShell，未执行命令。");
        token.ThrowIfCancellationRequested();
        return await AiShell.ExecuteAsync(root, request.Command, request.WorkingDirectory, request.TimeoutSeconds, token, executable);
    }
}
