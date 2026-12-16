using System.Windows;
using System.Windows.Controls;
using TeXeed.App.Controls;
using TeXeed.Core;

namespace TeXeed.App;

public partial class MainWindow
{
    private readonly Dictionary<string, (ProjectFile File, IndexEntry[] Entries)> _markdownOutlineFiles = new(StringComparer.OrdinalIgnoreCase);
    private ProjectFile[] _markdownOutlineSources = [];
    private ProjectIndex? _markdownOutlineBase, _markdownOutline;

    // Only skip the parser when the complete change fits in one isolated
    // prose line. A Setext underline or a display formula can change which
    // lines are headings even when no '#' was edited.
    private static bool SameMarkdownHeadings(ProjectFile before, ProjectFile after)
    {
        if (before == after) return true;
        if (before.Path != after.Path) return false;
        var oldText = before.Content.AsSpan();
        var newText = after.Content.AsSpan();
        var common = oldText.CommonPrefixLength(newText);
        var start = oldText[..common].LastIndexOf('\n') + 1;
        if (start > 0)
        {
            var previous = oldText[..(start - 1)];
            if (previous.EndsWith("\r")) previous = previous[..^1];
            if (!previous.IsEmpty && previous[^1] != '\n') return false;
        }
        static int ProseLength(ReadOnlySpan<char> text)
        {
            var end = text.IndexOfAny('\r', '\n');
            if (end < 0) end = text.Length;
            if (!MarkdownDocumentLayout.StartsProse(text[..end])) return -1;
            var line = text[..end].TrimEnd();
            if (line.EndsWith("$$") || line.EndsWith(@"\]")) return -1;
            var rest = text[end..];
            if (rest.StartsWith("\r")) rest = rest[1..];
            if (rest.StartsWith("\n")) rest = rest[1..];
            return rest.IsEmpty || rest[0] is '\n' or '\r' ? end : -1;
        }
        var oldLength = ProseLength(oldText[start..]);
        var newLength = ProseLength(newText[start..]);
        return oldLength >= 0 && newLength >= 0 &&
            oldText[(start + oldLength)..].SequenceEqual(newText[(start + newLength)..]);
    }

    // Keep the project outline and at most one Markdown view in a mixed
    // workspace. A tab switch should not recreate every visible heading.
    private DocumentOutline? _mixedMarkdownTree;
    private ProjectIndex? _mixedMarkdownIndex;
    private DocumentOutline ActiveOutline => _outlineDocument != null && _mixedMarkdownTree != null
        ? _mixedMarkdownTree : OutlineTree;

    private void ResetOutlineViews()
    {
        if (_mixedMarkdownTree != null)
        {
            ((Panel)OutlineTree.Parent).Children.Remove(_mixedMarkdownTree);
            _mixedMarkdownTree = null;
        }
        _outlineDocument = null;
        _mixedMarkdownIndex = _outlineIndex = null;
        _markdownOutlineFiles.Clear();
        _markdownOutlineSources = [];
        _markdownOutlineBase = _markdownOutline = null;
        OutlineTree.ResetDocumentFolds();
    }

    private void ShowOutline(ProjectIndex index, string mainPath)
    {
        var mixed = _outlineDocument != null && !ProjectFile.IsMarkdownPath(mainPath);
        if (mixed && _mixedMarkdownTree == null)
        {
            _mixedMarkdownTree = new DocumentOutline();
            _mixedMarkdownTree.NavigateRequested += Outline_NavigateRequested;
            ((Panel)OutlineTree.Parent).Children.Add(_mixedMarkdownTree);
        }
        var visible = _sidebar == "outline";
        OutlineTree.Visibility = visible && !mixed ? Visibility.Visible : Visibility.Collapsed;
        if (_mixedMarkdownTree != null)
            _mixedMarkdownTree.Visibility = visible && mixed ? Visibility.Visible : Visibility.Collapsed;

        ref var previous = ref (mixed ? ref _mixedMarkdownIndex : ref _outlineIndex);
        if (!ReferenceEquals(previous, index))
        {
            ActiveOutline.Update(index.Outline, _outlineDocument ?? mainPath, _outlineDocument == null ? index.Todos : null);
            previous = index;
        }
    }

    private string? _outlineDocument;
    private string? MarkdownOutlineTarget => Editor.IsMarkdownDocument ? Editor.CurrentFilePath : null;

    private void RefreshOutlineTarget()
    {
        if (_sidebar == "outline" && !_transitioning && !_closing &&
            !string.Equals(_outlineDocument, MarkdownOutlineTarget, StringComparison.OrdinalIgnoreCase))
            RefreshIndex();
    }

