using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using ICSharpCode.AvalonEdit.Document;
using ICSharpCode.AvalonEdit.Indentation.CSharp;

namespace TeXeed.App.Controls;

internal sealed partial class MarkdownCodeEditor
{
    // Exclude the separator immediately before the closing fence. All
    // whitespace inside the body, including explicit blank lines, is data.
    private (int Start, int Length) ContentRange()
    {
        var doc = Body.Document;
        if (doc.LineCount < 3) return (doc.GetLineByNumber(1).EndOffset, 0);
        var start = doc.GetLineByNumber(2).Offset;
        return (start, doc.GetLineByNumber(doc.LineCount - 1).EndOffset - start);
    }

    private void SelectContent()
    {
        var (start, length) = ContentRange();
        Body.Select(start, length);
    }

    private void CopyContent()
    {
        var (start, length) = ContentRange();
        if (length == 0) return;
        var data = new DataObject(DataFormats.UnicodeText, Body.Document.GetText(start, length));
        var copying = new DataObjectCopyingEventArgs(data, false);
        Body.RaiseEvent(copying);
        if (!copying.CommandCancelled) Clipboard.SetDataObject(copying.DataObject, true);
    }

    private ContextMenu? _menu;
    private Action? _refreshMenu;

    internal void OpenCodeMenu(LatexEditor editor, bool pointer, Action<ContextMenu> addAnnotations, Action clipboardBusy)
    {
        if (Body.ContextMenu?.IsOpen == true) return;
        var area = Body.TextArea;
        area.Focus();
        if (_menu == null) CreateCodeMenu(editor, addAnnotations, clipboardBusy);
        _refreshMenu!();
        var menu = _menu!;
        menu.Placement = pointer ? PlacementMode.MousePoint : PlacementMode.RelativePoint;
        menu.PlacementRectangle = area.Caret.CalculateCaretRectangle();
        Body.ContextMenu = menu;
        menu.IsOpen = true;
    }

    private void CreateCodeMenu(LatexEditor editor, Action<ContextMenu> addAnnotations, Action clipboardBusy)
    {
        var menu = _menu = new ContextMenu { PlacementTarget = Body.TextArea };
        menu.Closed += (_, _) => Body.ContextMenu = null;
        var version = editor.Document.Version;
        var anchor = Anchor;
        var updates = new List<Action>();
        void Add(string label, Action action, Func<bool>? enabled = null, string shortcut = "")
        {
            var item = new MenuItem { Header = label, InputGestureText = shortcut };
            if (enabled != null) updates.Add(() => item.IsEnabled = enabled());
            item.Click += (_, _) =>
            {
                if (!IsLoaded || anchor != Anchor || anchor.IsDeleted || version != editor.Document.Version) return;
                try { action(); }
                catch (Exception ex) when (ex is System.Runtime.InteropServices.ExternalException or UnauthorizedAccessException)
                { clipboardBusy(); }
            };
            menu.Items.Add(item);
        }
        bool writable = false, selected = false, hasContent = false, safe = false, overlaps = false;
        var supportsIndent = _token?.ToLowerInvariant() is "c" or "cpp" or "c++" or "cs" or "c#" or "csharp" or "java" or
            "js" or "javascript" or "ts" or "typescript";
        _refreshMenu = () =>
        {
            anchor = Anchor;
            version = editor.Document.Version;
            writable = !Body.IsReadOnly && !editor.IsReadOnly;
            selected = Body.SelectionLength > 0;
            var (start, length) = ContentRange();
            hasContent = length > 0;
            // Leading spaces can be data inside a multiline string.
            safe = supportsIndent && writable && hasContent && !MayContainMultilineString(Body.Document.GetText(start, length));
            overlaps = selected && Body.SelectionStart < start + length && Body.SelectionStart + Body.SelectionLength > start;
            foreach (var update in updates) update();
        };
        addAnnotations(menu);
        menu.Items.Add(new Separator());
        Add("撤销", () => _undo(false), () => writable && editor.Document.UndoStack.CanUndo, "Ctrl+Z");
        Add("重做", () => _undo(true), () => writable && editor.Document.UndoStack.CanRedo, "Ctrl+Y");
        menu.Items.Add(new Separator());
        Add("剪切", Body.Cut, () => selected && writable, "Ctrl+X");
        Add("复制", Body.Copy, () => selected, "Ctrl+C");
        Add("粘贴", Body.Paste, () => writable, "Ctrl+V");
        Add("全选", SelectContent, () => hasContent, "Ctrl+A");
        Add("全选（含定界符）", Body.SelectAll);
        menu.Items.Add(new Separator());
        Add("复制代码块内容", CopyContent, () => hasContent);
        if (supportsIndent)
        {
            Add("为选中内容调整缩进", () => IndentCode(true), () => safe && overlaps);
            Add("为整个代码块调整缩进", () => IndentCode(false), () => safe);
        }
    }

