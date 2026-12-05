using TeXeed.App.AI;
using TeXeed.Core;

namespace TeXeed.Mac.Bridge;

internal static partial class Program
{
    private static async Task<string> InspectAiProjectAsync(BridgeRequest request, CancellationToken token)
    {
        var root = MacAiAttachments.ProjectRoot(Required(request.Root, "root"));
        var action = request.ProjectToolOperation;
        if (action == "search")
        {
            var live = AiProjectFiles(root, request.Contents ?? [], token);
            var knownOrder = KnownAiProjectFiles(root, request.RetainedPaths ?? [], token);
            return await AiWorkspaceFiles.SearchAsync(root, request.Query ?? "", live, token, knownOrder.Select(file => file.Path));
        }
        if (action != "directory") throw new ArgumentException("未知的项目检查操作。");
        var directory = request.Path ?? ".";
        var known = KnownAiProjectFiles(root, request.RetainedPaths ?? [], token);
        var catalog = AiWorkspaceFiles.Discover(root, directory, request.ProjectToolDepth, token);
        return AiWorkspaceFiles.Format(catalog, known, directory, request.ProjectToolOffset, supportsShell: false);
    }

    internal static string FormatAiProjectInventory(string root, MacProjectToolSession.Inventory inventory, CancellationToken token)
    {
        AiWorkspaceFiles.ValidatePath(root, inventory.MainFile);
        var known = KnownAiProjectFiles(root, inventory.KnownFiles, token);
        var catalog = AiWorkspaceFiles.Discover(root, ".", AiWorkspaceFiles.MaximumDepth, token);
        var warnings = inventory.Warnings.Length > 0
            ? "载入警告：\n" + string.Join('\n', inventory.Warnings.Take(40)) : "无载入警告。";
        return $"项目根目录：{root}\n主文件：{inventory.MainFile} · 编译引擎：{inventory.Engine}\n{warnings}\n" +
            AiWorkspaceFiles.Format(catalog, known, compact: true, supportsShell: false);
    }

    private static IReadOnlyList<ProjectFile> KnownAiProjectFiles(string root, IEnumerable<string> paths, CancellationToken token) =>
        AiProjectFiles(root, paths.Distinct().Select(path => new KeyValuePair<string, string>(path, "")), token);

    private static IReadOnlyList<ProjectFile> AiProjectFiles(string root, IEnumerable<KeyValuePair<string, string>> values, CancellationToken token)
    {
        var files = new List<ProjectFile>();
        foreach (var (relative, content) in values)
        {
            token.ThrowIfCancellationRequested();
            try
            {
                var path = AiWorkspaceFiles.ValidatePath(root, relative, allowBuildMetadataRead: true);
                files.Add(new(path, Path.GetRelativePath(root, path), AiWorkspaceFiles.Kind(path), content));
            }
            catch (UnauthorizedAccessException) { }
        }
        return files;
    }
}
