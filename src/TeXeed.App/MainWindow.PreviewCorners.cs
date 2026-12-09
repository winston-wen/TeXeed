using System.Windows;
using System.Windows.Controls;
using TeXeed.Core;

namespace TeXeed.App;

public partial class MainWindow
{
    private enum PreviewCorner { TopLeft, TopRight, BottomLeft, BottomRight }
    private const double MinPreviewCellWidth = 48;
    private double _previewTopShare = .5;
    private bool NeedsBaseWorkspace => _workspaceTabs.Has(TabSide.Left) || _workspaceTabs.Has(TabSide.Right) ||
        _previewDocks.Any(d => d.Corner.HasValue);

    private static TabSide CornerColumn(PreviewCorner corner) =>
        corner is PreviewCorner.TopLeft or PreviewCorner.BottomLeft ? TabSide.Left : TabSide.Right;
    private static bool IsTopCorner(PreviewCorner corner) => corner is PreviewCorner.TopLeft or PreviewCorner.TopRight;
    private PreviewDock? CornerDock(TabSide column) => _previewDocks.FirstOrDefault(d => d.Corner is { } c && CornerColumn(c) == column);

    private double PreviewTopShare()
    {
        var rows = Workspace.RowDefinitions;
        if (rows.Count != 3) return _previewTopShare;
        var top = rows[0].Height.Value;
        return top / (top + rows[2].Height.Value);
    }

    private void LayoutPreviewCorners()
    {
        var rows = Workspace.RowDefinitions;
        var split = _previewDocks.Any(d => d.Corner.HasValue);
        if (!split && rows.Count == 0) return;
        if (split && rows.Count == 0)
        {
            rows.Add(new RowDefinition { Height = new GridLength(_previewTopShare, GridUnitType.Star), MinHeight = 52 });
            rows.Add(new RowDefinition { Height = new GridLength(4) });
            rows.Add(new RowDefinition { Height = new GridLength(1 - _previewTopShare, GridUnitType.Star), MinHeight = 52 });
        }
        else if (!split && rows.Count > 0)
        {
            _previewTopShare = PreviewTopShare();
            rows.Clear();
        }
        var span = split ? 3 : 1;
        Grid.SetRowSpan(SidebarHost, span);
        Grid.SetRowSpan(SidebarSplitter, span);
        Grid.SetRowSpan(PreviewSplitter, span);
        foreach (var side in new[] { TabSide.Left, TabSide.Right })
        {
            var pane = GroupPane(side);
            var dock = CornerDock(side);
            if (dock?.Corner is not { } corner)
            {
                Grid.SetRow(pane, 0);
                Grid.SetRowSpan(pane, span);
                continue;
            }
            var column = side == TabSide.Left ? 2 : 4;
            var row = IsTopCorner(corner) ? 0 : 2;
            Grid.SetRow(pane, 2 - row);
            Grid.SetRowSpan(pane, 1);
            Grid.SetColumn(dock.Pane, column);
            Grid.SetRow(dock.Pane, row);
            Workspace.Children.Add(dock.Pane);
            if (dock.RowSplitter is null)
            {
                var divider = new GridSplitter { ResizeDirection = GridResizeDirection.Rows, ResizeBehavior = GridResizeBehavior.PreviousAndNext,
                    HorizontalAlignment = HorizontalAlignment.Stretch, VerticalAlignment = VerticalAlignment.Stretch };
                divider.SetResourceReference(BackgroundProperty, "Line");
                Grid.SetColumn(divider, column);
                Grid.SetRow(divider, 1);
                Workspace.Children.Add(divider);
                dock.RowSplitter = divider;
            }
        }
    }

    private void DockPreviewInCorner(string key, PreviewCorner corner)
    {
        if (_closing || _transitioning || _workspaceTabs.Owner(key) is not { } owner) return;
        var column = CornerColumn(corner);
        var dock = CornerDock(column);
        var layoutChanged = false;
        if (dock is null)
        {
            dock = AddPreviewDock(IsTopCorner(corner) ? Dock.Top : Dock.Bottom, corner: corner);
            layoutChanged = true;
        }
        else if (dock.Corner != corner && dock.Side == owner && _workspaceTabs.Tabs(owner).Count == 1)
        {
            dock.Corner = corner;
            layoutChanged = true;
        }
        var target = dock.Corner == corner ? dock.Side : column;
        if (!layoutChanged)
        {
            if (owner != target) MoveWorkspaceTab(key, target);
            else SelectWorkspaceTab(target, key);
            return;
        }
        CancelPendingNavigation();
        if (TabWorkspace.IsPreview(_workspaceTabs.FocusedTab ?? "")) _followAwaitingSourceInteraction = true;
        if (owner != target) _workspaceTabs.Move(key, target);
        else _workspaceTabs.Select(target, key);
        RemoveEmptyPreviewDocks(rebuild: false);
        RebuildPreviewDocks();
        RefreshTabs();
        ActivateMovedPreviewIfNeeded(target, key);
    }

