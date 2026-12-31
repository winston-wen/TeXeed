using System.Runtime.InteropServices;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace TeXeed.App.AI;

// Bind the original path-based Mac notebook to the directory, not to an editable
// project file. A copied or forged workspace.json must never open another notebook.
internal static class MacWorkspaceIdentity
{
    // Darwin's 64-bit struct stat, including the birth timespec.
    [StructLayout(LayoutKind.Explicit, Size = 144)]
    private struct FileStatus
    {
        [FieldOffset(0)] internal int Device;
        [FieldOffset(8)] internal ulong Inode;
        [FieldOffset(80)] internal long Seconds;
        [FieldOffset(88)] internal long Nanoseconds;
    }

    [DllImport("libSystem.B.dylib", EntryPoint = "stat")]
    private static extern int Stat(string path, out FileStatus status);
    [DllImport("libSystem.B.dylib", EntryPoint = "stat$INODE64")]
    private static extern int StatIntel(string path, out FileStatus status);

    // Same Darwin fields and textual form as ProjectDirectoryView.identity.
    internal static string? DirectoryIdentity(string root)
    {
        if (!OperatingSystem.IsMacOS()) return null;
        var result = RuntimeInformation.ProcessArchitecture == Architecture.X64
            ? StatIntel(root, out var status) : Stat(root, out status);
        return result != 0 || status.Inode == 0 ? null :
            FormattableString.Invariant($"directory:{status.Device}:{status.Inode}:{status.Seconds}:{status.Nanoseconds}");
    }

    private static readonly AsyncLocal<(string Root, string Id)?> Expected = new();

    internal static void Bind(string root, string? id)
    {
        if (id == null) return; // Older clients did not send an identity.
        Expected.Value = (Path.TrimEndingDirectorySeparator(Path.GetFullPath(root)), id);
        Check();
    }

    internal static void Check()
    {
        if (Expected.Value is { } expected && DirectoryIdentity(expected.Root) != expected.Id)
            throw new IOException("项目目录已移动或被替换。请保留当前草稿，重新打开原项目。");
    }

    private static readonly Dictionary<string, string> Resolved = new(StringComparer.Ordinal);

    internal static string StorageId(string root)
    {
        root = Path.TrimEndingDirectorySeparator(Path.GetFullPath(root));
        Check();
        lock (Resolved)
        {
            if (Resolved.TryGetValue(root, out var id)) return id;
            var legacy = AiStorage.Hash(root.ToUpperInvariant());
            if (DirectoryIdentity(root) is not { } directory) return legacy;
            var identity = AiStorage.Hash(directory["directory:".Length..]);
            var folder = Path.Combine(AiStorage.Home, "directories");
            Directory.CreateDirectory(folder);
            var binding = Path.Combine(folder, identity + ".id");
            if (!File.Exists(binding))
            {
                // Reserve the original ID even after a rename, in case its old path is reused.
                var owner = Path.Combine(folder, legacy + ".owner");
                Install(owner, identity);
                var candidate = File.ReadAllText(owner) == identity ? legacy : AiStorage.Hash("mac:" + identity);
                Install(binding, candidate);
            }
            id = File.ReadAllText(binding);
            if (id.Length != 64 || !id.All(char.IsAsciiHexDigit)) throw new InvalidDataException("目录会话索引损坏。");
            return Resolved[root] = id;
        }
    }

    private static void Install(string destination, string value)
    {
        var temporary = destination + "." + Guid.NewGuid().ToString("N");
        try
        {
            File.WriteAllText(temporary, value);
            try { File.Move(temporary, destination); }
            catch (IOException) when (File.Exists(destination)) { }
        }
        finally { File.Delete(temporary); }
    }

    internal static void Index(string root)
    {
        var id = StorageId(root);
        var directory = Path.Combine(root, ".texeed");
        var path = Path.Combine(directory, "workspace.json");
        var temporary = path + "." + Guid.NewGuid().ToString("N");
        try
        {
            if (new DirectoryInfo(directory).LinkTarget is not null || new FileInfo(path).LinkTarget is not null) return;
            Directory.CreateDirectory(directory);
            JsonObject record = new();
            if (File.Exists(path))
            {
                if (new FileInfo(path).Length > 16384 || JsonNode.Parse(File.ReadAllText(path)) is not JsonObject existing) return;
                record = existing;
            }
            // Retain a Windows index when the directory is shared between systems.
            if (record["MacStorageId"]?.ToString() == id) return;
            if (record["StorageId"] is null || record["StorageId"]?.ToString() == record["MacStorageId"]?.ToString())
                record["StorageId"] = id;
            record["Version"] ??= 1;
            record["MacStorageId"] = id;
            File.WriteAllText(temporary, record.ToJsonString());
            Check();
            File.Move(temporary, path, true);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException)
        { /* The private binding also works in read-only projects. */ }
        finally { if (File.Exists(temporary)) File.Delete(temporary); }
    }
}
