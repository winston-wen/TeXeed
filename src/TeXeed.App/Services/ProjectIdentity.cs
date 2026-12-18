using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Microsoft.Win32.SafeHandles;

namespace TeXeed.App.Services;

internal static class ProjectIdentity
{
    private const string Prefix = ".texeed-workspace-";
    private sealed record Index(int Version, string StorageId);
    [StructLayout(LayoutKind.Sequential)]
    private struct FileInfoByHandle
    {
        public uint Attributes;
        public System.Runtime.InteropServices.ComTypes.FILETIME Created, Accessed, Written;
        public uint Volume, SizeHigh, SizeLow, Links, IndexHigh, IndexLow;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern SafeFileHandle CreateFileW(string path, uint access, FileShare share, IntPtr security,
        FileMode mode, uint flags, IntPtr template);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetFileInformationByHandle(SafeFileHandle handle, out FileInfoByHandle info);

    private static string Hash(string value) => Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(value)));

    // The virtual filename keeps Path.GetDirectoryName usable for relative image and attachment links.
    internal static string ForEntry(string entry)
    {
        var root = Path.GetDirectoryName(Path.GetFullPath(entry))!;
        using var handle = CreateFileW(root, 0, FileShare.ReadWrite | FileShare.Delete, IntPtr.Zero,
            FileMode.Open, 0x02000000 /* FILE_FLAG_BACKUP_SEMANTICS */, IntPtr.Zero);
        if (handle.IsInvalid || !GetFileInformationByHandle(handle, out var info) || (info.IndexHigh | info.IndexLow) == 0)
            return Path.Combine(root, Prefix + Hash("path:" + root.ToUpperInvariant()));

        // Validate the index against the actual directory. A copied or forged index cannot select a different notebook.
        var id = Hash($"directory:{info.Volume:X8}{info.IndexHigh:X8}{info.IndexLow:X8}{info.Created.dwHighDateTime:X8}{info.Created.dwLowDateTime:X8}");
        const string name = "workspace.json";
        try
        {
            var path = ProjectExplorerSettings.SettingsPath(root, name);
            if (File.Exists(path))
            {
                if (new FileInfo(path).Length > 4096) return Path.Combine(root, Prefix + id);
                var saved = JsonSerializer.Deserialize<Index>(File.ReadAllText(path));
                if (saved is not { Version: 1 }) return Path.Combine(root, Prefix + id);
                if (saved.StorageId == id) return Path.Combine(root, Prefix + saved.StorageId);
            }
            ProjectExplorerSettings.Write(root, name, new Index(1, id));
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException)
        { System.Diagnostics.Trace.TraceWarning("无法更新项目反查索引：{0}", ex.Message); }
        return Path.Combine(root, Prefix + id);
    }

    internal static bool IsWorkspace(string key) =>
        Path.GetFileName(key) is var name && name.Length == Prefix.Length + 64 &&
        name.StartsWith(Prefix, StringComparison.Ordinal) && name.AsSpan(Prefix.Length).IndexOfAnyExcept("0123456789ABCDEF") < 0;

    internal static string StorageId(string key) => IsWorkspace(key)
        ? Path.GetFileName(key)[Prefix.Length..] : Hash(Path.GetFullPath(key).ToUpperInvariant());
}
