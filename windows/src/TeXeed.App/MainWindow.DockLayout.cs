using System.Windows;
using System.Windows.Controls;
using TeXeed.App.Services;
using TeXeed.Core;

namespace TeXeed.App;

public partial class MainWindow
{
    private DockLayoutState? _dockTree;
    private bool _renderedLocalLayout;
    private DockLayoutState? _columnNode;
    private Dictionary<DockLayoutState, Grid> _localSplits = new(ReferenceEqualityComparer.Instance);
    private readonly HashSet<TabSide> _laidOutGroups = [];
    private bool _localLayoutDirty;

    private IEnumerable<TabSide> WorkspaceGroups() => new[] { TabSide.Left, TabSide.Right }.Concat(_workspaceTabs.ExtraGroups);
    private static DockLayoutState Leaf(TabSide side) => new() { Group = side };
    private static DockLayoutState? Join(DockLayoutState? first, DockLayoutState? second, bool rows, double share = .5) =>
        first is null ? second : second is null ? first : new() { First = first, Second = second, Rows = rows, Share = share is > 0 and < 1 ? share : .5 };

    private DockLayoutState? LegacyLayout()
    {
        DockLayoutState? Column(TabSide side)
        {
            var leaf = _workspaceTabs.Has(side) ? Leaf(side) : null;
            if (CornerDock(side) is not { Corner: { } corner } dock) return leaf;
            return IsTopCorner(corner) ? Join(Leaf(dock.Side), leaf, true, PreviewTopShare()) : Join(leaf, Leaf(dock.Side), true, PreviewTopShare());
        }
        var left = Workspace.ColumnDefinitions[2].ActualWidth;
        var right = Workspace.ColumnDefinitions[4].ActualWidth;
        var tree = Join(Column(TabSide.Left), Column(TabSide.Right), false, left / (left + right));
        foreach (var dock in _previewDocks.Where(d => !d.Corner.HasValue))
        {
            var rows = dock.Edge is Dock.Top or Dock.Bottom;
            var total = rows ? dock.Split?.ActualHeight : dock.Split?.ActualWidth;
            var share = total > 4 ? (rows ? dock.Pane.ActualHeight : dock.Pane.ActualWidth) / (total.Value - 4) : dock.Share;
            tree = dock.Edge is Dock.Top or Dock.Left ? Join(Leaf(dock.Side), tree, rows, share) : Join(tree, Leaf(dock.Side), rows, 1 - share);
        }
        return tree;
    }

    private DockLayoutState? CaptureLocalLayout()
    {
        if (_columnNode is not null)
        {
            var left = Workspace.ColumnDefinitions[2].Width.Value;
            var right = Workspace.ColumnDefinitions[4].Width.Value;
            if (left + right > 0) _columnNode.Share = left / (left + right);
        }
        foreach (var (node, grid) in _localSplits)
        {
            var a = node.Rows ? grid.RowDefinitions[0].Height.Value : grid.ColumnDefinitions[0].Width.Value;
            var b = node.Rows ? grid.RowDefinitions[2].Height.Value : grid.ColumnDefinitions[2].Width.Value;
            if (a + b > 0) node.Share = a / (a + b);
        }
        return _dockTree;
    }

    private static DockLayoutState? MapLeaves(DockLayoutState? node, Func<TabSide, DockLayoutState?> map)
    {
        if (node is null) return null;
        if (node.Group is { } side)
        {
            var replacement = map(side);
            return replacement?.Group == side ? node : replacement;
        }
        var first = MapLeaves(node.First, map);
        var second = MapLeaves(node.Second, map);
        return first is not null && second is not null && ReferenceEquals(first, node.First) && ReferenceEquals(second, node.Second)
            ? node : Join(first, second, node.Rows, node.Share);
    }

    private void SplitLocalGroup(string key, TabSide destination, Dock edge, bool wholeWorkspace = false)
    {
        if (_closing || _transitioning || _workspaceTabs.Owner(key) is not { } owner ||
            !wholeWorkspace && owner == destination && _workspaceTabs.Tabs(owner).Count == 1) return;
        var tree = CaptureLocalLayout() ?? LegacyLayout();
        var dock = AddPreviewDock(edge);
        var rows = edge is Dock.Top or Dock.Bottom;
        DockLayoutState? Insert(DockLayoutState? target) => edge is Dock.Left or Dock.Top
            ? Join(Leaf(dock.Side), target, rows) : Join(target, Leaf(dock.Side), rows);
        _dockTree = wholeWorkspace ? Insert(tree) : MapLeaves(tree, side => side == destination ? Insert(Leaf(side)) : Leaf(side));
        _localLayoutDirty = true;
        if (TabWorkspace.IsPreview(key)) _followAwaitingSourceInteraction = true;
        MoveWorkspaceTab(key, dock.Side);
    }

    private static void Detach(FrameworkElement element)
    {
        if (element.Parent is Panel parent) parent.Children.Remove(element);
    }

    private static void Place(FrameworkElement element, Grid parent, int row, int column, int span = 1)
    {
        Grid.SetRow(element, row); Grid.SetColumn(element, column);
        Grid.SetRowSpan(element, 1); Grid.SetColumnSpan(element, span);
        if (element.Parent == parent) return;
        Detach(element);
        parent.Children.Add(element);
    }

