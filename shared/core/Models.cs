namespace TeXeed.Core;

public enum ProjectFileKind { Tex, Bibliography, Style, Asset, Markdown }
public sealed record ProjectFile(string Path, string RelativePath, ProjectFileKind Kind, string Content)
{
    public string Name => System.IO.Path.GetFileName(Path);
    public bool IsEditable => Kind != ProjectFileKind.Asset;
    public static bool IsMarkdownPath(string? path) =>
        string.Equals(System.IO.Path.GetExtension(path), ".md", StringComparison.OrdinalIgnoreCase) ||
        string.Equals(System.IO.Path.GetExtension(path), ".markdown", StringComparison.OrdinalIgnoreCase);
}
public sealed record TexProject(string Root, string MainPath, IReadOnlyList<ProjectFile> Files, IReadOnlyList<string> Warnings)
{
    public bool IsolateEntryOutputs { get; init; }
    public string? ConfiguredName { get; init; }
    public bool IsMarkdown => ProjectFile.IsMarkdownPath(MainPath);
    public string Name => string.IsNullOrWhiteSpace(ConfiguredName) ? new System.IO.DirectoryInfo(Root).Name : ConfiguredName;
    public string DocumentTitle => TitleFromSource(
        Files.FirstOrDefault(f => string.Equals(f.Path, MainPath, StringComparison.OrdinalIgnoreCase))?.Content ?? "");
    public static string TitleFromSource(string source) => LatexTitle.PlainText(LatexSyntax.Commands(LatexSyntax.Analyze(source).Code)
        .FirstOrDefault(c => c.Name == "title" && c.Arguments.Count > 0)?.Arguments[0] ?? "");
}
public sealed record SourceLocation(string Path, int Line, int Column = 1);
public sealed record IndexEntry(string Title, string Path, int Line, string Detail = "", int Level = 0)
{
    public string? Latex { get; init; }
    internal bool BookmarkRelativeLevel { get; init; }
    internal int BookmarkLevelOffset { get; init; }
    internal bool BookmarkKeepLevel { get; init; }
    public string Location => $"{System.IO.Path.GetFileName(Path)}:{Line}";
}
public sealed record ProjectIndex(IReadOnlyList<IndexEntry> Outline, IReadOnlyList<IndexEntry> Labels, IReadOnlyList<IndexEntry> Citations, IReadOnlyList<IndexEntry> Todos)
{
    public IReadOnlyList<IndexEntry> Bookmarks { get; init; } = [];
    internal IReadOnlyList<BookmarkEvent> BookmarkEvents { get; init; } = [];
}
internal sealed record BookmarkEvent(string Path, IndexEntry? Entry, string? Input);
public enum TexEngine { Auto, Latexmk, XeLaTeX, PdfLaTeX, LuaLaTeX, Tectonic }
public enum PreviewFollowMode { None = 0, Cursor = 1, Viewport = 2, Bidirectional = 3 }
public sealed record AppSettings
{
    public string ThemeId { get; init; } = "ristretto";
    public TexEngine Engine { get; init; } = TexEngine.Auto;
    public string EnginePath { get; init; } = "";
    public string SynctexPath { get; init; } = "";
    public bool LivePreview { get; init; } = true;
    public bool ReplaceCurrencySymbols { get; init; }
    public PreviewFollowMode FollowMode { get; init; } = PreviewFollowMode.Viewport;
    public bool InvertPdfColors { get; init; } = true;
    public bool AutoCropPdf { get; init; } = true;
    public bool CompressPdfWhitespace { get; init; } = true;
    public double AutoWidthMaximumCm { get; init; } = 30;
    public int DebounceMs { get; init; } = 1000;
    public double FontSize { get; init; } = 15;
    public string EditorFontFamily { get; init; } = "Sarasa Mono SC, Cascadia Code, Consolas, Microsoft YaHei";
    public bool WordWrap { get; init; } = true;
    public string[] RecentProjects { get; init; } = [];
}
public sealed record Diagnostic(string Message, string Path, int Line, bool IsWarning = false);
public sealed record CompileResult(bool Success, string? PdfPath, string Log, IReadOnlyList<Diagnostic> Diagnostics, TimeSpan Duration, string Engine, bool SynctexAvailable)
{
    // Null means verification was unavailable (for example a bounded cache scan).
    // False is positive evidence that inputs changed while the engine was running.
    public bool? InputsCurrent { get; init; }
}
public sealed record PdfLocation(int Page, double X, double Y, double Width = 0, double Height = 0);
public sealed record ToolInfo(string Name, string Path);
public sealed record Toolchain(IReadOnlyList<ToolInfo> Engines, string? SynctexPath);
