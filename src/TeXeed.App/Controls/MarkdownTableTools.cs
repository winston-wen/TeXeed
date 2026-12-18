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

    internal void FocusCell(int row, int column, int? caret = null) =>
        FocusCell(row, column, caret, 0);

    internal void FocusCell(int row, int column, int? caret, int selectionLength)
    {
        if ((uint)row >= _layout.Rows.Count || (uint)column >= _layout.Columns.Count) return;
        Activate(_cells[row * _layout.Columns.Count + column], caret, selectionLength);
    }

    internal void Execute(TableAction action, int target = 0, int width = 0, bool firstColumn = false)
    {
        if (_activeCell is not { } cell) return;
        ExecuteAt(StructureTarget(cell), action, target, width, firstColumn);
    }

    private Cell StructureTarget(Cell fallback) => _selection is { } range ? _cells[range.First] : fallback;

    private void ExecuteAt(Cell cell, TableAction action, int target = 0, int width = 0, bool firstColumn = false)
    {
        var result = _layout.Change(action, cell.Row, cell.Column, target, width);
        if (result is not { } change)
        {
            if (_tools != null) _tools.ToolTip = "无法安全调整表格，请检查源码中的分隔符。";
            return;
        }
        // The cell's editor includes visual newlines after break tags. Its
        // offsets remain valid because a move preserves the entire field.
        if (action is TableAction.MoveRow or TableAction.MoveColumn &&
            cell == _activeCell && _selection == null && _sourceEditor is { } input)
        {
            change = change with { Caret = input.SelectionStart, SelectionLength = input.SelectionLength };
            if (change.Markdown == Source)
            {
                // Even identical neighbors have distinct destinations.
                FocusCell(change.Row, change.Column, change.Caret, change.SelectionLength);
                return;
            }
        }
        if (change.Markdown == Source) return;
        HideTools();
        _restructure(Source, firstColumn ? change with { Column = 0 } : change);
    }

    internal const string TableFormat = "TeXeed.Markdown.Table.v1";
    internal Action<string, Func<bool>>? CutWholeTable { get; init; }
    internal Action<string, MouseButtonEventArgs>? DragWholeTable { get; init; }

    private void CopyTable() => CopyText(Source, wholeTable: true);

    private void CutTable()
    {
        if (!IsHitTestVisible) return;
        var source = Source;
        CutWholeTable?.Invoke(source, () => CopyText(source, wholeTable: true));
    }

    private bool CopyText(string text, string? html = null, bool wholeTable = false)
    {
        var data = new DataObject(DataFormats.UnicodeText, text);
        // External applications still receive the unmodified Markdown text.
        if (wholeTable) data.SetData(TableFormat, new System.IO.MemoryStream([1]), false);
        if (html != null) data.SetData(DataFormats.Html, html, false);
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
            var move = _tools.Add("\uE7C2", "拖动以移动表格", _ => { });
            move.Cursor = Cursors.SizeAll;
            move.PreviewMouseLeftButtonDown += (_, e) => DragWholeTable?.Invoke(Source, e);
            _tools.Add("\uE8C6", "剪切表格", _ => CutTable());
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

    // Hit-test before opening the source editor. The selection may start
    // in a different cell or at a separator with no selected anchor text.
    private void PositionForMenu(Cell cell, Point point)
    {
        int? position = null;
        var index = Index(cell);
        if (_selection is { } range && index > range.First && index < range.Last) return;
        if (cell == _activeCell && _sourceEditor is { } input)
        {
            var hit = Position(input, TranslatePoint(point, input));
            // WPF can already have collapsed the TextBox selection on mouse-up.
            // The table still holds the original anchor and its direction.
            if (_selection is { } selected)
            {
                if (index == selected.First ? hit >= _rangeAnchor : hit <= _rangeAnchor) return;
            }
            else if (input.SelectionLength > 0 && hit >= input.SelectionStart &&
                     hit <= input.SelectionStart + input.SelectionLength) return;
            ClearRange();
            input.Select(hit, 0);
            return;
        }
        if (cell == _endCell && _endText != null && _selection is { } selection)
        {
            var hit = HitEndpoint(TranslatePoint(point, _endText));
            if (index == selection.Last ? hit <= _rangeEndpoint : hit >= _rangeEndpoint) return;
            position = hit;
        }
        position ??= PreviewOffset(cell, point);
        Activate(cell);
        var editor = _sourceEditor!;
        editor.UpdateLayout();
        var offset = position ?? Position(editor, TranslatePoint(point, editor));
        editor.Select(Math.Min(editor.Text.Length, offset), 0);
    }

    internal LatexEditor? HostEditor { get; init; }
    internal Func<string, int, int>? AnnotationOffset { get; init; }
    private TableMenu? _tableMenu;

    private void ShowMenu(Cell cell, FrameworkElement origin, bool pointer, Point? point = null)
    {
        if (_menuOpen) return;
        if (point.HasValue) PositionForMenu(cell, point.Value);
        else if (_activeCell != cell) Activate(cell);
        (_tableMenu ??= new TableMenu(this)).Open(cell, origin, pointer);
    }

    // The text selection belongs to the anchor editor. Structural commands
    // use the first selected cell in reading order, including reverse drags.
    private sealed class TableMenu
    {
        private readonly MarkdownTableEditor _owner;
        private readonly ContextMenu _menu = new();
        private Cell _target = null!;
        private readonly MenuItem _cut, _copy, _paste, _clear, _insertAbove, _up, _down, _deleteRow;
        private readonly MenuItem _left, _right, _deleteColumn;
        private readonly Separator _textSeparator = new();

        internal TableMenu(MarkdownTableEditor owner)
        {
            _owner = owner;
            MenuItem Add(string title, Action run, string shortcut = "")
            {
                var item = new MenuItem { Header = title, InputGestureText = shortcut };
                item.Click += (_, _) => run();
                _menu.Items.Add(item);
                return item;
            }
            void Change(TableAction action, int target = 0) => owner.ExecuteAt(_target, action, target);
            if (owner.HostEditor?.AddTableAnnotations is { } addAnnotations)
            {
                addAnnotations(_menu, owner);
                _menu.Items.Add(new Separator());
            }
            _cut = Add("剪切", () => ApplicationCommands.Cut.Execute(null, owner._sourceEditor), "Ctrl+X");
            _copy = Add("复制", () => ApplicationCommands.Copy.Execute(null, owner._sourceEditor), "Ctrl+C");
            _paste = Add("粘贴", () => owner._sourceEditor!.Paste(), "Ctrl+V");
            _clear = Add("删除所选内容", () => owner.ReplaceRange(""), "Del");
            _menu.Items.Add(_textSeparator);
            _insertAbove = Add("在上方插入行", () => Change(TableAction.InsertAbove));
            Add("在下方插入行", () => Change(TableAction.InsertBelow), "Ctrl+Enter");
            _up = Add("上移行", () => Change(TableAction.MoveRow, _target.Row - 1), "Alt+↑");
            _down = Add("下移行", () => Change(TableAction.MoveRow, _target.Row + 1), "Alt+↓");
            _deleteRow = Add("删除行", () => Change(TableAction.DeleteRow), "Ctrl+Shift+Backspace");
            _menu.Items.Add(new Separator());
            Add("在左侧插入列", () => Change(TableAction.InsertLeft));
            Add("在右侧插入列", () => Change(TableAction.InsertRight));
            _left = Add("左移列", () => Change(TableAction.MoveColumn, _target.Column - 1), "Alt+←");
            _right = Add("右移列", () => Change(TableAction.MoveColumn, _target.Column + 1), "Alt+→");
            _deleteColumn = Add("删除列", () => Change(TableAction.DeleteColumn));
            _menu.Items.Add(new Separator());
            Add("默认对齐", () => Change(TableAction.AlignDefault));
            Add("调整表格大小", owner.ResizeTable);
            Add("剪切表格", owner.CutTable);
            Add("复制表格", owner.CopyTable);
            Add("格式化表格源码", () => Change(TableAction.Format));
            _menu.Items.Add(new Separator());
            Add("删除表格", () => Change(TableAction.DeleteTable));
            _menu.Closed += (_, _) =>
            {
                owner._menuOpen = false;
                _menu.PlacementTarget = null;
                if (owner._tools != null && owner.IsVisible) owner._sourceEditor?.Focus();
            };
        }

        internal void Open(Cell cell, FrameworkElement origin, bool pointer)
        {
            cell = _owner.StructureTarget(cell);
            _target = cell;
            _deleteRow.Header = _owner._selection != null ? $"删除第 {cell.Row + 1} 行" : "删除行";
            _deleteColumn.Header = _owner._selection != null ? $"删除第 {cell.Column + 1} 列" : "删除列";
            var rows = _owner._layout.Rows.Count;
            var columns = _owner._layout.Columns.Count;
            _insertAbove.IsEnabled = cell.Row > 0;
            _up.IsEnabled = cell.Row > 1;
            _down.IsEnabled = cell.Row > 0 && cell.Row + 1 < rows;
            _deleteRow.IsEnabled = rows > 1;
            _left.IsEnabled = cell.Column > 0;
            _right.IsEnabled = cell.Column + 1 < columns;
            _deleteColumn.IsEnabled = columns > 1;
            _cut.Visibility = _copy.Visibility = _paste.Visibility = _textSeparator.Visibility =
                pointer ? Visibility.Visible : Visibility.Collapsed;
            _cut.IsEnabled = _copy.IsEnabled = _owner._selection != null || _owner._sourceEditor?.SelectionLength > 0;
            _clear.Visibility = pointer && _owner._selection != null ? Visibility.Visible : Visibility.Collapsed;
            _menu.PlacementTarget = origin;
            _menu.Placement = pointer ? PlacementMode.MousePoint : PlacementMode.Bottom;
            _owner._menuOpen = true;
            _menu.IsOpen = true;
        }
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
        if (HostEditor?.IsAiMarking == true || Edge(cell, e) is not bool column || !CaptureMouse()) return false;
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
        internal Button Add(string glyph, string label, Action<Button> run, bool right = false)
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
            return button;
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
