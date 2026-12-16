using System.Collections.ObjectModel;
using System.ComponentModel;
using System.IO;
using System.Runtime.CompilerServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using TeXeed.Core;

namespace TeXeed.App.Controls;

public partial class DocumentOutline : UserControl
{
    private const int HoldDelayMilliseconds = 400;
    private readonly ObservableCollection<OutlineNode> _roots = [];
    private readonly ObservableCollection<OutlineNode> _displayRoots = [];
    private readonly Dictionary<OutlineNode, bool> _filterFolds = [];
    private string _filter = "";
    public bool JoinFiles { get; set; }
    public static readonly DependencyProperty ShowLevelBadgesProperty = DependencyProperty.Register(nameof(ShowLevelBadges), typeof(bool), typeof(DocumentOutline), new PropertyMetadata(true));
    public bool ShowLevelBadges { get => (bool)GetValue(ShowLevelBadgesProperty); set => SetValue(ShowLevelBadgesProperty, value); }
    public int FilteredItemCount => _nodes.Values.Count(node => node.IsSearchVisible);
    private Dictionary<NodeKey, OutlineNode> _nodes = [];
    private string? _mainPath;
    private readonly Dictionary<string, HashSet<NodeKey>> _documentFolds = new(StringComparer.OrdinalIgnoreCase);

    internal void ResetDocumentFolds()
    {
        _documentFolds.Clear();
        _mainPath = null;
    }

    private (string Path, int FirstLine, int LastLine)? _visibleRange;
    private bool _updating;
    private SourceLocation? _caret;
    private IReadOnlyList<IndexEntry> _todos = [];
    private OutlineNode? _lastClickedNode;
    private bool _beforeSingleClickExpanded;
    private Button? _marqueeButton;
    private MouseButton _marqueeMouseButton;
    private bool _leftHoldStarted;
    private long _holdStartedAt;
    private readonly DispatcherTimer _leftHoldTimer = new() { Interval = TimeSpan.FromMilliseconds(HoldDelayMilliseconds) };
    public event EventHandler<SourceLocation>? NavigateRequested;

    public DocumentOutline()
    {
        InitializeComponent();
        Tree.ItemsSource = _displayRoots;
        _leftHoldTimer.Tick += (_, _) =>
        {
            _leftHoldTimer.Stop();
            if (_marqueeButton is not { } button) return;
            _leftHoldStarted = true;
            FindTitle(button)?.StartMarquee(0);
        };
        Unloaded += (_, _) => StopHeadingMarquee();
    }

    public void SetAllExpanded(bool expanded)
    {
        _updating = true;
        foreach (var node in _nodes.Values) node.IsExpanded = expanded;
        _updating = false;
        RefreshVisibleHeadings();
    }
    public void SetFilter(string query)
    {
        query = query.Trim();
        if (_filter == query) return;
        _filter = query; RefreshFilter(); RefreshVisibleHeadings();
    }
    private void RefreshFilter()
    {
        var updating = _updating; _updating = true;
        if (_filter.Length != 0)
            foreach (var node in _nodes.Values) _filterFolds.TryAdd(node, node.IsExpanded);
        else
        {
            foreach (var (node, expanded) in _filterFolds) node.IsExpanded = expanded;
            _filterFolds.Clear();
        }
        bool Visit(OutlineNode node)
        {
            var children = node.Children.Where(child => Visit(child)).ToList();
            node.IsSearchVisible = _filter.Length == 0 || children.Count > 0
                || node.Title.Contains(_filter, StringComparison.OrdinalIgnoreCase) || node.Entry.Detail.Contains(_filter, StringComparison.OrdinalIgnoreCase);
            Reconcile(node.VisibleChildren, children);
            if (_filter.Length != 0 && children.Count > 0) node.IsExpanded = true;
            return node.IsSearchVisible;
        }
        Reconcile(_displayRoots, _roots.Where(node => Visit(node)).ToList());
        var retained = _nodes.Values.ToHashSet();
        foreach (var node in _filterFolds.Keys.Where(node => !retained.Contains(node)).ToArray()) _filterFolds.Remove(node);
        _updating = updating;
    }

    public void MarkCaret(SourceLocation? caret)
    {
        if (string.Equals(_caret?.Path, caret?.Path, StringComparison.OrdinalIgnoreCase) && _caret?.Line == caret?.Line) return;
        _caret = caret;
        RefreshCaret();
    }

    private OutlineNode? _caretNode;
    private Dictionary<string, OutlineNode[]> _byPath = new(StringComparer.OrdinalIgnoreCase);
    private HashSet<OutlineNode> _highlighted = [];
    private HashSet<OutlineNode> _nextHighlights = [];

