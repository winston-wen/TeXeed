using System.IO;
using System.Text.Json;
using TeXeed.App.Controls;
using TeXeed.Core;

namespace TeXeed.App.Services;

internal sealed record PreviewDockState
{
    public int? Group { get; init; }
    public string Edge { get; init; } = "Right";
    public string? Corner { get; init; }
    public double Share { get; init; } = .5;
    public string[] Tabs { get; init; } = [];
    public string? Active { get; init; }
    public bool Focused { get; init; }
}

internal sealed record DockLayoutState
{
    public TabSide? Group { get; init; }
    public bool Rows { get; init; }
    public double Share { get; set; } = .5;
    public DockLayoutState? First { get; init; }
    public DockLayoutState? Second { get; init; }
}

internal sealed record ProjectReadingState
{
    public string? Entry { get; init; }
    public int Version { get; init; } = 1;
    public string[] LeftTabs { get; init; } = [];
    public string[] RightTabs { get; init; } = [];
    public string? LeftActive { get; init; }
    public string? RightActive { get; init; }
    public TabSide FocusedSide { get; init; }
    public PreviewDockState[] PreviewDocks { get; init; } = [];
    public DockLayoutState? DockLayout { get; init; }
    public double PreviewTopShare { get; init; } = .5;
    public string? ActivePreviewEntry { get; init; }
    public Dictionary<string, EditorReadingPosition> Editors { get; init; } = new(StringComparer.OrdinalIgnoreCase);
    public PdfReadingPosition? Preview { get; init; }
    public Dictionary<string, PdfReadingPosition> PreviewPositions { get; init; } = new(StringComparer.OrdinalIgnoreCase);
    public string[] MainEntries { get; init; } = [];
    public double LeftWidth { get; init; } = 1;
    public double RightWidth { get; init; } = 1;
    public bool SidebarExpanded { get; init; } = true;
    public double SidebarWidth { get; init; } = 294;
    public string Sidebar { get; init; } = "outline";
    public double WindowLeft { get; init; }
    public double WindowTop { get; init; }
    public double WindowWidth { get; init; }
    public double WindowHeight { get; init; }
    public bool Maximized { get; init; }
    public bool Fullscreen { get; init; }
}

internal static class ProjectReadingStore
{
    private static readonly JsonSerializerOptions LayoutJson = new() { MaxDepth = 128 };
    private static string PathFor(string project)
    {
        var home = Environment.GetEnvironmentVariable("TEXEED_HOME") is { Length: > 0 } directory
            ? Path.GetFullPath(directory) : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "TeXeed");
        var key = ProjectIdentity.StorageId(project);
        return Path.Combine(home, "reading-history", key + ".json");
    }
    public static ProjectReadingState? Load(string project) => Load(project, out _);

    internal static ProjectReadingState? Load(string project, out Session session)
    {
        var path = PathFor(ProjectIdentity.ForEntry(project));
        string? content = null;
        try { content = File.ReadAllText(path); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        session = new Session(path, content);
        var state = (content is null ? null : Parse(content)) ?? Read(project);
        if (state?.Entry is not { } entry || Path.GetDirectoryName(entry) is not { } previous) return state;
        var root = Path.GetDirectoryName(Path.GetFullPath(project))!;
        if (root.Equals(previous, StringComparison.OrdinalIgnoreCase)) return state;

        string MovePath(string path) => path.StartsWith(Path.TrimEndingDirectorySeparator(previous) + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase)
            ? Path.Combine(root, Path.GetRelativePath(previous, path)) : path;
        string Map(string key) => TabWorkspace.PreviewEntry(key) is { } preview
            ? TabWorkspace.PreviewKeyFor(MovePath(preview)) : TabWorkspace.IsSource(key) ? MovePath(key) : key;
        string[] Tabs(string[]? tabs) => (tabs ?? []).OfType<string>().Select(Map).ToArray();
        string? Active(string? key) => key is null ? null : Map(key);
        return state with
        {
            Entry = MovePath(entry), LeftTabs = Tabs(state.LeftTabs), RightTabs = Tabs(state.RightTabs),
            LeftActive = Active(state.LeftActive), RightActive = Active(state.RightActive),
            PreviewDocks = (state.PreviewDocks ?? []).OfType<PreviewDockState>().Select(d =>
                d with { Tabs = Tabs(d.Tabs), Active = Active(d.Active) }).ToArray(),
            ActivePreviewEntry = Active(state.ActivePreviewEntry), MainEntries = Tabs(state.MainEntries),
            Editors = (state.Editors ?? []).ToDictionary(p => MovePath(p.Key), p => p.Value, StringComparer.OrdinalIgnoreCase),
            PreviewPositions = (state.PreviewPositions ?? []).ToDictionary(p => MovePath(p.Key), p => p.Value, StringComparer.OrdinalIgnoreCase)
        };
    }

    private static ProjectReadingState? Read(string project)
    {
        try
        {
            return Parse(File.ReadAllText(PathFor(project)));
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return null; }
    }
    private static ProjectReadingState? Parse(string json)
    {
        try
        {
            var state = JsonSerializer.Deserialize<ProjectReadingState>(json, LayoutJson);
            return state?.Version == 1 ? state : null;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException or ArgumentException or NotSupportedException) { return null; }
    }
    internal sealed class Session(string path, string? baseline)
    {
        private static string Hash(string text) => Convert.ToHexString(
            System.Security.Cryptography.SHA256.HashData(System.Text.Encoding.UTF8.GetBytes(text)));

        internal bool Save(string project, ProjectReadingState state)
        {
            var directory = Path.GetDirectoryName(path)!;
            Directory.CreateDirectory(directory);
            var content = JsonSerializer.Serialize(state with { Entry = Path.GetFullPath(project) }, LayoutJson);
            using var gate = new Mutex(false, @"Local\TeXeed.Layout." + Hash(path.ToUpperInvariant()));
            try { if (!gate.WaitOne(TimeSpan.FromSeconds(2))) throw new IOException("布局正由其他窗口保存。"); }
            catch (AbandonedMutexException) { }
            try
            {
                string? current;
                try { current = File.ReadAllText(path); }
                catch (FileNotFoundException) { current = null; }
                if (content == current) { baseline = content; return true; }
                if (current != baseline)
                {
                    var conflicts = Path.Combine(directory, "conflicts", Path.GetFileNameWithoutExtension(path));
                    Directory.CreateDirectory(conflicts);
                    var backup = Path.Combine(conflicts, Hash(content) + ".json");
                    if (!File.Exists(backup)) Write(backup, content);
                    return false;
                }
                Write(path, content);
                baseline = content;
                return true;
            }
            finally { gate.ReleaseMutex(); }
        }
    }

    private static void Write(string path, string content)
    {
        var temporary = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try { File.WriteAllText(temporary, content); AtomicFile.Replace(temporary, path); }
        finally { if (File.Exists(temporary)) File.Delete(temporary); }
    }

    public static void Save(string project, ProjectReadingState state)
    {
        Load(project, out var session);
        if (!session.Save(project, state)) throw new IOException("布局已由其他窗口更新。");
    }
}
