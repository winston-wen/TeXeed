using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using ICSharpCode.AvalonEdit;
using ICSharpCode.AvalonEdit.Editing;

namespace TeXeed.App.Controls;

// Only the active input owns a visual. It takes no layout space or pointer events.
internal sealed class EditorFocus : Adorner
{
    private readonly FrameworkElement _input;
    private readonly AdornerLayer _layer;
    private readonly UIElement? _native;
    private readonly Brush? _original;
    private readonly SolidColorBrush _caret = new();
    private DispatcherTimer? _blink;
    private long _start;
    private readonly bool _custom;
    private static readonly DependencyProperty AccentProperty = DependencyProperty.Register(
        "Accent", typeof(SolidColorBrush), typeof(EditorFocus), new FrameworkPropertyMetadata(Brushes.Teal, FrameworkPropertyMetadataOptions.AffectsRender));
    private static bool _registered;

    internal static void Register()
    {
        if (_registered) return;
        _registered = true;
        foreach (var type in new[] { typeof(TextArea), typeof(TextBoxBase), typeof(PasswordBox) })
            EventManager.RegisterClassHandler(type, Keyboard.GotKeyboardFocusEvent,
                new KeyboardFocusChangedEventHandler(Enter), true);
    }

    private static void Enter(object sender, KeyboardFocusChangedEventArgs e)
    {
        if (sender != e.NewFocus || sender is not FrameworkElement input || input is TextBoxBase { IsReadOnly: true }) return;
        FrameworkElement frame = input;
        if (input is TextArea || input.Name == "Composer")
            for (var parent = VisualTreeHelper.GetParent(input); parent != null; parent = VisualTreeHelper.GetParent(parent))
            {
                if (parent is TextEditor editor && editor.TextArea == input)
                {
                    if (editor.IsReadOnly) return;
                    frame = editor;
                    break;
                }
                if (parent is Border { Name: "ComposerBorder" } border) { frame = border; break; }
            }
        // A closing popup may briefly restore focus to a previous editor before
        // a context menu takes capture. Decorate only the settled keyboard target.
        input.Dispatcher.InvokeAsync(() =>
        {
            if (input.IsKeyboardFocused && input.IsLoaded && input.IsVisible &&
                AdornerLayer.GetAdornerLayer(frame) is { } layer &&
                layer.GetAdorners(frame)?.Any(a => a is EditorFocus) != true)
                layer.Add(new EditorFocus(frame, input, layer));
        }, System.Windows.Threading.DispatcherPriority.Loaded);
    }

    private EditorFocus(FrameworkElement frame, FrameworkElement input, AdornerLayer layer) : base(frame)
    {
        _input = input; _layer = layer;
        IsHitTestVisible = false;
        SetResourceReference(AccentProperty, "RevisionCaret");
        input.LostKeyboardFocus += Leave;
        input.Unloaded += Remove;
        if (input is TextArea area && frame is not RevisionLineEditor)
        {
            _native = area.TextView.Layers.OfType<UIElement>().FirstOrDefault(l => l.GetType().Name == "CaretLayer");
            if (_native == null) return;
            _native.Opacity = area.OverstrikeMode ? 1 : 0;
            area.Caret.PositionChanged += Restart;
            area.SelectionChanged += Restart;
            area.TextView.VisualLinesChanged += Reposition;
            area.TextView.ScrollOffsetChanged += Reposition;
        }
        else if (input is TextBoxBase box && box.CaretBrush != Brushes.Transparent)
        {
            _original = box.CaretBrush;
            box.SetCurrentValue(TextBoxBase.CaretBrushProperty, Brushes.Transparent);
            box.SelectionChanged += Restart;
            box.AddHandler(ScrollViewer.ScrollChangedEvent, new ScrollChangedEventHandler(Reposition), true);
        }
        else if (input is PasswordBox password)
        {
            _original = password.CaretBrush;
            password.SetCurrentValue(PasswordBox.CaretBrushProperty, input.TryFindResource("RevisionCaret"));
            return;
        }
        else return;
        _custom = true;
        _blink = new DispatcherTimer(DispatcherPriority.Render, Dispatcher);
        _blink.Tick += Tick;
        Restart(this, EventArgs.Empty);
    }

    private void Reposition(object? sender, EventArgs e) => InvalidateVisual();
    private void Restart(object? sender, EventArgs e)
    {
        _start = Environment.TickCount64;
        _caret.Opacity = 1;
        _blink!.Interval = TimeSpan.FromMilliseconds(250);
        _blink.Start();
        InvalidateVisual();
    }

