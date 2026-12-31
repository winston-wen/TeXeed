using System.Text;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Data;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Shapes;

namespace TeXeed.App.Controls;

public partial class AiPanel
{
    private Button? _bookmarkButton;
    private Canvas _bookmarkOverlay = null!;
    private Border? _bookmarkSurface;
    private TextBox? _bookmarkSearch;
    private ListBox? _userBookmarks;
    private TextBlock? _bookmarkEmpty;
    private ComboBox? _bookmarkOrder;
    private IReadOnlyList<AiBookmarkTarget> _bookmarkItems = [];

    private sealed record BookmarkRow(AiBookmarkTarget Target)
    {
        public string Display => string.IsNullOrWhiteSpace(Target.Description) ? Target.Label : $"{Target.Label}  {Target.Description}";
    }

    private void InitializeBookmarkUi()
    {
        _bookmarkOverlay = new Canvas { ClipToBounds = true };
        Grid.SetRowSpan(_bookmarkOverlay, 4); Panel.SetZIndex(_bookmarkOverlay, 10);
        ChatRoot.Children.Add(_bookmarkOverlay);
        _bookmarkOverlay.SizeChanged += (_, _) => PlaceBookmarkSurface();
        ChatRoot.PreviewMouseDown += (_, e) =>
        {
            if (_bookmarkSurface?.Visibility == Visibility.Visible &&
                !WithinBookmarkElement(e.OriginalSource as DependencyObject, _bookmarkSurface) &&
                (_bookmarkButton is null || !WithinBookmarkElement(e.OriginalSource as DependencyObject, _bookmarkButton))) CloseBookmarkUi();
        };
    }