    private ProjectIndex WithMarkdownOutline(ProjectIndex index, IReadOnlyList<ProjectFile> files)
    {
        _outlineDocument = MarkdownOutlineTarget;
        if (_outlineDocument is null) return index;
        var sources = files.Where(file => file.Kind == ProjectFileKind.Markdown &&
            file.Path.Equals(_outlineDocument, StringComparison.OrdinalIgnoreCase)).ToArray();
        if (_markdownOutline is { } cached && ReferenceEquals(index, _markdownOutlineBase) &&
            sources.Length == _markdownOutlineSources.Length)
        {
            var i = 0;
            while (i < sources.Length && SameMarkdownHeadings(_markdownOutlineSources[i], sources[i])) i++;
            if (i == sources.Length)
            {
                for (i = 0; i < sources.Length; i++)
                {
                    var file = sources[i];
                    if (!ReferenceEquals(_markdownOutlineSources[i], file))
                        _markdownOutlineFiles[file.Path] = (file, _markdownOutlineFiles[file.Path].Entries);
                }
                _markdownOutlineSources = sources;
                return cached;
            }
        }

        var outline = new List<IndexEntry>();
        foreach (var file in sources)
        {
            if (!_markdownOutlineFiles.TryGetValue(file.Path, out var entry) || entry.File != file)
            {
                var headings = MarkdownDocumentLayout.ReadHeadings(file.Content)
                    .Select(heading => new IndexEntry(heading.Title, file.Path, heading.Line, Level: heading.Level)).ToArray();
                _markdownOutlineFiles[file.Path] = entry = (file, headings);
            }
            outline.AddRange(entry.Entries);
        }
        var retained = sources.Select(file => file.Path).ToHashSet(StringComparer.OrdinalIgnoreCase);
        foreach (var path in _markdownOutlineFiles.Keys.Where(path => !retained.Contains(path)).ToArray())
            _markdownOutlineFiles.Remove(path);
        _markdownOutlineBase = index;
        _markdownOutlineSources = sources;
        return _markdownOutline = index with { Outline = outline };
    }

    private bool IsPreviewOnly => Preview.IsVisible && !Editors.Any(editor => editor.IsVisible);
    private async Task<bool> TryNavigateOutlinePreviewAsync(SourceLocation location)
    {
        if (!IsPreviewOnly || _project is null || _pdfPath is null || Preview.PageCount == 0 || _previewInputs is null ||
            _pdfRevision != _revision || _previewWarning || HasCompileEdits || _building || _externalChangePending || _transitioning || _closing)
            return false;
        var project = _previewProject ?? _project; var inputs = _previewInputs; var pdf = _pdfPath; var settings = _settings;
        var session = _session; var revision = _revision; var generation = _pdfGeneration; var inputVersion = inputs.ChangeVersion;
        _syncTimer.Stop(); CancelForwardSync(); var request = ++_navigationRequest;
        using var cancellation = new CancellationTokenSource(); _forwardSyncCancellation = cancellation;
        bool IsCurrent() => session == _session && revision == _revision && generation == _pdfGeneration && request == _navigationRequest &&
            ReferenceEquals(inputs, _previewInputs) && _pdfRevision == revision && !_previewWarning && _changes.Count == 0 &&
            !_building && !_externalChangePending && !_transitioning && !_closing && IsPreviewOnly;
        try
        {
            // A matching editor revision alone does not cover external assets or
            // macro-loaded dependencies. Reuse the displayed PDF's input snapshot.
            var current = await inputs.IsCurrentAsync(_projects, cancellation.Token);
            if (!IsCurrent()) return true; // A newer action owns navigation now.
            if (!current) return false;
            var point = await _sync.ForwardAsync(project, pdf, location, settings, cancellation.Token);
            if (!IsCurrent() || inputVersion != inputs.ChangeVersion) return true;
            if (point is null) return false;
            Preview.ShowLocation(point, highlight: true, viewportFraction: .35);
            var key = _activePreviewEntry is null ? TabWorkspace.PreviewKey : PreviewKeyForEntry(_activePreviewEntry);
            if (_workspaceTabs.Owner(key) is { } side) _workspaceTabs.Focus(side);
            return true;
        }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested) { return true; }
        catch (Exception ex)
        {
            if (IsCurrent()) Status("定位失败：" + ex.Message);
            return true;
        }
        finally { if (ReferenceEquals(_forwardSyncCancellation, cancellation)) _forwardSyncCancellation = null; }
    }
}