    // Rebuild once per outline change. Caret and viewport updates share the
    // visible headings, including the fold and search state of the tree.
    private void RefreshVisibleHeadings()
    {
        var visible = new List<OutlineNode>();
        void Visit(IEnumerable<OutlineNode> nodes)
        {
            foreach (var node in nodes)
            {
                visible.Add(node);
                if (node.IsExpanded) Visit(node.VisibleChildren);
            }
        }
        Visit(_displayRoots);
        _byPath = visible.GroupBy(node => node.Entry.Path, StringComparer.OrdinalIgnoreCase)
            .ToDictionary(group => group.Key, group => group.OrderBy(node => node.Entry.Line).ToArray(), StringComparer.OrdinalIgnoreCase);
        RefreshHighlights();
        RefreshCaret();
        var todoNodes = _todos.Select(todo => Owner(todo.Path, todo.Line)).OfType<OutlineNode>().ToHashSet();
        foreach (var node in _nodes.Values) node.HasTodo = todoNodes.Contains(node);
    }

    private static int FirstAfter(OutlineNode[] headings, int line)
    {
        var low = 0;
        var high = headings.Length;
        while (low < high)
        {
            var mid = low + (high - low) / 2;
            if (headings[mid].Entry.Line <= line) low = mid + 1; else high = mid;
        }
        return low;
    }

    private OutlineNode? Owner(string path, int line)
    {
        if (!_byPath.TryGetValue(path, out var headings)) return null;
        var index = FirstAfter(headings, line) - 1;
        return index < 0 ? null : headings[index];
    }

    private void RefreshCaret()
    {
        var next = _caret is { } caret ? Owner(caret.Path, caret.Line) : null;
        if (_caretNode == next) return;
        if (_caretNode != null) _caretNode.HasCaret = false;
        _caretNode = next;
        if (next != null) next.HasCaret = true;
    }

    public void HighlightViewport((string Path, int FirstLine, int LastLine)? range)
    {
        if (_visibleRange == range) return;
        _visibleRange = range;
        RefreshHighlights();
    }

