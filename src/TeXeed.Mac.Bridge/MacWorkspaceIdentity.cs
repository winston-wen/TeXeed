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

    private static readonly Dictionary<string, string> Resolved = new(StringComparer.Ordinal);

    internal static string StorageId(string root)
    {
        root = Path.TrimEndingDirectorySeparator(Path.GetFullPath(root));
        lock (Resolved)
        {
            if (Resolved.TryGetValue(root, out var id)) return id;
            var legacy = AiStorage.Hash(root.ToUpperInvariant());
            if (!OperatingSystem.IsMacOS()) return legacy;
            var result = RuntimeInformation.ProcessArchitecture == Architecture.X64
                ? StatIntel(root, out var status) : Stat(root, out status);
            if (result != 0 || status.Inode == 0) return legacy;
            var identity = AiStorage.Hash($"{status.Device}:{status.Inode}:{status.Seconds}:{status.Nanoseconds}");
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
            File.Move(temporary, path, true);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException)
        { /* The private binding also works in read-only projects. */ }
        finally { if (File.Exists(temporary)) File.Delete(temporary); }
    }
}
