using System.Windows.Threading;
using TeXeed.App.Controls;
using TeXeed.Core;

namespace TeXeed.App;

public partial class MainWindow
{
    private sealed record FollowPdf(string Entry, PdfPreview View, string Path, TexProject Project, CompileInputSnapshot Inputs);
    private sealed record FollowSource(SourceLocation Location, bool MoveCaret, int Session, int Revision, SourceLocation? Caret = null);
    private sealed record FollowPreview(FollowPdf Pdf, PdfLocation Location, bool Center, bool PageStart, int Revision);
    private readonly Dictionary<string, FollowSource> _pendingFollowSources = new(StringComparer.OrdinalIgnoreCase);
    private readonly Dictionary<PdfPreview, FollowPreview> _pendingFollowPreviews = [];
    private LatexEditor? _followSourceInput;
    private bool _followSourceCaret;
    private (string Entry, PdfPreview View)? _followPdfScroll;
    private CancellationTokenSource? _bidirectionalQuery;
    private string? _bidirectionalDestination;

    private bool BidirectionalFollow => _settings.FollowMode == PreviewFollowMode.Bidirectional;
    private bool CanFollow => BidirectionalFollow && !_transitioning && !_closing && !_building &&
        !_externalChangePending && !_switchingEntryPreview && _project is { IsMarkdown: false };

    private void CancelBidirectionalQuery()
    {
        _bidirectionalQuery?.Cancel();
        _followSourceInput = null;
        _followSourceCaret = false;
        _followPdfScroll = null;
    }

    private void StartSourceFollow(LatexEditor editor)
    {
        if (!ReferenceEquals(_followSourceInput, editor)) CancelPendingNavigation();
        _followSourceInput = editor;
        if (editor.CurrentFilePath is { } path) _pendingFollowSources.Remove(path);
    }

    private void QueueBidirectionalSource(LatexEditor editor, bool caret)
    {
        if (!CanFollow || _inverseNavigationOwner != 0 || !ReferenceEquals(_followSourceInput, editor) || !editor.IsVisible) return;
        _bidirectionalQuery?.Cancel();
        _followSourceCaret |= caret;
        if (!_syncTimer.IsEnabled) _syncTimer.Start();
    }

    private void QueueBidirectionalPdfScroll(string entry, PdfPreview view)
    {
        if (!CanFollow) return;
        _bidirectionalQuery?.Cancel();
        _followSourceInput = null;
        _followSourceCaret = false;
        _followPdfScroll = (entry, view);
        if (!_syncTimer.IsEnabled) _syncTimer.Start();
    }

    private void StartPdfFollowInput(PdfPreview view)
    {
        _pendingFollowPreviews.Remove(view);
        if (_followPdfScroll is not { } pending || !ReferenceEquals(pending.View, view)) CancelPendingNavigation();
    }

    private FollowPdf? FollowTarget(string entry, PdfPreview? expected = null)
    {
        if (!CanFollow || _workspaceTabs.Owner(PreviewKeyForEntry(entry)) is null ||
            !_entryPreviews.TryGetValue(entry, out var state) || state.View is not { } view ||
            expected is not null && !ReferenceEquals(expected, view)) return null;
        var active = entry.Equals(_activePreviewEntry, StringComparison.OrdinalIgnoreCase);
        var (path, project, inputs, revision, warning) = active
            ? (_pdfPath, _previewProject, _previewInputs, _pdfRevision, _previewWarning)
            : (state.Pdf, state.Project, state.Inputs, state.Revision, state.Warning);
        return path is not null && project is not null && inputs is not null && revision == _revision &&
            !warning && path.Equals(state.LoadedPdf, StringComparison.OrdinalIgnoreCase) && view.PageCount > 0
            ? new FollowPdf(entry, view, path, project, inputs) : null;
    }

    private FollowPdf? FollowTargetForSource(string path)
    {
        // A separately compiled root always belongs to its own preview, even if included by another root.
        if (_entryPreviews.ContainsKey(path)) return FollowTarget(path);
        if (_activePreviewEntry is { } active && FollowTarget(active) is { } current && current.Inputs.Contains(path)) return current;
        FollowPdf? match = null;
        foreach (var (entry, state) in _entryPreviews)
        {
            if (state.Inputs?.Contains(path) != true || FollowTarget(entry) is not { } candidate) continue;
            if (match is not null) return null;
            match = candidate;
        }
        return match;
    }

    private async Task FollowBidirectionallyAsync()
    {
        if (_followPdfScroll is { } scroll)
        {
            _followPdfScroll = null;
            if (scroll.View.IsVisible && scroll.View.ViewportLocation is { } point)
                await FollowFromPdfAsync(scroll.Entry, scroll.View, point, moveCaret: false);
            return;
        }
        if (_followSourceInput is not { IsVisible: true } editor) return;
        _followSourceInput = null;
        var caret = _followSourceCaret;
        _followSourceCaret = false;
        var source = caret ? editor.CurrentLocation : editor.ViewportFollowLocation;
        if (source is null || FollowTargetForSource(source.Path) is not { } pdf) return;
        var pageStart = !caret && editor.VerticalOffset <= .01;
        await RunBidirectionalQueryAsync(pdf, async token =>
        {
            var point = await _sync.ForwardViewportAsync(pdf.Project, pdf.Path, source, _settings, token);
            if (token.IsCancellationRequested || point is null || FollowTarget(pdf.Entry) != pdf ||
                !source.Path.Equals(editor.CurrentFilePath, StringComparison.OrdinalIgnoreCase) ||
                editor.IsVisible && (caret ? editor.CurrentLocation : editor.ViewportFollowLocation) != source) return;
            var target = new FollowPreview(pdf, point, caret, pageStart, _revision);
            if (!ApplyFollowPreview(target)) _pendingFollowPreviews[pdf.View] = target;
        }, destination: PreviewKeyForEntry(pdf.Entry));
    }

