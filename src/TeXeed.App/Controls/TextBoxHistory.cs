using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;

namespace TeXeed.App.Controls;

// Keep WPF's native undo units (including IME and selection data). Only the
// number of native units in each logical edit is tracked, never a copy of text.
internal sealed class TextBoxHistory
{
    private readonly EditSequence _edits = new();
    private readonly List<int> _undo = [], _redo = [];
    private bool _replaying;
    private readonly TextBoxBase _box;
    private static readonly DependencyProperty State = DependencyProperty.RegisterAttached(
        "State", typeof(TextBoxHistory), typeof(TextBoxHistory));

    internal static void Register()
    {
        EventManager.RegisterClassHandler(typeof(TextBoxBase), UIElement.PreviewTextInputEvent,
            new TextCompositionEventHandler((sender, e) =>
            {
                if (sender is TextBoxBase { IsReadOnly: false } box && e.Text.Length != 0)
                    For(box).Start(EditSequence.Typing(e.Text));
            }));
        EventManager.RegisterClassHandler(typeof(TextBoxBase), CommandManager.PreviewExecutedEvent,
            new ExecutedRoutedEventHandler((sender, e) =>
            {
                if (sender is not TextBoxBase { IsReadOnly: false } box) return;
                var state = For(box);
                if (state._replaying) return;
                var kind = EditSequence.DeleteKind(e.Command);
                if (kind != EditSequence.Kind.None) state.Start(kind);
                else
                {
                    state.Finish();
                    state._edits.Break();
                    if (box.IsUndoEnabled && (e.Command == ApplicationCommands.Undo || e.Command == ApplicationCommands.Redo))
                        state.Replay(e, e.Command == ApplicationCommands.Redo);
                }
            }));
    }

    private static TextBoxHistory For(TextBoxBase box)
    {
        if (box.GetValue(State) is TextBoxHistory state) return state;
        state = new TextBoxHistory(box);
        box.SetValue(State, state);
        return state;
    }

    private TextBoxHistory(TextBoxBase box)
    {
        _box = box;
        _edits.Track(box);
        box.AddHandler(UIElement.TextInputEvent, new TextCompositionEventHandler((_, _) => Finish()), true);
        box.AddHandler(CommandManager.ExecutedEvent, new ExecutedRoutedEventHandler((_, _) => Finish()), true);
        box.TextChanged += Changed;
        box.LostKeyboardFocus += (_, _) => Finish();
    }

    private void Start(EditSequence.Kind kind)
    {
        Finish();
        var selected = _box is TextBox t ? t.SelectionLength != 0 : _box is RichTextBox r && !r.Selection.IsEmpty;
        if (!_edits.Begin(kind, _box is TextBox input ? input.SelectionStart : 0, selected) && _box.IsUndoEnabled)
            _box.LockCurrentUndoUnit();
    }

    private void Finish()
    {
        if (_edits.Active) _edits.End(_box is TextBox t ? t.CaretIndex : 0);
    }

    private void Changed(object sender, TextChangedEventArgs e)
    {
        if (!_box.IsUndoEnabled || _replaying) return;
        if (e.UndoAction == UndoAction.Create)
        {
            _redo.Clear();
            if (_edits.Active && _edits.Continuing && _undo.Count > 0) _undo[^1]++;
            else _undo.Add(1);
            if (_box.UndoLimit > 0 && _undo.Count > _box.UndoLimit) _undo.RemoveAt(0);
        }
        else if (e.UndoAction != UndoAction.Merge)
        {
            // A programmatic Undo(), document load or history reset may bypass
            // routed commands. Defer to native history until the next edit.
            _undo.Clear();
            _redo.Clear();
        }
        if (!_edits.Active) _edits.Break();
    }

    private void Replay(ExecutedRoutedEventArgs e, bool redo)
    {
        var from = redo ? _redo : _undo;
        if (from.Count == 0) return;
        e.Handled = true;
        _replaying = true;
        var count = 0;
        try
        {
            while (count < from[^1] && (redo ? _box.Redo() : _box.Undo())) count++;
            from.RemoveAt(from.Count - 1);
            if (count != 0) (redo ? _undo : _redo).Add(count);
        }
        finally { _replaying = false; }
    }

    // Table inputs mirror their text into the parent document instead of
    // maintaining a second undo stack in the cell.
    internal static bool OpenCell(TextBox box, LatexEditor? editor, EditSequence edits)
    {
        if (editor == null || box.GetValue(State) is not TextBoxHistory state || !state._edits.Active) return false;
        if (!state._edits.Continuing) edits.Break();
        edits.Open(editor.Document.UndoStack, EditSequence.Kind.Text, 0, false);
        return true;
    }
}
