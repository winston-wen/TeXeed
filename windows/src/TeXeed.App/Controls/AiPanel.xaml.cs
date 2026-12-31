using System.IO;
using System.Collections.ObjectModel;
using System.Net.Http;
using System.Security.Cryptography;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using TeXeed.App.AI;
using TeXeed.Core;

namespace TeXeed.App.Controls;

public partial class AiPanel : UserControl, IDisposable
{
    private readonly AiConnection _connection;
    private readonly bool _ownsSettings;
    private readonly EventHandler _settingsChanged;
    private AiWorkspaceStore? _store;
    internal string ConversationId => _book.ActiveConversationId;
    internal AiConversation Conversation => _book.Active;
    private readonly ChatScrollViewer MessagesScroll;
    private readonly AutoScrollController _autoScroll;
    private readonly DispatcherTimer _saveTimer = new() { Interval = TimeSpan.FromMilliseconds(700) };
    private bool _contentDirty, _positionDirty, _transcriptDeferred;
    private readonly SemaphoreSlim _positionGate = new(1);
    private readonly SemaphoreSlim _saveGate = new(1);
    private AiNotebook _book = new();
    private readonly ObservableCollection<object> _transcriptItems = [];
    private readonly ObservableCollection<AiSegment> _liveSegments = [];
    internal Func<AiToolRunner>? CreateToolRunner { get; set; }
    internal HashSet<string> ShellApprovals => _book.Active.ShellApprovals;
    internal AiPermission Permission => _book.Active.Permission;
    private string? _project;
    private bool _updating, _disposed;
    public AiSettingsPanel Settings { get; }
    public event EventHandler? SettingsRequested;
    private int _generation;
    // Describing a tab must never load deferred conversation bodies.
    internal static bool ShowTabIndicator(AiConversation chat, AiPanel? panel) =>
        panel?._operation != null || (chat.DeferredBody == null && chat.Turns.Exists(turn => turn.IsWaitingForInput));
    internal event Action? ResponseStateChanged;
    private CancellationTokenSource? _operation;
    private TaskCompletionSource? _operationDone;
    private AiSteeringController? _steering;
    private AiStreamBuffer? _followUpBuffer;
    private AiTurn? _foldingLiveTurn;
    private readonly ChatOrdinalAlignment _liveOrdinalAlignment;
    private int _ordinalGutter;
    public Func<IReadOnlyList<ProjectFile>>? ProjectFiles { get; set; }
    private string? _activeSource;
    private bool _sourceExcluded;
    internal string? ComposerSource => _sourceExcluded ? null : _activeSource;

    internal void SetActiveSource(string? path)
    {
        if (_activeSource == path) return;
        _activeSource = path;
        _sourceExcluded = false;
        RefreshSourceChip();
    }

    private void ToggleActiveSource(object sender, RoutedEventArgs e)
    {
        _sourceExcluded = !_sourceExcluded;
        RefreshSourceChip();
        Composer.Focus();
    }

    private void RefreshSourceChip()
    {
        ActiveSourceChip.Visibility = _activeSource is null ? Visibility.Collapsed : Visibility.Visible;
        SourceChipName.Text = _sourceExcluded ? "当前文件" : Path.GetFileName(_activeSource);
        SourceChipAction.Text = _sourceExcluded ? "+" : "×";
        var hint = _sourceExcluded ? "恢复当前文件上下文" : "当前文件 · 点击移出上下文";
        ActiveSourceChip.ToolTip = _activeSource + "\n" + hint;
        System.Windows.Automation.AutomationProperties.SetName(ActiveSourceChip, hint + " " + _activeSource);
    }