    private async Task FollowFromPdfAsync(string entry, PdfPreview view, PdfLocation point, bool moveCaret)
    {
        if (!view.IsVisible || FollowTarget(entry, view) is not { } pdf) return;
        var settings = _settings;
        await RunBidirectionalQueryAsync(pdf, async token =>
        {
            // A hot SyncTeX index can resolve synchronously. Keep its text and
            // dependency lookups off the input dispatcher during PDF scrolling.
            var source = await Task.Run(() => _sync.InverseAsync(pdf.Project, pdf.Path, point, settings, token), token);
            if (token.IsCancellationRequested || source is null || FollowTarget(entry) != pdf ||
                !CurrentFiles().Any(file => file.IsEditable && file.Path.Equals(source.Path, StringComparison.OrdinalIgnoreCase))) return;
            // Keep the source tab in its current group. A background tab consumes this
            // location when the user next opens it, even if the PDF shares its group.
            var target = new FollowSource(source, moveCaret, _session, _revision);
            if (Editors.FirstOrDefault(editor => editor.IsVisible &&
                source.Path.Equals(editor.CurrentFilePath, StringComparison.OrdinalIgnoreCase)) is { } editor)
                ApplyFollowSource(editor, target);
            else if (_pendingFollowSources.TryGetValue(source.Path, out var earlier) && !moveCaret &&
                     (earlier.MoveCaret || earlier.Caret is not null) && earlier.Session == _session && earlier.Revision == _revision)
                _pendingFollowSources[source.Path] = target with { MoveCaret = false, Caret = earlier.Caret ?? earlier.Location };
            else _pendingFollowSources[source.Path] = target;
        });
    }

    private async Task RunBidirectionalQueryAsync(FollowPdf pdf, Func<CancellationToken, Task> query, string? destination = null)
    {
        _bidirectionalQuery?.Cancel();
        using var cancellation = new CancellationTokenSource();
        _bidirectionalQuery = cancellation;
        _bidirectionalDestination = destination;
        try { await query(cancellation.Token); }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested) { }
        catch (Exception ex) when (ex is System.IO.IOException or UnauthorizedAccessException or InvalidOperationException)
        { if (!cancellation.IsCancellationRequested && FollowTarget(pdf.Entry) == pdf) Status("同步失败：" + ex.Message); }
        finally
        {
            if (ReferenceEquals(_bidirectionalQuery, cancellation))
            {
                _bidirectionalQuery = null;
                _bidirectionalDestination = null;
            }
        }
    }

    private bool ApplyFollowPreview(FollowPreview target)
    {
        if (!target.Pdf.View.IsVisible) return false;
        target.Pdf.View.ShowLocation(target.Location, highlight: false, viewportFraction: .5,
            centerBounds: target.Center, pageStart: target.PageStart);
        return true;
    }

    private void RestoreFollowPreview(PdfPreview view)
    {
        if (!_pendingFollowPreviews.Remove(view, out var target) || target.Revision != _revision ||
            FollowTarget(target.Pdf.Entry) != target.Pdf) return;
        if (!ApplyFollowPreview(target)) _pendingFollowPreviews[view] = target;
    }

    private void PrepareFollowForTab(string key)
    {
        // Opening the destination of a pending source gesture should reveal that
        // gesture even if it is still inside the synchronization throttle.
        if (_followSourceInput is { CurrentFilePath: { } path } && _syncTimer.IsEnabled &&
            TabWorkspace.IsPreview(key) && FollowTargetForSource(path) is { } pdf && PreviewKeyForEntry(pdf.Entry) == key)
        {
            _syncTimer.Stop();
            _ = FollowBidirectionallyAsync();
        }
        else if (_bidirectionalQuery is not { IsCancellationRequested: false } ||
                 !string.Equals(_bidirectionalDestination, key, StringComparison.OrdinalIgnoreCase))
            CancelPendingNavigation();
    }

    private void RestoreFollowSource(LatexEditor editor, string path)
    {
        if (!_pendingFollowSources.Remove(path, out var target) || !BidirectionalFollow ||
            target.Session != _session || target.Revision != _revision) return;
        ApplyFollowSource(editor, target);
    }

    private void ApplyFollowSource(LatexEditor editor, FollowSource target)
    {
        if (target.MoveCaret || target.Caret is not null)
            editor.NavigateTo(target.Caret ?? target.Location, center: target.MoveCaret, focus: false);
        if (!target.MoveCaret) editor.FollowPreviewViewport(target.Location);
        editor.SuppressPendingViewportFollow();
    }
}