    private void NodeChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (!_updating && e.PropertyName == nameof(OutlineNode.IsExpanded)) RefreshVisibleHeadings();
    }

    private void RefreshHighlights()
    {
        if (_visibleRange is { } range && _byPath.TryGetValue(range.Path, out var headings))
        {
            // A heading owns its following lines up to the next visible heading.
            var first = Math.Max(0, FirstAfter(headings, range.FirstLine) - 1);
            var end = FirstAfter(headings, range.LastLine);
            for (var i = first; i < end; i++) _nextHighlights.Add(headings[i]);
            for (var i = first; i < end; i++)
                for (var parent = headings[i].OutlineParent; parent != null; parent = parent.OutlineParent)
                    _nextHighlights.Remove(parent);
        }
        foreach (var node in _highlighted)
            if (!_nextHighlights.Contains(node)) node.IsViewportHighlighted = false;
        foreach (var node in _nextHighlights) node.IsViewportHighlighted = true;
        (_highlighted, _nextHighlights) = (_nextHighlights, _highlighted);
        _nextHighlights.Clear();
    }

    public void Update(IReadOnlyList<IndexEntry> entries, string mainPath, IReadOnlyList<IndexEntry>? todos = null)
    {
        _todos = todos ?? [];
        _updating = true;
        foreach (var node in _nodes.Values) node.PropertyChanged -= NodeChanged;
        HashSet<NodeKey>? restore = null;
        if (!string.Equals(mainPath, _mainPath, StringComparison.OrdinalIgnoreCase))
        {
            if (_mainPath != null && !JoinFiles)
            {
                foreach (var (key, node) in _nodes)
                {
                    if (node.IsExpanded || node.Children.Count == 0) continue;
                    if (!_documentFolds.TryGetValue(_mainPath, out var folds))
                        _documentFolds[_mainPath] = folds = [];
                    folds.Add(key);
                }
            }
            _documentFolds.Remove(mainPath, out restore);
            _roots.Clear(); _nodes.Clear(); _filterFolds.Clear(); _mainPath = mainPath;
            // Only realize Markdown headings around the viewport. Keep folds in the node model.
            var virtualize = !JoinFiles && ProjectFile.IsMarkdownPath(mainPath);
            VirtualizingPanel.SetIsVirtualizing(Tree, virtualize);
            ScrollViewer.SetCanContentScroll(Tree, virtualize);
        }
        var next = new Dictionary<NodeKey, OutlineNode>();
        var occurrences = new Dictionary<(string Path, int Level, string Title), int>();
        var planned = entries.Select(entry =>
        {
            var identity = (entry.Path.ToUpperInvariant(), entry.Level, entry.Title);
            occurrences.TryGetValue(identity, out var occurrence);
            occurrences[identity] = occurrence + 1;
            return (Entry: entry, Key: new NodeKey(identity.Item1, entry.Level, entry.Title, occurrence));
        }).ToArray();
        var exactKeys = planned.Select(item => item.Key).ToHashSet();
        var renamedCandidates = _nodes.Where(pair => !exactKeys.Contains(pair.Key)).Select(pair => pair.Value).ToList();
        var roots = new List<OutlineNode>();
        var children = new Dictionary<OutlineNode, List<OutlineNode>>();
        var parents = new Stack<OutlineNode>();
        string? previousFile = null;
        foreach (var (entry, key) in planned)
        {
            // The index lists files separately, not expanded TeX input order. Do not
            // attach the next file's headings to an unrelated previous file's section.
            if (!JoinFiles && !string.Equals(previousFile, entry.Path, StringComparison.OrdinalIgnoreCase)) parents.Clear();
            previousFile = entry.Path;
            // Line numbers deliberately do not identify nodes: editing above a heading
            // must update navigation without resetting its collapsed state.
            if (!_nodes.TryGetValue(key, out var node))
            {
                // Preserve a heading being renamed in place, without taking nodes
                // that still have an exact match elsewhere after an insertion.
                var renamed = renamedCandidates.Where(candidate => candidate.Entry.Line == entry.Line
                    && candidate.Entry.Level == entry.Level && string.Equals(candidate.Entry.Path, entry.Path, StringComparison.OrdinalIgnoreCase)).Take(2).ToArray();
                node = renamed.Length == 1 ? renamed[0] : new OutlineNode();
                renamedCandidates.Remove(node);
            }
            while (parents.TryPeek(out var parent) && parent.Entry.Level >= entry.Level) parents.Pop();
            node.Update(entry, Path.GetDirectoryName(mainPath)!, parents.Count + 1);
            if (restore?.Contains(key) == true) node.IsExpanded = false;
            next.Add(key, node); children[node] = [];
            parents.TryPeek(out var container);
            node.OutlineParent = container;
            if (container != null) children[container].Add(node); else roots.Add(node);
            parents.Push(node);
        }
        foreach (var pair in children) Reconcile(pair.Key.Children, pair.Value);
        Reconcile(_roots, roots);
        _nodes = next;
        RefreshFilter();
        foreach (var node in _nodes.Values) node.PropertyChanged += NodeChanged;
        _updating = false;
        RefreshVisibleHeadings();
    }

    private static void Reconcile(ObservableCollection<OutlineNode> current, List<OutlineNode> desired)
    {
        for (var index = 0; index < desired.Count; index++)
        {
            if (index < current.Count && ReferenceEquals(current[index], desired[index])) continue;
            var previous = current.IndexOf(desired[index]);
            if (previous >= 0) current.Move(previous, index); else current.Insert(index, desired[index]);
        }
        while (current.Count > desired.Count) current.RemoveAt(current.Count - 1);
    }

    private void Heading_Click(object sender, RoutedEventArgs e)
    {
        if (sender is Button { DataContext: OutlineNode node })
        {
            e.Handled = true;
            node.IsSelected = true;
            _lastClickedNode = node;
            _beforeSingleClickExpanded = node.IsExpanded;
            if (node.Children.Count > 0) node.IsExpanded = !node.IsExpanded;
        }
    }

    private void Heading_LeftDown(object sender, MouseButtonEventArgs e)
    {
        if (sender is not Button { DataContext: OutlineNode node } button) return;
        if (e.ClickCount != 2)
        {
            if (BeginHeadingHold(button, MouseButton.Left))
            {
                e.Handled = true;
                button.Focus();
                _leftHoldTimer.Start();
            }
            return;
        }
        e.Handled = true;
        StopHeadingMarquee();
        // Single-click feedback is immediate. Undo the first click's fold when
        // it becomes a double click, so navigation does not alter the hierarchy.
        if (ReferenceEquals(_lastClickedNode, node)) node.IsExpanded = _beforeSingleClickExpanded;
        _lastClickedNode = null;
        node.IsSelected = true;
        Navigate(node);
    }
    private void Heading_LeftUp(object sender, MouseButtonEventArgs e)
    {
        if (!ReferenceEquals(sender, _marqueeButton) || _marqueeMouseButton != MouseButton.Left) return;
        e.Handled = true;
        var button = _marqueeButton!;
        CompleteHeadingLeftHold(button, e.GetPosition(button));
    }
    private void CompleteHeadingLeftHold(Button button, Point releasePosition)
    {
        var click = !_leftHoldStarted && Environment.TickCount64 - _holdStartedAt < HoldDelayMilliseconds
            && new Rect(button.RenderSize).Contains(releasePosition);
        StopHeadingMarquee();
        // We own capture for clipped titles, so a completed hold cannot become
        // a Button.Click when the left button is released.
        if (click) Heading_Click(button, new RoutedEventArgs(Button.ClickEvent));
    }
    private void Heading_RightDown(object sender, MouseButtonEventArgs e)
    {
        if (sender is not Button button) return;
        e.Handled = true;
        if (BeginHeadingHold(button, MouseButton.Right)) FindTitle(button)?.StartMarquee();
    }
    private bool BeginHeadingHold(Button button, MouseButton mouseButton)
    {
        StopHeadingMarquee();
        var title = FindTitle(button);
        if (title is null || !title.IsClipped) return false;
        _marqueeButton = button;
        _marqueeMouseButton = mouseButton;
        _leftHoldStarted = false;
        _holdStartedAt = Environment.TickCount64;
        ToolTipService.SetIsEnabled(button, false);
        ToolTipService.SetIsEnabled(title, false);
        if (button.CaptureMouse()) return true;
        StopHeadingMarquee();
        return false;
    }
    private void Heading_RightUp(object sender, MouseButtonEventArgs e)
    {
        e.Handled = true;
        if (_marqueeMouseButton == MouseButton.Right) StopHeadingMarquee();
    }
    private void Heading_LostCapture(object sender, MouseEventArgs e)
    {
        if (ReferenceEquals(sender, _marqueeButton)) StopHeadingMarquee();
    }
    private void StopHeadingMarquee()
    {
        _leftHoldTimer.Stop();
        var button = _marqueeButton; _marqueeButton = null;
        if (button is null) return;
        if (FindTitle(button) is { } title)
        {
            title.StopMarquee();
            ToolTipService.SetIsEnabled(title, true);
        }
        ToolTipService.SetIsEnabled(button, true);
        if (button.IsMouseCaptured) button.ReleaseMouseCapture();
    }
    private static OutlineTitleViewport? FindTitle(DependencyObject parent)
    {
        if (parent is OutlineTitleViewport title) return title;
        for (var index = 0; index < VisualTreeHelper.GetChildrenCount(parent); index++)
            if (FindTitle(VisualTreeHelper.GetChild(parent, index)) is { } child) return child;
        return null;
    }

    private void Tree_KeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Enter && Tree.SelectedItem is OutlineNode node)
        { Navigate(node); e.Handled = true; }
    }

    private void Navigate(OutlineNode node) => NavigateRequested?.Invoke(this,
        new SourceLocation(node.Entry.Path, node.Entry.Line));
    private readonly record struct NodeKey(string Path, int Level, string Title, int Occurrence);
}

