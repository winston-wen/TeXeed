using System.Windows;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;
using ICSharpCode.AvalonEdit;
using ICSharpCode.AvalonEdit.Editing;

namespace TeXeed.App.Controls;

// Extend the focused line-number gutter through the padding. Leave the native caret untouched.
internal sealed class EditorFocus : Adorner
{
    private readonly FrameworkElement _input;
    private readonly AdornerLayer _layer;
    private static bool _registered;

    internal static void Register()
    {
        if (_registered) return;
        _registered = true;
        EventManager.RegisterClassHandler(typeof(TextArea), Keyboard.GotKeyboardFocusEvent,
                new KeyboardFocusChangedEventHandler(Enter), true);
    }

    private static void Enter(object sender, KeyboardFocusChangedEventArgs e)
    {
        if (sender != e.NewFocus || sender is not TextArea input) return;
        DependencyObject? parent = input;
        while (parent != null && parent is not TextEditor) parent = VisualTreeHelper.GetParent(parent);
        if (parent is not LatexEditor { IsReadOnly: false } frame || frame.TextArea != input) return;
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
        input.LostKeyboardFocus += Leave;
        input.Unloaded += Remove;
    }

    private void Leave(object sender, KeyboardFocusChangedEventArgs e)
    {
        if (e.OldFocus == _input) Remove(sender, e);
    }

    private void Remove(object sender, RoutedEventArgs e)
    {
        _input.LostKeyboardFocus -= Leave;
        _input.Unloaded -= Remove;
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
    }
}
