using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using TeXeed.App.AI;

namespace TeXeed.App.Controls;

public partial class AiPanel
{
    internal bool FocusComposer() => Composer.Focus();

    private (string Conversation, string Turn, AiSegment Final)? _pendingAnswerStart;

    private async Task RevealCompletedAnswerAsync(string turnId, AiSegment? final)
    {
        if (final is null || _disposed) return;
        if (!IsVisible)
        {
            _pendingAnswerStart = (_book.Active.Id, turnId, final);
            _restoreWhenVisible = true;
            return;
        }
        var conversation = _book.Active;
        CancelLayoutAnchor();
        CancelReadingRestore();
        var version = _readingRestoreVersion;
        bool Current() => !_disposed && IsVisible && version == _readingRestoreVersion && _book.Active == conversation;
        await Dispatcher.InvokeAsync(() => { }, System.Windows.Threading.DispatcherPriority.Loaded);
        if (!Current()) return;
        var turn = conversation.Turns.FirstOrDefault(t => t.Id == turnId);
        if (turn is null || turn.Collapsed) return;
        var index = _transcriptItems.IndexOf(turn);
        if (index < 0) return;
        VisualChildren<ChatVirtualizingPanel>(History).FirstOrDefault()?.Reveal(index);
        await Dispatcher.InvokeAsync(() => { }, System.Windows.Threading.DispatcherPriority.Loaded);
        if (!Current() || !_turnViews.TryGetValue(turnId, out var view)) return;
        var answer = view.Answers.FirstOrDefault(a => a.DataContext is AiSegment s && s.Id == final.Id);
        if (answer?.Parent is not Panel body) return;
        var position = body.Children.IndexOf(answer);
        if (position < 1 || body.Children[position - 1] is not Border divider) return;
        // Recheck after deferred markdown layout, unless the reader has moved on.
        for (var pass = 0; pass < 2; pass++)
        {
            if (!Current() || !answer.IsVisible || !answer.IsLoaded) return;
            History.UpdateLayout();
            // Reserve the upper half of the glyphs plus breathing room for the hanging number.
            var top = divider.TranslatePoint(new Point(), MessagesScroll).Y;
            MessagesScroll.ScrollToVerticalOffset(Math.Clamp(MessagesScroll.VerticalOffset + top - 12, 0, MessagesScroll.ScrollableHeight));
            MessagesScroll.UpdateLayout();
            ScheduleViewportCapture();
            if (pass == 0)
            {
                await Task.WhenAll(view.Answers.Select(a => a.RenderTask));
                await Dispatcher.InvokeAsync(() => { }, System.Windows.Threading.DispatcherPriority.Loaded);
            }
        }
    }

