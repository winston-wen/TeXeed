using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;

namespace TeXeed.App.Controls;

public partial class AiPanel
{
    private void MessagesScroll_Wheel(object sender, MouseWheelEventArgs e)
        => RouteMessagesWheel(e, Keyboard.Modifiers);

    internal void RouteMessagesWheel(MouseWheelEventArgs e, ModifierKeys modifiers)
    {
        if (modifiers.HasFlag(ModifierKeys.Control) || modifiers.HasFlag(ModifierKeys.Alt)) { CancelLayoutAnchor(); return; }
        var horizontal = modifiers.HasFlag(ModifierKeys.Shift);
        MessagesScroll.CancelFocusReveal();
        CancelReadingRestore();
        // Tunnel before RichTextBox/TextBox and horizontal-only formula scrollers
        // consume the wheel. A vertically scrollable activity keeps its own scroll;
        // at its edge the gesture continues through the enclosing conversation.
        for (DependencyObject? item = e.OriginalSource as DependencyObject; item is not null; item = ScrollParent(item))
        {
            if (item is System.Windows.Controls.Primitives.TextBoxBase box &&
                box.Template?.FindName("PART_ContentHost", box) is ScrollViewer content &&
                ScrollNestedWithLayoutAnchor(content, e.Delta, horizontal)) { e.Handled = true; return; }
            if (item is ScrollViewer scroll)
            {
                var handled = !horizontal && ReferenceEquals(scroll, MessagesScroll)
                    ? MessagesScroll.ScrollHistoryWheel(e.Delta, _layoutAnchorPending ? TrackLayoutAnchorWheel : null)
                    : ScrollNestedWithLayoutAnchor(scroll, e.Delta, horizontal);
                if (handled) { e.Handled = true; return; }
            }
            if (ReferenceEquals(item, MessagesScroll)) break;
        }
    }

    private void CancelReadingRestore()
    {
        _pendingAnswerStart = null;
        _restoreWhenVisible = false;
        _readingRestoreVersion++;
        _restoringReading = false;
    }

    private void NavigationMouseDown(object sender, MouseButtonEventArgs e)
    {
        CancelLayoutAnchor();
        MessagesScroll.CancelFocusReveal();
        for (var item = e.OriginalSource as DependencyObject; item is not null; item = ScrollParent(item))
        {
            if (!ReferenceEquals(item, MessagesScroll)) continue;
            CancelReadingRestore();
            break;
        }
    }

    private void NavigationKeyDown(object sender, KeyEventArgs e)
    {
        CancelLayoutAnchor();
        MessagesScroll.CancelFocusReveal();
        if (e.Key == Key.Tab && (Keyboard.Modifiers & ~ModifierKeys.Shift) == ModifierKeys.None)
        {
            CancelReadingRestore();
            MessagesScroll.QueueFocusReveal();
            return;
        }
        if (e.Key is Key.Left or Key.Right or Key.Up or Key.Down or Key.PageUp or Key.PageDown or Key.Home or Key.End)
        {
            for (var item = e.OriginalSource as DependencyObject; item is not null; item = ScrollParent(item))
            {
                if (item is not (MarkdownView or TextBox or System.Windows.Controls.Primitives.ToggleButton)) continue;
                if (!MessagesScroll.IsAncestorOf(item)) break;
                CancelReadingRestore();
                if (item is not TextBox { AcceptsReturn: true }) MessagesScroll.QueueFocusReveal();
                return;
            }
        }
        if (e.Key is not (Key.Up or Key.Down or Key.PageUp or Key.PageDown or Key.Home or Key.End or Key.Space)) return;
        for (var item = e.OriginalSource as DependencyObject; item is not null; item = ScrollParent(item))
            if (item is System.Windows.Controls.Primitives.TextBoxBase { IsReadOnly: false } or PasswordBox or ComboBox or System.Windows.Controls.Primitives.ButtonBase) return;
        CancelReadingRestore();
    }

    private void NavigationTextInput(object sender, TextCompositionEventArgs e)
    {
        if (Keyboard.FocusedElement is TextBox { IsReadOnly: false, AcceptsReturn: false } box && MessagesScroll.IsAncestorOf(box))
            MessagesScroll.QueueFocusReveal(box);
    }

    private void NavigationCommand(object sender, ExecutedRoutedEventArgs e)
    {
        if ((e.Command is RoutedCommand { OwnerType: var owner } && owner == typeof(EditingCommands) ||
            e.Command == ApplicationCommands.Paste || e.Command == ApplicationCommands.Cut ||
            e.Command == ApplicationCommands.Undo || e.Command == ApplicationCommands.Redo) &&
            Keyboard.FocusedElement is TextBox { IsReadOnly: false, AcceptsReturn: false } box && MessagesScroll.IsAncestorOf(box))
            MessagesScroll.QueueFocusReveal(box);
    }

    private void NavigationTouchMove(object? sender, TouchEventArgs e)
    {
        MessagesScroll.CancelFocusReveal();
        CancelLayoutAnchor();
        CancelReadingRestore();
    }
    internal static bool ScrollWheel(ScrollViewer scroll, int delta, bool horizontal, Action<double, double>? beforeScroll = null, double? pendingOffset = null)
    {
        var extent = horizontal ? scroll.ScrollableWidth : scroll.ScrollableHeight;
        var offset = pendingOffset ?? (horizontal ? scroll.HorizontalOffset : scroll.VerticalOffset);
        if (delta == 0 || extent <= 0 || (delta > 0 ? offset <= 0 : offset >= extent)) return false;
        var lines = SystemParameters.WheelScrollLines;
        if (lines == 0) return true;
        var step = lines < 0 ? (horizontal ? scroll.ViewportWidth : scroll.ViewportHeight) : lines * 16d;
        var next = Math.Clamp(offset - delta / 120d * step, 0, extent);
        beforeScroll?.Invoke(offset, next);
        if (horizontal) scroll.ScrollToHorizontalOffset(next); else scroll.ScrollToVerticalOffset(next);
        return true;
    }
    private static DependencyObject? ScrollParent(DependencyObject value) => value switch
    {
        Visual or System.Windows.Media.Media3D.Visual3D => VisualTreeHelper.GetParent(value),
        FrameworkContentElement content => content.Parent,
        ContentElement content => ContentOperations.GetParent(content),
        _ => LogicalTreeHelper.GetParent(value)
    };
}
