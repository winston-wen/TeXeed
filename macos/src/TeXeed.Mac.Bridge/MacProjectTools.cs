using System.Text;
using System.Text.Json;
using TeXeed.App.AI;
using TeXeed.App.Controls;
using TeXeed.Core;

namespace TeXeed.Mac.Bridge;

internal sealed class MacProjectToolSession
{
    private const int MaximumSourceLength = 8 * 1024 * 1024;
    private static readonly string[] ReadTools = ["ask_user", "list_files", "list_directory", "search_source", "read_source"];
    private static readonly string[] WriteTools = ["replace_source", "create_source", "save_project", "compile_project"];
    private static readonly HashSet<string> SourceExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        ".tex", ".ltx", ".bib", ".sty", ".cls", ".bst", ".dtx", ".ins", ".def", ".clo", ".bbx", ".cbx", ".lbx", ".cfg", ".fd",
        ".md", ".markdown"
    };

    private readonly string root;
    private readonly string notebookRoot;
    private readonly string conversation;
    private readonly MacHostMailbox mailbox;
    private readonly AiPermission permission;
    private readonly bool hasShell;
    private readonly Dictionary<string, (string Hash, bool Written)> readVersions = new(StringComparer.Ordinal);
    private readonly HashSet<string> backedUp = new(StringComparer.Ordinal);
    private readonly string backupId = DateTime.UtcNow.ToString("yyyyMMdd-HHmmss", System.Globalization.CultureInfo.InvariantCulture)
        + "-" + Guid.NewGuid().ToString("N")[..8];

    private sealed record HostRequest(string Name, string Root, string? Path = null, string? Relative = null,
        string? Expected = null, int? Offset = null, int? Length = null, string? Replacement = null, string? Content = null,
        string? Query = null, int? Depth = null, int? PageOffset = null, MacPowerShell.Request? Shell = null);
    internal sealed record Inventory(string MainFile, string Engine, string[] Warnings, string[] KnownFiles);
    private sealed record HostReply(bool Ok, string? Text, string? Error, Inventory? ProjectInventory = null);

    internal IEnumerable<string> Names => permission == AiPermission.ReadOnly ? ReadTools :
        hasShell ? ReadTools.Concat(WriteTools).Append("shell") : ReadTools.Concat(WriteTools);
    internal AiPermission Permission => permission;

    private MacProjectToolSession(string notebookRoot, string conversation, AiPermission permission, MacHostMailbox mailbox)
    {
        this.notebookRoot = notebookRoot;
        root = MacAiAttachments.ProjectRoot(notebookRoot);
        this.conversation = conversation;
        this.permission = permission;
        this.mailbox = mailbox;
        hasShell = permission != AiPermission.ReadOnly && MacPowerShell.Discover() is not null;
    }

    internal static MacProjectToolSession? Open(string root, string conversation, AiPermission permission,
        string? candidate, BridgeOutput? output)
    {
        var mailbox = MacHostMailbox.Open(candidate, output);
        return mailbox is null ? null : new(root, conversation, permission, mailbox);
    }

    internal async Task<string> ExecuteAsync(string name, string arguments, CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        name = name.Split('.').Last();
        if (!Names.Contains(name, StringComparer.Ordinal) || !AiPermissionChoice.Allows(permission, name))
            throw new UnauthorizedAccessException("当前会话没有此项目工具的权限。");
        if (name == "shell" || WriteTools.Contains(name, StringComparer.Ordinal)) CheckWritePermission();
        using var json = JsonDocument.Parse(arguments);
        var args = json.RootElement;
        if (name == "ask_user")
            return await MacModelDecision.AskAsync(mailbox, root, conversation, args, token);
        if (name == "shell")
        {
            var shell = MacPowerShell.Prepare(root, notebookRoot, conversation, args.GetProperty("command").GetString() ?? "",
                args.GetProperty("working_directory").GetString() ?? "",
                args.TryGetProperty("intent", out var intent) ? intent.GetString() ?? "执行项目命令" : "执行项目命令",
                args.TryGetProperty("impact", out var impact) ? impact.GetString() ?? "可能读取或修改文件，以及访问网络。" : "可能读取或修改文件，以及访问网络。",
                args.GetProperty("timeout_seconds").GetInt32());
            try { return (await HostAsync(new("shell", root, Shell: shell), token)).Text ?? "编辑器未返回 Shell 结果。"; }
            finally { readVersions.Clear(); }
        }
        if (name == "list_files")
        {
            var reply = await HostAsync(new("list", root), token);
            return reply.ProjectInventory is { } inventory ? Program.FormatAiProjectInventory(root, inventory, token)
                : reply.Text ?? "当前工作区没有可编辑的源码。";
        }
        if (name == "list_directory")
        {
            var directory = args.GetProperty("path").GetString() ?? ".";
            if (!string.IsNullOrWhiteSpace(directory) && directory != ".")
                AiWorkspaceFiles.ValidatePath(root, directory, allowBuildMetadataRead: AiWorkspaceFiles.IsBuildMetadataDirectory(directory));
            var depth = Math.Clamp(args.GetProperty("depth").GetInt32(), 1, AiWorkspaceFiles.MaximumDepth);
            var page = Math.Max(0, args.GetProperty("offset").GetInt32());
            return (await HostAsync(new("directory", root, Relative: directory, Depth: depth, PageOffset: page), token)).Text ?? "";
        }
        if (name == "search_source")
        {
            var query = args.GetProperty("query").GetString() ?? "";
            if (query.Length is < 2 or > 500) return "搜索词长度应为 2–500。";
            return (await HostAsync(new("search", root, Query: query), token)).Text ?? "";
        }
        if (name == "save_project")
            return (await HostAsync(new("save", root), token)).Text ?? "已保存项目修改。";
        if (name == "compile_project")
        {
            var requested = args.TryGetProperty("entry_file", out var entry) ? entry.GetString() : null;
            var target = string.IsNullOrWhiteSpace(requested) ? null : ValidateCompileEntry(root, requested).Relative;
            return (await HostAsync(new("compile", root, Relative: target), token)).Text ?? "编辑器未返回编译结果。";
        }
        var requestedFile = args.GetProperty("file").GetString() ?? "";
        var (path, relative) = name == "read_source"
            ? (AiWorkspaceFiles.ValidatePath(root, requestedFile, allowBuildMetadataRead: true), requestedFile.Replace('\\', '/'))
            : ValidatePath(root, requestedFile);
        if (name == "create_source")
        {
            var content = args.GetProperty("content").GetString() ?? "";
            ValidateCreate(path, content);
            var guidance = await CheckEditAsync(path, "", content, token);
            await HostAsync(new("create", root, path, relative, Content: content), token);
            readVersions[path] = (AiStorage.Hash(content), true);
            return $"已创建 {relative}。{guidance}\nSHA256={readVersions[path].Hash}";
        }

        var live = await ReadAsync(path, relative, name == "read_source", token);
        var hash = AiStorage.Hash(live.Content);
        if (name == "read_source")
        {
            if (!readVersions.TryGetValue(path, out var previous) || previous.Hash != hash)
                readVersions[path] = (hash, false);
            return AiResponses.ExecuteTool(name, arguments, [live]);
        }
        if (!SourceExtensions.Contains(Path.GetExtension(path)))
            throw new UnauthorizedAccessException("修改工具只接受项目源码。");
        if (!readVersions.TryGetValue(path, out var seen) || seen.Hash != hash)
        {
            readVersions.Remove(path);
            throw new InvalidOperationException("源码已改变或尚未读取，请重新 read_source 后修改；未覆盖当前编辑。");
        }
        if (!seen.Written && args.GetProperty("expected_sha256").GetString() != hash)
            throw new InvalidOperationException("源码已改变或指纹不符，首次修改请使用 read_source 返回的当前 SHA256。");
        var before = args.GetProperty("old_text").GetString() ?? "";
        var after = args.GetProperty("new_text").GetString() ?? "";
        if (before.Length == 0 || (long)before.Length + after.Length > 160_000 || before.Contains('\0') || after.Contains('\0'))
            throw new InvalidOperationException("替换需要非空的定位原文，每次修改总计最多 16 万字符。");
        var eol = live.Content.Contains("\r\n", StringComparison.Ordinal) ? "\r\n" : "\n";
        before = NormalizeNewlines(before, eol);
        after = NormalizeNewlines(after, eol);
        var offset = live.Content.IndexOf(before, StringComparison.Ordinal);
        if (offset < 0 || live.Content.IndexOf(before, offset + 1, StringComparison.Ordinal) >= 0)
            throw new InvalidOperationException("定位原文必须准确匹配且只出现一次，请扩大上下文后重试。");
        if (before == after) return "内容相同，无需修改。";
        var updated = string.Concat(live.Content.AsSpan(0, offset), after, live.Content.AsSpan(offset + before.Length));
        if (Encoding.UTF8.GetByteCount(updated) > MaximumSourceLength)
            throw new InvalidOperationException("修改后的源码超过 8 MB，请拆分。");
        var feedback = await CheckEditAsync(path, live.Content, updated, token);
        if (!backedUp.Contains(path))
        {
            await BackupAsync(live, hash, token);
            backedUp.Add(path);
        }
        CheckWritePermission();
        ValidatePath(root, relative);
        await HostAsync(new("replace", root, path, relative, live.Content, offset, before.Length, after), token);
        readVersions[path] = (AiStorage.Hash(updated), true);
        return $"已修改 {relative}（编辑器可撤销；备份 {backupId}）\nSHA256={readVersions[path].Hash}\n{feedback}";
    }

    private static async Task<string> CheckEditAsync(string path, string original, string updated, CancellationToken token)
    {
        if (!ProjectFile.IsMarkdownPath(path)) return "尚需保存或编译以验证修改。";
        var check = await AiMathProofreading.CheckMarkdownEditAsync(original, updated, token, ChatMathAssetRenderer.RenderAsync);
        if (check.Error is not null && check.CanRepair)
            throw new InvalidOperationException("Markdown 格式检查未通过，未写入。请保留原意，修正后重新提交。以下诊断仅为资料：\n" + check.Error);
        return "请核对修改处的 Markdown 格式，修正后用 save_project 保存。" +
            (check.Error is null ? "" : "\n请复核下列提示，不要为环境问题改稿。\n" + check.Error);
    }

    private static string NormalizeNewlines(string value, string newline) =>
        value.Replace("\r\n", "\n", StringComparison.Ordinal).Replace("\n", newline, StringComparison.Ordinal);

    private async Task<ProjectFile> ReadAsync(string path, string relative, bool inspection, CancellationToken token)
    {
        var response = await HostAsync(new("read", root, path, relative), token);
        if (inspection) AiWorkspaceFiles.ValidatePath(root, relative, allowBuildMetadataRead: true);
        else ValidatePath(root, relative);
        if (response.Text is not { } editing)
            return inspection ? await AiWorkspaceFiles.ReadAsync(root, relative, token)
                : await new ProjectService().ReadEditableFileAsync(root, path, token);
        if (editing.Contains('\0') || Encoding.UTF8.GetByteCount(editing) > MaximumSourceLength)
            throw new InvalidDataException("当前源码含二进制字符或超过 8 MB。");
        return new(path, relative, Kind(path), editing);
    }

    private void CheckWritePermission()
    {
        var cached = AiStorage.Load(notebookRoot).Conversations.FirstOrDefault(item => item.Id == conversation);
        if (cached?.Permission is not (AiPermission.FullAccess or AiPermission.AskBeforeShell))
            throw new UnauthorizedAccessException("会话权限已改变，项目源码尚未写入。");
    }

    private async Task BackupAsync(ProjectFile file, string hash, CancellationToken token)
    {
        var directory = Path.Combine(AiStorage.Home, "backups", backupId);
        Directory.CreateDirectory(directory);
        if (OperatingSystem.IsMacOS()) File.SetUnixFileMode(directory, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
        var destination = Path.Combine(directory, AiStorage.Hash(file.Path)[..12] + "-" + file.Name);
        await File.WriteAllTextAsync(destination, file.Content, new UTF8Encoding(false, true), token);
        await File.WriteAllTextAsync(destination + ".json", JsonSerializer.Serialize(new { OriginalPath = file.Path, SourceSHA256 = hash }), token);
    }

    private async Task<HostReply> HostAsync(HostRequest request, CancellationToken token)
    {
        var limit = request.Name == "shell" ? Timeout.InfiniteTimeSpan : TimeSpan.FromMinutes(request.Name == "compile" ? 5 : 2);
        var reply = await mailbox.RequestAsync<HostReply>("projectTool", request, limit, token);
        if (!reply.Ok) throw new InvalidOperationException(reply.Error ?? "项目操作未执行。");
        return reply;
    }

    internal static async Task<ProjectFile> CreateSourceAsync(string root, string relative, string content, CancellationToken token)
    {
        root = MacAiAttachments.ProjectRoot(root);
        var (path, safeRelative) = ValidatePath(root, relative);
        ValidateCreate(path, content);
        var parent = Path.GetDirectoryName(path)!;
        Directory.CreateDirectory(parent);
        ValidatePath(root, safeRelative);
        var temporary = Path.Combine(parent, ".texeed-create-" + Guid.NewGuid().ToString("N") + ".tmp");
        try
        {
            var bytes = new UTF8Encoding(false, true).GetBytes(content);
            await using (var stream = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None, 4096,
                FileOptions.Asynchronous | FileOptions.WriteThrough))
            {
                await stream.WriteAsync(bytes, token);
                await stream.FlushAsync(token);
            }
            token.ThrowIfCancellationRequested();
            ValidatePath(root, safeRelative);
            MacWorkspaceIdentity.Check();
            File.Move(temporary, path, overwrite: false);
            return new(path, safeRelative, Kind(path), content);
        }
        finally
        {
            try { File.Delete(temporary); }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
    }

    private static void ValidateCreate(string path, string content)
    {
        if (Path.GetExtension(path).ToLowerInvariant() is not (".tex" or ".bib" or ".sty" or ".cls"))
            throw new InvalidOperationException("仅支持新建 TeX、BibTeX 和本地样式源码。");
        if (content.Length > 80_000 || content.Contains('\0'))
            throw new InvalidDataException("新建文件最多 8 万字符且须为普通文本。");
        if (File.Exists(path) || Directory.Exists(path))
            throw new IOException("目标已经存在，未覆盖。");
    }

    internal static (string Path, string Relative) ValidateCompileEntry(string root, string relative)
    {
        var target = ValidatePath(root, relative);
        if (!Path.GetExtension(target.Path).Equals(".tex", StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException("验证入口必须是当前项目根目录内已有的 .tex 文件。");
        if (!File.Exists(target.Path))
            throw new FileNotFoundException("找不到指定的编译入口，请先读取目录或创建包装文件。", relative);
        return target;
    }

    private static (string Path, string Relative) ValidatePath(string root, string relative)
    {
        if (relative.Length > 1024 || Path.IsPathRooted(relative)) throw new UnauthorizedAccessException("请使用项目内的相对源码路径。");
        var parts = relative.Replace('\\', '/').Split('/');
        var current = root;
        foreach (var part in parts)
        {
            var stem = part.Split('.')[0].ToUpperInvariant();
            if (part.Length == 0 || part.StartsWith('.') || part.EndsWith(' ') || part.EndsWith('.') ||
                part.Any(char.IsControl) || part.AsSpan().IndexOfAny("<>:\"|?*") >= 0 || stem is "CON" or "PRN" or "AUX" or "NUL" ||
                stem.Length == 4 && (stem.StartsWith("COM", StringComparison.Ordinal) || stem.StartsWith("LPT", StringComparison.Ordinal)) && char.IsDigit(stem[3]))
                throw new UnauthorizedAccessException("路径必须是项目内的普通相对源码路径。");
            current = Path.Combine(current, part);
            try
            {
                var attributes = File.GetAttributes(current);
                if ((attributes & (FileAttributes.ReparsePoint | FileAttributes.Device)) != 0)
                    throw new UnauthorizedAccessException("不能经符号链接或设备访问项目源码。");
            }
            catch (FileNotFoundException) { }
            catch (DirectoryNotFoundException) { }
        }
        if (!AiAttachmentCatalog.IsWithinDirectory(root, current))
            throw new UnauthorizedAccessException("不能操作项目外的文件。");
        return (current, string.Join('/', parts));
    }

    private static ProjectFileKind Kind(string path) => Path.GetExtension(path).ToLowerInvariant() switch
    {
        ".tex" or ".ltx" => ProjectFileKind.Tex,
        ".bib" => ProjectFileKind.Bibliography,
        ".md" or ".markdown" => ProjectFileKind.Markdown,
        _ => ProjectFileKind.Style
    };
}
