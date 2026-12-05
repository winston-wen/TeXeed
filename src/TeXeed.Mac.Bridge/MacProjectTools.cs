using System.Text;
using System.Text.Json;
using TeXeed.App.AI;
using TeXeed.Core;

namespace TeXeed.Mac.Bridge;

internal sealed class MacProjectToolSession
{
    private const int MaximumSourceLength = 8 * 1024 * 1024;
    private const int MaximumReplyBytes = 48 * 1024 * 1024;
    private static readonly JsonSerializerOptions Protocol = new(JsonSerializerDefaults.Web);
    private static readonly string[] ReadTools = ["list_files", "list_directory", "search_source", "read_source"];
    private static readonly string[] WriteTools = ["replace_source", "create_source", "save_project", "compile_project"];
    private static readonly HashSet<string> SourceExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        ".tex", ".ltx", ".bib", ".sty", ".cls", ".bst", ".dtx", ".ins", ".def", ".clo", ".bbx", ".cbx", ".lbx", ".cfg", ".fd",
        ".md", ".markdown"
    };

    private readonly string root;
    private readonly string notebookRoot;
    private readonly string conversation;
    private readonly string mailbox;
    private readonly AiPermission permission;
    private readonly BridgeOutput output;
    private readonly Dictionary<string, string> readVersions = new(StringComparer.Ordinal);
    private readonly HashSet<string> backedUp = new(StringComparer.Ordinal);
    private readonly string backupId = DateTime.UtcNow.ToString("yyyyMMdd-HHmmss", System.Globalization.CultureInfo.InvariantCulture)
        + "-" + Guid.NewGuid().ToString("N")[..8];

    private sealed record HostRequest(string Name, string Root, string? Path = null, string? Relative = null,
        string? Expected = null, int? Offset = null, int? Length = null, string? Replacement = null, string? Content = null,
        string? Query = null, int? Depth = null, int? PageOffset = null);
    internal sealed record Inventory(string MainFile, string Engine, string[] Warnings, string[] KnownFiles);
    private sealed record HostReply(bool Ok, string? Text, string? Error, Inventory? ProjectInventory = null);

    internal IEnumerable<string> Names => permission == AiPermission.ReadOnly ? ReadTools : ReadTools.Concat(WriteTools);
    internal AiPermission Permission => permission;

    private MacProjectToolSession(string notebookRoot, string conversation, AiPermission permission, string mailbox, BridgeOutput output)
    {
        this.notebookRoot = notebookRoot;
        root = MacAiAttachments.ProjectRoot(notebookRoot);
        this.conversation = conversation;
        this.permission = permission;
        this.mailbox = mailbox;
        this.output = output;
    }

    internal static MacProjectToolSession? Open(string root, string conversation, AiPermission permission,
        string? candidate, BridgeOutput? output)
    {
        if (candidate is null || output is null) return null;
        var directory = MacAiAttachments.ProjectRoot(candidate);
        var name = Path.GetFileName(directory);
        const string prefix = "TeXeed-project-tools-";
        if (!name.StartsWith(prefix, StringComparison.Ordinal) || !Guid.TryParseExact(name[prefix.Length..], "N", out _) ||
            !OperatingSystem.IsMacOS() ||
            File.GetUnixFileMode(directory) != (UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute))
            throw new UnauthorizedAccessException("项目编辑通道无效，请重新启动本轮操作。");
        return new(root, conversation, permission, directory, output);
    }

    internal async Task<string> ExecuteAsync(string name, string arguments, CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        name = name.Split('.').Last();
        if (!Names.Contains(name, StringComparer.Ordinal) || !AiPermissionChoice.Allows(permission, name))
            throw new UnauthorizedAccessException("当前会话没有此项目工具的权限。");
        if (WriteTools.Contains(name, StringComparer.Ordinal)) CheckWritePermission();
        using var json = JsonDocument.Parse(arguments);
        var args = json.RootElement;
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
            await HostAsync(new("create", root, path, relative, Content: content), token);
            return $"已创建 {relative}。可按文稿用途单独编译。\nSHA256={AiStorage.Hash(content)}";
        }

        var live = await ReadAsync(path, relative, name == "read_source", token);
        var hash = AiStorage.Hash(live.Content);
        if (name == "read_source")
        {
            readVersions[path] = hash;
            return AiResponses.ExecuteTool(name, arguments, [live]);
        }
        if (!SourceExtensions.Contains(Path.GetExtension(path)))
            throw new UnauthorizedAccessException("修改工具只接受项目源码。");
        if (!readVersions.TryGetValue(path, out var seen) || seen != hash || args.GetProperty("expected_sha256").GetString() != hash)
            throw new InvalidOperationException("源码已改变或尚未读取，请重新 read_source 后修改；未覆盖当前编辑。");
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
        if (!backedUp.Contains(path))
        {
            await BackupAsync(live, hash, token);
            backedUp.Add(path);
        }
        CheckWritePermission();
        ValidatePath(root, relative);
        await HostAsync(new("replace", root, path, relative, live.Content, offset, before.Length, after), token);
        readVersions[path] = AiStorage.Hash(updated);
        return $"已修改 {relative}（编辑器可撤销；备份 {backupId}）\nSHA256={readVersions[path]}\n尚需保存或编译以验证修改。";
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
        var id = Guid.NewGuid().ToString("N");
        var destination = Path.Combine(mailbox, id + ".json");
        await output.PublishRequiredAsync(new("projectTool", JsonSerializer.Serialize(request, Protocol), id), token);
        try
        {
            using var limit = CancellationTokenSource.CreateLinkedTokenSource(token);
            limit.CancelAfter(TimeSpan.FromMinutes(request.Name == "compile" ? 5 : 2));
            while (true)
            {
                try
                {
                    if (File.Exists(destination))
                    {
                        if ((File.GetAttributes(destination) & FileAttributes.ReparsePoint) != 0)
                            throw new UnauthorizedAccessException("项目编辑通道回复不是普通文件。");
                        using var stream = File.OpenRead(destination);
                        if (stream.Length > MaximumReplyBytes) throw new InvalidDataException("项目编辑通道回复过大。");
                        var reply = await JsonSerializer.DeserializeAsync<HostReply>(stream, Protocol, limit.Token)
                            ?? throw new InvalidDataException("项目编辑通道没有收到有效回复。");
                        if (!reply.Ok) throw new InvalidOperationException(reply.Error ?? "项目操作未执行。");
                        return reply;
                    }
                    await Task.Delay(TimeSpan.FromMilliseconds(25), limit.Token);
                }
                catch (OperationCanceledException) when (!token.IsCancellationRequested)
                {
                    throw new IOException("编辑器没有及时确认项目操作，请核对当前项目后重试。");
                }
            }
        }
        finally
        {
            try { File.Delete(destination); }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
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
