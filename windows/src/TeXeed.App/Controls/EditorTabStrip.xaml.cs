using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using Shape = System.Windows.Shapes.Shape;
using Path = System.Windows.Shapes.Path;
using System.Windows.Threading;
using TeXeed.App.Services;

namespace TeXeed.App.Controls;

public sealed record EditorTab(string Path, string Title, bool Modified, bool IsPreview = false, bool Warning = false,
    string? FullTitle = null, string? PreviewEntry = null, bool PreviewOpen = false, bool Thinking = false);
public enum TabCloseScope { This, All, Others, Left, Right }
public partial class EditorTabStrip : UserControl
{
    private readonly Dictionary<string, Border> _views = new(StringComparer.OrdinalIgnoreCase);
    private IReadOnlyList<EditorTab> _tabs = [];
    private string? _active, _dragPath;
    private Point _dragStart;
    private bool _dragging;
    private Point _dragPoint;
    private readonly DispatcherTimer _dragScroll = new() { Interval = TimeSpan.FromMilliseconds(50) };
    public event Action<string>? Selected;
    internal Func<string, MenuItem?>? PreviewExportItem { get; set; }
    public event Action<string>? PreviewRequested;
    public event Action<string>? RenameRequested;
    public event Action<string, TabCloseScope>? CloseRequested;
    public Func<string, Point, bool>? DockDragMoved { get; set; }
    public event Action<string, Point>? DockDropped;
    public event Action? DragEnded;
    public bool IsDraggingTab => _dragging;
    public void CancelDrag() => EndDrag();
    public int InsertionIndex(Point screen)
    {
        var point = PointFromScreen(screen);
        for (var i = 0; i < _tabs.Count; i++)
            if (point.X < _views[_tabs[i].Path].TranslatePoint(new Point(_views[_tabs[i].Path].ActualWidth / 2, 0), this).X) return i;
        return _tabs.Count;
    }
    internal bool OverTab(Point screen)
    {
        var hit = InputHitTest(PointFromScreen(screen)) as DependencyObject;
        while (hit is not null && hit != this)
        {
            if (hit is Border { Tag: string key } && _views.ContainsKey(key)) return true;
            hit = hit is Visual ? VisualTreeHelper.GetParent(hit) : LogicalTreeHelper.GetParent(hit);
        }
        return false;
    }

    internal Rect InsertionMarker(int index, UIElement overlay)
    {
        var last = index >= _tabs.Count;
        var x = 0.0;
        if (_tabs.Count > 0)
        {
            var view = _views[_tabs[last ? _tabs.Count - 1 : index].Path];
            x = view.TranslatePoint(new Point(last ? view.ActualWidth : 0, 0), this).X;
        }
        return new Rect(TranslatePoint(new Point(Math.Clamp(x, 0, Math.Max(0, ActualWidth - 3)), 4), overlay),
            new Size(3, Math.Max(0, ActualHeight - 8)));
    }
    public double HorizontalOffset => Scroller.HorizontalOffset;
    public double ScrollableWidth => Scroller.ScrollableWidth;
    internal void FocusTitle(string key)
    {
        if (_views.TryGetValue(key, out var view) && view.Child is Grid row && row.Children[0] is Button title)
            title.Focus();
    }