    private Rect CornerWorkspaceBounds(string key)
    {
        var area = new Rect(DockDropOverlay.RenderSize);
        // Releasing the last tab of an outer dock frees its space before the grid is arranged.
        for (var i = _previewDocks.Count - 1; i >= 0; i--)
        {
            var dock = _previewDocks[i];
            if (dock.Corner.HasValue) continue;
            var tabs = _workspaceTabs.Tabs(dock.Side);
            if (tabs.Count == 1 && string.Equals(tabs[0], key, StringComparison.OrdinalIgnoreCase)) continue;
            var horizontal = dock.Edge is Dock.Left or Dock.Right;
            var total = horizontal ? dock.Split?.ActualWidth : dock.Split?.ActualHeight;
            var size = horizontal ? dock.Pane.ActualWidth : dock.Pane.ActualHeight;
            var share = total is > 1 && size > 1 ? Math.Clamp(size / total.Value, .1, .9) : dock.Share;
            var remaining = Math.Max(0, (horizontal ? area.Width : area.Height) - 4) * (1 - share);
            area = horizontal
                ? new Rect(dock.Edge == Dock.Left ? area.Right - remaining : area.Left, area.Top, remaining, area.Height)
                : new Rect(area.Left, dock.Edge == Dock.Top ? area.Bottom - remaining : area.Top, area.Width, remaining);
        }
        var sidebar = SidebarColumn.Width.Value + SidebarSplitterColumn.Width.Value;
        return new Rect(area.Left + sidebar, area.Top, Math.Max(0, area.Width - sidebar), area.Height);
    }

    private (PreviewCorner Corner, Rect Bounds)? PreviewCornerTarget(string key, Point point)
    {
        var overlay = new Rect(DockDropOverlay.RenderSize);
        var area = CornerWorkspaceBounds(key);
        if (area.Width < 8 || area.Height < 8) return null;
        var leftShare = _wasSplit ? Workspace.ColumnDefinitions[2].Width.Value : _splitLeftWidth.Value;
        var rightShare = _wasSplit ? Workspace.ColumnDefinitions[4].Width.Value : _splitRightWidth.Value;
        var width = area.Width - 2;
        var leftWidth = width * leftShare / (leftShare + rightShare);
        if (width >= 2 * MinPreviewCellWidth) leftWidth = Math.Clamp(leftWidth, MinPreviewCellWidth, width - MinPreviewCellWidth);
        var height = area.Height - 4;
        var topHeight = height * PreviewTopShare();
        if (height >= 104) topHeight = Math.Clamp(topHeight, 52, height - 52);
        var left = point.X < area.Left + leftWidth + 1;
        var top = point.Y < area.Top + topHeight + 2;
        var corner = (left, top) switch { (true, true) => PreviewCorner.TopLeft, (true, false) => PreviewCorner.BottomLeft,
            (false, true) => PreviewCorner.TopRight, _ => PreviewCorner.BottomRight };
        var bounds = new Rect(left ? area.Left : area.Left + leftWidth + 2, top ? area.Top : area.Top + topHeight + 4,
            left ? leftWidth : width - leftWidth, top ? topHeight : height - topHeight);
        // Four outer corners remain reachable alongside a sidebar or an existing edge dock.
        bool NearCorner(Rect rect) => (Math.Abs(point.X - rect.Left) < 52 || Math.Abs(point.X - rect.Right) < 52) &&
            (Math.Abs(point.Y - rect.Top) < 52 || Math.Abs(point.Y - rect.Bottom) < 52);
        var column = CornerColumn(corner);
        var emptyCell = Workspace.RowDefinitions.Count == 3 && !_workspaceTabs.Has(column) && CornerDock(column)?.Corner != corner;
        return NearCorner(area) || NearCorner(overlay) || emptyCell && bounds.Contains(point) ? (corner, bounds) : null;
    }
}