    private void Tick(object? sender, EventArgs e)
    {
        var elapsed = Environment.TickCount64 - _start;
        _caret.Opacity = elapsed / 250 % 2 == 0 ? 1 : 0;
        _blink!.Interval = TimeSpan.FromMilliseconds(250 - elapsed % 250);
    }

    private void Leave(object sender, KeyboardFocusChangedEventArgs e)
    {
        if (e.OldFocus == _input) Remove(sender, e);
    }

    private void Remove(object sender, RoutedEventArgs e)
    {
        _input.LostKeyboardFocus -= Leave;
        _input.Unloaded -= Remove;
        _blink?.Stop();
        if (_input is TextArea area && _native != null)
        {
            _native.Opacity = 1;
            area.Caret.PositionChanged -= Restart;
            area.SelectionChanged -= Restart;
            area.TextView.VisualLinesChanged -= Reposition;
            area.TextView.ScrollOffsetChanged -= Reposition;
        }
        if (_custom && _input is TextBoxBase box)
        {
            if (box.CaretBrush == Brushes.Transparent) box.SetCurrentValue(TextBoxBase.CaretBrushProperty, _original);
            box.SelectionChanged -= Restart;
            box.RemoveHandler(ScrollViewer.ScrollChangedEvent, new ScrollChangedEventHandler(Reposition));
        }
        if (_input is PasswordBox password) password.SetCurrentValue(PasswordBox.CaretBrushProperty, _original);
        _layer.Remove(this);
    }

    // DragScrollController also probes the visual tree directly, bypassing IsHitTestVisible.
    protected override HitTestResult? HitTestCore(PointHitTestParameters hit) => null;

    protected override void OnRender(DrawingContext dc)
    {
        if (ActualWidth < 4 || ActualHeight < 4 || !_input.IsKeyboardFocused) return;
        // AvalonEdit clips its margins to the scroll viewport. Continue the
        // gutter across the surrounding padding without covering the digits.
        if (AdornedElement is LatexEditor { IsReadOnly: false } source &&
            source.TextArea.LeftMargins.OfType<EditorLineNumbers>().FirstOrDefault() is { IsVisible: true } numbers)
        {
            var offset = numbers.TranslatePoint(new Point(), source);
            var fill = (Brush)source.FindResource("ChatQuestionBackground");
            if (offset.X > 0) dc.DrawRectangle(fill, null, new Rect(0, 0, offset.X, ActualHeight));
            if (offset.Y > 0) dc.DrawRectangle(fill, null, new Rect(offset.X, 0, numbers.ActualWidth + 2, offset.Y));
        }
        var accent = (SolidColorBrush)GetValue(AccentProperty);
        if (!_custom) return;
        Rect caret;
        FrameworkElement relative = _input;
        if (_input is TextArea area)
        {
            if (_native!.Opacity != (area.OverstrikeMode ? 1 : 0)) _native.Opacity = area.OverstrikeMode ? 1 : 0;
            if (area.OverstrikeMode) return;
            var view = area.TextView;
            if (!area.Selection.IsEmpty || !view.VisualLinesValid || view.GetVisualLine(area.Caret.Line) == null) return;
            relative = view;
            caret = area.Caret.CalculateCaretRectangle();
            if (caret.IsEmpty) return;
            caret.Offset(-view.HorizontalOffset, -view.VerticalOffset);
            caret = _native!.RenderTransform.TransformBounds(caret);
        }
        else if (_input is TextBox { SelectionLength: 0 } text)
            caret = text.GetRectFromCharacterIndex(text.CaretIndex);
        else if (_input is RichTextBox rich && rich.Selection.IsEmpty && rich.CaretPosition.HasValidLayout)
            caret = rich.CaretPosition.GetCharacterRect(LogicalDirection.Forward);
        else return;
        if (caret.IsEmpty || caret.Height <= 0) return;
        if (!ReferenceEquals(relative, AdornedElement) && !AdornedElement.IsAncestorOf(relative)) return;
        var origin = relative.TranslatePoint(new Point(), AdornedElement);
        var clip = new Rect(origin, relative.RenderSize);
        if (caret.Right < 0 || caret.Left > relative.ActualWidth + 1) return;
        _caret.Color = accent.Color;
        dc.PushClip(new RectangleGeometry(clip));
        dc.DrawRectangle(_caret, null, new Rect(Math.Clamp(origin.X + caret.X, clip.Left, Math.Max(clip.Left, clip.Right-3)),
            origin.Y + caret.Y, 3, caret.Height));
        dc.Pop();
    }
}