    public EditorTabStrip()
    {
        InitializeComponent();
        SizeChanged += (_, _) => UpdateOverflow();
        Loaded += (_, _) => { ThemeManager.Changed += ThemeChanged; UpdateChrome(); };
        Unloaded += (_, _) => { ThemeManager.Changed -= ThemeChanged; EndDrag(); };
        PreviewMouseMove += Drag_Move;
        PreviewMouseLeftButtonUp += Drag_Up;
        AddHandler(Mouse.QueryCursorEvent, new QueryCursorEventHandler((_, e) =>
        {
            if (!_dragging) return;
            e.Cursor = DragCursors.Grabbing; e.Handled = true;
        }), true);
        LostMouseCapture += (_, e) => { if (ReferenceEquals(e.OriginalSource, this)) EndDrag(); };
        _dragScroll.Tick += (_, _) =>
        {
            if (!_dragging || Mouse.LeftButton != MouseButtonState.Pressed) { EndDrag(); return; }
            if (!new Rect(RenderSize).Contains(_dragPoint)) return;
            if (_dragPoint.X < 30 || _dragPoint.X > ActualWidth - 30)
            {
                ScrollBy(_dragPoint.X < 30 ? -24 : 24);
                DockDragMoved?.Invoke(_dragPath!, PointToScreen(_dragPoint));
            }
        };
    }
    private void ThemeChanged(object? sender, EventArgs e) => UpdateChrome();
    public void SetTabs(IReadOnlyList<EditorTab> tabs, string? active)
    {
        var reveal = !string.Equals(_active, active, StringComparison.OrdinalIgnoreCase);
        _tabs = tabs; _active = active;
        foreach (var path in _views.Keys.Where(path => !tabs.Any(t => string.Equals(t.Path, path, StringComparison.OrdinalIgnoreCase))).ToArray())
        { Items.Children.Remove(_views[path]); _views.Remove(path); }
        for (var i = 0; i < tabs.Count; i++)
        {
            var tab = tabs[i];
            if (!_views.TryGetValue(tab.Path, out var view)) { view = CreateTab(tab.Path); _views.Add(tab.Path, view); }
            var grid = (Grid)view.Child;
            var title = (Button)grid.Children[0];
            var row = title.Content as ThinkingTitle;
            var label = row == null ? (TextBlock)title.Content : (TextBlock)row.Children[1];
            if (tab.Thinking != (row != null))
            {
                if (tab.Thinking)
                {
                    title.Content = null;
                    title.Content = new ThinkingTitle(label);
                }
                else
                {
                    row!.Children.Remove(label);
                    title.Content = label;
                }
                if (tab.Path == active) reveal = true;
            }
            var text = tab.Title + (tab.Warning ? " ⚠" : "") + (tab.Modified ? "  ●" : "");
            if (label.Text != text && string.Equals(tab.Path, active, StringComparison.OrdinalIgnoreCase)) reveal = true;
            label.Text = text;
            AutomationProperties.SetName((Button)grid.Children[1], "关闭 " + (tab.FullTitle ?? tab.Title));
            UpdatePreviewButton(grid, tab);
            view.ToolTip = tab.Warning ? "本次编译未生成有效预览，当前显示上次缓存的 PDF。请查看编译输出。" : tab.FullTitle ?? (TeXeed.Core.TabWorkspace.IsSource(tab.Path) ? tab.Path : tab.Title) + (tab.Modified ? "\n尚未保存" : "");
            var previous = Items.Children.IndexOf(view);
            if (previous != i) { if (previous >= 0) Items.Children.Remove(view); Items.Children.Insert(i, view); }
        }
        UpdateChrome();
        Dispatcher.BeginInvoke(DispatcherPriority.Loaded, new Action(() => { UpdateOverflow(); if (reveal && active is not null) Reveal(active); }));
    }
    private void UpdatePreviewButton(Grid grid, EditorTab tab)
    {
        var eye = grid.Children.Count == 3 ? (Button)grid.Children[2] : null;
        if (tab.PreviewEntry is not { } entry)
        {
            if (eye is not null)
            {
                grid.Children.Remove(eye); Grid.SetColumn(grid.Children[1], 1);
                grid.ColumnDefinitions.RemoveAt(2);
            }
            return;
        }
        if (eye is null)
        {
            var icon = new Path { Width = 16, Height = 16, StrokeThickness = 1.4, StrokeStartLineCap = PenLineCap.Round,
                StrokeEndLineCap = PenLineCap.Round, StrokeLineJoin = PenLineJoin.Round };
            icon.SetResourceReference(Shape.StrokeProperty, "Ink");
            eye = new Button { Style = (Style)Resources["TabButton"], Width = 22, Height = 22, Content = icon };
            eye.Click += (sender, e) =>
            {
                e.Handled = true;
                if (((Button)sender).Tag is string target) PreviewRequested?.Invoke(target);
            };
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            Grid.SetColumn(grid.Children[1], 2); Grid.SetColumn(eye, 1); grid.Children.Add(eye);
        }
        var path = (Path)eye.Content;
        var geometry = (Geometry)Resources[tab.PreviewOpen ? "OpenPreviewEye" : "ClosedPreviewEye"];
        if (Equals(eye.Tag, entry) && ReferenceEquals(path.Data, geometry)) return;
        eye.Tag = entry; path.Data = geometry;
        var label = (tab.PreviewOpen ? "显示已打开的预览" : "打开预览") + " · " + System.IO.Path.GetFileName(entry);
        eye.ToolTip = label; AutomationProperties.SetName(eye, label);
    }
    private sealed class ThinkingTitle : StackPanel
    {
        private DispatcherTimer? _timer;
        private bool _running;
        private readonly System.Windows.Shapes.Ellipse _dot = new() { Width = 10, Height = 10 };

        internal ThinkingTitle(TextBlock label)
        {
            Orientation = Orientation.Horizontal;
            _dot.IsHitTestVisible = false;
            _dot.Margin = new Thickness(0, 0, 6, 0);
            Children.Add(_dot);
            Children.Add(label);
            _dot.SetResourceReference(Shape.FillProperty, "ChatThinking");
            Loaded += (_, _) => { SystemParameters.StaticPropertyChanged += SettingsChanged; Update(); };
            Unloaded += (_, _) => { SystemParameters.StaticPropertyChanged -= SettingsChanged; Stop(); };
            IsVisibleChanged += (_, _) => Update();
        }

