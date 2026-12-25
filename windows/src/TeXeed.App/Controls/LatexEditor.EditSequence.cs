using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Documents;
using ICSharpCode.AvalonEdit;
using ICSharpCode.AvalonEdit.Document;

namespace TeXeed.App.Controls;

// A single space belongs to the following word. A run of spaces stands alone.
// No clock: a pause to think or select an IME candidate is not a new edit.
internal sealed class EditSequence
{
    internal enum Kind { None, Text, Space, Spaces, Back, Delete, Slash, Pair }
    private Kind _last;
    private int _end;
    private object _token = new();
    internal bool Continuing { get; private set; }
    internal bool Active { get; private set; }
    internal int Start { get; private set; }

    internal static Kind Typing(string text) => text switch
    {
        " " => Kind.Space,
        "" => Kind.None,
        _ => text.AsSpan().IndexOfAny('\r', '\n', '\t') >= 0 ? Kind.None : Kind.Text
    };

    internal static Kind DeleteKind(ICommand command) =>
        command == EditingCommands.Backspace ? Kind.Back :
        command == EditingCommands.Delete ? Kind.Delete : Kind.None;

    internal void Break() => _last = Kind.None;

    internal bool Begin(Kind kind, int start, bool selected)
    {
        Start = start;
        Active = true;
        if (kind == Kind.Space && _last is Kind.Space or Kind.Spaces && start == _end && !selected)
            kind = Kind.Spaces;
        Continuing = !selected && start == _end && kind != Kind.None &&
            (kind == _last && kind != Kind.Slash || _last == Kind.Space && kind is Kind.Text or Kind.Spaces ||
             _last == Kind.Slash && kind is Kind.Pair or Kind.Text);
        _last = kind == Kind.Pair ? Kind.None : kind;
        return Continuing;
    }

    internal void End(int end) { _end = end; Active = false; }

    // The slash immediately before a manually typed closer is tentative.
    // Only cancel a single insertion we own, never existing document text.
    internal bool CancelSlash(UndoStack stack, int at)
    {
        if (Active || _last != Kind.Slash || Start + 1 != at || _end != at ||
            !stack.CanUndo || !ReferenceEquals(stack.LastGroupDescriptor, _token)) return false;
        Break();
        stack.Undo();
        stack.ClearRedoStack();
        return true;
    }

    private UndoStack? _open;

    internal void Open(UndoStack stack, Kind kind, int start, bool selected)
    {
        if (Begin(kind, start, selected) && ReferenceEquals(stack.LastGroupDescriptor, _token))
            stack.StartContinuedUndoGroup(_token);
        else
        {
            _token = new object();
            stack.StartUndoGroup(_token);
        }
        _open = stack;
    }

    internal void Close(int end)
    {
        var stack = _open;
        _open = null;
        End(end);
        stack?.EndUndoGroup();
    }

    internal void Track(Control control)
    {
        control.LostKeyboardFocus += (_, _) => Break();
        control.PreviewMouseDown += (_, _) => Break();
        control.PreviewKeyDown += (_, e) =>
        {
            if (e.Key is Key.Left or Key.Right or Key.Up or Key.Down or Key.Home or Key.End or Key.PageUp or
                Key.PageDown or Key.Enter or Key.Tab or Key.Escape ||
                Keyboard.Modifiers.HasFlag(ModifierKeys.Control) && e.Key is Key.Z or Key.Y or Key.V or Key.X or Key.S or Key.A)
                Break();
        };
    }

    // The parent document owns the undo stack for embedded Markdown code.
    // Revision rows instead capture their own immutable snapshots during the edit.
    internal void Attach(TextEditor editor, Func<UndoStack?> history)
    {
        var area = editor.TextArea;
        Track(area);
        area.Caret.PositionChanged += (_, _) => { if (!Active) Break(); };
        area.SelectionChanged += (_, _) => { if (!Active && !area.Selection.IsEmpty) Break(); };
        void StartEdit(Kind kind)
        {
            if (history() is { } stack) Open(stack, kind, editor.SelectionStart, editor.SelectionLength != 0);
            else Begin(kind, editor.SelectionStart, editor.SelectionLength != 0);
        }
        area.TextEntering += (_, e) =>
        {
            if (e.Handled || editor.IsReadOnly || Active) return;
            StartEdit(e.Text == @"\" && editor is LatexEditor && editor.SelectionLength == 0 && !editor.TextArea.OverstrikeMode ? Kind.Slash : Typing(e.Text));
        };
        area.TextEntered += (_, _) => { if (Active) Close(editor.CaretOffset); };

        // Dispatch a deletion through the existing command handlers so protected
        // ranges, whole graphemes and Markdown boundary handling stay intact.
        CommandManager.AddPreviewExecutedHandler(area, (_, e) =>
        {
            if (e.Handled || Active || editor.IsReadOnly || !ReferenceEquals(e.OriginalSource, area)) return;
            var kind = DeleteKind(e.Command);
            if (kind == Kind.None) { Break(); return; }
            e.Handled = true;
            StartEdit(kind);
            try { ((RoutedCommand)e.Command).Execute(e.Parameter, area); }
            finally { Close(editor.CaretOffset); }
        });
    }
}