    private static bool MayContainMultilineString(string text) =>
        text.Contains('`') || text.Contains("\"\"\"") || text.Contains("@\"") || text.Contains("@$\"") ||
        text.Contains("R\"") || text.Contains("\\\n") || text.Contains("\\\r");

    private void IndentCode(bool selectionOnly)
    {
        var (start, length) = ContentRange();
        var from = selectionOnly ? Math.Max(start, Body.SelectionStart) : start;
        var to = selectionOnly ? Math.Min(start + length, Body.SelectionStart + Body.SelectionLength) : start + length;
        if (Body.IsReadOnly || from >= to) return;
        // Give the indenter the preceding lines for context without exposing
        // the delimiters. Commit all affected lines as one document change.
        var document = Body.Document;
        var first = document.GetLineByOffset(from);
        var last = document.GetLineByOffset(to - 1);
        var scratch = new TextDocument(document.GetText(start, length));
        var strategy = new CSharpIndentationStrategy { IndentationString = new string(' ', Body.Options.IndentationSize) };
        strategy.IndentLines(scratch, first.LineNumber - 1, last.LineNumber - 1);
        var firstNumber = first.LineNumber;
        var lastNumber = last.LineNumber;
        var offset = first.Offset;
        var count = last.EndOffset - offset;
        var replacement = new System.Text.StringBuilder(count);
        var selection = Body.SelectionStart;
        var selectionEnd = selection + Body.SelectionLength;
        var backward = Body.CaretOffset == selection;
        var newStart = selection;
        var newEnd = selectionEnd;

        // Only accept leading whitespace from the formatter. Map both
        // endpoints through each change, preserving partial-line selections.
        for (var i = firstNumber; i <= lastNumber; i++)
        {
            var line = document.GetLineByNumber(i);
            var formatted = scratch.GetLineByNumber(i - 1);
            var indent = TextUtilities.GetWhitespaceAfter(document, line.Offset).Length;
            var next = TextUtilities.GetWhitespaceAfter(scratch, formatted.Offset).Length;
            if (line.Length == indent)
                replacement.Append(document.GetText(line));
            else
            {
                replacement.Append(scratch.GetText(formatted.Offset, next));
                replacement.Append(document.GetText(line.Offset + indent, line.Length - indent));
                newStart += Shift(selection, selection != selectionEnd);
                newEnd += Shift(selectionEnd, false);
            }
            if (i < lastNumber) replacement.Append(document.GetText(line.EndOffset, line.DelimiterLength));

            int Shift(int position, bool left)
            {
                if (position < line.Offset || left && position == line.Offset) return 0;
                return next - Math.Min(indent, position - line.Offset);
            }
        }
        var text = replacement.ToString();
        if (text == document.GetText(offset, count)) return;
        document.Replace(offset, count, text);
        Body.Select(newStart, newEnd - newStart);
        if (backward) Body.CaretOffset = newStart;
    }
}
