using System.Text.Json;

namespace TeXeed.Mac.Bridge;

internal sealed class MacHostMailbox(string directory, BridgeOutput output)
{
    private const int MaximumReplyBytes = 48 * 1024 * 1024;
    private static readonly JsonSerializerOptions Protocol = new(JsonSerializerDefaults.Web);

    internal static MacHostMailbox? Open(string? candidate, BridgeOutput? output)
    {
        if (candidate is null || output is null) return null;
        var directory = MacAiAttachments.ProjectRoot(candidate);
        var name = Path.GetFileName(directory);
        const string prefix = "TeXeed-project-tools-";
        if (!name.StartsWith(prefix, StringComparison.Ordinal) || !Guid.TryParseExact(name[prefix.Length..], "N", out _) ||
            !OperatingSystem.IsMacOS() ||
            File.GetUnixFileMode(directory) != (UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute))
            throw new UnauthorizedAccessException("项目编辑通道无效，请重新启动本轮操作。");
        return new(directory, output);
    }

    internal async Task<TReply> RequestAsync<TReply>(string eventName, object request, TimeSpan timeout, CancellationToken token)
        where TReply : class
    {
        var id = Guid.NewGuid().ToString("N");
        var destination = Path.Combine(directory, id + ".json");
        await output.PublishRequiredAsync(new(eventName, JsonSerializer.Serialize(request, Protocol), id), token);
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(token);
        limit.CancelAfter(timeout);
        try
        {
            while (true)
            {
                if (File.Exists(destination))
                {
                    if ((File.GetAttributes(destination) & FileAttributes.ReparsePoint) != 0)
                        throw new UnauthorizedAccessException("项目编辑通道回复不是普通文件。");
                    using var stream = File.OpenRead(destination);
                    if (stream.Length > MaximumReplyBytes) throw new InvalidDataException("项目编辑通道回复过大。");
                    return await JsonSerializer.DeserializeAsync<TReply>(stream, Protocol, limit.Token)
                        ?? throw new InvalidDataException("项目编辑通道没有收到有效回复。");
                }
                await Task.Delay(TimeSpan.FromMilliseconds(25), limit.Token);
            }
        }
        catch (OperationCanceledException) when (!token.IsCancellationRequested)
        {
            throw new IOException("编辑器没有及时确认项目操作，请核对当前项目后重试。");
        }
        finally
        {
            try { File.Delete(destination); }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
    }
}