public sealed class OutlineNode : INotifyPropertyChanged
{
    public IndexEntry Entry { get; private set; } = new("", "", 1);
    public string Title => Entry.Title;
    public string Latex => Entry.Latex ?? Entry.Title;
    public bool IsPlainTextTitle => ProjectFile.IsMarkdownPath(Entry.Path);
    public string Tooltip { get; private set; } = "";
    public bool IsRoot { get; private set; }
    public string LevelLabel { get; private set; } = "h1";
    public ObservableCollection<OutlineNode> Children { get; } = [];
    public ObservableCollection<OutlineNode> VisibleChildren { get; } = [];
    internal OutlineNode? OutlineParent { get; set; }
    internal bool IsSearchVisible { get; set; } = true;
    private bool _isExpanded = true, _isSelected, _isViewportHighlighted;
    private bool _hasCaret, _hasTodo;
    public bool HasCaret { get => _hasCaret; internal set { if (_hasCaret != value) { _hasCaret = value; Changed(); } } }
    public bool HasTodo { get => _hasTodo; internal set { if (_hasTodo != value) { _hasTodo = value; Changed(); } } }
    public bool IsViewportHighlighted { get => _isViewportHighlighted; internal set { if (_isViewportHighlighted != value) { _isViewportHighlighted = value; Changed(); } } }
    public bool IsExpanded { get => _isExpanded; set { if (_isExpanded != value) { _isExpanded = value; Changed(); } } }
    public bool IsSelected { get => _isSelected; set { if (_isSelected != value) { _isSelected = value; Changed(); } } }
    public event PropertyChangedEventHandler? PropertyChanged;

    internal void Update(IndexEntry entry, string root, int depth)
    {
        if (Entry != entry)
        {
            Entry = entry;
            Tooltip = $"{entry.Title}\n{Path.GetRelativePath(root, entry.Path)}:{entry.Line}";
            Changed(nameof(Title)); Changed(nameof(Latex)); Changed(nameof(IsPlainTextTitle)); Changed(nameof(Tooltip));
        }
        var isRoot = depth == 1;
        if (IsRoot != isRoot) { IsRoot = isRoot; Changed(nameof(IsRoot)); }
        var label = $"h{(IsPlainTextTitle ? entry.Level : depth)}";
        if (LevelLabel != label) { LevelLabel = label; Changed(nameof(LevelLabel)); }
    }
    private void Changed([CallerMemberName] string? name = null) => PropertyChanged?.Invoke(this, new(name));
}
