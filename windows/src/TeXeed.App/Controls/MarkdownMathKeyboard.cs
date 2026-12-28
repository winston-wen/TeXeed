using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Threading;

namespace TeXeed.App.Controls;

// Apply the policy only to the focused input, never to its parent window or
// the user's selected keyboard. Keep the original IME's conversion state.
internal sealed class MarkdownMathKeyboard
{
    private readonly Control _input;
    private readonly Func<bool> _inFormula;
    private bool _pending;
    private bool _direct;

    internal MarkdownMathKeyboard(Control input, Func<bool> inFormula)
    {
        _input = input;
        _inFormula = inFormula;
        input.IsKeyboardFocusedChanged += (_, _) => Refresh();
        input.Unloaded += (_, _) => Restore();
        input.Loaded += (_, _) => Refresh();
    }

    internal static void Attach(TextBox cell)
    {
        var keyboard = new MarkdownMathKeyboard(cell, () => !cell.IsReadOnly &&
            MarkdownMathInput.Contains(cell.Text, cell.SelectionStart, cell.SelectionLength));
        cell.SelectionChanged += (_, _) => keyboard.Refresh();
        cell.TextChanged += (_, _) => keyboard.Refresh();
    }

    // Let IME commit, document changes, selection and caret settle together
    // before Windows dispatches the next input event.
    internal void Refresh()
    {
        if (!_input.IsKeyboardFocused) { Restore(); return; }
        if (_pending) return;
        _pending = true;
        _input.Dispatcher.InvokeAsync(() =>
        {
            _pending = false;
            Update();
        }, DispatcherPriority.Normal);
    }

    internal void Update()
    {
        if (!_input.IsKeyboardFocused || !_input.IsLoaded || !_inFormula()) { Restore(); return; }
        if (_direct || !InputMethod.GetIsInputMethodEnabled(_input)) return;
        _direct = true;
        _input.SetCurrentValue(InputMethod.IsInputMethodEnabledProperty, false);
    }

    internal void Restore()
    {
        if (!_direct) return;
        _direct = false;
        _input.SetCurrentValue(InputMethod.IsInputMethodEnabledProperty, true);
    }
}
