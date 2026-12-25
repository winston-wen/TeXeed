using System.Globalization;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;

namespace TeXeed.App.Controls;

public sealed class PdfPreviewFooter : Border
{
    private readonly TextBlock _message = new() { TextTrimming = TextTrimming.CharacterEllipsis };
    private readonly TextBlock _total = new();
    private readonly TextBox _page = new()
    {
        Name = "PdfPageNumber", MinWidth = 27, Height = 22, MaxLength = 10,
        Padding = new Thickness(4, 0, 4, 0), Margin = new Thickness(3, 0, 4, 0),
        TextAlignment = TextAlignment.Center, VerticalContentAlignment = VerticalAlignment.Center,
        ToolTip = "输入页码，按 Enter 或离开输入框后跳转"
    };
    private readonly StackPanel _navigation = new() { Orientation = Orientation.Horizontal, Visibility = Visibility.Collapsed };
    private PdfPreview? _preview;
    private string _status = "等待首次编译";
    private bool _edited, _displaying;
    private int _count;

    public PdfPreviewFooter()
    {
        BorderThickness = new Thickness(0, 1, 0, 0);
        SetResourceReference(BackgroundProperty, "SidebarBackground");
        SetResourceReference(BorderBrushProperty, "Line");
        var row = new DockPanel { Margin = new Thickness(12, 0, 12, 0), VerticalAlignment = VerticalAlignment.Center };
        row.SetValue(TextElement.FontSizeProperty, 11d);
        row.SetResourceReference(TextElement.ForegroundProperty, "Muted");
        var prefix = new TextBlock { Text = "第", VerticalAlignment = VerticalAlignment.Center };
        _total.VerticalAlignment = VerticalAlignment.Center;
        _navigation.Children.Add(prefix);
        _navigation.Children.Add(_page);
        _navigation.Children.Add(_total);
        DockPanel.SetDock(_navigation, Dock.Left);
        _message.VerticalAlignment = VerticalAlignment.Center;
        row.Children.Add(_navigation);
        row.Children.Add(_message);
        Child = row;
        RefreshMessage();
        AutomationProperties.SetName(_page, "当前页码");
        _page.TextChanged += (_, _) => { if (!_displaying) _edited = true; };
        _page.GotKeyboardFocus += (_, _) => _page.SelectAll();
        _page.LostKeyboardFocus += (_, _) => Commit();
        _page.PreviewKeyDown += (_, e) =>
        {
            if (e.Key != Key.Enter) return;
            e.Handled = true;
            Commit();
            _page.SelectAll();
        };
    }

    internal string Message
    {
        get => _status;
        set { _status = value; RefreshMessage(); }
    }

    private void RefreshMessage()
    {
        const string hint = "已反色，按 Ctrl+I 还原";
        _message.Text = _preview?.TemporaryInversion == true
            ? _status.Length == 0 ? hint : hint + " · " + _status
            : _status;
        _message.ToolTip = _message.Text.Length == 0 ? null : _message.Text;
        _message.Margin = new Thickness(_message.Text.Length > 0 && _count > 0 ? 10 : 0, 0, 0, 0);
    }

    internal void Bind(PdfPreview preview)
    {
        _preview = preview;
        preview.TemporaryInversionChanged += (_, _) => RefreshMessage();
        preview.PagesChanged += (_, pages) => ShowPages(pages.Page, pages.Count);
        ShowPages(preview.ReportedPages.Page, preview.ReportedPages.Count);
    }

    private void ShowPages(int page, int count)
    {
        if (_count != count)
        {
            _count = count;
            _navigation.Visibility = count == 0 ? Visibility.Collapsed : Visibility.Visible;
            _total.Text = $"/ {count} 页";
            RefreshMessage();
        }
        if (!_edited)
            Display(page);
    }

    private void Display(int page)
    {
        _edited = false;
        _displaying = true;
        _page.Text = page > 0 ? page.ToString(CultureInfo.InvariantCulture) : "";
        _displaying = false;
    }

    private void Commit()
    {
        if (_preview is not { } preview || !_edited) return;
        var value = _page.Text.Trim();
        Display(preview.ReportedPages.Page);
        if (int.TryParse(value, NumberStyles.None, CultureInfo.InvariantCulture, out var requested) &&
            requested >= 1 && requested <= _count)
            preview.GoToPage(requested);
    }
}
