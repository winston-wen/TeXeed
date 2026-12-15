using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Media;

namespace TeXeed.App.Controls;

internal sealed class TableSizeWindow : Window
{
    private readonly TextBox _rows = new() { Width = 64 };
    private readonly TextBox _columns = new() { Width = 64 };
    private readonly UniformGrid _grid = new() { Columns = 6, Rows = 10 };

    internal static (int Rows, int Columns)? Choose(FrameworkElement source, int rows = 0, int columns = 0)
    {
        var window = new TableSizeWindow(rows, columns) { Owner = GetWindow(source) };
        return window.ShowDialog() == true ? (int.Parse(window._rows.Text) + 1, int.Parse(window._columns.Text)) : null;
    }

    private TableSizeWindow(int rows, int columns)
    {
        Title = rows == 0 ? "插入表格" : "调整表格大小";
        SizeToContent = SizeToContent.WidthAndHeight;
        ResizeMode = ResizeMode.NoResize;
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        ShowInTaskbar = false;
        SetResourceReference(BackgroundProperty, "EditorBackground");
        SetResourceReference(ForegroundProperty, "EditorForeground");
        var panel = new StackPanel { Margin = new Thickness(16), MinWidth = 220 };
        var inputs = new StackPanel { Orientation = Orientation.Horizontal };
        Content = panel;
        panel.Children.Add(inputs);
        inputs.Children.Add(new TextBlock { Text = "列 ", VerticalAlignment = VerticalAlignment.Center });
        inputs.Children.Add(_columns);
        inputs.Children.Add(new TextBlock { Text = "  数据行 ", VerticalAlignment = VerticalAlignment.Center });
        inputs.Children.Add(_rows);
        panel.Children.Add(new TextBlock { Text = "另有一行表头", Margin = new Thickness(0, 5, 0, 8) });
        var ok = new Button { IsDefault = true, Content = "确定", Padding = new Thickness(8, 4, 8, 4) };
        panel.Children.Add(_grid);
        for (var i = 0; i < 60; i++)
        {
            var index = i;
            var box = new Border { Height = 19, Margin = new Thickness(1), BorderThickness = new Thickness(1) };
            box.SetResourceReference(Border.BorderBrushProperty, "Guide");
            box.MouseEnter += (_, _) =>
            {
                for (var j = 0; j < 60; j++)
                    _grid.Children[j].SetValue(Border.BackgroundProperty,
                        j / 6 <= index / 6 && j % 6 <= index % 6 ? FindResource("Accent") : Brushes.Transparent);
            };
            box.MouseLeftButtonUp += (_, _) =>
            {
                _rows.Text = (index / 6 + 1).ToString();
                _columns.Text = (index % 6 + 1).ToString();
                Accept();
            };
            _grid.Children.Add(box);
        }
        var message = new TextBlock { Margin = new Thickness(0, 6, 0, 6), TextWrapping = TextWrapping.Wrap, MaxWidth = 215 };
        panel.Children.Add(message);
        var cancel = new Button { IsCancel = true, Content = "取消", Padding = ok.Padding };
        var actions = new UniformGrid { Rows = 1 };
        actions.Children.Add(cancel);
        actions.Children.Add(ok);
        panel.Children.Add(actions);
        void Accept()
        {
            if (!ok.IsEnabled) return;
            DialogResult = true;
        }
        ok.Click += (_, _) => Accept();
        void Refresh()
        {
            int.TryParse(_rows.Text, out var r);
            int.TryParse(_columns.Text, out var c);
            var valid = r > 0 && c > 0 && ((long)r + 1) * c <= 10000;
            ok.IsEnabled = valid;
            message.Text = !valid ? "请输入正整数，最多一万格" :
                r + 1 < rows || c < columns ? "超出新范围的内容将被删除" : "";
            for (var i = 0; i < 60; i++)
                _grid.Children[i].SetValue(Border.BackgroundProperty,
                    i / 6 < r && i % 6 < c ? FindResource("Accent") : Brushes.Transparent);
        }
        _grid.MouseLeave += (_, _) => Refresh();
        void Update(object sender, TextChangedEventArgs e) => Refresh();
        _rows.TextChanged += Update;
        _columns.TextChanged += Update;
        _rows.Text = Math.Max(1, rows == 0 ? 2 : rows - 1).ToString();
        _columns.Text = (columns == 0 ? 3 : columns).ToString();
        Loaded += (_, _) => { _columns.Focus(); _columns.SelectAll(); };
    }
}