    public AiPanel() : this(new AiConnection()) { }
    internal AiPanel(AiConnection connection, AiSettingsPanel? sharedSettings = null)
    {
        _connection = connection; InitializeComponent(); InitializeComposer(); InitializeBookmarkUi(); InitializeMentions(); InitializeComposerDrop();
        History.FontFamily = ChatReadingTypography.Family;
        System.Windows.Documents.Typography.SetStylisticSet4(History, true);
        if (!ChatReadingTypography.HasHiragino || !ChatReadingTypography.HasPlex)
        {
            FontFallbackNotice.Text = !ChatReadingTypography.HasHiragino && !ChatReadingTypography.HasPlex ? "未找到阅读字体，暂用系统字体。" :
                !ChatReadingTypography.HasHiragino ? "未找到冬青黑体 W3，中文暂用系统字体。" : "未找到 IBM Plex Sans，英文与数字暂用系统字体。";
            FontFallbackNotice.ToolTip = !ChatReadingTypography.HasHiragino ? "冬青黑体位置：" + System.IO.Path.Combine(ChatReadingTypography.LocalFontDirectory, ChatReadingTypography.HiraginoFile) : null;
            FontFallbackNotice.Visibility = Visibility.Visible;
        }
        Composer.PreviewTextInput += CurrencyInput.OnPreviewTextInput;
        LiveQuestion.Loaded += (_, _) => BookmarkQuestionLoaded(LiveQuestion);
        LiveQuestion.Unloaded += (_, _) => BookmarkQuestionUnloaded(LiveQuestion);
        LiveTurnNumber.FontFamily = LiveQuestion.FontFamily;
        LiveTurnNumber.FontSize = AiChatTypography.FontSize;
        LiveSentTime.Focusable = true; LiveSentTime.Cursor = Cursors.Hand;
        _liveOrdinalAlignment = new ChatOrdinalAlignment(LiveQuestion, LiveTurnNumber);
        LiveSentTime.MouseLeftButtonDown += (_, e) => { if (e.ClickCount == 2) { ToggleLiveTurn(); e.Handled = true; } };
        LiveSentTime.KeyDown += (_, e) => { if (e.Key is Key.Enter or Key.Space) { if (!e.IsRepeat) ToggleLiveTurn(); e.Handled = true; } };
        History.ApplyTemplate();
        MessagesScroll = (ChatScrollViewer)History.Template.FindName("MessagesScroll", History);
        ChatRoot.ReadingViewport = ReadingArea;
        ChatRoot.ViewportMoved = delta =>
        {
            if (!_restoringReading && !_disposed) MessagesScroll.KeepContentPosition(delta);
        };
        MessagesScroll.TextNavigationStarting = () => { CancelLayoutAnchor(); CancelReadingRestore(); };
        MessagesScroll.AddHandler(MarkdownView.AsyncLayoutChangingEvent, new RoutedEventHandler(AsyncLayoutChanging));
        AddHandler(PreviewMouseDownEvent, new MouseButtonEventHandler(NavigationMouseDown), true);
        AddHandler(PreviewKeyDownEvent, new KeyEventHandler(NavigationKeyDown), true);
        AddHandler(PreviewTouchDownEvent, new EventHandler<TouchEventArgs>(NavigationTouchMove), true);
        AddHandler(PreviewTouchMoveEvent, new EventHandler<TouchEventArgs>(NavigationTouchMove), true);
        MessagesScroll.AddHandler(TextInputEvent, new TextCompositionEventHandler(NavigationTextInput), true);
        MessagesScroll.AddHandler(CommandManager.ExecutedEvent, new ExecutedRoutedEventHandler(NavigationCommand), true);
        _autoScroll = new AutoScrollController(MessagesScroll);
        DragScrollController.Attach(MessagesScroll, () =>
        {
            CancelLayoutAnchor();
            CancelReadingRestore();
            MessagesScroll.CancelFocusReveal();
            MessagesScroll.ResetWheelRemainder();
        });
        RegisterName(nameof(MessagesScroll), MessagesScroll);
        // The ItemsPresenter must be the direct ScrollViewer content so WPF can
        // use IScrollInfo. A wrapping StackPanel silently disables virtualization.
        History.Items.Clear(); _transcriptItems.Add(EmptyConversation); _transcriptItems.Add(LiveContainer);
        History.ItemsSource = _transcriptItems; LiveSegments.ItemsSource = _liveSegments;
        _ownsSettings = sharedSettings is null; Settings = sharedSettings ?? new AiSettingsPanel(connection);
        UpdateConnectionLabel();
        PermissionPicker.ItemsSource = AiPermissionChoice.Choices;
        SyncPermission();
        _settingsChanged = (_, _) => SyncModelChoices(); Settings.ConnectionChanged += _settingsChanged;
        Settings.WorkspaceLabelChanged += WorkspaceLabel_Changed;
        SizeChanged += (_, _) =>
        {
            ContextScroll.MaxHeight = Math.Clamp(ActualHeight * .35, 40, 260);
            AttachmentsScroll.MaxHeight = Math.Clamp(ActualHeight * .35, 40, 260);
            LimitComposerHeight();
            if (EntriesPopup.Child is FrameworkElement surface) surface.Width = Math.Clamp(ActualWidth - 24, 230, 480);
            if (AttachmentsPopup.Child is FrameworkElement attachmentsSurface) attachmentsSurface.Width = Math.Clamp(ActualWidth - 24, 230, 480);
            ScheduleViewportCapture(); ResizeChoices();
        };
        _saveTimer.Tick += async (_, _) => { _saveTimer.Stop(); try { if (_contentDirty) await SaveAsync(); else await FlushPositionAsync(); } catch (Exception ex) { ShowError(ex); } };
        MessagesScroll.ScrollChanged += (_, e) =>
        {
            if (!ReferenceEquals(e.OriginalSource, MessagesScroll)) return;
            if (!_restoringReading && !_transcriptDeferred && IsVisible && e.VerticalChange != 0)
            {
                _book.Active.ReadingOffset = MessagesScroll.VerticalOffset;
                _positionDirty = true;
                _saveTimer.Stop(); _saveTimer.Start();
            }
            ScheduleViewportCapture();
        };
        IsVisibleChanged += (_, _) => { if (IsVisible && _restoreWhenVisible) RestoreReadingAnchor(); };
        Loaded += async (_, _) => { Settings.RefreshWorkspaceLabel(onlyIfUnloaded: true); SyncModelChoices(); if (Settings.SelectedModel is null) await RefreshModelChoicesAsync(); };
        PreviewKeyDown += (_, e) =>
        {
            if (IsSendGesture(e.Key, Keyboard.Modifiers) && Composer.IsKeyboardFocusWithin)
                Composer_KeyDown(this, e);
            else if (e.Key == Key.G && Keyboard.Modifiers == ModifierKeys.Control)
            { OpenBookmarkUi(focusSearch: true); e.Handled = true; }
            else if (e.Key == Key.Escape && _bookmarkSurface?.Visibility == Visibility.Visible)
            { CloseBookmarkUi(); Composer.Focus(); e.Handled = true; }
            else if (e.Key == Key.F && Keyboard.Modifiers == ModifierKeys.Control)
            { MessageSearchPanel.Visibility = Visibility.Visible; MessageSearchBox.Focus(); MessageSearchBox.SelectAll(); e.Handled = true; }
            else if (e.Key == Key.Escape && MessageSearchPanel.IsVisible)
            { MessageSearchPanel.Visibility = Visibility.Collapsed; Composer.Focus(); e.Handled = true; }
        };
    }
    public async Task SetProjectAsync(string project)
    {
        await StopFollowUpsAsync();
        _operation?.Cancel(); if (_operationDone is { } pending) await pending.Task;
        _generation++; _saveTimer.Stop(); await SaveAsync();
        _store = null; _transcriptDeferred = false;
        var loaded = await Task.Run(() => AiStorage.Load(project));
        _project = project; _book = loaded;
        _restoringReading = true;
        _updating = true; Composer.Text = _book.Draft; _updating = false;
        foreach (var entry in _book.Entries.Where(e => e.State == "提交中")) entry.State = "上次提交未完成，可重试";
        if (_book.RequiresSave || File.Exists(AiTurnCheckpoint.PathFor(project))) await SaveAsync();
        ShowCurrentConversation();
    }
    internal void Bind(AiWorkspaceStore store, string id)
    {
        BindMetadata(store, id);
        ShowBoundTranscript();
    }
    internal void BindMetadata(AiWorkspaceStore store, string id)
    {
        _store = store; _project = store.Project; _book = store.View(id);
        _transcriptDeferred = true;
    }
    internal void ShowBoundTranscript()
    {
        if (!_transcriptDeferred) return;
        _book.Active.Materialize();
        _transcriptDeferred = false;
        ShowCurrentConversation();
    }
    public bool AddEntry(AiEntry entry, bool focusComposer = true)
    {
        if (_project is null) { StatusText.Text = "请先打开项目。"; return false; }
        if (_book.Conversations.Sum(c => c.SentPdfBytes + c.Entries.Sum(e => e.PdfBlocks.Sum(p => (long)p.ImageBase64.Length))) + entry.PdfBlocks.Sum(p => (long)p.ImageBase64.Length) > 44_000_000) { StatusText.Text = "项目问题截图合计最多约 32 MB，请清除不再需要的条目。"; return false; }
        if (_book.Entries.Count >= 100) { StatusText.Text = "最多保留 100 个条目，请先在引用或附件列表中移除不需要的条目。"; return false; }
        entry.Number = _book.Entries.Count + 1;
        _book.Entries.Add(entry); InvalidateAttachmentFeedback(entry); Rebind(); Dirty();
        if (focusComposer) Composer.Focus();
        return true;
    }
    private void Rebind()
    {
        _answerAnnotationsSnapshot = null;
        for (var i = 0; i < _book.Entries.Count; i++) _book.Entries[i].Number = i + 1;
        foreach (var entry in _book.Entries)
        {
            entry.PropertyChanged -= AnnotationChanged; entry.PropertyChanged += AnnotationChanged;
        }
        AnnotationsChanged?.Invoke(this, EventArgs.Empty);
        foreach (var layer in _answerLayers.Values) layer.Refresh();
        Entries.ItemsSource = null;
        var references = _book.Entries.Where(entry => entry.HasReference && AiSessionExcerptReferences.IsPendingReference(_book.Active, entry)).ToArray();
        var attachments = _book.Entries.Where(entry => entry.HasAttachments).ToArray();
        Entries.ItemsSource = references;
        Attachments.ItemsSource = null;
        Attachments.ItemsSource = attachments;
        ContextExpander.Visibility = references.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        ContextExpander.Header = $"引用与批注 · {references.Length}";
        EntriesButton.Content = $"引用 · {references.Length}";
        AttachmentsButton.Content = $"附件 · {attachments.Sum(entry => entry.AttachmentItems.Count + (entry.HasAttachmentImages ? entry.Images.Count : 0))}";
        _refreshBranchNavigation?.Invoke();
        UpdateComposerAction();
    }
    private void Dirty() { if (_updating || _disposed) return; _contentDirty = true; _saveTimer.Stop(); _saveTimer.Start(); }
    public async Task SaveAsync()
    {
        if (_project is null) return;
        var project = _project;
        if (!_transcriptDeferred) _book.Draft = Composer.Text;
        _contentDirty = false;
        try
        {
            await FlushPositionAsync();
            if (_store is not null) { await _store.SaveAsync(); return; }
            await _saveGate.WaitAsync();
            try
            {
                var current = _book;
                var snapshot = current.Snapshot();
                await Task.Run(() => AiStorage.Save(project, snapshot));
                current.StorageRevision = snapshot.StorageRevision;
            }
            finally { _saveGate.Release(); }
        }
        catch { _contentDirty = true; throw; }
    }
    private async Task FlushPositionAsync()
    {
        await _positionGate.WaitAsync();
        try
        {
            if (!_positionDirty || _project is not { } project) return;
            _positionDirty = false;
            if (IsVisible && CaptureReadingAnchor() is { } turn) _book.Active.ReadingText = CaptureReadingText(turn);
            var id = ConversationId;
            var position = AiReadingPosition.From(_book.Active);
            try { await Task.Run(() => AiStorage.SavePosition(project, id, position)); }
            catch { _positionDirty = true; throw; }
        }
        finally { _positionGate.Release(); }
    }
    private async Task RunOperationAsync(Func<CancellationToken, Task> work)
    {
        if (_operation is not null) return;
        var operation = new CancellationTokenSource(); var done = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously); _operationDone = done; _operation = operation; UpdateComposerAction(); QueueButton.IsEnabled = false; if (_ownsSettings) Settings.IsEnabled = false; ModelControls.IsEnabled = false; PermissionPicker.IsEnabled = false;
        UpdateRetryActions();
        try { ResponseStateChanged?.Invoke(); await work(operation.Token); }
        catch (OperationCanceledException) { StatusText.Text = "已停止；本轮已保留，可继续提问。"; }
        catch (Exception ex) { ShowError(ex); }
        finally { _continuingInputTurn = null; _steering?.Close(); _steering = null; _followUpBuffer = null; _liveQueuedId = null; operation.Dispose(); _operation = null; if (!_disposed) { UpdateComposerAction(); SteerButton.IsEnabled = false; QueueButton.IsEnabled = false; if (_ownsSettings) Settings.IsEnabled = true; ModelControls.IsEnabled = true; PermissionPicker.IsEnabled = true; Entries.IsEnabled = true; Attachments.IsEnabled = true; UpdateRetryActions(); RefreshFollowUps(); } _operationDone = null; done.TrySetResult(); if (!_disposed) ResponseStateChanged?.Invoke(); }
    }
    private void ShowError(Exception ex) => StatusText.Text = ex is HttpRequestException ? "网络连接失败，请检查网络后重试。问题已保留。" : ex is CryptographicException ? "加密凭据或登录身份验证失败，请重新登录。" : ex.Message;
    private void Remove_Click(object sender, RoutedEventArgs e) { if ((sender as FrameworkElement)?.DataContext is AiEntry entry) RemoveAnnotation(entry); }
    private void RemoveReference_Click(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.DataContext is not AiEntry entry || entry.State == "提交中") return;
        RemoveReference(entry);
    }
    private void RemoveReference(AiEntry entry)
    {
        if (AiSessionExcerptReferences.IsBranchOrigin(_book.Active, entry)) return;
        if (!entry.HasAttachments) { RemoveAnnotation(entry); return; }
        entry.AnswerAnchor = null; entry.Sources.Clear(); entry.PdfBlocks.Clear(); entry.PdfRevision = "";
        if (!entry.HasAttachmentImages) entry.Images.Clear();
        entry.Question = ""; entry.EntryKind = "attachment"; entry.ReferenceSelection = false;
        Rebind(); Dirty();
    }
    private void RemoveAttachmentEntry_Click(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.DataContext is not AiEntry entry || entry.State == "提交中") return;
        InvalidateAttachmentFeedback(entry);
        var keepReference = entry.HasReference;
        entry.Files.Clear(); if (entry.HasAttachmentImages) entry.Images.Clear(); entry.AttachmentSelection = false;
        if (!keepReference) { RemoveAnnotation(entry); return; }
        Rebind(); Dirty();
    }
    private void Entry_Changed(object sender, RoutedEventArgs e) { if ((sender as FrameworkElement)?.DataContext is AiEntry entry) InvalidateAttachmentFeedback(entry); Dirty(); RefreshFormEnabled(); }
    private void Question_Changed(object sender, TextChangedEventArgs e) => Dirty();
    private void AnnotationInput_Loaded(object sender, RoutedEventArgs e)
    {
        if (sender is not TextBox { DataContext: AiEntry entry } input || input.Tag is AiEntry) return;
        input.Tag = entry;
        input.PreviewTextInput += CurrencyInput.OnPreviewTextInput;
        var separated = false;
        AiAnnotationImages.EnablePaste(input, entry, () =>
        {
            if (separated)
            {
                var caret = input.CaretIndex; Rebind();
                _ = Dispatcher.BeginInvoke(DispatcherPriority.Loaded, new Action(() =>
                {
                    if (!EntriesPopup.IsOpen || EntriesPopup.Child is not DependencyObject root) return;
                    var replacement = VisualChildren<TextBox>(root).FirstOrDefault(box => ReferenceEquals(box.DataContext, entry) && ReferenceEquals(box.Tag, entry));
                    if (replacement is not null) { replacement.Focus(); replacement.CaretIndex = Math.Min(caret, replacement.Text.Length); }
                }));
            }
            Dirty(); SaveAnnotationChanges();
        }, message => StatusText.Text = message, addImage: bitmap =>
        {
            var success = AddReferenceImage(entry, bitmap, out var error, out separated);
            return (success, error);
        });
    }
    internal bool AddReferenceImage(AiEntry entry, BitmapSource image, out string error, out bool separated)
    {
        separated = false;
        if (!entry.HasReference || !entry.HasAttachmentImages) return AiAnnotationImages.Add(entry, image, out error);
        if (!_book.Entries.Contains(entry)) { error = "引用已不可用，请重新选择。"; return false; }
        var encoded = new AiEntry();
        if (!AiAnnotationImages.Add(encoded, image, out error)) return false;
        var attachment = new AiEntry
        {
            Title = entry.Title, EntryKind = "attachment", Selected = entry.Selected,
            AttachmentSelection = entry.AttachmentSelection,
            Images = new(entry.Images), Files = [.. entry.Files],
            AdditionalData = entry.AdditionalData is null ? null : new(entry.AdditionalData)
        };
        var position = _book.Entries.IndexOf(entry);
        _book.Entries.Insert(position + 1, attachment);
        entry.Images.Clear(); entry.Files.Clear(); entry.EntryKind = "reference"; entry.AttachmentSelection = false;
        entry.Images.Add(encoded.Images[0]); separated = true;
        return true;
    }
    private void AnnotationImages_Loaded(object sender, RoutedEventArgs e)
    {
        if (sender is ContentControl { DataContext: AiEntry entry, Content: null } control)
        {
            if (Equals(control.Tag, "ReferenceImages") && entry.HasAttachmentImages) return;
            var attachmentImage = entry.HasAttachmentImages;
            control.Content = AiAnnotationImages.Create(entry, () =>
            {
                if (attachmentImage && entry.Files.Count == 0 && entry.Images.Count == 0 && entry.AnswerAnchor is null && entry.Sources.Count == 0 && entry.PdfBlocks.Count == 0 && string.IsNullOrWhiteSpace(entry.Question)) RemoveAnnotation(entry);
                else if (attachmentImage) Rebind();
                Dirty(); SaveAnnotationChanges();
            });
        }
    }
    private AiTurn? ComposerWaitingTurn()
    {
        if (!string.IsNullOrWhiteSpace(Composer.Text) || _book.Turns.LastOrDefault(turn => turn.IsWaitingForInput) is not { } waiting) return null;
        return SelectedEntryParts().Any(part => AiAnnotationSubmission.HasContent(part.Entry, part.Reference, part.Attachment)) ? null : waiting;
    }

    private void UpdateComposerAction()
    {
        if (_transcriptDeferred || SubmitButton is null || StopButton is null) return;
        var waiting = _operation is null && ComposerWaitingTurn() is not null;
        SubmitButton.IsEnabled = _operation is null && !waiting && !_modelPreferenceSaving;
        StopButton.IsEnabled = _operation is not null || waiting;
        var label = waiting ? "停止等待并结束本轮" : "停止回答";
        if (Equals(StopButton.ToolTip, label)) return;
        StopButton.ToolTip = label;
        System.Windows.Automation.AutomationProperties.SetName(StopButton, label);
    }

    private async void Stop_Click(object sender, RoutedEventArgs e)
    {
        if (_operation is { } operation) operation.Cancel();
        else if (ComposerWaitingTurn() is { } waiting) await CancelTurnInputAsync(waiting);
    }
    private void Thumbnail_Loaded(object sender, RoutedEventArgs e)
    {
        if (sender is not Image image || image.DataContext is not AiPdfBlock block) return;
        try { var bitmap = new BitmapImage(); bitmap.BeginInit(); bitmap.CacheOption = BitmapCacheOption.OnLoad; bitmap.DecodePixelWidth = 500; bitmap.StreamSource = new MemoryStream(Convert.FromBase64String(block.ImageBase64)); bitmap.EndInit(); bitmap.Freeze(); image.Source = bitmap; ImagePreview.Enable(image, $"PDF 第 {block.Page} 页圈选区域", () => ImagePreview.LoadBase64(block.ImageBase64)); }
        catch (Exception) { image.ToolTip = "截图无法读取"; }
    }
    private void RefreshTranscript()
    {
        InvalidateSameConversationLinks();
        UpdateOrdinalGutter(_book.Turns.Count);
        SyncTranscriptRows();
        EmptyConversation.Visibility = _book.Turns.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        RefreshBranchOriginPreview();
        LiveContainer.Visibility = Visibility.Collapsed;
        _liveSegments.Clear();
        RefreshMessageMatches();
        RefreshVisibleBranchLinks();
        UpdateComposerAction();
    }
    private void UpdateOrdinalGutter(int turnCount)
    {
        // Each additional Plex numeral at the reading size needs about 11 DIP.
        var gutter = Math.Max(0, turnCount.ToString(System.Globalization.CultureInfo.InvariantCulture).Length - 2) * 11;
        if (gutter == _ordinalGutter) return;
        _ordinalGutter = gutter;
        // Give virtualized rows their final text width on their first measure.
        History.Resources["ConversationOrdinalInset"] = new Thickness(gutter, 0, 0, 0);
        var margin = LiveContainer.Margin;
        LiveContainer.Margin = new Thickness(12 + gutter, margin.Top, margin.Right, margin.Bottom);
    }
    private void Settings_Click(object sender, RoutedEventArgs e) => SettingsRequested?.Invoke(this, EventArgs.Empty);
    private void Composer_Changed(object sender, TextChangedEventArgs e) { if (!_updating) _book.Draft = Composer.Text; UpdateComposerAction(); Dirty(); }
    private async void Composer_KeyDown(object sender, KeyEventArgs e)
    {
        if (!IsSendGesture(e.Key, Keyboard.Modifiers)) return;
        e.Handled = true;
        if (!e.IsRepeat) await SubmitAsync();
    }
    internal static bool IsSendGesture(Key key, ModifierKeys modifiers) => key == Key.Enter && modifiers == ModifierKeys.Control;
    private (AiEntry Entry, bool Reference, bool Attachment)[] SelectedEntryParts() =>
        _book.Entries.Where(e => !BelongsToWaitingQuestion(e)).Select(e => (Entry: e,
            Reference: e.HasReference && e.ReferenceSelected && AiSessionExcerptReferences.IsPendingReference(_book.Active, e),
            Attachment: e.HasAttachments && e.AttachmentSelected)).Where(x => x.Reference || x.Attachment).ToArray();
    internal static AiEntry SnapshotSelectedParts(AiEntry entry, bool reference, bool attachment, int number)
    {
        var imageIsAttachment = entry.HasAttachmentImages;
        var snapshot = entry.Snapshot(number);
        snapshot.SentReferencePart = reference; snapshot.SentAttachmentPart = attachment;
        if (!attachment)
        {
            snapshot.Files.Clear(); if (imageIsAttachment) snapshot.Images.Clear();
            snapshot.AdditionalData?.Remove(AiAttachmentMetadataCompatibility.Key);
            snapshot.AdditionalData?.Remove(AiEntry.MentionTokenKey);
            snapshot.AdditionalData?.Remove(AiFormAttachmentOrigins.Key);
        }
        if (!reference)
        {
            snapshot.AnswerAnchor = null; snapshot.Sources.Clear(); snapshot.PdfBlocks.Clear(); snapshot.PdfRevision = "";
            if (!imageIsAttachment) snapshot.Images.Clear();
            snapshot.AdditionalData?.Remove(AiSessionExcerptReferences.MetadataKey);
            snapshot.AdditionalData?.Remove(AiSessionExcerptReferences.OriginLockKey);
            snapshot.EntryKind = "attachment";
            snapshot.Question = attachment ? AiFormAttachmentOrigins.Description(snapshot) : "";
        }
        if (snapshot.AdditionalData?.Count == 0) snapshot.AdditionalData = null;
        return snapshot;
    }
    internal void ConsumeSelectedParts(AiNotebook book, AiEntry entry, bool reference, bool attachment)
    {
        if (AiAnnotationSubmission.Consume(book.Active, entry, reference, attachment) && !book.Entries.Contains(entry))
        { entry.State = "提交中"; entry.PropertyChanged -= AnnotationChanged; }
    }
    private void ConsumeAcceptedEntries(AiNotebook book, IReadOnlyList<AiEntry> originals, IReadOnlyList<AiEntry> snapshots)
    {
        for (var i = 0; i < originals.Count; i++)
        {
            var entry = originals[i];
            if (!book.Entries.Contains(entry)) continue;
            var parts = AiAnnotationSubmission.AcceptedParts(entry, snapshots[i]);
            ConsumeSelectedParts(book, entry, parts.Reference, parts.Attachment);
        }
    }
    private async void Submit_Click(object sender, RoutedEventArgs e) => await SubmitAsync();
    internal async Task SubmitAsync(AiTurn? retry = null, AiFollowUpMessage? queued = null)
    {
        if (retry?.CanRetryInputReply == true) { await ResumeConfirmedInputAsync(retry); return; }
        if (_formUnlockWait is { } unlockWait) { unlockWait.Cancel(); if (_formUnlockPopup is not null) _formUnlockPopup.IsOpen = false; }
        if (_project is null || _operation is not null || queued is null && (_queueDispatching || _endingTurnInput)) return;
        if (_modelPreferenceSaving || _formUnlockSaving) { StatusText.Text = "正在保存，请稍候。"; return; }
        if (BlockPendingFormAttachmentRead(_book.Active)) return;
        if (retry is not null && (_book.Turns.LastOrDefault()?.Id != retry.Id || !retry.IsIncomplete)) return;
        if (Settings.IsBusy) { StatusText.Text = "AI 设置正在连接，请等待完成或在设置中取消。"; return; }
        var activeSource = queued is not null ? queued.ActiveSource : retry is not null ? retry.ActiveSource : ComposerSource;
        var submittedDraft = Composer.Text;
        var prompt = queued is not null ? queued.Prompt : retry is null ? submittedDraft.Trim() : retry.Prompt ?? (retry.SentAnnotations.Count == 0 ? retry.DisplayQuestion : "");
        var selectedParts = retry is null && queued is null ? SelectedEntryParts() : [];
        var selected = queued is not null ? queued.Entries.Select(e => e.Snapshot()).ToArray() : retry is null ? selectedParts.Select(x => x.Entry).ToArray() : retry.SentAnnotations.Select(e => e.Snapshot()).ToArray();
        var sentAnnotations = queued is not null ? selected.Select((entry, i) => entry.Snapshot(i + 1)).ToList() : retry is null ? selectedParts.Select((item, i) => SnapshotSelectedParts(item.Entry, item.Reference, item.Attachment, i + 1)).ToList() : selected.Select((entry, i) => entry.Snapshot(i + 1)).ToList();
        var submittedForms = retry is not null ? AiForms.AllFromTurn(retry).ToArray() : _book.Turns
            .Where(turn => !turn.IsWaitingForInput && !turn.CanRetryInputReply && AiForms.SubmittedFor(_book.Active, turn.Id) is null)
            .Select(AiForms.Snapshot).OfType<AiForms.Submission>().ToArray();
        foreach (var submission in submittedForms) AiFormAttachmentOrigins.RecordSelected(submission, sentAnnotations);
        var hasFormResponse = submittedForms.Any(submission => _book.Turns.FirstOrDefault(turn => turn.Id == submission.TurnId) is { } source && AiForms.HasResponse(source, submission));
        if (sentAnnotations.Any(entry => entry.HasUnresolvedAttachmentMetadata))
        { StatusText.Text = "附件经过旧版本处理后无法安全匹配，原数据已保留；请从备份恢复，或在新会话重新添加附件。"; return; }
        if (prompt.Length == 0 && !hasFormResponse && !sentAnnotations.Any(AiAnnotationSubmission.HasContent))
        { StatusText.Text = "请输入问题，或选择要发送的批注或附件。"; return; }
        if (sentAnnotations.Count > 20 || sentAnnotations.Sum(e => e.Sources.Sum(s => s.Text.Length) + e.Question.Length + (e.AnswerAnchor?.Quote.Length ?? 0)) + prompt.Length + submittedForms.Sum(form => (long)AiForms.Describe(form).Length + 100) > 80000 || sentAnnotations.Sum(e => e.PdfBlocks.Sum(p => p.ImageBase64.Length)) > 24_000_000)
        { StatusText.Text = "每批最多 20 个问题、8 万字符和约 18 MB 截图，请分批提交。"; return; }
        InitializeConversationModel();
        var requestedModelId = ConversationModelId;
        var requestedEffort = ConversationEffort;
        var catalog = Settings.AvailableModels;
        if (requestedModelId is not null && catalog.Count > 0)
        {
            var selectedModel = catalog.FirstOrDefault(item => item.Id == requestedModelId);
            if (selectedModel is null) { StatusText.Text = "当前会话选择的模型暂不可用，请刷新模型或选择其他模型。"; return; }
            if (!AiEffort.Choices(selectedModel).Any(item => item.Value == requestedEffort))
            { StatusText.Text = "当前会话的推理强度暂不可用，请重新选择。"; return; }
        }
        var (revision, revisionNotice) = retry is null
            ? AiAnswerRevision.ResolveSubmission(prompt, _book.Turns, submittedForms, sentAnnotations, _book)
            : (retry.RevisionRequest, retry.RevisionRequest == null ? AiAnswerRevision.ResolveSubmission(prompt,
                _book.Turns.TakeWhile(turn => turn.Id != retry.Id).ToArray(), submittedForms, sentAnnotations, _book).Notice : null);
        if (revision is { Cancelled: false } && _book.Active.Permission == AiPermission.ReadOnly)
            revisionNotice = "当前会话为只读。可以讨论改稿内容，原回答尚未写回。";
        var waitingForRevisionReply = false;
        var revisionRunner = revision is { Cancelled: false } && _book.Active.Permission != AiPermission.ReadOnly
            ? CreateRevisionRunner(revision, waiting => waitingForRevisionReply = waiting) : null;
        var followUpTurnSucceeded = false;
        var followUpBook = _book;
        await RunOperationAsync(async token =>
        {
            var connection = ConnectionForTurn(retry);
            if (revisionRunner is not null) await SaveUserDraftAsync(revision!.TargetTurnId, token);
            var batch = sentAnnotations.Select(entry => entry.Snapshot()).ToList();
            if (prompt.Length > 0) batch.Insert(0, new AiEntry { Title = "统一问题", Question = prompt });
            var generation = _generation; var book = _book;
            var sentAt = DateTimeOffset.Now;
            DateTimeOffset? answeredAt = null;
            var permission = book.Active.Permission;
            var question = string.Join("\n", batch.Select(x => x.Title == "统一问题" ? x.Question :
                x.HasReference && string.IsNullOrWhiteSpace(x.Question) ? $"{x.DisplayTitle}：{AiTurnView.AnnotationSummary(x)}" : $"{x.DisplayTitle}：{x.Question}"));
            if (question.Length == 0 && submittedForms.Length > 0) question = "提交填写的答案";
            // Name the conversation as soon as the first valid question is accepted. The
            // initial save below persists it before any model request can fail or stall.
            if (book.Turns.Count == 0 && book.Active.Title == "新对话") book.Active.Title = AiConversation.MakeTitle(question);
            book.Active.UpdatedAt = DateTimeOffset.UtcNow;
            var buffer = new AiStreamBuffer();
            var pendingTurn = AiForms.WithSubmissions(new AiTurn(question, "[本轮未完成]") { Id = queued?.DispatchTurnId ?? Guid.NewGuid().ToString("N"), CreatedAt = sentAt, SentAt = sentAt, Incomplete = true, Prompt = prompt, ActiveSource = activeSource, ConnectionProfileId = connection.ProfileId, RevisionRequest = revision, SentAnnotations = sentAnnotations }, submittedForms);
            foreach (var submission in submittedForms) batch.Add(new AiEntry { Title = "用户填写的控件", Question = "本次提交消息标识：" + pendingTurn.Id + "\n" + AiForms.Describe(submission) });
            _followUpBuffer = buffer;
            _steering = CreateSteeringController(book, pendingTurn.Id);
            CancelReadingRestore();
            var liveRevealVersion = _readingRestoreVersion;
            _liveSegments.Clear();
            LiveQuestion.LocalLink = key =>
            {
                if (key.StartsWith("snapshot-", StringComparison.Ordinal) && int.TryParse(key.AsSpan("snapshot-".Length), out var n) && n > 0 && n <= sentAnnotations.Count)
                    OpenAnswerReference(sentAnnotations[n - 1], pendingTurn);
            };
            var liveReferences = AiReferencePresentation.Markup(sentAnnotations);
            var liveMarkdown = sentAnnotations.Count == 0 ? question : (string.IsNullOrWhiteSpace(prompt) ? "" : prompt + "\n\n") + liveReferences;
            LiveQuestion.SetLiveQuestion(liveMarkdown, question, sentAnnotations);
            if (string.IsNullOrWhiteSpace(prompt) && LiveQuestion.Document.Blocks.FirstBlock is System.Windows.Documents.List liveList)
            { liveList.Padding = new Thickness(0); liveList.Margin = new Thickness(0); }
            UpdateOrdinalGutter(book.Turns.Count + 1);
            LiveTurnNumber.Text = $"[{book.Turns.Count + 1}]";
            _liveOrdinalAlignment.Schedule();
            _liveBookmarkCheckpointReady = false; _foldingLiveTurn = pendingTurn; LiveSegments.Visibility = Visibility.Visible;
            LiveSentTime.Text = pendingTurn.SentTime;
            LiveReplyStatus.PendingText = "等待 AI 响应";
            LiveContainer.Visibility = Visibility.Visible; EmptyConversation.Visibility = Visibility.Collapsed;
            _liveQueuedId = queued?.Id;
            if (queued is not null) RefreshFollowUps();
            _ = Dispatcher.BeginInvoke(DispatcherPriority.Loaded, new Action(() =>
            {
                if (_foldingLiveTurn == pendingTurn && !_disposed && liveRevealVersion == _readingRestoreVersion) RevealLiveTurn();
            }));
            AiTurnCheckpoint checkpoint;
            _pendingFormSubmissions.Clear();
            foreach (var submission in submittedForms) _pendingFormSubmissions[submission.TurnId] = submission;
            RefreshFormEnabled();
            try { checkpoint = await AiTurnCheckpoint.StartAsync(_project!, book.Active.Id, book.Active.Title, pendingTurn, buffer, scoped: _store is not null); _liveBookmarkCheckpointReady = true; }
            catch { _pendingFormSubmissions.Clear(); RefreshFormEnabled(); LiveContainer.Visibility = Visibility.Collapsed; _foldingLiveTurn = null; SyncTranscriptRows(); throw; }
            var queueRefreshed = false;
            if (queued is not null)
            {
                try { queueRefreshed = await MutateFollowUpsAsync(book, queue => queue.Complete([queued.Id])); }
                catch (Exception ex) { ShowError(ex); }
            }
            InvalidateSameConversationLinks(); RefreshVisibleBranchLinks();
            foreach (var submission in submittedForms) AiForms.Lock(book.Active, submission);
            RefreshFormEnabled();
            if (!queueRefreshed) RefreshFollowUps();
            book.Active.LastSentAt = sentAt;
            if (retry is null && queued is null && Composer.Text == submittedDraft)
            {
                DetachUnsentMentions(selectedParts.Where(item => item.Attachment).Select(item => item.Entry));
                _editingMention = true;
                try { Composer.Clear(); }
                finally { _editingMention = false; }
            }
            StatusText.Text = "";
            if (retry is null && queued is null)
                ConsumeAcceptedEntries(book, selected, sentAnnotations);
            Rebind();
            SteerButton.IsEnabled = QueueButton.IsEnabled = true;
            var renderTimer = new DispatcherTimer(DispatcherPriority.Background) { Interval = TimeSpan.FromMilliseconds(200) };
            long renderedVersion = -1;
            long renderedStatusVersion = -1;
            void Flush()
            {
                if (_generation != generation || _disposed) return;
                var pendingStatus = buffer.PendingStatus;
                if (pendingStatus.Version != renderedStatusVersion)
                {
                    renderedStatusVersion = pendingStatus.Version;
                    LiveReplyStatus.PendingText = pendingStatus.Text;
                }
                var version = buffer.Version;
                if (version == renderedVersion) return;
                renderedVersion = version;
                var follow = MessagesScroll.ScrollableHeight - MessagesScroll.VerticalOffset < 40;
                var snapshot = buffer.Snapshot();
                foreach (var stale in _liveSegments.Where(s => snapshot.All(current => current.Id != s.Id)).ToArray()) _liveSegments.Remove(stale);
                foreach (var segment in snapshot)
                {
                    segment.ReferenceTime = sentAt;
                    var existing = _liveSegments.FirstOrDefault(s => s.Id == segment.Id);
                    if (existing is null) _liveSegments.Add(segment);
                    else { if (existing.Text != segment.Text) existing.Text = segment.Text; if (existing.Kind != segment.Kind) existing.Kind = segment.Kind; existing.CreatedAt = segment.CreatedAt; existing.Details = segment.Details; }
                }
                if (follow) MessagesScroll.ScrollToEnd();
            }
            renderTimer.Tick += (_, _) => Flush(); Flush(); renderTimer.Start();
            var modelId = ""; var effort = ""; string? endReason = null;
            IReadOnlySet<string> allowedGradingSources = new HashSet<string>(StringComparer.Ordinal);
            try
            {
                await SaveAsync();
                if (Settings.AvailableModels.Count == 0) await Settings.LoadModelsAsync(token);
                if (requestedModelId is null)
                {
                    InitializeConversationModel();
                    requestedModelId = ConversationModelId;
                    requestedEffort = ConversationEffort;
                }
                var model = Settings.AvailableModels.FirstOrDefault(item => item.Id == requestedModelId)
                    ?? throw new InvalidOperationException(requestedModelId is null ? "请选择可用模型。" : "当前会话选择的模型暂不可用，请刷新模型或选择其他模型。");
                if (!AiEffort.Choices(model).Any(item => item.Value == requestedEffort))
                    throw new InvalidOperationException("当前会话的推理强度暂不可用，请重新选择。");
                modelId = model.Id; effort = requestedEffort;
                var files = ProjectFiles?.Invoke().ToArray() ?? [];
                var toolRunner = CreateToolRunner?.Invoke();
                var acceptedSteers = AiFollowUpQueue.Load(book.Active).History;
                var history = book.Active.InheritedTurns.Concat(book.Turns).Select(turn => WithSteeringContext(turn, acceptedSteers)).ToArray();
                await Task.Run(() => new AiResponses(_connection) { ActiveSource = activeSource }.RunAsync(model.Id, batch, history, files,
                    _ => { }, _ => { }, token, effort, toolRunner, evt =>
                    {
                        buffer.Add(evt);
                    }, connectionIdentity: connection.Identity, permission: permission, usage: measured => Dispatcher.BeginInvoke(() =>
                    {
                        if (_generation == generation && !_disposed) { book.Active.ContextUsage = measured; UpdateContextUsage(); }
                    }), contextWindow: model.ContextWindow, memory: book.Active.ContextMemory, compacted: state => Dispatcher.Invoke(() => { if (_generation == generation && !_disposed) book.Active.ContextMemory = state; }), proofread: AiMathProofreading.CheckAsync, resuming: retry is not null, isBranch: book.Active.ParentConversationId is not null, steering: _steering, formSourceIds: book.Turns.Select(turn => turn.Id).ToHashSet(StringComparer.Ordinal), formCurrentSubmissions: submittedForms, formCurrentSubmissionId: pendingTurn.Id, formGradingAvailable: ids => allowedGradingSources = ids.ToHashSet(StringComparer.Ordinal), revisionRunner: revisionRunner, revisionNotice: revisionNotice, waitForInput: () => waitingForRevisionReply = true), token);
                answeredAt = DateTimeOffset.Now;
                renderTimer.Stop(); Flush();
                foreach (var entry in selected.Where(entry => !book.Entries.Contains(entry))) { entry.State = "已完成"; entry.Selected = false; }
            }
            catch (Exception ex)
            {
                endReason = token.IsCancellationRequested ? "user" : "program";
                foreach (var entry in selected.Where(entry => !book.Entries.Contains(entry))) entry.State = "未完成，可重试";
                buffer.Add(token.IsCancellationRequested ? new("failure", "activity", "已停止。已完成的修改保留；可继续提问。") : AiFailureNotice.Record(ex));
            }
            finally
            {
                var endedAt = answeredAt ?? DateTimeOffset.Now;
                renderTimer.Stop();
                await checkpoint.StopAsync();
                if (_generation == generation)
                {
                    Flush();
                    var segments = buffer.Snapshot();
                    var answer = string.Join("\n\n", segments.Where(s => s.Kind == "final").Select(s => s.Text));
                    if (answer.Length == 0) answer = "[本轮未完成]\n" + string.Join("\n", segments.Where(s => s.Kind == "text").Select(s => s.Text));
                    var completedTurn = AttachSteeringHistory(pendingTurn with { RevisionRequest = revision is null ? null : revision with { AwaitingReply = waitingForRevisionReply }, Answer = answer, AnsweredAt = answeredAt, EndedAt = endedAt, Incomplete = answeredAt is null, EndReason = endReason, Model = modelId, ReasoningEffort = effort, Segments = segments }, AiFollowUpQueue.Load(book.Active).History);
                    if (answeredAt.HasValue && waitingForRevisionReply) completedTurn = AiTurnInput.WithQuestion(completedTurn, segments);
                    _formGradeCommitPending = completedTurn.AnsweredAt is not null && AiFormGrading.HasCandidate(completedTurn.Answer);
                    if (_formGradeCommitPending) { QueueButton.IsEnabled = false; SteerButton.IsEnabled = false; }
                    try
                    {
                        if (_formGradeCommitPending && _followUpIdle is { } followUp) await followUp.Task;
                        var grading = await SaveCompletedFormTurnAsync(book, completedTurn, allowedGradingSources);
                        checkpoint.Commit(); _pendingFormSubmissions.Clear(); Rebind(); RefreshTranscript(); RefreshFormEnabled();
                        if (answeredAt.HasValue) _ = RevealCompletedAnswerAsync(pendingTurn.Id, segments.FirstOrDefault(s => s.Kind == "final"));
                        await FinishFollowUpTurnAsync(book, pendingTurn.Id, queued, answeredAt is not null);
                        if (grading.Invalid) StatusText.Text = "判题结果无法关联原表单，未解锁，请让 AI 核对后重试。";
                        else if (grading.QueuePaused) StatusText.Text = "表单已重新开放；排队已暂停，请检查答案后选择是否继续。";
                        followUpTurnSucceeded = answeredAt is not null;
                    }
                    finally { _formGradeCommitPending = false; }
                }
                if (ReferenceEquals(_foldingLiveTurn, pendingTurn)) { _foldingLiveTurn = null; _liveBookmarkCheckpointReady = false; }
            }
        });
        if (!followUpTurnSucceeded) await PauseFollowUpsAfterFailureAsync(followUpBook);
        else if (!_disposed) _ = DispatchNextQueuedAsync();
    }
    private void ToggleLiveTurn()
    {
        if (_foldingLiveTurn is not { } turn) return;
        ChangeTurnFold(turn, LiveSentTime);
    }
    public async Task StopAndSaveAsync()
    {
        await StopFollowUpsAsync();
        try
        {
            _operation?.Cancel();
            if (_operationDone is { } pending) await pending.Task;
            if (_ownsSettings) await Settings.StopAsync();
            if (_transcriptDeferred && !_contentDirty) await FlushPositionAsync();
            else await SaveAsync();
        }
        catch (AiRevisionConflict) when (_store is not null)
        {
            try { await _store.RecoverDraftsAsync(); }
            catch { _followUpsClosing = false; throw; }
        }
        catch { _followUpsClosing = false; throw; }
    }

    internal void ResumeAfterFailedClose() => _followUpsClosing = false;
    public void Dispose() { CancelLayoutAnchor(); _disposed = true; CancelAnswerMarking(); CancelAnswerExitHint(); ClearBookmarkMarkers(); _autoScroll.Dispose(); _liveOrdinalAlignment.Dispose(); _operation?.Cancel(); _lifetime.Cancel(); _saveTimer.Stop(); Settings.ConnectionChanged -= _settingsChanged; Settings.WorkspaceLabelChanged -= WorkspaceLabel_Changed; if (_ownsSettings) { Settings.Dispose(); _connection.Dispose(); } _lifetime.Dispose(); }
}
