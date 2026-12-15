using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;
using Markdig.Extensions.Tables;

namespace TeXeed.App.Controls;

internal sealed partial class MarkdownTableEditor
{
    private readonly Action<string, TableChange> _restructure;
    private TableTools? _tools, _cachedTools;
    private AdornerLayer? _layer;
    private bool _menuOpen;
    private (Cell From, bool Column, Point Point)? _drag;
    private Cell? _destination;

    internal void FocusCell(int row, int column, int? caret = null)
    {
        if ((uint)row >= _layout.Rows.Count || (uint)column >= _layout.Columns.Count) return;
        Activate(_cells[row * _layout.Columns.Count + column]);
        if (caret.HasValue && _sourceEditor is { } input)
            input.Select(Math.Min(caret.Value, input.Text.Length), 0);
    }

    internal void Execute(TableAction action, int target = 0, int width = 0, bool firstColumn = false)
    {
        if (_activeCell is not { } cell) return;
        var result = _layout.Change(action, cell.Row, cell.Column, target, width);
        if (result is not { } change)
        {
            if (_tools != null) _tools.ToolTip = "无法安全调整表格，请检查源码中的分隔符。";
            return;
        }
        if (change.Markdown == Source) return;
        HideTools();
        _restructure(Source, firstColumn ? change with { Column = 0 } : change);
    }

    private void CopyTable() => CopyText(Source);

    private bool CopyText(string text)
    {
        var data = new DataObject(DataFormats.UnicodeText, text);
        var copying = new DataObjectCopyingEventArgs(data, false);
        RaiseEvent(copying);
        if (copying.CommandCancelled) return false;
        try { Clipboard.SetDataObject(copying.DataObject, true); return true; }
        catch (System.Runtime.InteropServices.ExternalException)
        {
            MessageBox.Show("剪贴板暂时不可用，请重试。", "复制表格", MessageBoxButton.OK, MessageBoxImage.Warning);
            return false;
        }
    }

    private void ShowTools(Cell cell)
    {
        if (_tools == null)
        {
            var frame = Parent as ScrollViewer ?? (FrameworkElement)this;
            _layer = AdornerLayer.GetAdornerLayer(frame);
            if (_layer == null) return;
            if (_cachedTools?.AdornedElement == frame)
            {
                _tools = _cachedTools;
                _layer.Add(_tools);
                _tools.Highlight(_layout.Columns[cell.Column]);
                return;
            }
            _cachedTools = _tools = new TableTools(frame);
            _tools.Add("\uE80A", "调整表格大小", _ => ResizeTable());
            _tools.Add("\uE8E4", "左对齐", _ => Execute(TableAction.AlignLeft));
            _tools.Add("\uE8E3", "居中对齐", _ => Execute(TableAction.AlignCenter));
            _tools.Add("\uE8E2", "右对齐", _ => Execute(TableAction.AlignRight));
            _tools.Add("\uE74D", "删除表格", _ => Execute(TableAction.DeleteTable), true);
            _tools.Add("\uE712", "更多表格操作", button =>
            {
                if (_activeCell is { } active) ShowMenu(active, button, false);
            }, true);
            _layer.Add(_tools);
        }
        _tools.Highlight(_layout.Columns[cell.Column]);
    }

    private void HideTools()
    {
        if (_tools != null) _layer?.Remove(_tools);
        _tools = null;
        _layer = null;
    }

    private void ResizeTable()
    {
        _menuOpen = true;
        try
        {
            var size = TableSizeWindow.Choose(this, _layout.Rows.Count, _layout.Columns.Count);
            if (size is { } value) Execute(TableAction.Resize, value.Rows, value.Columns);
        }
        finally
        {
            _menuOpen = false;
            if (_tools != null) _sourceEditor?.Focus();
        }
    }

    private void ShowMenu(Cell cell, FrameworkElement origin, bool pointer)
    {
        if (_menuOpen) return;
        if (_activeCell != cell) Activate(cell);
        var menu = new ContextMenu { PlacementTarget = origin, Placement = pointer ? PlacementMode.MousePoint : PlacementMode.Bottom };
        void Add(string title, Action run, bool enabled = true, string shortcut = "")
        {
            var item = new MenuItem { Header = title, IsEnabled = enabled, InputGestureText = shortcut };
            item.Click += (_, _) => run();
            menu.Items.Add(item);
        }
        var r = cell.Row;
        var c = cell.Column;
        if (pointer && _sourceEditor is { } input)
        {
            Add("剪切", input.Cut, input.SelectionLength > 0);
            Add("复制", input.Copy, input.SelectionLength > 0);
            Add("粘贴", input.Paste);
            menu.Items.Add(new Separator());
        }
        Add("在上方插入行", () => Execute(TableAction.InsertAbove), r > 0);
        Add("在下方插入行", () => Execute(TableAction.InsertBelow), true, "Ctrl+Enter");
        Add("上移行", () => Execute(TableAction.MoveRow, r - 1), r > 1, "Alt+↑");
        Add("下移行", () => Execute(TableAction.MoveRow, r + 1), r > 0 && r + 1 < _layout.Rows.Count, "Alt+↓");
        Add("删除行", () => Execute(TableAction.DeleteRow), r > 0 && _layout.Rows.Count > 2, "Ctrl+Shift+Backspace");
        menu.Items.Add(new Separator());
        Add("在左侧插入列", () => Execute(TableAction.InsertLeft));
        Add("在右侧插入列", () => Execute(TableAction.InsertRight));
        Add("左移列", () => Execute(TableAction.MoveColumn, c - 1), c > 0, "Alt+←");
        Add("右移列", () => Execute(TableAction.MoveColumn, c + 1), c + 1 < _layout.Columns.Count, "Alt+→");
        Add("删除列", () => Execute(TableAction.DeleteColumn), _layout.Columns.Count > 1);
        menu.Items.Add(new Separator());
        Add("默认对齐", () => Execute(TableAction.AlignDefault));
        Add("调整表格大小", ResizeTable);
        Add("复制表格", CopyTable);
        Add("格式化表格源码", () => Execute(TableAction.Format));
        menu.Items.Add(new Separator());
        Add("删除表格", () => Execute(TableAction.DeleteTable));
        _menuOpen = true;
        menu.Closed += (_, _) =>
        {
            _menuOpen = false;
            if (_tools != null && IsVisible) _sourceEditor?.Focus();
        };
        menu.IsOpen = true;
    }

