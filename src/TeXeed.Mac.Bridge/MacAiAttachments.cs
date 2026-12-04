using System.Buffers.Binary;
using TeXeed.App.AI;

namespace TeXeed.Mac.Bridge;

internal static class MacAiAttachments
{
    private const int MaximumImageBytes = 8 * 1024 * 1024;
    private const string DirectoryReference = "application/vnd.texeed.directory-reference";
    private const string FileReference = "application/vnd.texeed.file-reference";
    private static readonly byte[] PngSignature = [137, 80, 78, 71, 13, 10, 26, 10];
    private static readonly HashSet<string> TextExtensions = new("""
        json yaml yml toml ini cfg conf config env properties js jsx ts tsx mjs cjs mts cts py pyw rb go rs java kt kts scala
        c h cpp hpp cc cxx cs fs fsx swift php pl pm lua r jl ex exs erl hrl clj cljs cljc elm hs ml mli v sv vhd vhdl asm s
        html htm xhtml xml svg css scss sass less vue svelte astro sh bash zsh fish ps1 psm1 psd1 bat cmd csv tsv sql graphql gql
        prisma md mdx markdown rst txt text rtf tex latex bib sty cls org adoc asciidoc makefile cmake gradle dockerfile
        containerfile vagrantfile rakefile gemfile podfile fastfile brewfile procfile lock sum log diff patch gitignore
        gitattributes editorconfig prettierrc eslintrc babelrc npmrc nvmrc yarnrc
        """.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries), StringComparer.OrdinalIgnoreCase);
    private static readonly HashSet<string> TextNames = new(StringComparer.OrdinalIgnoreCase)
    { "license", "readme", "changelog", "authors", "contributors", "copying" };

    internal static string ProjectRoot(string path)
    {
        var root = Path.TrimEndingDirectorySeparator(FullPath(path));
        if ((OrdinaryAttributes(root) & FileAttributes.Directory) == 0)
            throw new DirectoryNotFoundException("找不到 TeXeed 项目目录。");
        return root;
    }

    internal static IReadOnlyList<AiEntry> CreateEntries(string root, IReadOnlyList<MacAiAttachmentRequest> attachments, CancellationToken ct)
    {
        if (attachments.Count == 0) throw new ArgumentException("请选择要添加的附件。");
        var entries = new List<AiEntry>(attachments.Count);
        foreach (var attachment in attachments)
        {
            ct.ThrowIfCancellationRequested();
            if (attachment is null) throw new ArgumentException("附件不能为空。");
            if (attachment.Kind == "image") { entries.Add(CreateImage(attachment)); continue; }
            if (attachment.Kind is not ("upload" or "reference")) throw new ArgumentException("不支持的附件类型。");
            if (string.IsNullOrWhiteSpace(attachment.Path)) throw new ArgumentException("缺少附件路径。");
            var path = FullPath(attachment.Path, root);
            var attributes = OrdinaryAttributes(path);
            var isDirectory = (attributes & FileAttributes.Directory) != 0;
            if (attachment.Kind == "reference" || isDirectory)
            {
                var relative = ContainedPath(root, path);
                if (isDirectory) relative = relative.TrimEnd('/') + "/";
                var reference = new AiAttachedFile(relative, isDirectory ? DirectoryReference : FileReference, "")
                {
                    ReferenceKind = isDirectory ? "directory" : "file", ReferencePath = relative,
                    FolderPath = isDirectory ? relative : null
                };
                entries.Add(new AiEntry { Title = "路径引用：" + relative, EntryKind = "attachment", Files = [reference] });
                continue;
            }

            var name = Path.GetFileName(path);
            var mime = UploadMime(name);
            if (new FileInfo(path).Length == 0) throw new InvalidDataException($"附件为空：{name}");
            var (id, length) = AiAttachmentBlobStore.Store(path, ct);
            if (length == 0) throw new InvalidDataException($"附件为空：{name}");
            entries.Add(new AiEntry
            {
                Title = "附件：" + name, EntryKind = "attachment", Files = [new AiAttachedFile(name, mime, "") { BlobId = id }]
            });
        }
        return entries;
    }

    internal static bool IsReference(AiAttachedFile file) => file.ReferenceKind is "file" or "directory";

    internal static string ReadReferencePath(string root, AiAttachedFile file)
    {
        if (string.IsNullOrWhiteSpace(file.ReferencePath)) throw new ArgumentException("引用缺少有效路径。");
        var path = Path.TrimEndingDirectorySeparator(FullPath(file.ReferencePath, root));
        _ = ContainedPath(root, path);
        var isDirectory = (OrdinaryAttributes(path) & FileAttributes.Directory) != 0;
        if (isDirectory != (file.ReferenceKind == "directory")) throw new IOException("引用对象的类型已改变，请重新添加附件。");
        return path;
    }

    internal static AiEntry ForTransport(string root, AiEntry source)
    {
        var entry = source.Snapshot();
        if (entry.HasUnresolvedAttachmentMetadata)
        {
            entry.Files.Clear();
            return entry;
        }
        for (var i = 0; i < entry.Files.Count; i++)
        {
            var file = entry.Files[i];
            if (!IsReference(file)) continue;
            try
            {
                var path = ReadReferencePath(root, file);
                var relative = ContainedPath(root, path);
                entry.Files[i] = file with
                {
                    Name = relative, ReferencePath = path,
                    FolderPath = file.ReferenceKind == "directory" ? relative.TrimEnd('/') + "/" : null
                };
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException)
            {
                // Keep inaccessible historical references in the notebook. The catalog
                // reports them unavailable without receiving an out-of-project pathname.
                var label = file.Name.Replace('\\', '/').TrimEnd('/');
                entry.Files[i] = file with { Name = Path.GetFileName(label), ReferencePath = null, FolderPath = null };
            }
        }
        return entry;
    }

    private static AiEntry CreateImage(MacAiAttachmentRequest attachment)
    {
        var encoded = attachment.Base64 ?? "";
        if (encoded.Length == 0 || encoded.Length > (MaximumImageBytes + 2) / 3 * 4)
            throw new InvalidDataException("单张图片最多 8 MB。");
        if (attachment.MimeType is not (null or "image/png")) throw new InvalidDataException("粘贴的图片需要使用 PNG 编码。");
        byte[] bytes;
        try { bytes = Convert.FromBase64String(encoded); }
        catch (FormatException error) { throw new InvalidDataException("图片 Base64 编码无效。", error); }
        if (bytes.Length > MaximumImageBytes) throw new InvalidDataException("单张图片最多 8 MB。");
        if (bytes.Length < 33 || !bytes.AsSpan(0, 8).SequenceEqual(PngSignature) || !bytes.AsSpan(12, 4).SequenceEqual("IHDR"u8)
            || BinaryPrimitives.ReadUInt32BigEndian(bytes.AsSpan(16, 4)) == 0 || BinaryPrimitives.ReadUInt32BigEndian(bytes.AsSpan(20, 4)) == 0)
            throw new InvalidDataException("粘贴图片不是有效的 PNG。");
        return new AiEntry
        {
            Title = string.IsNullOrWhiteSpace(attachment.Name) ? "粘贴的图片" : Path.GetFileName(attachment.Name),
            EntryKind = "attachment", Images = [new AiPastedImage(Convert.ToBase64String(bytes))]
        };
    }

    private static string UploadMime(string name)
    {
        var extension = Path.GetExtension(name).TrimStart('.');
        return extension.ToLowerInvariant() switch
        {
            "png" => "image/png", "jpeg" or "jpg" => "image/jpeg", "webp" => "image/webp", "gif" => "image/gif", "pdf" => "application/pdf",
            _ when TextExtensions.Contains(extension) || TextNames.Contains(name) || TextExtensions.Contains(name) => "text/plain",
            _ => throw new InvalidDataException($"不支持的附件类型：{name}")
        };
    }

    private static string ContainedPath(string root, string full)
    {
        if (!string.Equals(root, Path.TrimEndingDirectorySeparator(full), StringComparison.Ordinal) && !AiAttachmentCatalog.IsWithinDirectory(root, full))
            throw new UnauthorizedAccessException("实时引用只能访问当前项目内的文件或目录。");
        return Path.GetRelativePath(root, full);
    }

    private static string FullPath(string path, string? root = null)
    {
        if (root is not null && !Path.IsPathFullyQualified(path))
        {
            if (path.StartsWith('\\') || path.Length >= 2 && char.IsAsciiLetter(path[0]) && path[1] == ':')
                throw new ArgumentException("此引用不是当前 Mac 项目中的路径。");
            path = path.Replace('\\', '/');
        }
        var full = root is null ? Path.GetFullPath(path) : Path.GetFullPath(path, root);
        // Finder, Swift and POSIX processes spell macOS system aliases differently.
        if (OperatingSystem.IsMacOS() && (full is "/tmp" or "/var" || full.StartsWith("/tmp/", StringComparison.Ordinal) || full.StartsWith("/var/", StringComparison.Ordinal)))
            full = "/private" + full;
        return full;
    }

    private static FileAttributes OrdinaryAttributes(string full)
    {
        var root = Path.GetPathRoot(full)!;
        var current = root;
        var attributes = File.GetAttributes(root);
        foreach (var part in full[root.Length..].Split(Path.DirectorySeparatorChar, StringSplitOptions.RemoveEmptyEntries))
        {
            current = Path.Combine(current, part);
            attributes = File.GetAttributes(current);
            if ((attributes & (FileAttributes.ReparsePoint | FileAttributes.Device)) != 0)
                throw new UnauthorizedAccessException($"附件路径包含符号链接或设备：{part}");
        }
        return attributes;
    }
}