        private void SettingsChanged(object? sender, System.ComponentModel.PropertyChangedEventArgs e)
        {
            if (string.IsNullOrEmpty(e.PropertyName) || e.PropertyName == nameof(SystemParameters.ClientAreaAnimation))
            { Stop(); Update(); }
        }

        private void Update()
        {
            if (!IsLoaded || !IsVisible) { Stop(); return; }
            if (_running) return;
            _running = true;
            _timer = AiReplyStatus.StartIndicator(_dot, SystemParameters.ClientAreaAnimation);
        }

        private void Stop()
        {
            if (!_running) return;
            AiReplyStatus.StopIndicator(_dot, ref _timer);
            _running = false;
        }
    }

    private Border CreateTab(string path)
    {
        var grid = new Grid(); grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto }); grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var select = new Button { Style = (Style)Resources["TabTitleButton"], Padding = new Thickness(11, 0, 7, 0), Content = new TextBlock { VerticalAlignment = VerticalAlignment.Center }, Tag = path };
        select.Click += (_, _) => Selected?.Invoke(path);
        var close = new Button { Style = (Style)Resources["TabButton"], Width = 20, Height = 20, Margin = new Thickness(0, 0, 7, 0), ToolTip = "关闭标签 (Ctrl+F4)", Focusable = false };
        AutomationProperties.SetName(close, "关闭 " + System.IO.Path.GetFileName(path));
        close.Content = new Path { Width = 12, Height = 12,
            Data = Geometry.Parse("M1,1 L11,11 M11,1 L1,11"),
            Stretch = Stretch.Uniform, StrokeThickness = 1.5, StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round };
        ((Path)close.Content).SetResourceReference(Shape.StrokeProperty, "Ink");
        close.Click += (_, e) => { e.Handled = true; CloseRequested?.Invoke(path, TabCloseScope.This); };
        grid.Children.Add(select);
        Grid.SetColumn(close, 1); grid.Children.Add(close);
        var view = new Border { Child = grid, Background = Brushes.Transparent, Height = 32, CornerRadius = new CornerRadius(16), BorderThickness = new Thickness(1.5), Margin = new Thickness(3, 4, 3, 4), Tag = path };
        var middlePressed = false;
        view.PreviewMouseDown += (_, e) =>
        {
            if (e.ChangedButton == MouseButton.Middle) { middlePressed = true; e.Handled = true; }
        };
        view.PreviewMouseUp += (_, e) =>
        {
            if (e.ChangedButton != MouseButton.Middle) return;
            e.Handled = true;
            if (middlePressed) CloseRequested?.Invoke(path, TabCloseScope.This);
            middlePressed = false;
        };
        view.MouseLeave += (_, _) => middlePressed = false;
        view.PreviewMouseLeftButtonDown += (_, e) =>
        {
            var target = e.OriginalSource as DependencyObject;
            if (IsInside(target, close) || grid.Children.Count == 3 && IsInside(target, grid.Children[2])) return;
            if (e.ClickCount == 2 && TeXeed.Core.TabWorkspace.IsAiConversation(path))
            { EndDrag(); e.Handled = true; RenameRequested?.Invoke(path); return; }
            _dragPath = path; _dragStart = e.GetPosition(this); _dragging = false;
        };
        view.PreviewMouseRightButtonUp += (_, e) => { e.Handled = true; ShowTabMenu(view, path); };
        return view;
    }
    private static bool IsInside(DependencyObject? target, DependencyObject parent)
    {
        while (target is not null) { if (ReferenceEquals(target, parent)) return true; target = target is Visual ? VisualTreeHelper.GetParent(target) : LogicalTreeHelper.GetParent(target); }
        return false;
    }
    private void UpdateChrome()
    {
        foreach (var (path, view) in _views)
        {
            var selected = string.Equals(path, _active, StringComparison.OrdinalIgnoreCase);
            view.BorderBrush = selected ? new LinearGradientBrush(ThemeManager.Brush("SyntaxCommand").Color, ThemeManager.Brush("Accent").Color, 0) : Brushes.Transparent;
        }
        UpdateOverflow();
    }
    private void ShowTabMenu(Border view, string path)
    {
        var position = _tabs.ToList().FindIndex(t => string.Equals(t.Path, path, StringComparison.OrdinalIgnoreCase));
        var menu = new ContextMenu { PlacementTarget = view, Placement = PlacementMode.MousePoint, Padding = new Thickness(4), BorderThickness = new Thickness(1) };
        menu.SetResourceReference(Control.BackgroundProperty, "EditorBackground"); menu.SetResourceReference(Control.ForegroundProperty, "Ink"); menu.SetResourceReference(Control.BorderBrushProperty, "Guide");
        if (TeXeed.Core.TabWorkspace.IsPreview(path) && PreviewExportItem?.Invoke(path) is { } export)
        {
            menu.Items.Add(export);
            menu.Items.Add(new Separator());
        }
        foreach (var (text, scope, enabled) in new[] { ("全部关闭", TabCloseScope.All, true), ("关闭其他标签", TabCloseScope.Others, _tabs.Count > 1), ("关闭左侧标签", TabCloseScope.Left, position > 0), ("关闭右侧标签", TabCloseScope.Right, position < _tabs.Count - 1) })
        {
            var item = new MenuItem { Header = text, IsEnabled = enabled, Tag = scope };
            item.Click += (_, _) => CloseRequested?.Invoke(path, scope); menu.Items.Add(item);
        }
        view.ContextMenu = menu; menu.IsOpen = true;
    }
    public void ScrollBy(double amount) => Scroller.ScrollToHorizontalOffset(Math.Clamp(Scroller.HorizontalOffset + amount, 0, Scroller.ScrollableWidth));
    private void Tabs_Wheel(object sender, MouseWheelEventArgs e) { if (Scroller.ScrollableWidth <= .5) return; e.Handled = true; ScrollBy(-e.Delta); }
    private void Left_Click(object sender, RoutedEventArgs e) => ScrollBy(-Math.Max(80, ActualWidth * .65));
    private void Right_Click(object sender, RoutedEventArgs e) => ScrollBy(Math.Max(80, ActualWidth * .65));
    private void Tabs_Scrolled(object sender, ScrollChangedEventArgs e) => UpdateOverflow();
    private void UpdateOverflow()
    {
        var left = Scroller.HorizontalOffset > .5; var right = Scroller.ScrollableWidth - Scroller.HorizontalOffset > .5;
        LeftButton.Visibility = left ? Visibility.Visible : Visibility.Collapsed;
        RightButton.Visibility = right ? Visibility.Visible : Visibility.Collapsed;
        var fade = Math.Min(.45, 38 / Math.Max(1, Scroller.ActualWidth));
        Scroller.OpacityMask = !left && !right ? null : new LinearGradientBrush(new GradientStopCollection
        {
            new(left ? Colors.Transparent : Colors.Black, 0), new(Colors.Black, left ? fade : 0),
            new(Colors.Black, right ? 1 - fade : 1), new(right ? Colors.Transparent : Colors.Black, 1)
        }, new Point(0, .5), new Point(1, .5));
    }
    private void Reveal(string path)
    {
        if (!_views.TryGetValue(path, out var view)) return;
        UpdateLayout();
        var left = view.TranslatePoint(new Point(), Scroller).X;
        var right = left + view.ActualWidth;
        if (left < (LeftButton.IsVisible ? 30 : 0)) ScrollBy(left - 32);
        else if (right > Scroller.ViewportWidth - (RightButton.IsVisible ? 30 : 0)) ScrollBy(right - Scroller.ViewportWidth + 32);
    }
    private void Drag_Move(object sender, MouseEventArgs e)
    {
        if (_dragPath is null || e.LeftButton != MouseButtonState.Pressed) return;
        var point = e.GetPosition(this);
        if (!_dragging)
        {
            if (Math.Abs(point.X - _dragStart.X) < SystemParameters.MinimumHorizontalDragDistance && Math.Abs(point.Y - _dragStart.Y) < SystemParameters.MinimumVerticalDragDistance) return;
            if (!BeginDrag()) return;
        }
        e.Handled = true;
        _dragPoint = point;
        DockDragMoved?.Invoke(_dragPath, PointToScreen(point));
    }
    private bool BeginDrag()
    {
        _dragging = CaptureMouse();
        if (!_dragging) return false;
        Mouse.UpdateCursor();
        _dragScroll.Start();
        return true;
    }
    private void Drag_Up(object sender, MouseButtonEventArgs e)
    {
        var path = _dragPath; var dragging = _dragging; var screen = PointToScreen(e.GetPosition(this));
        if (dragging) e.Handled = true; EndDrag();
        if (dragging && path is not null) DockDropped?.Invoke(path, screen);
    }
    private void EndDrag()
    {
        _dragScroll.Stop(); _dragPath = null;
        var wasDragging = _dragging; _dragging = false;
        if (IsMouseCaptured) ReleaseMouseCapture();
        if (wasDragging) { Mouse.UpdateCursor(); DragEnded?.Invoke(); }
    }
}