    internal static bool IsAnnotationInput(IInputElement? input) => input is FrameworkElement { Tag: AiEntry } or FrameworkElement { DataContext: AiEntry };
    private bool _restoringReading, _restoreWhenVisible;
    private readonly Dictionary<string, AiTurnView> _turnViews = [];
    private bool _readingQueued;
    private int _readingRestoreVersion;
    private AiTurnView? ActiveReadingTurn() => _turnViews.Values.Where(v => v.IsLoaded && v.IsVisible)
        .OrderBy(v => v.TranslatePoint(new Point(), MessagesScroll).Y)
        .FirstOrDefault(v => v.TranslatePoint(new Point(0, v.ActualHeight), MessagesScroll).Y > 0);
    private AiTurnView? CaptureReadingAnchor()
    {
        if (_restoringReading || ActiveReadingTurn() is not { } active) return null;
        var conversation = _book.Active;
        var offset = Math.Max(0, -active.TranslatePoint(new Point(), MessagesScroll).Y);
        if (conversation.ReadingTurnId != active.Turn.Id || Math.Abs(conversation.ReadingTurnOffset - offset) > .1)
            conversation.ReadingText = null;
        conversation.ReadingTurnId = active.Turn.Id;
        conversation.ReadingTurnOffset = offset;
        return active;
    }
    // Only hit-test when flushing the position file, never on each wheel event.
    private AiReadingText? CaptureReadingText(AiTurnView turn)
    {
        if (turn.Turn.Collapsed || MessagesScroll.ViewportHeight <= 0) return null;
        foreach (var answer in turn.Answers)
        {
            if (!answer.IsVisible || !answer.RenderTask.IsCompletedSuccessfully || answer.DataContext is not AiSegment segment) continue;
            var top = answer.TranslatePoint(new Point(), MessagesScroll).Y;
            var bottom = top + answer.ActualHeight;
            if (bottom < 6 || top >= MessagesScroll.ViewportHeight) continue;
            var y = Math.Clamp(MessagesScroll.ViewportHeight / 3, Math.Max(0, top), Math.Max(top, bottom - 6));
            var point = MessagesScroll.TranslatePoint(new Point(MessagesScroll.ViewportWidth / 2, y), answer);
            if (answer.GetPositionFromPoint(point, true) is not { Paragraph: not null } hit ||
                !TryLayoutAnchorY(answer, hit, out var textY) || textY >= MessagesScroll.ViewportHeight) continue;
            var start = answer.Document.ContentStart;
            return new(segment.Id, answer.Revision, start.GetOffsetToPosition(hit),
                start.GetOffsetToPosition(answer.Document.ContentEnd), textY, answer.ActualWidth);
        }
        return null;
    }
    private double RestoredTurnOffset(AiTurnView turn, AiConversation conversation)
    {
        if (turn.Turn.Collapsed) return 0;
        if (conversation.ReadingText is { } saved && turn.Turn.Id == conversation.ReadingTurnId &&
            turn.Answers.FirstOrDefault(a => a.DataContext is AiSegment s && s.Id == saved.Segment) is { IsVisible: true } answer &&
            Math.Abs(answer.ActualWidth - saved.Width) > .1 && answer.Revision == saved.Revision)
        {
            var start = answer.Document.ContentStart;
            if (saved.Offset >= 0 && saved.Offset <= saved.Length && saved.Length == start.GetOffsetToPosition(answer.Document.ContentEnd) &&
                start.GetPositionAtOffset(saved.Offset) is { } hit && TryLayoutAnchorY(answer, hit, out var textY))
                return textY - turn.TranslatePoint(new Point(), MessagesScroll).Y - saved.Y;
        }
        return conversation.ReadingTurnOffset;
    }
    private void RestoreReadingAnchor()
    {
        if (IsVisible && _pendingAnswerStart is { } pending)
        {
            _pendingAnswerStart = null;
            if (pending.Conversation == _book.Active.Id)
            {
                _ = RevealCompletedAnswerAsync(pending.Turn, pending.Final);
                return;
            }
        }
        CancelLayoutAnchor();
        var version = ++_readingRestoreVersion;
        _restoreWhenVisible = !IsVisible;
        if (!_restoreWhenVisible) _ = RestoreReadingAnchorAsync(_book.Active, version);
    }
    private async Task RestoreReadingAnchorAsync(AiConversation conversation, int version)
    {
        try
        {
            await Dispatcher.InvokeAsync(() => { }, System.Windows.Threading.DispatcherPriority.Loaded);
            if (version != _readingRestoreVersion || _book.Active != conversation || _disposed) return;
            var savedTurn = conversation.Turns.FirstOrDefault(t => t.Id == conversation.ReadingTurnId);
            var representative = savedTurn is null ? null : FoldRepresentative(savedTurn);
            var index = representative is null ? -1 : _transcriptItems.IndexOf(representative);
            if (index >= 0) VisualChildren<ChatVirtualizingPanel>(History).FirstOrDefault()?.Reveal(index);
            else MessagesScroll.ScrollToVerticalOffset(conversation.ReadingOffset);
            await Dispatcher.InvokeAsync(() => { }, System.Windows.Threading.DispatcherPriority.Loaded);
            if (version != _readingRestoreVersion || _book.Active != conversation || _disposed) return;
            if (representative is not null && _turnViews.TryGetValue(representative.Id, out var view))
            {
                await Task.WhenAll(view.Answers.Select(a => a.RenderTask));
                await Dispatcher.InvokeAsync(() => { }, System.Windows.Threading.DispatcherPriority.Loaded);
                if (version != _readingRestoreVersion || _book.Active != conversation || _disposed) return;
                var offset = RestoredTurnOffset(view, conversation);
                // Realizing an adjacent turn can change the estimated heights above this
                // one. Correct only the remaining displacement in viewport coordinates.
                for (var pass = 0; pass < 3 && view.IsLoaded && view.IsVisible; pass++)
                {
                    var delta = view.TranslatePoint(new Point(), MessagesScroll).Y + offset;
                    var current = MessagesScroll.VerticalOffset;
                    var next = Math.Clamp(current + delta, 0, MessagesScroll.ScrollableHeight);
                    if (Math.Abs(next - current) <= .1) break;
                    MessagesScroll.ScrollToVerticalOffset(next);
                    MessagesScroll.UpdateLayout();
                    if (version != _readingRestoreVersion || _book.Active != conversation || _disposed) return;
                }
            }
            _restoringReading = false; ScheduleViewportCapture();
        }
        catch (Exception ex) when (ex is not OutOfMemoryException)
        {
            if (version != _readingRestoreVersion || _disposed) return;
            _restoringReading = false;
            ShowError(ex);
        }
    }
    private void ScheduleViewportCapture()
    {
        if (_readingQueued || _disposed) return;
        _readingQueued = true;
        Dispatcher.BeginInvoke(System.Windows.Threading.DispatcherPriority.Background, new Action(() =>
        { _readingQueued = false; if (!_disposed && IsLoaded) CaptureReadingAnchor(); }));
    }
    private static IEnumerable<T> VisualChildren<T>(DependencyObject parent) where T : DependencyObject
    {
        for (var i = 0; i < VisualTreeHelper.GetChildrenCount(parent); i++)
        {
            var child = VisualTreeHelper.GetChild(parent, i);
            if (child is T match) yield return match;
            foreach (var descendant in VisualChildren<T>(child)) yield return descendant;
        }
    }
    private void Entries_Click(object sender, RoutedEventArgs e) { AttachmentsPopup.IsOpen = false; EntriesPopup.IsOpen = !EntriesPopup.IsOpen; }
    private void CloseEntries_Click(object sender, RoutedEventArgs e) => EntriesPopup.IsOpen = false;
    private void Attachments_Click(object sender, RoutedEventArgs e) { EntriesPopup.IsOpen = false; AttachmentsPopup.IsOpen = !AttachmentsPopup.IsOpen; }
    private void CloseAttachments_Click(object sender, RoutedEventArgs e) => AttachmentsPopup.IsOpen = false;
    private void Entry_KeyDown(object sender, KeyEventArgs e)
    {
        if (sender is FrameworkElement { DataContext: AiEntry entry }) HandleEntryKey(entry, e, Keyboard.Modifiers);
    }
    internal void HandleEntryKey(AiEntry entry, KeyEventArgs e, ModifierKeys modifiers)
    {
        if (!IsSendGesture(e.Key, modifiers)) return;
        e.Handled = true;
        if (e.IsRepeat) return;
        ConfirmAnnotation(entry);
        EntriesPopup.IsOpen = false;
        SaveAnnotationChanges();
    }
    private void Turn_Loaded(object sender, RoutedEventArgs e)
    {
        if (sender is not AiTurnView view) return;
        UpdateFoldedView(view);
        view.ImageBaseDirectory = System.IO.Path.GetDirectoryName(_project);
        _turnViews[view.Turn.Id] = view;
        view.Unloaded -= Turn_Unloaded; view.Unloaded += Turn_Unloaded;
        ScheduleViewportCapture();
        view.Changed = () => { Dirty(); ScheduleViewportCapture(); };
        view.FoldRequested = target => ChangeTurnFold(view.Turn, target);
        view.FoldGroupRequested = target => ChangeFoldGroup(view.Turn, target);
        view.SourceRequested = OpenChatSource;
        view.ConfigureRevisionMenu = menu => AddRevisionCommands(menu, () => view.Turn);
        if (!view.Turn.Collapsed && _revisionEditors.TryGetValue(view.Turn.Id, out var openEditor)) view.SetRevisionEditor(openEditor);
        view.RetryRequested = async () => await SubmitAsync(view.Turn);
        view.ConfirmInputRequested = async () => await ConfirmTurnInputAsync(view.Turn);
        view.EndInputRequested = async () => await CancelTurnInputAsync(view.Turn);
        UpdateTurnActions(view, _book.Turns.LastOrDefault()?.Id);
        view.PreviewChanged = _ => { foreach (var other in VisualChildren<AiTurnView>(History).Where(v => v != view)) other.ClosePreview(); };
        view.AnswerReady = answer => Answer_Loaded(answer, new RoutedEventArgs());
        view.AnswerFoldingChanged = AddBranchLinks;
        view.AnswerReferenceRequested = entry => OpenAnswerReference(entry, view.Turn);
        view.AnswerGone = answer => Answer_Unloaded(answer, new RoutedEventArgs());
        view.QuestionReady = BookmarkQuestionLoaded;
        view.QuestionGone = BookmarkQuestionUnloaded;
        foreach (var answer in view.Answers.Where(a => a.IsLoaded)) Answer_Loaded(answer, new RoutedEventArgs());
        foreach (var question in view.Questions.Where(q => q.IsLoaded)) BookmarkQuestionLoaded(question);
    }
    private void Turn_Unloaded(object sender, RoutedEventArgs e)
    {
        if (sender is AiTurnView view && _turnViews.GetValueOrDefault(view.Turn.Id) == view) _turnViews.Remove(view.Turn.Id);
    }
    private void UpdateRetryActions()
    {
        var lastId = _book.Turns.LastOrDefault()?.Id;
        foreach (var view in _turnViews.Values) UpdateTurnActions(view, lastId);
    }
    private void UpdateTurnActions(AiTurnView view, string? lastId)
    {
        view.CanRetry = _operation is null && (view.Turn.CanRetryInputReply || lastId == view.Turn.Id && view.Turn.IsIncomplete);
        RefreshInputActions(view);
        RefreshInputReplyStatus(view);
    }
    private void RefreshInputActions(AiTurnView view)
    {
        var waiting = view.Turn.IsWaitingForInput;
        var available = waiting && _operation is null && !_disposed;
        view.SetInputActions(waiting, available && CanConfirmTurnInput(view.Turn), available);
    }
    private void RevealLiveTurn()
    {
        CancelLayoutAnchor();
        VisualChildren<ChatVirtualizingPanel>(History).FirstOrDefault()?.Reveal(_transcriptItems.Count - 1);
        MessagesScroll.ScrollToEnd();
    }
}
