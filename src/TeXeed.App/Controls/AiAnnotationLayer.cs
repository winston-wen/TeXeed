using System.Globalization;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Data;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;
using TeXeed.App.AI;

namespace TeXeed.App.Controls;

/// <summary>One shared draft in the composer and at its original document position.</summary>
internal sealed partial class AiAnnotationLayer : Adorner, IDisposable
{
    [DllImport("user32.dll")]
    private static extern uint GetDoubleClickTime();
    private readonly FrameworkElement _host;
    private readonly Func<IReadOnlyList<AiEntry>> _entries;
    private readonly Func<AiEntry, Point?> _anchor;
    private readonly Action<AiEntry> _remove;
    private readonly bool _margin;
    private readonly Action<AiEntry>? _confirm;
    private readonly Action<AiEntry>? _commit;
    private readonly Popup _popup = new() { StaysOpen = true, AllowsTransparency = true, Placement = PlacementMode.Relative };
    private Window? _contextWindow;
    private Rect _editingHostBounds, _editingClip, _editingAnchor;
    private int _editingDocumentVersion;
    private double _editingZoom;
    private List<(AiEntry Entry, Rect Bounds)> _positions = [];
    private AiEntry? _editing;
    private TextBox? _editingInput;
    private AiEntry? _pendingEdit;
    internal Func<FrameworkElement, Point>? AnswerPopupPointerPosition { get; set; }
    private bool _refreshQueued, _disposed;
    private Rect _lastClip = Rect.Empty;
    private Size _lastSize;
    private int _lastDocumentVersion = -1;
    internal AiAnnotationLayer(FrameworkElement host, Func<IReadOnlyList<AiEntry>> entries, Func<AiEntry, Point?> anchor, Action<AiEntry> remove, bool margin = false, Action<AiEntry>? confirm = null, Action<AiEntry>? commit = null, AnnotationDisplay? display = null) : base(host)
    {
        _display = display;
        _host = host; _entries = entries; _anchor = anchor; _remove = remove; _margin = margin; _confirm = confirm; _commit = commit;
        _popup.PlacementTarget = host;
        _popup.Opened += (_, _) =>
        {
            if (_editingInput is not { } input) return;
            input.CaretIndex = input.Text.Length;
            var previous = Keyboard.FocusedElement;
            // The popup now owns a live visual tree. Transfer input before a keystroke
            // or IME commit can reach the reading area or the conversation composer.
            if (!input.Focus())
                input.Dispatcher.BeginInvoke(System.Windows.Threading.DispatcherPriority.Input, new Action(() =>
                {
                    if (_popup.IsOpen && ReferenceEquals(_editingInput, input) && ReferenceEquals(Keyboard.FocusedElement, previous))
                        input.Focus();
                }));
        };
        _popup.Closed += (_, _) =>
        {
            var entry = _editing;
            _editing = null;
            _editingInput = null;
            ObserveContext(false);
            if (entry is not null) _commit?.Invoke(entry);
            if (!_disposed && _display != null) QueueNotes();
        };
        host.Loaded += HostLoaded;
        host.Unloaded += HostUnloaded;
        host.LayoutUpdated += HostLayout;
        host.IsVisibleChanged += HostVisible;
        if (host.IsLoaded) Attach();
    }
    internal void CloseEditor() { _pendingEdit = null; _popup.IsOpen = false; }
    private void ConfirmEditor()
    {
        if (_editing is not { } entry) return;
        _confirm?.Invoke(entry);
        CloseEditor();
    }
    internal void HandleEditorKey(KeyEventArgs e, ModifierKeys modifiers)
    {
        if (!AiPanel.IsSendGesture(e.Key, modifiers)) return;
        e.Handled = true;
        if (!e.IsRepeat) ConfirmEditor();
    }
    private Rect HostBounds() => new(_host.PointToScreen(new Point()), _host.RenderSize);
    private void ObserveContext(bool observe)
    {
        if (_contextWindow is { } previous)
        {
            previous.RemoveHandler(ScrollViewer.ScrollChangedEvent, new ScrollChangedEventHandler(ContextScrolled));
            previous.LocationChanged -= ContextChanged;
            previous.SizeChanged -= ContextSizeChanged;
        }
        _host.SizeChanged -= ContextSizeChanged;
        if (_host is LatexEditor oldEditor) oldEditor.TextArea.TextView.ScrollOffsetChanged -= ContextChanged;
        if (_host is PdfPreview oldPreview) oldPreview.ZoomChanged -= ContextZoomChanged;
        _contextWindow = observe ? Window.GetWindow(_host) : null;
        if (!observe) return;
        if (_contextWindow is { } window)
        {
            window.AddHandler(ScrollViewer.ScrollChangedEvent, new ScrollChangedEventHandler(ContextScrolled), true);
            window.LocationChanged += ContextChanged;
            window.SizeChanged += ContextSizeChanged;
        }
        _host.SizeChanged += ContextSizeChanged;
        if (_host is LatexEditor editor) editor.TextArea.TextView.ScrollOffsetChanged += ContextChanged;
        if (_host is PdfPreview preview) preview.ZoomChanged += ContextZoomChanged;
    }
    private void ContextScrolled(object sender, ScrollChangedEventArgs e)
    {
        if (e.OriginalSource is not Visual scroll || !(_host.IsAncestorOf(scroll) || scroll.IsAncestorOf(_host))) return;
        if (IsAnswerPopup && (e.ViewportWidthChange != 0 || e.ViewportHeightChange != 0)) { QueueAnswerPopupFit(); return; }
        if (e.VerticalChange != 0 || e.HorizontalChange != 0 || e.ViewportWidthChange != 0 || e.ViewportHeightChange != 0) CloseEditor();
    }
    private void ContextChanged(object? sender, EventArgs e)
    {
        if (IsAnswerPopup) RefreshAnswerPopupPlacement(); else CloseEditor();
    }
    private void ContextSizeChanged(object sender, SizeChangedEventArgs e)
    {
        if (IsAnswerPopup) QueueAnswerPopupFit(); else CloseEditor();
    }
    private void ContextZoomChanged(object? sender, EventArgs e)
    {
        if (_host is PdfPreview preview && preview.Zoom != _editingZoom) CloseEditor();
    }
    private void HostLoaded(object sender, RoutedEventArgs e) => Attach();
    private void HostUnloaded(object sender, RoutedEventArgs e) { _pendingEdit = null; _popup.IsOpen = false; AdornerLayer.GetAdornerLayer(_host)?.Remove(this); }
    private void HostVisible(object sender, DependencyPropertyChangedEventArgs e)
    {
        Visibility = _host.IsVisible ? Visibility.Visible : Visibility.Collapsed;
        if (!_host.IsVisible) ClearPositions(); else Refresh();
    }
    private void ClearPositions()
    {
        _popup.IsOpen = false;
        if (_positions.Count > 0) { _positions.Clear(); InvalidateVisual(); }
        _lastClip = Rect.Empty;
    }
    private void HostLayout(object? sender, EventArgs e)
    {
        // LayoutUpdated is global in WPF. An idle/empty annotation layer must not
        // walk ancestors or force FlowDocument character layout on unrelated input.
        if (_disposed || _refreshQueued || !_host.IsVisible || _entries().Count == 0) return;
        _refreshQueued = true;
        _host.Dispatcher.BeginInvoke(System.Windows.Threading.DispatcherPriority.Background, new Action(() =>
        { _refreshQueued = false; if (!_disposed) Refresh(false); }));
    }
    public void Dispose()
    {
        _disposed = true;
        ResetNotes();
        _popup.IsOpen = false; _host.Loaded -= HostLoaded; _host.Unloaded -= HostUnloaded; _host.LayoutUpdated -= HostLayout; _host.IsVisibleChanged -= HostVisible;
        AdornerLayer.GetAdornerLayer(_host)?.Remove(this);
    }
    private void Attach()
    {
        var layer = AdornerLayer.GetAdornerLayer(_host);
        if (layer is not null && !(layer.GetAdorners(_host)?.Contains(this) ?? false)) layer.Add(this);
        Refresh();
    }
    internal void Refresh() => Refresh(true);
    private void Refresh(bool force)
    {
        if (!_host.IsLoaded || !_host.IsVisible) { ClearPositions(); return; }
        var entries = _entries();
        if (force)
        {
            bool StillPending(AiEntry entry) => entries.Contains(entry) && entry.HasReference &&
                (!IsAnswerPopup || entry.AnswerAnchor is not null);
            if (_pendingEdit is { } pendingEdit && !StillPending(pendingEdit)) _pendingEdit = null;
            if (_editing is { } open && !StillPending(open)) CloseEditor();
        }
        if (entries.Count == 0) { ResetNotes(); ClearPositions(); return; }
        var visible = new Rect(_host.RenderSize);
        for (DependencyObject? parent = VisualTreeHelper.GetParent(_host); parent is Visual; parent = VisualTreeHelper.GetParent(parent))
            if (parent is ScrollContentPresenter clip)
                visible.Intersect(clip.TransformToDescendant(_host).TransformBounds(new Rect(clip.RenderSize)));
        var documentVersion = (_host as MarkdownView)?.LayoutVersion ?? -1;
        // Source/PDF positions also depend on their inner viewport, zoom and text
        // edits, even when the outer control's size and clip have not changed.
        if (_notes != null && _noteLight != Light) force = true;
        if (!force && !_noteLayoutPending && _host is MarkdownView && documentVersion == _lastDocumentVersion && visible == _lastClip && _host.RenderSize == _lastSize && _pendingEdit is null && !_popup.IsOpen) return;
        _lastDocumentVersion = documentVersion;
        _lastClip = visible; _lastSize = _host.RenderSize;
        if (_display != null && _host is MarkdownView answer && (force || _noteLayoutPending || documentVersion != _noteVersion || _noteSize != answer.RenderSize))
            ArrangeNotes(answer, entries);
        if (visible.IsEmpty)
        {
            if (IsAnswerPopup && _popup.IsOpen) { if (_positions.Count > 0) { _positions.Clear(); InvalidateVisual(); } return; }
            ClearPositions(); return;
        }
        var positions = new List<(AiEntry, Rect)>();
        foreach (var entry in entries.Where(e => e.State != "已完成" && e.State != "提交中"))
        {
            if (_notes?.TryGetValue(entry, out var note) == true)
            {
                if (note.Bounds.IntersectsWith(visible) || _pendingEdit == entry) positions.Add((entry, note.Bounds));
                continue;
            }
            var point = _anchor(entry);
            if (visible.IsEmpty || point is not { } p || p.X < visible.Left || p.X > visible.Right || p.Y < visible.Top - 24 || p.Y >= visible.Bottom) continue;
            var x = _margin ? visible.Right - 30 : p.X + 4;
            var rect = new Rect(Math.Clamp(x, visible.Left, Math.Max(visible.Left, visible.Right - 30)), Math.Max(p.Y, visible.Top), 28, 24);
            while (positions.Any(x => x.Item2.IntersectsWith(rect)))
            {
                if (_margin && rect.Left - 30 >= visible.Left) rect.Offset(-30, 0);
                else if (!_margin && rect.Right + 30 <= visible.Right) rect.Offset(30, 0);
                else { rect.X = Math.Clamp(x, visible.Left, Math.Max(visible.Left, visible.Right - 30)); rect.Offset(0, 26); }
            }
            positions.Add((entry, rect));
        }
        if (!_positions.SequenceEqual(positions)) { _positions = positions; InvalidateVisual(); }
        if (_pendingEdit is { } pending && _positions.Any(x => x.Entry == pending))
        {
            _pendingEdit = null;
            _host.Dispatcher.BeginInvoke(System.Windows.Threading.DispatcherPriority.Loaded, new Action(() => OpenEditor(pending)));
        }
        if (_popup.IsOpen && _editing is { } editing)
        {
            var position = _positions.FirstOrDefault(x => x.Entry == editing);
            if (IsAnswerPopup ? documentVersion != _editingDocumentVersion
                : position.Entry is null || position.Bounds != _editingAnchor || visible != _editingClip
                    || HostBounds() != _editingHostBounds || documentVersion != _editingDocumentVersion) CloseEditor();
        }
    }
    protected override void OnRender(DrawingContext drawing)
    {
        if (!_host.IsVisible || _lastClip.IsEmpty) return;
        drawing.PushClip(new RectangleGeometry(_lastClip));
        var background = (Brush?)TryFindResource("ChatFocus") ?? Brushes.SteelBlue;
        foreach (var (entry, bounds) in _positions)
        {
            if (_notes?.TryGetValue(entry, out var note) == true)
            {
                DrawNote(drawing, entry, note);
                continue;
            }
            drawing.DrawRoundedRectangle(background, null, bounds, 10, 10);
            var text = new FormattedText(entry.Number.ToString(CultureInfo.InvariantCulture), CultureInfo.CurrentCulture,
                FlowDirection.LeftToRight, new Typeface("Segoe UI"), 12, Brushes.White, VisualTreeHelper.GetDpi(this).PixelsPerDip);
            drawing.DrawText(text, new Point(bounds.X + (bounds.Width - text.Width) / 2, bounds.Y + 3));
        }
        drawing.Pop();
    }
    protected override HitTestResult? HitTestCore(PointHitTestParameters parameters) =>
        _host.IsVisible && _positions.Any(x => x.Bounds.Contains(parameters.HitPoint)) ? new PointHitTestResult(this, parameters.HitPoint) : null;
    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
    {
        var hit = _positions.FirstOrDefault(x => x.Bounds.Contains(e.GetPosition(this)));
        if (hit.Entry is null) return;
        e.Handled = true;
        if (!HandleNote(hit.Entry, e.GetPosition(this))) Edit(hit.Entry);
    }
    internal void Edit(AiEntry entry)
    {
        _pendingEdit = entry;
        _host.Dispatcher.BeginInvoke(System.Windows.Threading.DispatcherPriority.Loaded, new Action(() => { _host.UpdateLayout(); Refresh(); }));
    }
    private void OpenEditor(AiEntry entry)
    {
        Refresh();
        var position = _positions.FirstOrDefault(x => x.Entry == entry);
        if (position.Entry is null) return;
        _popup.IsOpen = false; _editing = entry;
        var stack = new StackPanel();
        var header = new Grid { Margin = new Thickness(0, 0, 0, 8) };
        if (IsAnswerPopup) EnableAnswerPopupDrag(header);
        header.ColumnDefinitions.Add(new ColumnDefinition());
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.Children.Add(new TextBlock { Text = entry.DisplayTitle, TextWrapping = TextWrapping.Wrap, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 8, 0) });
        stack.Children.Add(header);
        var input = new TextBox
        {
            Tag = entry, IsReadOnly = false, AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, MinHeight = 72, MaxHeight = 200,
            AcceptsTab = true, FontSize = 15,
            Padding = new Thickness(8), BorderThickness = new Thickness(0), Background = Brushes.Transparent,
            VerticalContentAlignment = VerticalAlignment.Top, VerticalScrollBarVisibility = ScrollBarVisibility.Auto
        };
        TextBlock.SetLineHeight(input, 20);
        TextBlock.SetLineStackingStrategy(input, LineStackingStrategy.BlockLineHeight);
        input.SetBinding(TextBox.TextProperty, new Binding(nameof(AiEntry.Question)) { Source = entry, Mode = BindingMode.TwoWay, UpdateSourceTrigger = UpdateSourceTrigger.PropertyChanged });
        System.Windows.Automation.AutomationProperties.SetName(input, "原位批注内容");
        input.PreviewTextInput += CurrencyInput.OnPreviewTextInput;
        input.PreviewKeyDown += (_, e) => HandleEditorKey(e, Keyboard.Modifiers);
        var imageStatus = new TextBlock { TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 4, 0, 0) };
        imageStatus.SetResourceReference(TextElement.ForegroundProperty, "Muted");
        AiAnnotationImages.EnablePaste(input, entry, () => { imageStatus.Text = ""; _commit?.Invoke(entry); }, message => imageStatus.Text = message);
        var inputGrid = new Grid(); inputGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto }); inputGrid.ColumnDefinitions.Add(new ColumnDefinition());
        var numbers = new TextBoxLineNumbers();
        numbers.SetResourceReference(Control.ForegroundProperty, "Muted");
        numbers.SetResourceReference(Control.BackgroundProperty, "PanelBackground");
        numbers.SetResourceReference(Control.BorderBrushProperty, "Guide");
        numbers.Attach(input);
        Grid.SetColumn(input, 1); inputGrid.Children.Add(numbers); inputGrid.Children.Add(input);
        var editor = new Border { Child = inputGrid, BorderThickness = new Thickness(1.5) };
        editor.SetResourceReference(Border.BackgroundProperty, "ChatQuestionBackground");
        var editorStyle = new Style(typeof(Border));
        editorStyle.Setters.Add(new Setter(Border.BorderBrushProperty, new DynamicResourceExtension("Guide")));
        var focused = new Trigger { Property = IsKeyboardFocusWithinProperty, Value = true };
        focused.Setters.Add(new Setter(Border.BorderBrushProperty, new DynamicResourceExtension("ChatFocus")));
        editorStyle.Triggers.Add(focused); editor.Style = editorStyle;
        stack.Children.Add(editor);
        stack.Children.Add(imageStatus);
        stack.Children.Add(AiAnnotationImages.Create(entry, () => _commit?.Invoke(entry)));
        Button Icon(string name, string tooltip, string geometry, int column)
        {
            var path = new System.Windows.Shapes.Path { Data = Geometry.Parse(geometry), Width = 16, Height = 16, Stretch = Stretch.Uniform, StrokeThickness = 1.5, StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round, StrokeLineJoin = PenLineJoin.Round };
            path.SetResourceReference(System.Windows.Shapes.Shape.StrokeProperty, "Ink");
            var button = new Button { Name = name, Content = path, ToolTip = tooltip, Width = 28, Height = 28, Padding = new Thickness(5), Margin = new Thickness(2, 0, 0, 0), BorderThickness = new Thickness(0), VerticalAlignment = VerticalAlignment.Top };
            if (IsAnswerPopup) button.Cursor = Cursors.Arrow;
            System.Windows.Automation.AutomationProperties.SetName(button, tooltip);
            Grid.SetColumn(button, column); header.Children.Add(button); return button;
        }
        var remove = Icon("AnnotationDelete", "双击删除此条批注", "M3,5 H17 M7,5 V2 H13 V5 M5,5 L6,18 H14 L15,5 M8,8 V15 M12,8 V15", 1);
        void DeleteAnnotation() { _remove(entry); CloseEditor(); }
        var pendingDelete = false;
        ToolTip? deleteHint = null;
        void CancelDelete()
        {
            pendingDelete = false;
            if (deleteHint is not null) deleteHint.IsOpen = false;
            System.Windows.Automation.AutomationProperties.SetHelpText(remove, "");
        }
        if (IsAnswerPopup)
        {
            remove.ToolTip = entry.CanRemoveReference ? "点击两次删除此条批注" : "追问出处暂不可删除";
            remove.IsEnabled = entry.CanRemoveReference;
            ToolTipService.SetShowOnDisabled(remove, true);
            System.Windows.Automation.AutomationProperties.SetName(remove, "删除此条批注，点击或按两次回车或空格");
            void RequestDelete()
            {
                if (!entry.CanRemoveReference) return;
                if (pendingDelete) { CancelDelete(); DeleteAnnotation(); return; }
                pendingDelete = true;
                deleteHint ??= new ToolTip { Content = "再点一下删除", PlacementTarget = remove, Placement = PlacementMode.Top, StaysOpen = true };
                remove.Tag = deleteHint;
                System.Windows.Automation.AutomationProperties.SetHelpText(remove, "再点一下删除");
                deleteHint.IsOpen = true;
            }
            remove.Click += (_, _) => RequestDelete();
            remove.PreviewKeyDown += (_, e) =>
            {
                if (e.Key is not (Key.Enter or Key.Space)) return;
                e.Handled = true;
                if (!e.IsRepeat) RequestDelete();
            };
            input.TextChanged += (_, _) => CancelDelete();
            System.Collections.Specialized.NotifyCollectionChangedEventHandler imagesChanged = (_, _) => CancelDelete();
            entry.Images.CollectionChanged += imagesChanged;
            remove.Unloaded += (_, _) => { entry.Images.CollectionChanged -= imagesChanged; CancelDelete(); };
        }
        else
        {
            System.Windows.Automation.AutomationProperties.SetName(remove, "删除此条批注，双击或连续按两次回车或空格");
            long? previousKeyActivation = null;
            remove.PreviewMouseLeftButtonDown += (_, _) => previousKeyActivation = null;
            remove.PreviewMouseDoubleClick += (_, e) => { if (e.ChangedButton != MouseButton.Left) return; e.Handled = true; DeleteAnnotation(); };
            remove.PreviewKeyDown += (_, e) =>
            {
                if (e.Key is not (Key.Enter or Key.Space)) return;
                e.Handled = true;
                if (e.IsRepeat) return;
                var now = Environment.TickCount64;
                if (previousKeyActivation is { } previous && now - previous <= GetDoubleClickTime())
                { previousKeyActivation = null; DeleteAnnotation(); }
                else previousKeyActivation = now;
            };
            remove.LostKeyboardFocus += (_, _) => previousKeyActivation = null;
        }
        var confirm = Icon("AnnotationConfirm", "保存并关闭浮窗\nCtrl+Enter", "M2,8 L6,12 L14,3", 2);
        var confirmIcon = (System.Windows.Shapes.Path)confirm.Content;
        confirm.Content = null;
        confirmIcon.Width = 14; confirmIcon.Height = 14;
        var confirmContent = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        confirmContent.Children.Add(confirmIcon);
        confirmContent.Children.Add(new TextBlock { Text = "完成", Margin = new Thickness(4, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center });
        confirm.Content = confirmContent; confirm.Width = double.NaN; confirm.Padding = new Thickness(5, 0, 5, 0);
        confirm.Click += (_, _) => ConfirmEditor();
        var surface = new Border { Child = stack, Width = Math.Clamp(_host.ActualWidth - 24, 220, 340), Padding = new Thickness(12), CornerRadius = new CornerRadius(10), BorderThickness = new Thickness(1) };
        if (IsAnswerPopup)
        {
            bool PointerInside()
            {
                if (!surface.IsLoaded) return false;
                var point = AnswerPopupPointerPosition?.Invoke(surface) ?? Mouse.GetPosition(surface);
                return point.X >= 0 && point.Y >= 0 && point.X < surface.ActualWidth && point.Y < surface.ActualHeight;
            }
            surface.MouseLeave += (_, _) => { if (!PointerInside()) CancelDelete(); };
            surface.IsKeyboardFocusWithinChanged += (_, _) =>
            {
                if (surface.IsKeyboardFocusWithin) return;
                surface.Dispatcher.BeginInvoke(System.Windows.Threading.DispatcherPriority.Input, new Action(() =>
                { if (!surface.IsKeyboardFocusWithin && !PointerInside()) CancelDelete(); }));
            };
            surface.Unloaded += (_, _) => CancelDelete();
        }
        surface.SetResourceReference(Border.BackgroundProperty, "PanelBackground"); surface.SetResourceReference(Border.BorderBrushProperty, "Accent"); surface.SetResourceReference(TextElement.ForegroundProperty, "Ink");
        // The editor stays open through focus changes, mouse release and Escape.
        // Confirmation/view changes keep the shared editable annotation; only the
        // conversation composer's send action freezes a snapshot and requests AI.
        var anchor = position.Bounds;
        if (_notes?.ContainsKey(entry) == true) anchor = new Rect(anchor.Left, Math.Max(anchor.Top, _lastClip.Top), 20, 24);
        ConfigureAnswerPopup(surface, stack, anchor);
        _editingHostBounds = HostBounds(); _editingClip = _lastClip; _editingAnchor = position.Bounds;
        _editingDocumentVersion = _lastDocumentVersion; _editingZoom = (_host as PdfPreview)?.Zoom ?? 0;
        _editingInput = input;
        _popup.IsOpen = true;
        ObserveContext(true);
    }
}