    internal void ToggleBookmarkUi()
    {
        if (_bookmarkSurface?.Visibility == Visibility.Visible) CloseBookmarkUi();
        else OpenBookmarkUi(focusSearch: true);
    }
    private void OpenBookmarkUi(bool focusSearch)
    {
        EnsureBookmarkSurface();
        _bookmarkItems = GetBookmarks();
        _bookmarkOrder!.SelectedIndex = _book.Active.BookmarkSort == "alphabetical" ? 1 : 0;
        _bookmarkSearch!.Text = ""; RefreshBookmarkLists();
        _bookmarkSurface!.Visibility = Visibility.Visible; PlaceBookmarkSurface();
        if (focusSearch) { _bookmarkSearch.Focus(); _bookmarkSearch.SelectAll(); }
    }
    private void CloseBookmarkUi()
    {
        if (_bookmarkSurface is not null) _bookmarkSurface.Visibility = Visibility.Collapsed;
    }
    private void EnsureBookmarkSurface()
    {
        if (_bookmarkSurface is not null) return;
        var panel = new StackPanel();
        var heading = new TextBlock { Text = "书签", FontSize = 15, Margin = new Thickness(0, 0, 0, 8) };
        heading.SetResourceReference(TextBlock.ForegroundProperty, "Ink"); panel.Children.Add(heading);
        _bookmarkSearch = new TextBox { IsReadOnly = false, ToolTip = "输入书签名称；↑↓ 选择，Tab 补全，Enter 跳转" };
        AutomationProperties.SetName(_bookmarkSearch, "跳转到书签");
        _bookmarkSearch.TextChanged += (_, _) => RefreshBookmarkLists();
        _bookmarkSearch.PreviewKeyDown += BookmarkSearch_KeyDown;
        var searchBox = new Grid { Margin = new Thickness(0, 0, 0, 8) }; searchBox.Children.Add(_bookmarkSearch);
        var hint = new TextBlock { Text = "跳转到书签 · Ctrl+G", FontSize = 12, Margin = new Thickness(9, 0, 4, 0),
            VerticalAlignment = VerticalAlignment.Center, IsHitTestVisible = false };
        hint.SetResourceReference(TextBlock.ForegroundProperty, "Muted");
        var hintStyle = new Style(typeof(TextBlock)); hintStyle.Setters.Add(new Setter(VisibilityProperty, Visibility.Collapsed));
        var empty = new DataTrigger { Binding = new Binding("Text") { Source = _bookmarkSearch }, Value = "" };
        empty.Setters.Add(new Setter(VisibilityProperty, Visibility.Visible)); hintStyle.Triggers.Add(empty); hint.Style = hintStyle;
        searchBox.Children.Add(hint); panel.Children.Add(searchBox);
        var userHeader = new DockPanel { Margin = new Thickness(0, 8, 0, 4), LastChildFill = false };
        _bookmarkOrder = new ComboBox { Width = 120, FontSize = 12, Padding = new Thickness(4, 1, 4, 1), ItemsSource = new[] { "按行文顺序", "按字典序" }, SelectedIndex = 0 };
        AutomationProperties.SetName(_bookmarkOrder, "书签排序");
        _bookmarkOrder.SelectionChanged += (_, _) =>
        {
            var order = _bookmarkOrder.SelectedIndex == 1 ? "alphabetical" : "document";
            if (_book.Active.BookmarkSort != order) { _book.Active.BookmarkSort = order; Dirty(); }
            RefreshBookmarkLists();
        };
        DockPanel.SetDock(_bookmarkOrder, Dock.Right); userHeader.Children.Add(_bookmarkOrder); panel.Children.Add(userHeader);
        _userBookmarks = CreateBookmarkList(true); _userBookmarks.MaxHeight = 118; panel.Children.Add(_userBookmarks);
        _bookmarkEmpty = new TextBlock { Text = "没有匹配的书签", FontSize = 12, Margin = new Thickness(0, 6, 0, 0), Visibility = Visibility.Collapsed };
        _bookmarkEmpty.SetResourceReference(TextBlock.ForegroundProperty, "Muted"); panel.Children.Add(_bookmarkEmpty);
        var scroll = new ScrollViewer { Content = panel, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        _bookmarkSurface = new Border { Child = scroll, Padding = new Thickness(12), CornerRadius = new CornerRadius(10),
            BorderThickness = new Thickness(1), Visibility = Visibility.Collapsed };
        _bookmarkSurface.SetResourceReference(Border.BackgroundProperty, "PanelBackground"); _bookmarkSurface.SetResourceReference(Border.BorderBrushProperty, "Guide");
        _bookmarkSurface.PreviewKeyDown += (_, e) => { if (e.Key == Key.Escape) { CloseBookmarkUi(); Composer.Focus(); e.Handled = true; } };
        _bookmarkOverlay.Children.Add(_bookmarkSurface);
    }
    private ListBox CreateBookmarkList(bool user)
    {
        var list = new ListBox { BorderThickness = new Thickness(0), Background = Brushes.Transparent, HorizontalContentAlignment = HorizontalAlignment.Stretch };
        ScrollViewer.SetHorizontalScrollBarVisibility(list, ScrollBarVisibility.Disabled);
        ScrollViewer.SetVerticalScrollBarVisibility(list, ScrollBarVisibility.Auto);
        VirtualizingPanel.SetIsVirtualizing(list, true); VirtualizingPanel.SetVirtualizationMode(list, VirtualizationMode.Recycling);
        AutomationProperties.SetName(list, user ? "用户标签" : "默认书签");
        var template = new DataTemplate(typeof(BookmarkRow)); var row = new FrameworkElementFactory(typeof(DockPanel));
        if (user)
        {
            var remove = new FrameworkElementFactory(typeof(Button)); remove.SetValue(ContentControl.ContentProperty, "×");
            remove.SetValue(FrameworkElement.ToolTipProperty, "删除标签"); remove.SetValue(Control.PaddingProperty, new Thickness(5, 0, 5, 0));
            remove.SetValue(Control.BorderThicknessProperty, new Thickness(0)); remove.SetValue(DockPanel.DockProperty, Dock.Right);
            remove.SetBinding(FrameworkElement.TagProperty, new Binding("Target")); remove.AddHandler(ButtonBase.ClickEvent, new RoutedEventHandler(RemoveBookmark_Click)); row.AppendChild(remove);
        }
        var text = new FrameworkElementFactory(typeof(TextBlock)); text.SetBinding(TextBlock.TextProperty, new Binding("Display"));
        text.SetValue(TextBlock.TextTrimmingProperty, TextTrimming.CharacterEllipsis); text.SetValue(TextBlock.VerticalAlignmentProperty, VerticalAlignment.Center);
        text.SetValue(FrameworkElement.MarginProperty, new Thickness(2, 3, 2, 3)); row.AppendChild(text); template.VisualTree = row; list.ItemTemplate = template;
        list.PreviewMouseLeftButtonUp += async (_, e) =>
        {
            if (FindBookmarkButton(e.OriginalSource as DependencyObject)) return;
            var item = ItemsControl.ContainerFromElement(list, e.OriginalSource as DependencyObject) as ListBoxItem;
            if (item?.DataContext is BookmarkRow selected) { e.Handled = true; await GoBookmarkAsync(selected.Target); }
        };
        list.PreviewKeyDown += async (_, e) => { if (e.Key == Key.Enter && list.SelectedItem is BookmarkRow selected) { e.Handled = true; await GoBookmarkAsync(selected.Target); } };
        return list;
    }
    private static bool FindBookmarkButton(DependencyObject? element)
    {
        for (var p = element; p is not null; p = p is Visual or System.Windows.Media.Media3D.Visual3D ? VisualTreeHelper.GetParent(p) : LogicalTreeHelper.GetParent(p))
            if (p is Button) return true;
        return false;
    }
    private static bool WithinBookmarkElement(DependencyObject? element, DependencyObject ancestor)
    {
        for (var p = element; p is not null; p = p is Visual or System.Windows.Media.Media3D.Visual3D ? VisualTreeHelper.GetParent(p) : LogicalTreeHelper.GetParent(p))
            if (ReferenceEquals(p, ancestor)) return true;
        return false;
    }
    private void RemoveBookmark_Click(object sender, RoutedEventArgs e)
    {
        e.Handled = true;
        if (sender is Button { Tag: AiBookmarkTarget target } && RemoveBookmark(target))
        { _bookmarkItems = GetBookmarks(); RefreshBookmarkLists(); }
    }
    private void RefreshBookmarkLists()
    {
        if (_userBookmarks is null || _bookmarkSearch is null) return;
        var query = _bookmarkSearch.Text.Trim();
        var numberQuery = query;
        var bracketed = query.Length > 1 && query[0] == '[' && char.IsDigit(query[1]);
        if (bracketed)
            numberQuery = query[1..].TrimEnd(']');
        var numbered = numberQuery.Length > 0 && char.IsDigit(numberQuery[0]);
        var matches = _bookmarkItems.Where(b => query.Length == 0 || (numbered ? b.Label.StartsWith(numberQuery, StringComparison.CurrentCultureIgnoreCase) : b.Label.Contains(query, StringComparison.CurrentCultureIgnoreCase)) || bracketed && b.Kind == AiBookmarkKind.User && b.Label.Contains(query, StringComparison.CurrentCultureIgnoreCase) || b.Description.Contains(query, StringComparison.CurrentCultureIgnoreCase)).ToArray();
        var users = matches.Where(b => b.Kind == AiBookmarkKind.User);
        if (_bookmarkOrder?.SelectedIndex == 1) users = users.OrderBy(b => b.Label, StringComparer.CurrentCultureIgnoreCase).ThenBy(b => b.TurnIndex).ThenBy(b => b.SegmentIndex).ThenBy(b => b.Position);
        var userRows = users.Select(b => new BookmarkRow(b)).ToArray();
        _userBookmarks.ItemsSource = userRows;
        _userBookmarks.Visibility = userRows.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        if (_bookmarkEmpty is not null) _bookmarkEmpty.Visibility = userRows.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        PlaceBookmarkSurface();
    }
    private void PlaceBookmarkSurface()
    {
        if (_bookmarkSurface is null || _bookmarkSurface.Visibility != Visibility.Visible || _bookmarkOverlay.ActualWidth <= 0) return;
        _bookmarkSurface.Width = Math.Max(0, Math.Min(360, _bookmarkOverlay.ActualWidth - 8));
        _bookmarkSurface.MaxHeight = Math.Max(0, _bookmarkOverlay.ActualHeight - 8);
        _bookmarkSurface.Measure(new Size(_bookmarkSurface.Width, _bookmarkSurface.MaxHeight));
        Canvas.SetRight(_bookmarkSurface, 4);
        Canvas.SetTop(_bookmarkSurface, 4);
    }
    private async void BookmarkSearch_KeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key is Key.Down or Key.Up)
        {
            var lists = new[] { _userBookmarks! }.Where(l => l.Items.Count > 0).ToArray();
            var count = lists.Sum(l => l.Items.Count); if (count == 0) return;
            var index = -1; var offset = 0;
            foreach (var list in lists) { if (list.SelectedIndex >= 0) index = offset + list.SelectedIndex; offset += list.Items.Count; }
            index = index < 0 ? (e.Key == Key.Down ? 0 : count - 1) : Math.Clamp(index + (e.Key == Key.Down ? 1 : -1), 0, count - 1);
            var chosen = lists[0];
            foreach (var list in lists) { list.SelectedIndex = -1; if (index >= list.Items.Count) { index -= list.Items.Count; continue; } chosen = list; break; }
            chosen.SelectedIndex = index;
            chosen.ScrollIntoView(chosen.SelectedItem); e.Handled = true;
        }
        else if (e.Key == Key.Tab || e.Key == Key.Enter)
        {
            var row = _userBookmarks!.SelectedItem as BookmarkRow ?? _userBookmarks.Items.Cast<BookmarkRow>().FirstOrDefault();
            if (row is null) return;
            e.Handled = true;
            if (e.Key == Key.Tab) { _bookmarkSearch!.Text = row.Target.Label; _bookmarkSearch.CaretIndex = _bookmarkSearch.Text.Length; }
            else await GoBookmarkAsync(row.Target);
        }
    }
    private async Task GoBookmarkAsync(AiBookmarkTarget target)
    {
        CloseBookmarkUi();
        if (!await NavigateBookmarkAsync(target)) StatusText.Text = "未能定位书签，原内容可能已变化。";
    }

    private void RequestBookmarkLabel(AiBookmarkSelection selection)
    {
        var selected = selection.Anchor.Quote.Trim();
        var dialog = new Window { Title = "添加标签", Owner = Window.GetWindow(this), Width = 380, SizeToContent = SizeToContent.Height,
            WindowStartupLocation = WindowStartupLocation.CenterOwner, ResizeMode = ResizeMode.NoResize, ShowInTaskbar = false };
        var content = new StackPanel { Margin = new Thickness(18) };
        content.Children.Add(new TextBlock { Text = "标签名称", Margin = new Thickness(0, 0, 0, 8) });
        var input = new TextBox { IsReadOnly = false, Text = string.Concat(selected.EnumerateRunes().Take(40)), MaxLength = 120 };
        AutomationProperties.SetName(input, "标签名称"); content.Children.Add(input);
        var actions = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 12, 0, 0) };
        var cancel = new Button { Content = "取消", IsCancel = true, Padding = new Thickness(14, 4, 14, 4), Margin = new Thickness(0, 0, 8, 0) };
        var add = new Button { Content = "添加", IsDefault = true, Padding = new Thickness(14, 4, 14, 4) };
        add.Click += (_, _) => { if (!string.IsNullOrWhiteSpace(input.Text)) dialog.DialogResult = true; };
        actions.Children.Add(cancel); actions.Children.Add(add); content.Children.Add(actions); dialog.Content = content;
        dialog.Loaded += (_, _) => { input.Focus(); input.SelectAll(); };
        if (dialog.ShowDialog() == true && !AddBookmarkFromSelection(selection, input.Text.Trim())) StatusText.Text = "无法添加标签，请重新选择文字。";
    }
}
