using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text.Json;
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
}
internal sealed class AiCredentials
{
    public string HostId { get; set; } = "urn:uuid:" + Guid.NewGuid();
    public string? ActiveClient { get; set; }
    public string ApiKey { get; set; } = "";
    public bool UseApiKey { get; set; }
    public string Model { get; set; } = "";
    public string ReasoningEffort { get; set; } = "";
    public List<AiAccount> Accounts { get; set; } = [];
    [System.Text.Json.Serialization.JsonIgnore]
    public string ConnectionIdentity => UseApiKey ? "key:" + AiStorage.Hash(ApiKey) : "chatgpt:" + ActiveClient + ":" + Active?.Subject;
    [System.Text.Json.Serialization.JsonIgnore]
    public AiAccount? Active => Accounts.FirstOrDefault(a => a.ClientId == ActiveClient);
    internal string WorkspaceLabel(AiAccount account) => !string.IsNullOrWhiteSpace(account.WorkspaceName) ? account.WorkspaceName
        : Accounts.Count == 1 ? "未命名工作区" : $"未命名工作区 {Accounts.IndexOf(account) + 1}";

    internal string ConnectionWorkspaceLabel() => UseApiKey && ApiKey.Length > 0 ? "API Key"
        : !UseApiKey && Active is { AccessToken.Length: > 0 } account ? WorkspaceLabel(account) : "未登录";
    private static string Location => Path.Combine(AiStorage.Home, "credentials.dpapi");
    internal static AiCredentials Load() => File.Exists(Location)
        ? JsonSerializer.Deserialize<AiCredentials>(Protect(File.ReadAllBytes(Location), false)) ?? new() : new();
    internal void Save()
    {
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
    internal static async Task<FileStream> LockAsync(CancellationToken token)
    {
        var directory = AiStorage.Home;
        Directory.CreateDirectory(directory);
        while (true)
        {
            token.ThrowIfCancellationRequested();
            try { return new FileStream(Path.Combine(directory, "credentials.lock"), FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None); }
            catch (IOException) { await Task.Delay(150, token); }
        }
    }
}