    private static bool? Edge(Cell cell, MouseEventArgs e)
    {
        var p = e.GetPosition(cell.Container);
        if (p.X < 0 || p.Y < 0 || p.X >= cell.Container.ActualWidth || p.Y >= cell.Container.ActualHeight) return null;
        if (cell.Row == 0 && p.Y <= 5) return true;
        if (cell.Column == 0 && cell.Row > 0 && p.X <= 6) return false;
        return null;
    }

    private bool StartDrag(Cell cell, MouseButtonEventArgs e)
    {
        if (Edge(cell, e) is not bool column || !CaptureMouse()) return false;
        _drag = (cell, column, e.GetPosition(this));
        return true;
    }

    private void DragMove(object sender, MouseEventArgs e)
    {
        if (_drag is not { } drag)
        {
            if (_press != null) DragText(e);
            if (e.Handled) return;
            if (e.OriginalSource is Border { Tag: ValueTuple<int, int> position } border)
            {
                if ((uint)position.Item1 >= _layout.Rows.Count || (uint)position.Item2 >= _layout.Columns.Count) return;
                var cell = _cells[position.Item1 * _layout.Columns.Count + position.Item2];
                if (cell.Container != border) return;
                border.Cursor = Edge(cell, e) is bool column ? (column ? Cursors.ScrollWE : Cursors.ScrollNS) : Cursors.IBeam;
            }
            return;
        }
        if (e.LeftButton != MouseButtonState.Pressed || e.RightButton == MouseButtonState.Pressed) { ClearDrag(); return; }
        var point = e.GetPosition(this);
        if ((point - drag.Point).Length < SystemParameters.MinimumHorizontalDragDistance) return;
        var destination = _cells.FirstOrDefault(cell => (drag.Column || cell.Row != 0) &&
            new Rect(cell.Container.TranslatePoint(new Point(), this), cell.Container.RenderSize).Contains(point));
        if (_destination == destination) return;
        ResetDestination();
        _destination = destination;
        foreach (var cell in DragTargets()) cell.Container.SetResourceReference(Border.BackgroundProperty, "TextSelectionBackground");
        e.Handled = true;
    }

    private IEnumerable<Cell> DragTargets() => _destination == null ? [] :
        _cells.Where(c => _drag?.Column == true ? c.Column == _destination.Column : c.Row == _destination.Row);

    private void ResetDestination()
    {
        foreach (var cell in DragTargets()) SetCellAppearance(cell, cell == _activeCell);
        _destination = null;
    }

    private void ClearDrag()
    {
        ResetDestination();
        _drag = null;
        if (IsMouseCaptured) ReleaseMouseCapture();
    }

    private void EndDrag(object sender, MouseButtonEventArgs e)
    {
        if (_drag is not { } drag) return;
        e.Handled = true;
        var target = _destination;
        ClearDrag();
        Activate(drag.From);
        if (target == null) return;
        if (drag.Column) Execute(TableAction.MoveColumn, target.Column);
        else Execute(TableAction.MoveRow, target.Row);
    }

    internal sealed class TableTools : Adorner
    {
        private readonly DockPanel _bar = new() { LastChildFill = false, Height = 26 };
        public TableTools(FrameworkElement frame) : base(frame)
        {
            AddVisualChild(_bar);
            AddLogicalChild(_bar);
            _bar.SetResourceReference(BackgroundProperty, "EditorBackground");
        }
        internal void Add(string glyph, string label, Action<Button> run, bool right = false)
        {
            var button = new Button
            {
                Content = glyph, ToolTip = label, Width = 28, Padding = new Thickness(0), Focusable = false,
                FontSize = 14, FontFamily = new FontFamily("Segoe Fluent Icons, Segoe MDL2 Assets"),
                Background = Brushes.Transparent, BorderThickness = new Thickness(1), BorderBrush = Brushes.Transparent
            };
            button.SetResourceReference(Button.ForegroundProperty, "EditorForeground");
            AutomationProperties.SetName(button, label);
            button.Click += (_, _) => run(button);
            DockPanel.SetDock(button, right ? Dock.Right : Dock.Left);
            _bar.Children.Add(button);
        }

        internal void Highlight(TableColumnAlign? alignment)
        {
            var index = alignment switch { TableColumnAlign.Left => 1, TableColumnAlign.Center => 2, TableColumnAlign.Right => 3, _ => 0 };
            for (var i = 1; i <= 3; i++)
            {
                var button = (Button)_bar.Children[i];
                if (i == index) button.SetResourceReference(Button.BorderBrushProperty, "Accent");
                else button.BorderBrush = Brushes.Transparent;
            }
        }
        protected override int VisualChildrenCount => 1;
        protected override Visual GetVisualChild(int index) => _bar;
        protected override Size MeasureOverride(Size constraint)
        {
            _bar.Measure(new Size(AdornedElement.RenderSize.Width, 26));
            return AdornedElement.RenderSize;
        }
        protected override Size ArrangeOverride(Size size)
        {
            _bar.Arrange(new Rect(0, -26, size.Width, 26));
            return size;
        }
    }
}