    private void ResetLocalLayout()
    {
        if (!_renderedLocalLayout) return;
        _renderedLocalLayout = false;
        _columnNode = _dockTree = null;
        _wasSplit = false;
        Workspace.ColumnDefinitions[2].Width = _splitLeftWidth;
        Workspace.ColumnDefinitions[4].Width = _splitRightWidth;
        Place(EditorPane, Workspace, 0, 2);
        Place(PreviewPane, Workspace, 0, 4);
        foreach (var grid in _localSplits.Values) Detach(grid);
        _localSplits.Clear();
        _laidOutGroups.Clear();
    }

    private void EnsureLocalLayout()
    {
        var left = _workspaceTabs.Has(TabSide.Left);
        var right = _workspaceTabs.Has(TabSide.Right);
        if (!_localLayoutDirty && _renderedLocalLayout && _laidOutGroups.Contains(TabSide.Left) == left &&
            _laidOutGroups.Contains(TabSide.Right) == right && _laidOutGroups.Count == _previewDocks.Count + (left ? 1 : 0) + (right ? 1 : 0)) return;
        CaptureLocalLayout();
        var available = WorkspaceGroups().Where(_workspaceTabs.Has).ToHashSet();
        _dockTree = MapLeaves(_dockTree, side => available.Remove(side) ? Leaf(side) : null);
        foreach (var side in available)
            _dockTree = side == TabSide.Left ? Join(Leaf(side), _dockTree, false) : Join(_dockTree, Leaf(side), false);
        if (_renderedLocalLayout && _previewDocks.Count == 0 &&
            (_dockTree is { Group: TabSide.Left or TabSide.Right } ||
             _dockTree is { Rows: false, First.Group: TabSide.Left, Second.Group: TabSide.Right }))
        {
            if (_dockTree.Group is null)
            {
                _splitLeftWidth = new GridLength(_dockTree.Share, GridUnitType.Star);
                _splitRightWidth = new GridLength(1 - _dockTree.Share, GridUnitType.Star);
            }
            ResetLocalLayout();
            return;
        }
        if (_dockTree is null)
        {
            ResetLocalLayout();
            RebuildPreviewDocks();
            return;
        }

        foreach (var dock in _previewDocks)
        {
            if (dock.RowSplitter is not null) Workspace.Children.Remove(dock.RowSplitter);
            dock.Corner = null;
            dock.Split = null;
            dock.RowSplitter = null;
        }
        if (Workspace.Parent != DockLayoutRoot)
        {
            Detach(Workspace);
            DockLayoutRoot.Children.Clear();
            Place(Workspace, DockLayoutRoot, 0, 0);
        }
        Workspace.RowDefinitions.Clear();
        Grid.SetRowSpan(SidebarHost, 1); Grid.SetRowSpan(SidebarSplitter, 1); Grid.SetRowSpan(PreviewSplitter, 1);
        var previous = _localSplits;
        _localSplits = new(ReferenceEqualityComparer.Instance);
        _laidOutGroups.Clear();
        _columnNode = _dockTree is { Group: null, Rows: false } ? _dockTree : null;
        if (_columnNode is not null)
        {
            // Keep the existing source pane, sidebar and splitter mounted when only the other column changes.
            Workspace.ColumnDefinitions[2].Width = new GridLength(_columnNode.Share, GridUnitType.Star);
            Workspace.ColumnDefinitions[4].Width = new GridLength(1 - _columnNode.Share, GridUnitType.Star);
            ArrangeNode(_columnNode.First!, Workspace, 0, 2, previous);
            ArrangeNode(_columnNode.Second!, Workspace, 0, 4, previous);
        }
        else ArrangeNode(_dockTree, Workspace, 0, 2, previous, span: 3);
        foreach (var unused in previous.Values) Detach(unused);
        _renderedLocalLayout = true;
        _localLayoutDirty = false;
    }

    private void ArrangeNode(DockLayoutState node, Grid parent, int row, int column, Dictionary<DockLayoutState, Grid> previous, int span = 1)
    {
        if (node.Group is { } side)
        {
            Place(GroupPane(side), parent, row, column, span);
            _laidOutGroups.Add(side);
            return;
        }
        if (!previous.Remove(node, out var grid)) grid = SplitGrid(node);
        Place(grid, parent, row, column, span);
        _localSplits.Add(node, grid);
        ArrangeNode(node.First!, grid, 0, 0, previous);
        ArrangeNode(node.Second!, grid, node.Rows ? 2 : 0, node.Rows ? 0 : 2, previous);
    }

    private Grid SplitGrid(DockLayoutState node)
    {
        var grid = new Grid { ClipToBounds = true };
        var divider = new GridSplitter { ResizeDirection = node.Rows ? GridResizeDirection.Rows : GridResizeDirection.Columns,
            ResizeBehavior = GridResizeBehavior.PreviousAndNext, HorizontalAlignment = HorizontalAlignment.Stretch, VerticalAlignment = VerticalAlignment.Stretch };
        divider.SetResourceReference(BackgroundProperty, "Line");
        var a = new GridLength(node.Share, GridUnitType.Star);
        var b = new GridLength(1 - node.Share, GridUnitType.Star);
        if (node.Rows)
        {
            grid.RowDefinitions.Add(new RowDefinition { Height = a, MinHeight = 48 });
            grid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(4) });
            grid.RowDefinitions.Add(new RowDefinition { Height = b, MinHeight = 48 });
            Grid.SetRow(divider, 1);
        }
        else
        {
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = a, MinWidth = 48 });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(4) });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = b, MinWidth = 48 });
            Grid.SetColumn(divider, 1);
        }
        grid.Children.Add(divider);
        return grid;
    }
}
