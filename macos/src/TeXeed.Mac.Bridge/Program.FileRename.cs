using System.Text.Json;
using System.Text.RegularExpressions;
using TeXeed.App.AI;
using TeXeed.Core;

namespace TeXeed.Mac.Bridge;

internal static partial class Program
{
    private static (string Root, string Previous, string Next) ResolveProjectFileRename(BridgeRequest request)
    {
        var root = Path.TrimEndingDirectorySeparator(Path.GetFullPath(Required(request.Root, "root")));
        var previous = Path.GetFullPath(Required(request.Path, "path"), root);
        var from = Path.GetRelativePath(root, previous).Replace('\\', '/');
        var name = Required(request.Text, "text");
        if (string.IsNullOrWhiteSpace(name) || name != name.Trim() || name.EndsWith('.') || name.IndexOfAny(['<', '>', ':', '"', '/', '\\', '|', '?', '*']) >= 0 ||
            name.Any(char.IsControl) || Regex.IsMatch(name, @"^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\.|$)", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant))
            throw new ArgumentException("请输入有效的文件名，不包含路径分隔符或 Windows 保留名称。");
        if (Path.IsPathRooted(from) || from == "." || from == ".." || from.StartsWith("../", StringComparison.Ordinal))
            throw new IOException("文件不属于当前项目。");
        var next = Path.Combine(Path.GetDirectoryName(previous)!, name);
        if ((request.RetainedPaths ?? []).Contains(previous, StringComparer.Ordinal) &&
            ProjectFile.IsMarkdownPath(previous) != ProjectFile.IsMarkdownPath(next))
            throw new ArgumentException("当前主文件须保留文档格式。Markdown 主文件使用 .md 或 .markdown。");
        return (root, previous, next);
    }

    private static void CheckProjectFileRename(string root, string previous, string next)
    {
        if (!File.Exists(previous)) throw new FileNotFoundException("找不到要重命名的文件。", previous);
        for (var current = previous; current != root; current = Path.GetDirectoryName(current)!)
            if ((File.GetAttributes(current) & FileAttributes.ReparsePoint) != 0)
                throw new IOException("不能重命名符号链接中的文件。");
        if (!previous.Equals(next, StringComparison.OrdinalIgnoreCase) && (File.Exists(next) || Directory.Exists(next)))
            throw new IOException("同名文件或文件夹已存在。");
    }

    private static object ValidateProjectFileRename(BridgeRequest request)
    {
        var (root, previous, next) = ResolveProjectFileRename(request);
        CheckProjectFileRename(root, previous, next);
        return new { Path = next };
    }

    private static async Task<object> RenameProjectFileAsync(BridgeRequest request, CancellationToken ct)
    {
        var (root, previous, next) = ResolveProjectFileRename(request);
        using var access = await OpenNotebookLockAsync(root, ct);
        CheckProjectFileRename(root, previous, next);
        if (previous == next) return new { Path = next };

        var name = Path.GetFileName(next);
        var from = Path.GetRelativePath(root, previous).Replace('\\', '/');
        var to = Path.GetRelativePath(root, next).Replace('\\', '/');
        var changed = false;
        var notebook = File.Exists(AiStorage.NotebookPath(root)) ? AiStorage.Load(root) : null;
        if (notebook is not null)
        {
            foreach (var conversation in notebook.Conversations)
            foreach (var entry in conversation.Entries.Concat(conversation.Turns.Concat(conversation.InheritedTurns).SelectMany(turn => turn.ContextEntries)))
            {
                for (var index = 0; index < entry.Sources.Count; index++)
                {
                    var source = entry.Sources[index];
                    if (source.File.Replace('\\', '/') != from) continue;
                    entry.Sources[index] = source with { File = to };
                    changed = true;
                }
                const string pdfSource = "__texeed_mac_pdf_source_v1";
                if (entry.AdditionalData?.TryGetValue(pdfSource, out var pdf) == true &&
                    pdf.ValueKind == JsonValueKind.String && pdf.GetString() == from)
                {
                    entry.AdditionalData[pdfSource] = JsonSerializer.SerializeToElement(to);
                    changed = true;
                }
            }
        }

        ct.ThrowIfCancellationRequested();
        MacWorkspaceIdentity.Check();
        try { MoveProjectFile(previous, next); }
        catch (IOException error) when (!previous.Equals(next, StringComparison.OrdinalIgnoreCase) && (File.Exists(next) || Directory.Exists(next)))
        {
            throw new IOException("同名文件或文件夹已存在。", error);
        }
        try
        {
            if (changed && notebook is not null) AiStorage.Save(root, notebook);
        }
        catch (Exception saveError)
        {
            try { MoveProjectFile(next, previous); }
            catch (Exception moveError)
            {
                throw new IOException($"文件已重命名为 {name}，但会话引用保存和文件回滚均失败。", new AggregateException(saveError, moveError));
            }
            throw;
        }
        return new { Path = next };
    }

    private static void MoveProjectFile(string from, string to)
    {
        if (!from.Equals(to, StringComparison.OrdinalIgnoreCase))
        {
            File.Move(from, to);
            return;
        }
        // A case-only rename needs an intermediate name on case-insensitive volumes.
        var temporary = Path.Combine(Path.GetDirectoryName(from)!, ".texeed-rename-" + Guid.NewGuid().ToString("N"));
        File.Move(from, temporary);
        try { File.Move(temporary, to); }
        catch
        {
            File.Move(temporary, from);
            throw;
        }
    }
}
