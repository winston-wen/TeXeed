using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Serialization;
using TeXeed.App.Services;

namespace TeXeed.App.AI;

internal sealed class AiAccount
{
    public string ClientId { get; set; } = "";
    public string Subject { get; set; } = "";
    public string Email { get; set; } = "";
    public string WorkspaceName { get; set; } = "";
    public string AccessToken { get; set; } = "";
    public string RefreshToken { get; set; } = "";
    public string IdToken { get; set; } = "";
    public string Scope { get; set; } = "";
    public DateTimeOffset ExpiresAt { get; set; }
    [JsonExtensionData] public Dictionary<string, JsonElement>? Extra { get; set; }
}
internal sealed partial class AiCredentials
{
    public string HostId { get; set; } = "urn:uuid:" + Guid.NewGuid();
    public string Model { get; set; } = "";
    public string ReasoningEffort { get; set; } = "";
    public List<AiConnectionProfile> Profiles { get; set; } = [];
    public string? ActiveProfileId { get; set; }
    [JsonExtensionData] public Dictionary<string, JsonElement>? Extra { get; set; }
    internal AiConnectionProfile? ActiveProfile => Profiles.FirstOrDefault(p => p.Id == ActiveProfileId);
    internal bool HasConnection => ActiveProfile?.IsReady == true;
    internal string ConnectionIdentity => ActiveProfile?.Identity ?? "disconnected";
    internal string ConnectionWorkspaceLabel() => HasConnection ? ActiveProfile!.DisplayName : "未激活连接";

    internal void SetActiveProfile(string? id)
    {
        if (id is not null && !Profiles.Any(p => p.Id == id && p.IsReady))
            throw new InvalidOperationException("该连接尚未配置完成或已被删除。");
        if (ActiveProfileId == id) return;
        StoreActiveDefaults();
        ActiveProfileId = id;
        Model = ActiveProfile?.Model ?? "";
        ReasoningEffort = ActiveProfile?.ReasoningEffort ?? "";
    }

    private void StoreActiveDefaults()
    {
        if (ActiveProfile is not { } profile) return;
        profile.Model = Model;
        profile.ReasoningEffort = ReasoningEffort;
    }

    private static string Location => Path.Combine(AiStorage.Home, "credentials.dpapi");
    internal static AiCredentials Load()
    {
        if (!File.Exists(Location)) return new();
        var data = Protect(File.ReadAllBytes(Location), false);
        try { return Read(data); }
        finally { CryptographicOperations.ZeroMemory(data); }
    }
    internal void Save()
    {
        StoreActiveDefaults();
        Directory.CreateDirectory(AiStorage.Home);
        var location = Location;
        var data = JsonSerializer.SerializeToUtf8Bytes(this);
        var temp = location + "." + Guid.NewGuid().ToString("N");
        try { File.WriteAllBytes(temp, Protect(data, true)); AtomicFile.Replace(temp, location); }
        finally { CryptographicOperations.ZeroMemory(data); if (File.Exists(temp)) File.Delete(temp); }
    }
    // Encrypt credentials for the current Windows user with DPAPI.
    private static byte[] Protect(byte[] bytes, bool encrypt)
    {
        var input = new Blob { Size = bytes.Length, Data = Marshal.AllocHGlobal(bytes.Length) };
        Blob output = default;
        try
        {
            Marshal.Copy(bytes, 0, input.Data, bytes.Length);
            var success = encrypt ? CryptProtectData(ref input, null, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, 1, out output)
                : CryptUnprotectData(ref input, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, 1, out output);
            if (!success) throw new CryptographicException("无法访问 Windows 加密凭据存储。");
            var result = new byte[output.Size]; Marshal.Copy(output.Data, result, 0, result.Length); return result;
        }
        finally { Marshal.Copy(new byte[bytes.Length], 0, input.Data, bytes.Length); Marshal.FreeHGlobal(input.Data); if (output.Data != IntPtr.Zero) LocalFree(output.Data); }
    }
    [StructLayout(LayoutKind.Sequential)] private struct Blob { public int Size; public IntPtr Data; }
    [DllImport("crypt32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern bool CryptProtectData(ref Blob input, string? description, IntPtr entropy, IntPtr reserved, IntPtr prompt, int flags, out Blob output);
    [DllImport("crypt32.dll", SetLastError = true)] private static extern bool CryptUnprotectData(ref Blob input, IntPtr description, IntPtr entropy, IntPtr reserved, IntPtr prompt, int flags, out Blob output);
    [DllImport("kernel32.dll")] private static extern IntPtr LocalFree(IntPtr memory);
    internal static Task<FileStream> LockAsync(CancellationToken token) => FileLockAsync("credentials.lock", token);
    internal static Task<FileStream> LockOAuthAsync(string profileId, CancellationToken token) =>
        FileLockAsync("oauth-" + AiStorage.Hash(profileId) + ".lock", token);
    private static async Task<FileStream> FileLockAsync(string fileName, CancellationToken token)
    {
        var directory = AiStorage.Home;
        Directory.CreateDirectory(directory);
        while (true)
        {
            token.ThrowIfCancellationRequested();
            try { return new FileStream(Path.Combine(directory, fileName), FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None); }
            catch (IOException) { await Task.Delay(150, token); }
        }
    }
}
