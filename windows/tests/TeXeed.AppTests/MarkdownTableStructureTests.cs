using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using Markdig.Extensions.Tables;
using TeXeed.App;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static async Task MarkdownDragAsync(MainWindow window, FrameworkElement target, Point start, Vector delta, bool? rightFirst, int steps = 1, bool shift = false, bool contextMenu = false, bool middle = false, Vector? returnTo = null)
    {
        var source = (HwndSource)PresentationSource.FromVisual(window)!;
        var keys = new byte[256];
        if (!GetKeyboardState(keys)) throw new Exception("Could not read private desktop keyboard state");
        async Task Send(uint message, int flags, Point p)
        {
            var state = (byte[])keys.Clone();
            state[1] = (byte)((flags & 1) != 0 ? 128 : 0);
            state[2] = (byte)((flags & 2) != 0 ? 128 : 0);
            if (middle) state[4] = (byte)((flags & 16) != 0 ? 128 : 0);
            if (shift)
            {
                state[0x10] = state[0xa0] = 128;
                flags |= 4;
            }
            SetKeyboardState(state);
            var point = source.CompositionTarget.TransformToDevice.Transform(p);
            if (!PostMessage(source.Handle, message, flags, CaptionPoint(point))) throw new Exception("Mouse message failed");
            await window.Dispatcher.InvokeAsync(() => { }, System.Windows.Threading.DispatcherPriority.ApplicationIdle);
            window.UpdateLayout();
        }
        try
        {
            var p = target.TranslatePoint(start, (UIElement)source.RootVisual);
            var hit = window.InputHitTest(p);
            if (hit is not DependencyObject child || child != target && !target.IsAncestorOf(child))
                throw new Exception($"Drag point {p} missed {target} ({target.RenderSize}) and hit {hit}");
            SetCapture(source.Handle);
            await Send(0x200, 0, p);
            if (middle)
            {
                await Send(0x207, 16, p);
                if (delta.Length > 0) await Send(0x200, 16, p + delta);
                await Send(0x208, 0, p + delta);
                return;
            }
            if (contextMenu)
            {
                await Send(0x204, 2, p);
                await Send(0x205, 0, p);
                return;
            }
            var right = rightFirst == true;
            await Send(right ? 0x204u : 0x201u, right ? 2 : 1, p);
            if (rightFirst != null)
            {
                await Send(right ? 0x201u : 0x204u, 3, p);
                if (Mouse.Captured is not ScrollViewer viewer || QueryCursorFor(viewer) != DragCursors.Grabbing)
                    throw new Exception($"Markdown drag did not capture ({target}, right first {right}, capture={Mouse.Captured}, point={p}, hit={hit}, after={window.InputHitTest(p)}, size={target.RenderSize}, direct={Mouse.DirectlyOver})");
            }
            for (int i = 1; i <= steps; i++)
                await Send(0x200, rightFirst == null ? 1 : 3, p + delta * ((double)i / steps));
            if (returnTo is Vector back)
            {
                delta = back;
                await Send(0x200, 1, p + delta);
            }
            if (rightFirst != null) await Send(right ? 0x205u : 0x202u, right ? 1 : 2, p + delta);
            await Send(rightFirst == false ? 0x205u : 0x202u, 0, p + delta);
            if (Mouse.Captured != null) throw new Exception($"Markdown drag remained captured by {Mouse.Captured}");
        }
        finally
        {
            SetKeyboardState(keys);
            if (!middle && !contextMenu) Mouse.Capture(null);
            if ((!middle || Mouse.Captured == null) && GetCapture() == source.Handle) ReleaseCapture();
        }
    }

    private static void CheckMarkdownHeaderChanges()
    {
        foreach (var nl in new[] { "\r\n", "\n" })
        {
            const string header = "| A | B | C |";
            const string divider = "| :--- | :---: | ---: |";
            const string first = @"| 左\|右 | $x^2$ |  丙  |";
            const string last = "| 丁 | 戊 | 己 |";
            var lines = string.Join(nl, header, divider, first, last);
            var layout = MarkdownTableLayout.Parse(lines)!;
            var promoted = layout.Change(TableAction.DeleteRow, 0, 1);
            if (promoted?.Markdown != string.Join(nl, first, divider, last) || promoted?.Column != 1 || promoted?.Row != 0)
                throw new Exception("Row promotion lost markup, spacing or column alignment");
            var one = MarkdownTableLayout.Parse(promoted.Value.Markdown)!.Change(TableAction.DeleteRow, 1, 2);
            if (one?.Markdown != first + nl + divider || one?.Row != 0 || one?.Column != 2)
                throw new Exception("Deleting the final data row damaged the header");
            var remaining = MarkdownTableLayout.Parse(one.Value.Markdown)!;
            if (remaining.Change(TableAction.DeleteRow, 0, 0) != null ||
                remaining.Change(TableAction.InsertBelow, 0, 0)?.Markdown != first + nl + divider + nl + "|  |  |  |")
                throw new Exception("Header-only table failed to retain the divider or insert a new row");
            var shortRow = MarkdownTableLayout.Parse(string.Join(nl, header, divider, "| 左 | 右 |", last));
            if (shortRow?.Change(TableAction.DeleteRow, 0, 0)?.Markdown != string.Join(nl, "| 左 | 右 |  |", divider, last))
                throw new Exception("Short first row did not acquire a missing header field");
        }
    }

    private static async Task CheckTableRangeAsync(MainWindow window, LatexEditor editor, string output)
    {
        const string table = "| A | B | C |\r\n| :--- | --- | ---: |\r\n| abcdef | ghi | jkl |\r\n| mno | pqrstu | vwx |";
        const string prefix = "前文\r\n\r\n", suffix = "\r\n\r\n后文";
        var source = prefix + table + suffix;
        editor.Document.Text = source;
        editor.CaretOffset = 1;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        MarkdownTableEditor Table() => Descendants<MarkdownTableEditor>(editor).Single();
        async Task<Point> At(int row, int col, int offset = 2)
        {
            Table().FocusCell(row, col);
            await SettleMarkdownAsync(window, editor);
            var input = (TextBox)Keyboard.FocusedElement;
            var rect = input.GetRectFromCharacterIndex(offset);
            var result = input.TranslatePoint(new Point(rect.X, rect.Y + rect.Height / 2), Table());
            editor.TextArea.Focus();
            await SettleMarkdownAsync(window, editor);
            return result;
        }
        TextBox ActiveInput() => (TextBox)Keyboard.FocusedElement;
        void Shift(Key key, bool control = false)
        {
            var saved = new byte[256];
            if (!GetKeyboardState(saved)) throw new Exception("Cannot read thread keys");
            var keys = new byte[256];
            keys[0x10] = keys[0xa0] = 128;
            if (control) keys[0x11] = keys[0xa2] = 128;
            try
            {
                if (!SetKeyboardState(keys)) throw new Exception("Cannot set Shift");
                var e = CreateKey(window, key, Keyboard.PreviewKeyDownEvent);
                ActiveInput().RaiseEvent(e);
                if (!e.Handled) throw new Exception($"Shift+{key} was ignored");
            }
            finally { SetKeyboardState(saved); }
            window.UpdateLayout();
        }
        void Range(int a, int start, int b, int end)
        {
            var actual = Field(Table(), "_selection");
            if (actual is not TableTextRange r || r != new TableTextRange(a, start, b, end))
                throw new Exception($"Expected {a}:{start} to {b}:{end}, got {actual} ({ActiveInput().SelectedText})");
        }
        async Task Menu(Point hit, string command, string? expectedText, bool edit = false)
        {
            var tableControl = Table();
            var range = Field(tableControl, "_selection");
            string? copied = null;
            void Copy(object sender, DataObjectCopyingEventArgs e)
            {
                e.CancelCommand();
                copied = e.DataObject.GetData(DataFormats.UnicodeText) as string;
            }
            DataObject.AddCopyingHandler(tableControl, Copy);
            try
            {
                await MarkdownDragAsync(window, tableControl, hit, default, null, contextMenu: true);
                await SettleMarkdownAsync(window, editor);
                var menu = PresentationSource.CurrentSources.OfType<HwndSource>()
                    .Where(s => s.Dispatcher == window.Dispatcher && s.RootVisual != null)
                    .SelectMany(s => Descendants<ContextMenu>(s.RootVisual)).SingleOrDefault(m => m.IsOpen)
                    ?? throw new Exception("Table right click did not open a menu");
                try
                {
                    var item = menu.Items.OfType<MenuItem>().Single(i => Equals(i.Header, command));
                    if (expectedText != null && (!item.IsEnabled || !Equals(Field(tableControl, "_selection"), range)))
                        throw new Exception($"Right click lost {range}, got {Field(tableControl, "_selection")}, {command} enabled={item.IsEnabled}");
                    if (edit)
                    {
                        if (!item.IsEnabled) throw new Exception($"Disabled {command}");
                        item.RaiseEvent(new RoutedEventArgs(MenuItem.ClickEvent));
                    }
                    else if (expectedText == null)
                    {
                        if (item.IsEnabled || Field(tableControl, "_selection") != null)
                            throw new Exception("Right click outside selection retained stale commands");
                    }
                    else item.RaiseEvent(new RoutedEventArgs(MenuItem.ClickEvent));
                }
                finally { menu.IsOpen = false; }
                await SettleMarkdownAsync(window, editor);
                if (edit) return;
                if (copied != expectedText || editor.Text != source ||
                    expectedText != null && !Equals(range, Field(tableControl, "_selection")))
                    throw new Exception($"Range menu changed selection or text, exported '{copied}'");
            }
            finally { DataObject.RemoveCopyingHandler(tableControl, Copy); }
        }

        CheckMarkdownHeaderChanges();
        Table().FocusCell(0, 1);
        await SettleMarkdownAsync(window, editor);
        Shift(Key.Tab);
        await SettleMarkdownAsync(window, editor);
        if (ActiveInput().SelectedText != "A" || editor.Text != source)
            throw new Exception("Shift+Tab from the second column should select the first header");
        var added = source.Replace("| abcdef", "|  |  |  |\r\n| abcdef");
        Shift(Key.Tab);
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != added || Keyboard.FocusedElement is not TextBox { Text.Length: 0, Parent: Border firstCell } ||
            !Equals(firstCell.Tag, (1, 0)))
            throw new Exception("Shift+Tab at the first header missed the new first data cell: " + editor.Text);
        Capture(window, Path.Combine(output, "table-first-backtab.png"));
        Shift(Key.Tab);
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != added || ActiveInput().SelectedText != "C")
            throw new Exception("Shift+Tab from the first data cell did not select the last header");
        Table().FocusCell(0, 0, 0);
        await SettleMarkdownAsync(window, editor);
        Shift(Key.Tab);
        await SettleMarkdownAsync(window, editor);
        SendUnicodeInput(GetFocus(), 0x0102, '新', 1);
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != added.Replace("|  |  |  |\r\n| abcdef", "| 新 |  |  |\r\n|  |  |  |\r\n| abcdef"))
            throw new Exception("Repeated first-header insertion misplaced text: " + editor.Text);
        for (var i = 0; i < 3; i++)
        {
            editor.Document.UndoStack.Undo();
            await SettleMarkdownAsync(window, editor);
            if (i == 1 && editor.Text != added || i == 2 && editor.Text != source)
                throw new Exception("First-header insertion undo damaged source: " + editor.Text);
        }
        Console.WriteLine("PASS: first-header Shift+Tab, repeated insertion, focus, typing, traversal and undo.");
        async Task DeleteFrom(int row, int column, int target, string expected)
        {
            Table().FocusCell(row, column, 0);
            await SettleMarkdownAsync(window, editor);
            Shift(Key.Back, control: true);
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != expected || Keyboard.FocusedElement is not TextBox { Parent: Border parent } ||
                !Equals(parent.Tag, (target, column)))
                throw new Exception($"Deleting row {row} lost focus or markup: {editor.Text}");
        }
        var firstPromoted = prefix + "| abcdef | ghi | jkl |\r\n| :--- | --- | ---: |\r\n| mno | pqrstu | vwx |" + suffix;
        var onlyHeader = prefix + "| abcdef | ghi | jkl |\r\n| :--- | --- | ---: |" + suffix;
        await DeleteFrom(0, 1, 0, firstPromoted);
        await DeleteFrom(1, 1, 0, onlyHeader);
        await DeleteFrom(0, 1, 0, onlyHeader);
        Capture(window, Path.Combine(output, "table-only-header.png"));
        Table().FocusCell(0, 0);
        await SettleMarkdownAsync(window, editor);
        Shift(Key.Tab);
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != onlyHeader.Insert(onlyHeader.Length - suffix.Length, "\r\n|  |  |  |") ||
            ActiveInput().Parent is not Border fresh || !Equals(fresh.Tag, (1, 0)))
            throw new Exception("Adding a row to a header-only table failed: " + editor.Text);
        foreach (var expected in new[] { onlyHeader, firstPromoted, source })
        {
            editor.Document.UndoStack.Undo();
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != expected) throw new Exception("Table row undo failed: " + editor.Text);
        }
        Console.WriteLine("PASS: Ctrl+Shift+Backspace header promotion, final row, reinsert and undo.");
        Table().FocusCell(1, 0, 6);
        await SettleMarkdownAsync(window, editor);
        Shift(Key.Right);
        Range(3, 6, 4, 0);
        if (ActiveInput().CaretBrush != System.Windows.Media.Brushes.Transparent)
            throw new Exception("Anchor caret visible in cross-cell selection");
        Capture(window, Path.Combine(output, "table-keyboard-separator.png"));
        Shift(Key.Right);
        Range(3, 6, 4, 1);
        Shift(Key.Right);
        Range(3, 6, 4, 2);
        Capture(window, Path.Combine(output, "table-keyboard-selection.png"));
        Shift(Key.Down);
        Range(3, 6, 5, 0);
        RevisionShortcut(window, ActiveInput(), Key.A);
        RevisionShortcut(window, ActiveInput(), Key.A);
        if (ActiveInput().CaretBrush == System.Windows.Media.Brushes.Transparent)
            throw new Exception("Caret did not return on Ctrl+A");
        if (ActiveInput().SelectedText != "jkl" || Field(Table(), "_selection") != null)
            throw new Exception("Ctrl+A did not select just the moving endpoint cell");
        Table().FocusCell(1, 1, 2);
        Shift(Key.Down);
        Range(4, 2, 5, 0);
        Shift(Key.Down);
        Range(4, 2, 6, 3);
        Shift(Key.Up);
        Range(4, 2, 5, 0);
        Shift(Key.Left);
        if (Field(Table(), "_selection") != null || ActiveInput().SelectedText != "i")
            throw new Exception("Shift+Left failed to retract into origin");
        Shift(Key.Left);
        Shift(Key.Left);
        if (ActiveInput().SelectedText != "h") throw new Exception("Shift did not reverse at anchor");
        Shift(Key.Left);
        Shift(Key.Left);
        Range(3, 6, 4, 2);
        Shift(Key.Left);
        Range(3, 5, 4, 2);
        ActiveInput().RaiseEvent(CreateKey(window, Key.Left, Keyboard.PreviewKeyDownEvent));
        if (ActiveInput().Text != "abcdef" || ActiveInput().CaretIndex != 5 || ActiveInput().SelectionLength != 0)
            throw new Exception("Left did not collapse reverse selection to first endpoint");
        Shift(Key.Right);
        Shift(Key.Right);
        Shift(Key.Right);
        Range(3, 5, 4, 1);
        ActiveInput().RaiseEvent(CreateKey(window, Key.Right, Keyboard.PreviewKeyDownEvent));
        if (ActiveInput().Text != "ghi" || ActiveInput().CaretIndex != 1 || ActiveInput().SelectionLength != 0)
            throw new Exception("Right did not collapse forward selection to last endpoint");
        Shift(Key.Up);
        Range(3, 6, 4, 1);
        ActiveInput().RaiseEvent(CreateKey(window, Key.Back, Keyboard.PreviewKeyDownEvent));
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != source.Replace("ghi", "hi")) throw new Exception("Keyboard range removed wrong text");
        ApplicationCommands.Undo.Execute(null, ActiveInput());
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != source) throw new Exception("Keyboard range edit did not undo");
        editor.TextArea.Focus();
        await SettleMarkdownAsync(window, editor);
        editor.Document.Text = source.Replace("ghi", "👩‍💻e\u0301Z").Replace("jkl", "");
        await SettleMarkdownAsync(window, editor);
        Table().FocusCell(1, 0, 6);
        Shift(Key.Right);
        Shift(Key.Right);
        Range(3, 6, 4, 5);
        Shift(Key.Right);
        Range(3, 6, 4, 7);
        Shift(Key.Left);
        Range(3, 6, 4, 5);
        Shift(Key.Left);
        Range(3, 6, 4, 0);
        Shift(Key.Down);
        Range(3, 6, 5, 0);
        Shift(Key.Right);
        Range(3, 6, 6, 0);
        Shift(Key.Left);
        Range(3, 6, 5, 0);
        editor.TextArea.Focus();
        await SettleMarkdownAsync(window, editor);
        editor.Document.Text = source;
        await SettleMarkdownAsync(window, editor);
        Console.WriteLine("PASS: Shift arrows, boundary selection, reversal, collapse, Ctrl+A and undo.");
        async Task PasteOverSelectionAsync(bool reverse)
        {
            var end = await At(1, reverse ? 0 : 2, 2);
            Table().FocusCell(1, reverse ? 2 : 0, 2);
            await SettleMarkdownAsync(window, editor);
            await MarkdownDragAsync(window, Table(), end, default, null, shift: true);
            Range(3, 2, 5, 2);
            var data = new DataObject(DataFormats.UnicodeText, "X\tY\tZ\r\nU\tV\tW");
            data.SetData(DataFormats.Html, MarkdownTableClipboard.WrapHtml(
                "<table><tr><td>X</td><td>Y</td><td>Z</td></tr><tr><td>U</td><td>V</td><td>W</td></tr></table>"));
            var paste = new DataObjectPastingEventArgs(data, false, DataFormats.UnicodeText);
            ActiveInput().RaiseEvent(paste);
            await SettleMarkdownAsync(window, editor);
            if (!paste.CommandCancelled || editor.Text != source.Replace("abcdef | ghi | jkl", "abX | Y | Zl")
                    .Replace("mno | pqrstu | vwx", "Umno | Vpqrstu | Wvwx") ||
                ActiveInput().Text != "Wvwx" || ActiveInput().CaretIndex != 1)
                throw new Exception($"Grid over selection (reverse={reverse}): {editor.Text}");
            if (reverse) Capture(window, Path.Combine(output, "table-grid-replacement.png"));
            editor.Undo();
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != source) throw new Exception("Grid replacement needs more than one undo");
        }
        await PasteOverSelectionAsync(false);
        await PasteOverSelectionAsync(true);
        Console.WriteLine("PASS: forward and backward grid replacement, caret and single undo.");
        async Task CopyGridAsync()
        {
            var end = await At(1, 2, 2);
            Table().FocusCell(1, 0, 2);
            await SettleMarkdownAsync(window, editor);
            await MarkdownDragAsync(window, Table(), end, default, null, shift: true);
            Range(3, 2, 5, 2);
            IDataObject? data = null;
            void Copy(object sender, DataObjectCopyingEventArgs args)
            {
                data = args.DataObject;
                args.CancelCommand();
            }
            DataObject.AddCopyingHandler(Table(), Copy);
            try { ApplicationCommands.Copy.Execute(null, ActiveInput()); }
            finally { DataObject.RemoveCopyingHandler(Table(), Copy); }
            if (data?.GetData(DataFormats.UnicodeText) as string != "cdef\tghi\tjk" ||
                data.GetData(DataFormats.Html, false) is not string html || html.Contains("abcdef") || html.Contains("jkl"))
                throw new Exception("Cross-cell copy missing grid or included unselected text");
            ActiveInput().RaiseEvent(CreateKey(window, Key.Right, Keyboard.PreviewKeyDownEvent));
            Table().FocusCell(2, 0, 1);
            await SettleMarkdownAsync(window, editor);
            ActiveInput().RaiseEvent(new DataObjectPastingEventArgs(data, false, DataFormats.UnicodeText));
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != source.Replace("mno | pqrstu | vwx", "mcdefno | ghipqrstu | jkvwx"))
                throw new Exception("Copy did not paste across three cells: " + editor.Text);
            Capture(window, Path.Combine(output, "table-grid-paste.png"));
            editor.Undo();
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != source) throw new Exception("Grid paste undo changed source");
        }
        await CopyGridAsync();
        var beforeStart = await At(1, 0, 1);
        var afterEnd = await At(2, 1, 4);
        var selectedStart = await At(1, 0, 4);
        var selectedEnd = await At(2, 1, 1);
        var middle = await At(1, 1);
        var first = await At(1, 0);
        var last = await At(2, 1);
        async Task SelectThroughMiddle(int start = 2)
        {
            Table().FocusCell(1, 0, start);
            await SettleMarkdownAsync(window, editor);
            await MarkdownDragAsync(window, Table(), last, default, null, shift: true);
            Range(3, start, 7, 2);
        }
        await SelectThroughMiddle(6);
        await Menu(middle, "复制", "\tghi\tjkl\r\nmno\tpq");
        await SelectThroughMiddle();
        await Menu(selectedEnd, "复制", "cdef\tghi\tjkl\r\nmno\tpq");
        await Menu(selectedStart, "复制", "cdef\tghi\tjkl\r\nmno\tpq");
        await Menu(beforeStart, "复制", null);
        if (ActiveInput().Text != "abcdef" || ActiveInput().CaretIndex != 1)
            throw new Exception($"Right click before range missed caret: {ActiveInput().CaretIndex}");
        await SelectThroughMiddle();
        await Menu(afterEnd, "复制", null);
        if (ActiveInput().Text != "pqrstu" || ActiveInput().CaretIndex != 4)
            throw new Exception($"Right click after range missed caret: {ActiveInput().CaretIndex}");
        await SelectThroughMiddle();
        await Menu(middle, "删除所选内容", null, edit: true);
        if (editor.Text != source.Replace("abcdef | ghi | jkl", "ab |  | ").Replace("mno | pqrstu", " | rstu"))
            throw new Exception("Range menu deleted the wrong text");
        editor.Undo();
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != source) throw new Exception("Range menu delete was not one undo");
        await SelectThroughMiddle();
        await Menu(middle, "删除第 1 列", null, edit: true);
        if (!editor.Text.Contains("| B | C |") || !editor.Text.Contains("ghi") || editor.Text.Contains("abcdef"))
            throw new Exception("Range menu column command targeted the wrong cell: " + editor.Text);
        editor.Undo();
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != source) throw new Exception("Column menu delete was not one undo");
        Table().FocusCell(2, 1, 2);
        await SettleMarkdownAsync(window, editor);
        await MarkdownDragAsync(window, Table(), first, default, null, shift: true);
        Range(3, 2, 7, 2);
        await Menu(last, "删除第 2 行", null, edit: true);
        if (editor.Text != source.Replace("| abcdef | ghi | jkl |\r\n", ""))
            throw new Exception("Reverse selection deleted the wrong row: " + editor.Text);
        editor.Undo();
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != source) throw new Exception("Row menu delete was not one undo");
        Console.WriteLine("PASS: cross-cell menu hit testing, empty anchor, range deletion and row/column targets.");
        Table().FocusCell(1, 0, 2);
        await SettleMarkdownAsync(window, editor);
        await MarkdownDragAsync(window, Table(), last, new Vector(), null, shift: true);
        Range(3, 2, 7, 2);
        Shift(Key.Left);
        Range(3, 2, 7, 1);
        await MarkdownDragAsync(window, Table(), last, first - last, null, 6, shift: true);
        if (Field(Table(), "_selection") != null || ActiveInput().CaretIndex != 2 || ActiveInput().SelectionLength != 0)
            throw new Exception("Shift+click and drag back did not return to the anchor");
        Table().FocusCell(2, 1, 2);
        await SettleMarkdownAsync(window, editor);
        await MarkdownDragAsync(window, Table(), first, new Vector(), null, shift: true);
        Range(3, 2, 7, 2);
        editor.TextArea.Focus();
        await SettleMarkdownAsync(window, editor);
        Console.WriteLine("PASS: Shift+click in both directions, keyboard continuation and drag to anchor.");
        foreach (var reverse in new[] { false, true })
        {
            await MarkdownDragAsync(window, Table(), reverse ? last : first, reverse ? first - last : last - first, null, 12);
            await SettleMarkdownAsync(window, editor);
            Capture(window, Path.Combine(output, $"table-selection-{reverse}.png"));
            if (Field(Table(), "_selection") is not TableTextRange range || range != new TableTextRange(3, 2, 7, 2))
                throw new Exception($"Incorrect table selection {Field(Table(), "_selection")} from {first} to {last}, focus {Keyboard.FocusedElement}");
            var input = (TextBox)Keyboard.FocusedElement;
            string? copied = null;
            void Copy(object sender, DataObjectCopyingEventArgs e)
            {
                e.CancelCommand();
                copied = e.DataObject.GetData(DataFormats.UnicodeText) as string;
            }
            DataObject.AddCopyingHandler(Table(), Copy);
            try { ApplicationCommands.Copy.Execute(null, input); }
            finally { DataObject.RemoveCopyingHandler(Table(), Copy); }
            if (copied != "cdef\tghi\tjkl\r\nmno\tpq" || editor.Text != source)
                throw new Exception($"Cross-cell copy changed source or text: {copied}");
            await Menu(middle, "复制", "cdef\tghi\tjkl\r\nmno\tpq");
            await Menu(middle, "剪切", "cdef\tghi\tjkl\r\nmno\tpq");
            var styled = source.Replace("abcdef | ghi | jkl", "ab**cdef** | **ghi** | **jkl**")
                .Replace("mno | pqrstu", "**mno** | **pq**rstu");
            RevisionShortcut(window, input, Key.B);
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != styled || !input.IsKeyboardFocused)
                throw new Exception($"Cross-cell emphasis lost text or focus: {editor.Text}");
            Range(3, 4, 7, 4);
            Capture(window, Path.Combine(output, $"table-emphasis-{reverse}.png"));
            RevisionShortcut(window, input, Key.B);
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != source) throw new Exception($"Table bold toggle lost source: {editor.Text}");
            Range(3, 2, 7, 2);
            RevisionShortcut(window, input, Key.U);
            await SettleMarkdownAsync(window, editor);
            var underlined = source.Replace("abcdef | ghi | jkl", "ab<u>cdef</u> | <u>ghi</u> | <u>jkl</u>")
                .Replace("mno | pqrstu", "<u>mno</u> | <u>pq</u>rstu");
            if (editor.Text != underlined || !input.IsKeyboardFocused)
                throw new Exception("Cross-cell underline lost text or focus: " + editor.Text);
            Range(3, 5, 7, 5);
            RevisionShortcut(window, input, Key.U);
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != source) throw new Exception("Cross-cell underline toggle changed source");
            Range(3, 2, 7, 2);
            if (reverse) TextCompositionManager.StartComposition(new TextComposition(InputManager.Current, input, "替换"));
            else input.RaiseEvent(CreateKey(window, Key.Delete, Keyboard.PreviewKeyDownEvent));
            await SettleMarkdownAsync(window, editor);
            var expected = source.Replace("abcdef | ghi | jkl", (reverse ? "ab替换" : "ab") + " |  | ").Replace("mno | pqrstu", " | rstu");
            if (editor.Text != expected || Keyboard.FocusedElement is not TextBox result || result.CaretIndex != (reverse ? 4 : 2))
                throw new Exception($"Cross-cell replacement failed: {editor.Text}, focus {Keyboard.FocusedElement}");
            ApplicationCommands.Undo.Execute(null, result);
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != source) throw new Exception("Cross-cell edit did not undo as one change");
            editor.TextArea.Focus();
            await SettleMarkdownAsync(window, editor);
        }
        await MarkdownDragAsync(window, Table(), first, last - first, null);
        RevisionShortcut(window, ActiveInput(), Key.I);
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != source.Replace("abcdef | ghi | jkl", "ab*cdef* | *ghi* | *jkl*")
            .Replace("mno | pqrstu", "*mno* | *pq*rstu")) throw new Exception("Cross-row italic failed");
        ApplicationCommands.Undo.Execute(null, ActiveInput());
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != source) throw new Exception("One undo did not restore all styled cells");
        await MarkdownDragAsync(window, Table(), first, last - first, null);
        RevisionShortcut(window, ActiveInput(), Key.U);
        await SettleMarkdownAsync(window, editor);
        if (!editor.Text.Contains("<u>mno</u>")) throw new Exception("Cross-row underline missing");
        ApplicationCommands.Undo.Execute(null, ActiveInput());
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != source) throw new Exception("One undo did not restore all underlined cells");
        Table().FocusCell(1, 0);
        await SettleMarkdownAsync(window, editor);
        await MarkdownDragAsync(window, Table(), first, last - first, null);
        await SettleMarkdownAsync(window, editor);
        if (Field(Table(), "_selection") is not TableTextRange(3, 2, 7, 2))
            throw new Exception($"Drag starting in an active editor failed: {Field(Table(), "_selection")}");
        var paste = new DataObjectPastingEventArgs(new DataObject(DataFormats.UnicodeText, "甲|乙\n丙"), false, DataFormats.UnicodeText);
        ((TextBox)Keyboard.FocusedElement).RaiseEvent(paste);
        await SettleMarkdownAsync(window, editor);
        if (!paste.CommandCancelled || editor.Text != source.Replace("abcdef | ghi | jkl", "ab甲\\|乙<br />丙 |  | ").Replace("mno | pqrstu", " | rstu"))
            throw new Exception($"Cross-cell paste lost a pipe or line break: {editor.Text}");
        editor.Document.UndoStack.Undo();
        editor.TextArea.Focus();
        await SettleMarkdownAsync(window, editor);
        await MarkdownDragAsync(window, Table(), first, last - first, null);
        ((TextBox)Keyboard.FocusedElement).RaiseEvent(CreateKey(window, Key.Escape, Keyboard.PreviewKeyDownEvent));
        await SettleMarkdownAsync(window, editor);
        if (Field(Table(), "_selection") != null || editor.Text != source || !editor.TextArea.IsKeyboardFocused)
            throw new Exception("Escape left an active table selection or changed the document");
        foreach (var newline in new[] { "\n", "\r\n" })
        {
            var styled = table.Replace("abcdef", "**abcdef**").Replace("pqrstu", "*pqrstu*").ReplaceLineEndings(newline);
            var cleared = MarkdownTableLayout.Parse(styled)!.ReplaceSelection(new(3, 2, 7, 7), "");
            if (cleared?.Markdown != styled.Replace("**abcdef** | ghi | jkl", " |  | ").Replace("mno | *pqrstu*", " | "))
                throw new Exception($"Orphan emphasis marker: {cleared?.Markdown}");
            var change = MarkdownTableLayout.Parse(styled)!.ReplaceSelection(new(3, 4, 7, 3), "X|Y");
            if (change?.Markdown != styled.Replace("**abcdef** | ghi | jkl", "**abX\\|Y** |  | ").Replace("mno | *pqrstu*", " | *rstu*"))
                throw new Exception($"Emphasis or pipe lost in table selection: {change?.Markdown}");
        }
        editor.Document.Text = source.Replace("abcdef", "**abcdef**").Replace("pqrstu", "*pqrstu*");
        editor.CaretOffset = 1;
        await SettleMarkdownAsync(window, editor);
        Point StyledHit(int index)
        {
            var cell = (MarkdownView)((Border)Table().Children[index]).Child;
            var pointer = cell.Document.ContentStart;
            while (pointer.GetPointerContext(System.Windows.Documents.LogicalDirection.Forward) != System.Windows.Documents.TextPointerContext.Text)
                pointer = pointer.GetNextContextPosition(System.Windows.Documents.LogicalDirection.Forward);
            var rect = pointer.GetPositionAtOffset(2).GetCharacterRect(System.Windows.Documents.LogicalDirection.Forward);
            return cell.TranslatePoint(new Point(rect.X, rect.Y + rect.Height / 2), Table());
        }
        var start = StyledHit(3);
        await MarkdownDragAsync(window, Table(), start, StyledHit(7) - start, null);
        await SettleMarkdownAsync(window, editor);
        Capture(window, Path.Combine(output, "table-selection-styled.png"));
        if (Field(Table(), "_selection") is not TableTextRange(3, 4, 7, 3))
            throw new Exception($"Selection missed rendered emphasis: {Field(Table(), "_selection")}");
        ((TextBox)Keyboard.FocusedElement).RaiseEvent(CreateKey(window, Key.Back, Keyboard.PreviewKeyDownEvent));
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != source.Replace("abcdef | ghi | jkl", "**ab** |  | ").Replace("mno | pqrstu", " | *rstu*"))
            throw new Exception($"Partial emphasis deletion changed Markdown: {editor.Text}");
        var empty = table.Replace("abcdef", "").Replace("pqrstu", "");
        var emptyResult = MarkdownTableLayout.Parse(empty)!.ReplaceSelection(new(3, 0, 7, 0), "X");
        if (emptyResult?.Markdown != empty.Replace(" | ghi | jkl", "X |  | ").Replace("mno | ", " | "))
            throw new Exception($"Selection between empty cells failed: {emptyResult?.Markdown}");
        Console.WriteLine("PASS: Forward and backward cross-cell selection, copy, delete, replacement and undo.");
    }

    private static async Task CheckTableFormulaPreviewAsync(MainWindow window, string output)
    {
        const string original = "正文\r\n\r\n| 项目 | 编号 | 说明 |\r\n| :--- | :---: | ---: |\r\n| 左\\|右 | 1 | $x^2$ |\r\n| [链接](a.md) | 2 | 文字 |\r\n| 3 | $x_{3,1}$ | 落霞与 $x_{3,1}$ 齐飞 |\r\n| 4 | \\(y_{4,0}\\) | 秋水共 $y_{4,0}$ 一色 |\r\n\r\n后文";
        var path = Path.Combine(output, "table-preview.md");
        File.WriteAllText(path, original);
        var editor = await OpenMarkdownFixtureAsync(window, path, original);
        editor.CaretOffset = 1;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        MarkdownTableEditor Table() => Descendants<MarkdownTableEditor>(editor).Single();
        UIElement PreviewAt(int index) => ((Border)Table().Children[index]).Child;
        var previews = Enumerable.Range(0, 9).Select(PreviewAt).ToArray();
        for (int index = 0; index < previews.Length; index++)
        {
            Table().FocusCell(index / 3, index % 3);
            await SettleMarkdownAsync(window, editor);
        }
        Keyboard.Focus(editor.TextArea);
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != original || previews.Where((view, i) => !ReferenceEquals(view, PreviewAt(i))).Any())
            throw new Exception("Navigating unedited cells rebuilt text, formula or link previews");
        async Task CheckFormulaPreview(string stage)
        {
            await WaitForMarkdownAssetsAsync(window, editor);
            if (!Descendants<ChatFormula>(PreviewAt(5)).Any(f => f.Source == "x^2" && f.Asset != null && f.IsVisible))
                throw new Exception($"Missing rendered formula after {stage}");
            Capture(window, Path.Combine(output, $"table-preview-{stage}.png"));
        }
        await CheckFormulaPreview("navigation");
        for (var sample = 0; sample < 6; sample++)
        {
            var before = GC.GetTotalAllocatedBytes(true);
            var timer = System.Diagnostics.Stopwatch.StartNew();
            editor.TextArea.TextView.Redraw();
            await SettleMarkdownAsync(window, editor);
            await WaitForMarkdownAssetsAsync(window, editor);
            timer.Stop();
            var bytes = GC.GetTotalAllocatedBytes(true) - before;
            Console.WriteLine($"FormulaCells,{sample},{timer.Elapsed.TotalMilliseconds:F3},{bytes},{Descendants<FrameworkElement>(editor).Count(e => e.IsVisible)}");
        }
        double Baseline(int index)
        {
            var formula = Descendants<ChatFormula>(PreviewAt(index)).Single(f => f.Asset != null && f.IsVisible);
            return formula.TranslatePoint(new Point(0, TextBlock.GetBaselineOffset(formula)), Table()).Y;
        }
        foreach (var index in new[] { 10, 13 })
        {
            var delta = Baseline(index) - Baseline(index + 1);
            Console.WriteLine($"FormulaBaseline,{index},{delta:F3}");
            if (Math.Abs(delta) > 1) throw new Exception($"Standalone table formula shifted {delta} DIP relative to mixed text");
        }
        Table().FocusCell(1, 2);
        await SettleMarkdownAsync(window, editor);
        ((TextBox)PreviewAt(5)).Text = "改为正文";
        await SettleMarkdownAsync(window, editor);
        await SendMarkdownArrow(window, editor, Key.Home, control: true);
        if (PreviewAt(5) is not TextBlock { Text: "改为正文" } || editor.Text != original.Replace("$x^2$", "改为正文"))
            throw new Exception("The previous formula survived a cell edit");
        editor.Undo();
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != original || PreviewAt(5) is TextBlock { Text: "改为正文" })
            throw new Exception("Undo left a stale text preview");
        await CheckFormulaPreview("undo");
        Console.WriteLine("PASS: unedited table previews reused, active cell edit and undo refreshed.");
    }

    private static async Task InsertTableRowAsync(MainWindow window, LatexEditor editor)
    {
        var oldKeys = new byte[256];
        if (!GetKeyboardState(oldKeys)) throw new Exception("Missing table keyboard state");
        try
        {
            var handle = GetFocus();
            var keys = new byte[256];
            keys[0x11] = keys[0xA2] = keys[0x0D] = 128;
            if (!SetKeyboardState(keys) || !PostMessage(handle, 0x100, 0x0D, 0x1c0001))
                throw new Exception("Ctrl+Enter key down failed");
            await SettleMarkdownAsync(window, editor);
            keys[0x0D] = 0;
            if (!SetKeyboardState(keys) || !PostMessage(handle, 0x101, 0x0D, unchecked((int)0xc01c0001)))
                throw new Exception("Ctrl+Enter key up failed");
            await SettleMarkdownAsync(window, editor);
        }
        finally { SetKeyboardState(oldKeys); }
    }

    private static async Task CheckQuotedTablesAsync(MainWindow window, string output)
    {
        foreach (var (prefix, nl) in new[] { ("> ", "\r\n"), ("> > ", "\n") })
        {
            var name = prefix.Length == 2 ? "quoted-table" : "nested-table";
            var source = string.Join(nl, "Intro", "", prefix + "Quoted", prefix.TrimEnd(),
                prefix + "| Head1 | Head2 | Head3 |", prefix.TrimEnd() + "| --- | --- | --- |",
                prefix + "| Alpha | Bravo | Charlie |", prefix.TrimEnd(), prefix + "End", "", "Last");
            var file = Path.Combine(output, name + ".md");
            File.WriteAllText(file, source);
            var editor = await OpenMarkdownFixtureAsync(window, file, source);
            var before = GC.GetTotalAllocatedBytes(true);
            var timer = System.Diagnostics.Stopwatch.StartNew();
            editor.TextArea.TextView.Redraw();
            await SettleMarkdownAsync(window, editor);
            timer.Stop();
            var bytes = GC.GetTotalAllocatedBytes(true) - before;
            var count = Descendants<FrameworkElement>(editor).Count(e => e.IsVisible);
            MarkdownTableEditor? Table() => Descendants<MarkdownTableEditor>(editor).SingleOrDefault();
            var grid = Table();
            Console.WriteLine($"QuotedTable,{name},{timer.Elapsed.TotalMilliseconds:F3},{bytes},{count},{grid != null}");
            Capture(window, Path.Combine(output, name + ".png"));
            if (grid == null || grid.ColumnDefinitions.Count != 3 || grid.RowDefinitions.Count != 2)
                throw new Exception("No editable table in " + name);
            var view = editor.TextArea.TextView;
            var quotedX = view.GetVisualPosition(new ICSharpCode.AvalonEdit.TextViewPosition(3, prefix.Length + 1),
                ICSharpCode.AvalonEdit.Rendering.VisualYPosition.LineMiddle).X - view.ScrollOffset.X;
            if (Math.Abs(grid.TranslatePoint(default, view).X - quotedX) > 1)
                throw new Exception("Quoted table is not aligned with quoted text");
            grid.FocusCell(1, 1, 5);
            await SettleMarkdownAsync(window, editor);
            SendUnicodeInput(GetFocus(), 0x0102, 'X', 1);
            await SettleMarkdownAsync(window, editor);
            var revised = source.Replace("Bravo", "BravoX");
            if (editor.Text != revised) throw new Exception("Quoted cell offset " + editor.Text);
            await InsertTableRowAsync(window, editor);
            SendUnicodeInput(GetFocus(), 0x0102, '新', 1);
            await SettleMarkdownAsync(window, editor);
            Capture(window, Path.Combine(output, name + "-active.png"));
            var lines = editor.Text.Split(nl);
            if (lines.Length != 12 || !lines[7].StartsWith(prefix + "| 新") || Table()?.RowDefinitions.Count != 3 ||
                string.Join(nl, lines.Where((_, i) => i != 7)) != revised)
                throw new Exception("Quoted row insertion " + editor.Text);
            editor.TextArea.Focus();
            for (int i = 0; i < 3; i++)
            {
                editor.Undo();
                await SettleMarkdownAsync(window, editor);
                if (i == 1 && editor.Text != revised) throw new Exception("Quoted structure undo");
            }
            if (editor.Text != source || Table() == null) throw new Exception("Quoted table undo lost markup");

            var header = prefix + "| A | B |";
            var createPath = Path.Combine(output, name + "-create.md");
            var create = "Intro" + nl + nl + header + nl + nl + "Last";
            File.WriteAllText(createPath, create);
            editor = await OpenMarkdownFixtureAsync(window, createPath, create);
            editor.TextArea.Focus();
            editor.CaretOffset = create.IndexOf(header) + header.Length;
            var enter = CreateKey(window, Key.Enter, Keyboard.PreviewKeyDownEvent);
            editor.TextArea.RaiseEvent(enter);
            await SettleMarkdownAsync(window, editor);
            if (!enter.Handled || Table()?.RowDefinitions.Count != 2 ||
                !editor.Text.Contains(header + nl + prefix + "| --- | --- |" + nl + prefix + "|") ||
                Keyboard.FocusedElement is not TextBox { Parent: Border cell } || !Equals(cell.Tag, (1, 0)))
                throw new Exception($"Quote header completion [{editor.Text}]");
            editor.TextArea.Focus();
            editor.Undo();
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != create) throw new Exception("Quote completion undo changed source");

            var minimal = create.Replace(header, header + nl + prefix + "| --- | --- |");
            var minimalPath = Path.Combine(output, name + "-minimal.md");
            File.WriteAllText(minimalPath, minimal);
            editor = await OpenMarkdownFixtureAsync(window, minimalPath, minimal);
            if (Table()?.RowDefinitions.Count != 1) throw new Exception("Missing quoted header-only table");
            Table()!.FocusCell(0, 1, 1);
            await SettleMarkdownAsync(window, editor);
            SendUnicodeInput(GetFocus(), 0x0102, 'Z', 1);
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != minimal.Replace("| B |", "| BZ |")) throw new Exception("Quote header write missed cell");
            editor.TextArea.Focus();
            editor.Undo();
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != minimal) throw new Exception("Header-only undo failed");
        }
    }

    private static async Task CheckVerticalTableSelectionAsync(MainWindow window, string output)
    {
        const string source = "Intro\r\n\r\n| Head1 | Head2 | Head3 |\r\n| --- | --- | --- |\r\n" +
            "| Alpha | WWWWWWWW | Charlie |\r\n| Delta | iiiiiiiiiiiiiiiiiiii | Foxtrot |\r\n" +
            "| Golf | WWWWWWWW | India |\r\n\r\nEnd";
        var path = Path.Combine(output, "table-vertical.md");
        File.WriteAllText(path, source);
        var editor = await OpenMarkdownFixtureAsync(window, path, source);
        MarkdownTableEditor Table() => Descendants<MarkdownTableEditor>(editor).Single();
        async Task<TextBox> Start(int row)
        {
            Table().FocusCell(row, 1, 3);
            await SettleMarkdownAsync(window, editor);
            return (TextBox)Keyboard.FocusedElement;
        }
        Task Step(Key key) => SendMarkdownArrow(window, editor, key, shift: true);
        void Check(int first, int start, int last, int end)
        {
            var actual = Field(Table(), "_selection");
            if (!Equals(actual, new TableTextRange(first, start, last, end)))
                throw new Exception($"Vertical selection [{actual}] expected {first}:{start} to {last}:{end}");
        }
        var narrow = await Start(2);
        var positions = Enumerable.Range(0, narrow.Text.Length + 1)
            .Select(i => narrow.TranslatePoint(narrow.GetRectFromCharacterIndex(i).TopLeft, Table()).X).ToArray();
        var input = await Start(1);
        var x = input.TranslatePoint(input.GetRectFromCharacterIndex(3).TopLeft, Table()).X;
        int aligned = Enumerable.Range(0, positions.Length).MinBy(i => Math.Abs(positions[i] - x));
        if (aligned <= 3 || aligned >= positions.Length - 1) throw new Exception("Need contrasting glyph widths");
        var before = GC.GetTotalAllocatedBytes(true);
        var watch = System.Diagnostics.Stopwatch.StartNew();
        for (int i = 0; i < 3; i++) await Step(Key.Down);
        watch.Stop();
        var bytes = GC.GetTotalAllocatedBytes(true) - before;
        var visible = Descendants<FrameworkElement>(editor).Count(e => e.IsVisible);
        var range = (TableTextRange)Field(Table(), "_selection")!;
        Console.WriteLine($"VerticalTable,{watch.Elapsed.TotalMilliseconds:F3},{bytes},{visible},{range.End},{aligned}");
        Capture(window, Path.Combine(output, "vertical-narrow.png"));
        Check(4, 3, 7, aligned);
        for (int i = 0; i < 3; i++) await Step(Key.Down);
        Check(4, 3, 10, 3);
        await Step(Key.Up);
        Check(4, 3, 9, 4);
        await Step(Key.Up);
        Check(4, 3, 8, 0);
        await Step(Key.Up);
        Check(4, 3, 7, aligned);
        for (int i = 0; i < 3; i++) await Step(Key.Up);
        if (input.CaretIndex != 3 || input.SelectionLength != 0 || Field(Table(), "_selection") != null)
            throw new Exception("Vertical selection did not return to the anchor");
        await Start(3);
        for (int i = 0; i < 3; i++) await Step(Key.Up);
        Check(7, aligned, 10, 3);
        await Step(Key.Right);
        Check(7, aligned + 1, 10, 3);
        if (editor.Text != source) throw new Exception("Vertical navigation changed the source");
        editor.TextArea.Focus();
        await SettleMarkdownAsync(window, editor);
        var wrapped = source.Replace("iiiiiiiiiiiiiiiiiiii", string.Join(" ", Enumerable.Repeat("iiiiiiiiiiiiiiii", 14)));
        var wrappedPath = Path.Combine(output, "table-vertical-wrap.md");
        File.WriteAllText(wrappedPath, wrapped);
        editor = await OpenMarkdownFixtureAsync(window, wrappedPath, wrapped);
        var multiline = await Start(2);
        int lines = multiline.LineCount;
        if (lines < 3) throw new Exception("Expected at least three wrapped lines");
        // At fractional line heights, line-index queries can repeat a soft
        // wrap boundary. Measure the actual caret positions on each row.
        var offsets = Enumerable.Range(0, multiline.Text.Length + 1)
            .Select(i => (Index: i, Point: multiline.TranslatePoint(multiline.GetRectFromCharacterIndex(i).TopLeft, Table())))
            .GroupBy(p => p.Point.Y).Select(row => row.MinBy(p => Math.Abs(p.Point.X - x)).Index).ToArray();
        if (offsets.Length != lines) throw new Exception("Could not measure every line");
        input = await Start(1);
        await Step(Key.Down);
        await Step(Key.Down);
        foreach (var offset in offsets)
        {
            await Step(Key.Down);
            Check(4, 3, 7, offset);
        }
        Capture(window, Path.Combine(output, "vertical-wrapped.png"));
        await Step(Key.Down);
        Check(4, 3, 8, 0);
        foreach (var offset in offsets.Reverse())
        {
            await Step(Key.Up);
            Check(4, 3, 7, offset);
        }
        for (int i = 0; i < 3; i++) await Step(Key.Up);
        if (input.CaretIndex != 3 || input.SelectionLength != 0 || editor.Text != wrapped)
            throw new Exception("Vertical selection failed to retract through wrapped lines");
        Console.WriteLine($"PASS: vertical table selection, {lines} wrapped lines, both directions, return to anchor.");
    }

    private static async Task CheckTableBoundaryAsync(MainWindow window, string output, bool fromProse = false, bool through = false, bool vertical = false, bool multiple = false)
    {
        const string source = "Intro\r\n\r\n| Head1 | Head2 | Head3 |\r\n| --- | --- | --- |\r\n" +
            "| Golf seven | Hotel eight | India nine |\r\n\r\nEnd";
        const string gap = "\r\n\r\n";
        const string second = "| A | B | C |\r\n| --- | --- | --- |\r\n| D | E | F |";
        const string many = "First" + gap + source + gap + "Next" + gap + second + gap + "Last";
        var path = Path.Combine(output, multiple ? "multiple-boundary.md" : vertical ? "vertical-boundary.md" : through ? "through.md" : fromProse ? "prose-to-table.md" : "boundary.md");
        File.WriteAllText(path, multiple ? many : source);
        var editor = await OpenMarkdownFixtureAsync(window, path, multiple ? many : source);
        MarkdownTableEditor Table() => multiple ? Descendants<MarkdownTableEditor>(editor).Single(t => t.Source.Contains("Head2"))
            : Descendants<MarkdownTableEditor>(editor).Single();
        async Task<TextBox> Start(int row, int column, int offset)
        {
            Table().FocusCell(row, column);
            await SettleMarkdownAsync(window, editor);
            var box = (TextBox)Keyboard.FocusedElement;
            box.CaretIndex = offset;
            return box;
        }
        Task Extend(Key key, bool word = false) => SendMarkdownArrow(window, editor, key, shift: true, control: word);
        string? Copy(TextBox input)
        {
            string? copied = null;
            void Intercept(object sender, DataObjectCopyingEventArgs e)
            {
                e.CancelCommand();
                copied = e.DataObject.GetData(DataFormats.UnicodeText) as string;
            }
            DataObject.AddCopyingHandler(input, Intercept);
            DataObject.AddCopyingHandler(Table(), Intercept);
            try { ApplicationCommands.Copy.Execute(null, input); }
            finally
            {
                DataObject.RemoveCopyingHandler(input, Intercept);
                DataObject.RemoveCopyingHandler(Table(), Intercept);
            }
            return copied;
        }
        async Task Remove(TextBox input, Key key, string first, string last)
        {
            input.RaiseEvent(CreateKey(window, key, Keyboard.PreviewKeyDownEvent));
            await SettleMarkdownAsync(window, editor);
            if (!editor.Text.StartsWith(first) || !editor.Text.EndsWith(last) ||
                !editor.Text.Contains("| --- | --- | --- |") || Table().Source.Count(c => c == '|') != 12)
                throw new Exception($"Table boundary deletion {editor.Text}");
            editor.Undo();
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != source || editor.Document.UndoStack.CanUndo)
                throw new Exception("Table and prose did not undo together");
        }

        if (multiple)
        {
            async Task DeleteAndUndo(TextBox box, string expected)
            {
                box.RaiseEvent(CreateKey(window, Key.Delete, Keyboard.PreviewKeyDownEvent));
                await SettleMarkdownAsync(window, editor);
                if (editor.Text != expected || Descendants<MarkdownTableEditor>(editor).Count() != 2)
                    throw new Exception($"Multi-paragraph deletion [{editor.Text}] expected [{expected}]");
                editor.Undo();
                await SettleMarkdownAsync(window, editor);
                if (editor.Text != many || editor.Document.UndoStack.CanUndo)
                    throw new Exception("Multi-paragraph undo did not restore the exact source");
            }
            var last = await Start(1, 2, 9);
            await Extend(Key.Down);
            if (Copy(last) != "e\r\nEnd") throw new Exception("Missed adjacent paragraph");
            var bytesAtStart = GC.GetTotalAllocatedBytes(true);
            var timer = System.Diagnostics.Stopwatch.StartNew();
            await Extend(Key.Down);
            timer.Stop();
            var allocated = GC.GetTotalAllocatedBytes(true) - bytesAtStart;
            var controls = Descendants<FrameworkElement>(editor).Count(e => e.IsVisible);
            string expectedCopy = "e\r\nEnd" + gap + "Next";
            var content = Copy(last);
            Console.WriteLine($"MultiParagraph,{timer.Elapsed.TotalMilliseconds:F3},{allocated},{controls},{content == expectedCopy}");
            Capture(window, Path.Combine(output, "between-tables.png"));
            if (content != expectedCopy) throw new Exception($"Second paragraph missing [{content}]");
            await Extend(Key.Up);
            if (Copy(last) != "e\r\nEnd") throw new Exception("Failed to retract one paragraph");
            await Extend(Key.Up);
            if (last.CaretIndex != 9 || last.SelectionLength != 0) throw new Exception("Did not retract to last cell");
            await Extend(Key.Down);
            await Extend(Key.Down);
            await Extend(Key.Down);
            if (Copy(last) != expectedCopy) throw new Exception("Unexpected selection into next table");
            await DeleteAndUndo(last, many.Replace("nine |" + gap + "End" + gap + "Next", "nin |"));
            var head = await Start(0, 0, 4);
            for (int i = 0; i < 3; i++) await Extend(Key.Up);
            if (Copy(head) != "First" + gap + "Intro\r\nHead") throw new Exception($"Reverse copy [{Copy(head)}]");
            await DeleteAndUndo(head, many[many.IndexOf('|')..].Replace("Head1", "1"));
            last = await Start(1, 2, 9);
            await Extend(Key.Down);
            await Extend(Key.Down);
            await Extend(Key.Left);
            if (Copy(last) != "e\r\nEnd" + gap + "Nex") throw new Exception($"Failed to shrink [{Copy(last)}]");
            await DeleteAndUndo(last, many.Replace("nine |" + gap + "End" + gap + "Nex", "nin |" + gap));
            last = await Start(1, 2, 9);
            var grid = Table();
            var viewForDrag = editor.TextArea.TextView;
            var caret = last.GetRectFromCharacterIndex(9);
            var begin = last.TranslatePoint(new Point(caret.X, caret.Y + caret.Height / 2), grid);
            var finish = viewForDrag.GetVisualPosition(new ICSharpCode.AvalonEdit.TextViewPosition(
                editor.Document.GetLocation(many.IndexOf("Next") + 3)), ICSharpCode.AvalonEdit.Rendering.VisualYPosition.LineMiddle)
                - viewForDrag.ScrollOffset;
            await MarkdownDragAsync(window, grid, begin, viewForDrag.TranslatePoint(finish, grid) - begin, null, steps: 28);
            await SettleMarkdownAsync(window, editor);
            if (Copy(last) != "e\r\nEnd" + gap + "Nex") throw new Exception($"Multi drag [{Copy(last)}]");
            await SendMarkdownArrow(window, editor, Key.Right);
            editor.Select(2, "rst".Length + gap.Length + "Intro".Length);
            await SettleMarkdownAsync(window, editor);
            await Extend(Key.Right);
            await Extend(Key.Right);
            if (Keyboard.FocusedElement is not TextBox header || Copy(header) != "rst" + gap + "Intro\r\nH")
                throw new Exception("Multi-paragraph anchor did not enter table");
            for (int i = 0; i < 7; i++) await Extend(Key.Down);
            Capture(window, Path.Combine(output, "multi-through.png"));
            var joined = Copy(header);
            if (joined == null || !joined.StartsWith("rst" + gap + "Intro\r\nHead1\t") ||
                !joined.Contains("India nine\r\nEnd" + gap + "N"))
                throw new Exception($"Through multiple paragraphs [{joined}]");
            return;
        }
        if (vertical)
        {
            var last = await Start(1, 2, 3);
            var initialBytes = GC.GetTotalAllocatedBytes(true);
            var clock = System.Diagnostics.Stopwatch.StartNew();
            await Extend(Key.Down);
            clock.Stop();
            var used = GC.GetTotalAllocatedBytes(true) - initialBytes;
            var elements = Descendants<FrameworkElement>(editor).Count(e => e.IsVisible);
            var value = Field(Table(), "_selection") == null ? null : Copy(last);
            Console.WriteLine($"VerticalBoundary,{clock.Elapsed.TotalMilliseconds:F3},{used},{elements},{value == "ia nine\r\nEnd"}");
            Capture(window, Path.Combine(output, "vertical-end.png"));
            if (value != "ia nine\r\nEnd") throw new Exception($"Vertical exit [{value}]");
            await Extend(Key.Up);
            if (last.CaretIndex != 3 || last.SelectionLength != 0 || Field(Table(), "_selection") != null)
                throw new Exception("Vertical exit did not retract to original position");
            await Extend(Key.Down);
            await Remove(last, Key.Delete, "Intro\r\n\r\n| Head1", "Ind |\r\n\r\n");
            var first = await Start(0, 0, 3);
            await Extend(Key.Up);
            if (Copy(first) != "\r\nHea") throw new Exception($"Vertical header exit [{Copy(first)}]");
            await Extend(Key.Up);
            if (Copy(first) != "Intro\r\nHea") throw new Exception("Did not reach document start");
            await Extend(Key.Down);
            if (first.SelectionLength != 0 || first.CaretIndex != 3) throw new Exception("Did not return to header");
            foreach (bool beforeTable in new[] { true, false })
            {
                int origin = beforeTable ? 5 : source.Length - 1;
                Keyboard.Focus(editor.TextArea);
                editor.Select(origin, 0);
                await SettleMarkdownAsync(window, editor);
                Key direction = beforeTable ? Key.Down : Key.Up;
                Key reverse = beforeTable ? Key.Up : Key.Down;
                await Extend(direction);
                if (Keyboard.FocusedElement is not TextBox box) throw new Exception("Shift from prose missed table");
                string entry = Copy(box) ?? "";
                if (beforeTable ? !entry.StartsWith("\r\nHe") : entry != "India nine\r\nEn")
                    throw new Exception($"Vertical entry {beforeTable} [{entry}]");
                await Extend(direction);
                if (Copy(box) != (beforeTable ? "\r\nHead1\t" : "Hotel eight\tIndia nine\r\nEn"))
                    throw new Exception($"Vertical second cell [{Copy(box)}]");
                await Extend(reverse);
                if (Copy(box) != entry) throw new Exception($"Vertical reversal [{Copy(box)}] vs [{entry}]");
                await Extend(reverse);
                if (!editor.TextArea.IsKeyboardFocused || editor.CaretOffset != origin || editor.SelectionLength != 0)
                    throw new Exception("Did not retract to paragraph");
            }
            editor.Select(2, 0);
            await SettleMarkdownAsync(window, editor);
            for (int i = 0; i < 7; i++) await Extend(Key.Down);
            if (Keyboard.FocusedElement is not TextBox span || Copy(span) is not string joined ||
                !joined.StartsWith("tro\r\nHead1\tHead2\tHead3\r\nGolf seven\tHotel eight\tIndia nine\r\nE"))
                throw new Exception("Vertical traversal dropped the anchor or part of the table");
            for (int i = 0; i < 7; i++) await Extend(Key.Up);
            if (!editor.TextArea.IsKeyboardFocused || editor.CaretOffset != 2 || editor.SelectionLength != 0)
                throw new Exception("Through-table vertical reversal missed the origin");
            var longText = string.Concat(Enumerable.Repeat("word ", 110));
            var wrapped = longText + source[5..^3] + longText;
            var wrappedPath = Path.Combine(output, "vertical-boundary-wrap.md");
            File.WriteAllText(wrappedPath, wrapped);
            editor = await OpenMarkdownFixtureAsync(window, wrappedPath, wrapped);
            foreach (bool above in new[] { true, false })
            {
                var box = await Start(above ? 0 : 1, above ? 0 : 2, 3);
                var outward = above ? Key.Up : Key.Down;
                var inward = above ? Key.Down : Key.Up;
                await Extend(outward);
                var one = Copy(box) ?? "";
                await Extend(outward);
                var two = Copy(box) ?? "";
                if (one.Length < 6 || two.Length <= one.Length || two.Length >= longText.Length ||
                    !(above ? two.EndsWith(one) : two.StartsWith(one)))
                    throw new Exception($"Wrapped boundary {above} {one.Length} {two.Length}");
                Capture(window, Path.Combine(output, above ? "vertical-above.png" : "vertical-below.png"));
                await Extend(inward);
                if (Copy(box) != one) throw new Exception("Wrapped line shifted on reversal");
                await Extend(inward);
                if (box.SelectionLength != 0 || box.CaretIndex != 3 || editor.Text != wrapped)
                    throw new Exception("Did not retract through wrapped prose");
                await Extend(above ? Key.Left : Key.Right);
                await Extend(above ? Key.Left : Key.Right);
                await Extend(outward);
                if ((Copy(box)?.Length ?? 0) <= 10)
                    throw new Exception("Horizontal-to-vertical change lost the paragraph");
            }
            return;
        }

        if (fromProse)
        {
            async Task Place(int position)
            {
                Keyboard.Focus(editor.TextArea);
                editor.Select(position, 0);
                await SettleMarkdownAsync(window, editor);
            }
            string? Selected() => Keyboard.FocusedElement is TextBox box ? Copy(box) : null;
            if (through)
            {
                const string gridText = "Head1\tHead2\tHead3\r\nGolf seven\tHotel eight\tIndia nine";
                const string entire = "o\r\n" + gridText + "\r\nE";
                var brush = editor.TextArea.SelectionBrush;
                var layers = editor.TextArea.TextView.BackgroundRenderers.Count;
                void VerifyReset()
                {
                    if (editor.TextArea.TextView.BackgroundRenderers.Count != layers ||
                        !ReferenceEquals(brush, editor.TextArea.SelectionBrush))
                        throw new Exception("Through table selection left highlight behind");
                }
                async Task VerifyEdit(string expected)
                {
                    await SettleMarkdownAsync(window, editor);
                    if (editor.Text != expected || !editor.TextArea.IsKeyboardFocused ||
                        editor.CaretOffset != expected.Length - 2 || Descendants<MarkdownTableEditor>(editor).Any())
                        throw new Exception($"Through table edit [{editor.Text}] at {editor.CaretOffset}");
                    editor.Undo();
                    await SettleMarkdownAsync(window, editor);
                    if (editor.Text != source || editor.Document.UndoStack.CanUndo || Table() == null)
                        throw new Exception("Whole table undo lost source");
                }
                foreach (bool forward in new[] { true, false })
                {
                    var direction = forward ? Key.Right : Key.Left;
                    var opposite = forward ? Key.Left : Key.Right;
                    int anchor = forward ? 4 : source.Length - 2;
                    await Place(anchor);
                    await Extend(direction);
                    string partial = forward ? "o\r\n" + gridText : gridText + "\r\nE";
                    for (int step = 0; step < 24 && Selected() != partial; step++)
                        await Extend(direction, true);
                    if (Selected() != partial) throw new Exception($"Failed to reach far cell [{Selected()}]");
                    var startBytes = GC.GetTotalAllocatedBytes(true);
                    var clock = System.Diagnostics.Stopwatch.StartNew();
                    await Extend(direction, true);
                    await Extend(direction);
                    clock.Stop();
                    var deltaBytes = GC.GetTotalAllocatedBytes(true) - startBytes;
                    var elements = Descendants<FrameworkElement>(editor).Count(e => e.IsVisible);
                    Console.WriteLine($"ThroughTable,{forward},{clock.Elapsed.TotalMilliseconds:F3},{deltaBytes},{elements},{Selected() == entire}");
                    Capture(window, Path.Combine(output, forward ? "through-forward.png" : "through-backward.png"));
                    if (Selected() != entire) throw new Exception($"Stopped at edge [{Selected()}]");
                    await Extend(opposite);
                    await Extend(opposite);
                    if (Selected() != partial) throw new Exception($"Through retraction [{Selected()}]");
                    await Extend(direction);
                    await Extend(direction);
                    if (forward) ((TextBox)Keyboard.FocusedElement).RaiseEvent(CreateKey(window, Key.Delete, Keyboard.PreviewKeyDownEvent));
                    else SendUnicodeInput(GetFocus(), 0x0102, 'X', 1);
                    await VerifyEdit(forward ? "Intrnd" : "IntrXnd");
                    await Place(anchor);
                    var surface = editor.TextArea.TextView;
                    Point At(int offset) => surface.GetVisualPosition(new ICSharpCode.AvalonEdit.TextViewPosition(
                        editor.Document.GetLocation(offset)), ICSharpCode.AvalonEdit.Rendering.VisualYPosition.LineMiddle) - surface.ScrollOffset;
                    var begin = At(anchor);
                    var end = At(forward ? source.Length - 2 : 4);
                    VerifyReset();
                    await MarkdownDragAsync(window, surface, begin, end - begin, null, steps: forward ? 1 : 16);
                    await SettleMarkdownAsync(window, editor);
                    if (Selected() != entire) throw new Exception($"Through drag [{Selected()}]");
                    if (forward)
                    {
                        await SendMarkdownArrow(window, editor, direction);
                        if (!editor.TextArea.IsKeyboardFocused || editor.CaretOffset != source.Length - 2 || editor.SelectionLength != 0)
                            throw new Exception("Through collapse");
                    }
                    else
                    {
                        var data = new DataObjectPastingEventArgs(new DataObject(DataFormats.UnicodeText, "甲\r\n乙"), false, DataFormats.UnicodeText);
                        ((TextBox)Keyboard.FocusedElement).RaiseEvent(data);
                        await VerifyEdit("Intr甲\r\n乙nd");
                    }
                    VerifyReset();
                }
                return;
            }
            await Place(4);
            await Extend(Key.Right);
            var initial = GC.GetTotalAllocatedBytes(true);
            var timer = System.Diagnostics.Stopwatch.StartNew();
            await Extend(Key.Right);
            await Extend(Key.Right);
            timer.Stop();
            var allocated = GC.GetTotalAllocatedBytes(true) - initial;
            var count = Descendants<FrameworkElement>(editor).Count(e => e.IsVisible);
            var selected = Selected();
            Console.WriteLine($"ProseToTable,{timer.Elapsed.TotalMilliseconds:F3},{allocated},{count},{selected == "o\r\nH"}");
            Capture(window, Path.Combine(output, "from-before.png"));
            if (selected != "o\r\nH") throw new Exception($"Entered first cell [{selected}] {editor.SelectedText}");
            await Extend(Key.Left);
            await Extend(Key.Left);
            if (!editor.TextArea.IsKeyboardFocused || editor.SelectedText != "o" || editor.CaretOffset != 5)
                throw new Exception("Did not retract to preceding paragraph");
            await Extend(Key.Right, true);
            await Extend(Key.Right, true);
            await Extend(Key.Right);
            await Extend(Key.Right);
            if (Selected() != "o\r\nHead1\tH") throw new Exception($"Across headers [{Selected()}]");
            await Remove((TextBox)Keyboard.FocusedElement, Key.Delete, "Intr\r\n\r\n|", "India nine |\r\n\r\nEnd");
            await Place(source.Length - 2);
            await Extend(Key.Left);
            await Extend(Key.Left);
            if (Selected() != "India nine\r\nE") throw new Exception($"Entered last cell [{Selected()}]");
            await Extend(Key.Left);
            await Extend(Key.Left, true);
            Capture(window, Path.Combine(output, "from-after.png"));
            if (Selected() != "eight\tIndia nine\r\nE") throw new Exception($"Reverse across cells [{Selected()}]");
            await Extend(Key.Right, true);
            await Extend(Key.Right);
            await Extend(Key.Right);
            if (Selected() != "ndia nine\r\nE") throw new Exception($"Retracted [{Selected()}]");
            await Remove((TextBox)Keyboard.FocusedElement, Key.Back, "Intro\r\n\r\n| Head1", "\r\n\r\nnd");
            foreach (var forward in new[] { true, false })
            {
                int anchor = forward ? 4 : source.Length - 2;
                await Place(anchor);
                var surface = editor.TextArea.TextView;
                var pos = surface.GetVisualPosition(new ICSharpCode.AvalonEdit.TextViewPosition(
                    editor.Document.GetLocation(anchor)), ICSharpCode.AvalonEdit.Rendering.VisualYPosition.LineMiddle) - surface.ScrollOffset;
                var grid = Table();
                var begin = surface.TranslatePoint(pos, grid);
                var row = grid.RowDefinitions[forward ? 0 : 1];
                var stop = new Point(grid.ColumnDefinitions[1].Offset + 10, row.Offset + row.ActualHeight / 2);
                await MarkdownDragAsync(window, surface, pos, stop - begin, null, steps: 12);
                await SettleMarkdownAsync(window, editor);
                var result = Selected();
                Capture(window, Path.Combine(output, forward ? "drag-before.png" : "drag-after.png"));
                if (result != (forward ? "o\r\nHead1\t" : "Hotel eight\tIndia nine\r\nE"))
                    throw new Exception($"Drag from prose {forward} [{result}] outer [{editor.SelectedText}]");
                await SendMarkdownArrow(window, editor, forward ? Key.Left : Key.Right);
                if (!editor.TextArea.IsKeyboardFocused || editor.CaretOffset != anchor || editor.SelectionLength != 0)
                    throw new Exception("Failed to collapse to prose");
                await Task.Delay((int)GetDoubleClickTime() + 30);
                var edge = surface.GetVisualPosition(new ICSharpCode.AvalonEdit.TextViewPosition(
                    editor.Document.GetLocation(forward ? 5 : source.Length - 3)), ICSharpCode.AvalonEdit.Rendering.VisualYPosition.LineMiddle) - surface.ScrollOffset;
                await MarkdownDragAsync(window, surface, pos, stop - begin, null, steps: 12, returnTo: edge - pos);
                await SettleMarkdownAsync(window, editor);
                if (!editor.TextArea.IsKeyboardFocused || editor.SelectedText != (forward ? "o" : "E"))
                    throw new Exception($"Drag did not retract {forward} [{editor.SelectedText}]");
            }
            return;
        }

        var input = await Start(1, 1, 6);
        for (var step = 0; step < 4; step++) await Extend(Key.Right, true);
        var before = GC.GetTotalAllocatedBytes(true);
        var watch = System.Diagnostics.Stopwatch.StartNew();
        await Extend(Key.Right, true);
        await Extend(Key.Right);
        watch.Stop();
        var bytes = GC.GetTotalAllocatedBytes(true) - before;
        var visible = Descendants<FrameworkElement>(editor).Count(e => e.IsVisible);
        var copy = Copy(input);
        Console.WriteLine($"TableBoundary,{watch.Elapsed.TotalMilliseconds:F3},{bytes},{visible},{copy == "eight\tIndia nine\r\nE"}");
        Capture(window, Path.Combine(output, "boundary-after.png"));
        if (copy != "eight\tIndia nine\r\nE" || editor.Text != source) throw new Exception($"Forward copy [{copy}]");
        await Extend(Key.Left);
        await Extend(Key.Left);
        if (Copy(input) != "eight\tIndia nine") throw new Exception("Did not retract to last cell");
        await Extend(Key.Right);
        await Extend(Key.Right);
        await Remove(input, Key.Delete, "Intro\r\n\r\n| Head1 | Head2 | Head3 |", "\r\n\r\nnd");
        input = await Start(0, 1, 1);
        for (var step = 0; step < 4; step++) await Extend(Key.Left, true);
        await Extend(Key.Left);
        Capture(window, Path.Combine(output, "boundary-before.png"));
        if (Copy(input) != "o\r\nHead1\tH") throw new Exception($"Backward copy [{Copy(input)}]");
        await Remove(input, Key.Back, "Intr\r\n\r\n|", "India nine |\r\n\r\nEnd");
        input = await Start(1, 2, 5);
        await Extend(Key.Right, true);
        await Extend(Key.Right, true);
        await Extend(Key.Right, true);
        await Extend(Key.Right);
        if (Copy(input) != " nine\r\nE") throw new Exception($"Last cell copy [{Copy(input)}]");
        SendUnicodeInput(GetFocus(), 0x0102, 'X', 1);
        await SettleMarkdownAsync(window, editor);
        if (!editor.Text.Contains("IndiaX") || !editor.Text.EndsWith("\r\n\r\nnd")) throw new Exception(editor.Text);
        editor.Undo();
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != source) throw new Exception("Replacement undo lost source");
        input = await Start(0, 0, 1);
        await Extend(Key.Left);
        await Extend(Key.Left);
        await Extend(Key.Left);
        var paste = new DataObjectPastingEventArgs(new DataObject(DataFormats.UnicodeText, "甲\r\n乙"), false, DataFormats.UnicodeText);
        input.RaiseEvent(paste);
        await SettleMarkdownAsync(window, editor);
        if (!paste.CommandCancelled || editor.Text != source.Replace("Intro", "Intr甲\r\n乙").Replace("Head1", "ead1") ||
            !editor.TextArea.IsKeyboardFocused || editor.CaretOffset != "Intr甲\r\n乙".Length)
            throw new Exception("Paste into preceding paragraph " + editor.Text);
        editor.Undo();
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != source) throw new Exception("Paste undo lost source");
        var view = editor.TextArea.TextView;
        var background = editor.TextArea.SelectionBrush;
        foreach (var beforeTable in new[] { false, true })
        {
            input = await Start(beforeTable ? 0 : 1, 1, beforeTable ? 1 : 6);
            var box = input.GetRectFromCharacterIndex(input.CaretIndex);
            var begin = input.TranslatePoint(new Point(box.X + .25, box.Y + box.Height / 2), Table());
            var dest = beforeTable ? 4 : source.Length - 2;
            var location = view.GetVisualPosition(new ICSharpCode.AvalonEdit.TextViewPosition(
                editor.Document.GetLocation(dest)), ICSharpCode.AvalonEdit.Rendering.VisualYPosition.LineMiddle) - view.ScrollOffset;
            var stop = view.TranslatePoint(location, Table());
            await MarkdownDragAsync(window, Table(), begin, stop - begin, null, steps: 12);
            await SettleMarkdownAsync(window, editor);
            var expected = beforeTable ? "o\r\nHead1\tH" : "eight\tIndia nine\r\nE";
            if (Copy(input) != expected || editor.SelectedText != (beforeTable ? "o" : "E"))
                throw new Exception($"Drag {beforeTable} selected [{Copy(input)}], prose [{editor.SelectedText}]");
            await SendMarkdownArrow(window, editor, beforeTable ? Key.Left : Key.Right);
            if (!editor.TextArea.IsKeyboardFocused || editor.CaretOffset != dest || editor.SelectionLength != 0 ||
                !ReferenceEquals(background, editor.TextArea.SelectionBrush) || editor.Text != source)
                throw new Exception($"Collapse {beforeTable} missed {dest}, got {editor.CaretOffset}");
        }
    }

    private static async Task CheckTableWordSelectionAsync(MainWindow window, string output)
    {
        const string source = "Intro\n\n| Head1 | Head2 | Head3 |\n| --- | --- | --- |\n" +
            "| Alpha one | Bravo two | Charlie three |\n| Delta four | Echo five | Foxtrot six |\n" +
            "| 中文测试，一二三。hello_world + 42 | Hotel eight | India nine |\n\nEnd";
        var path = Path.Combine(output, "word-selection.md");
        File.WriteAllText(path, source);
        var editor = await OpenMarkdownFixtureAsync(window, path, source);
        var table = Descendants<MarkdownTableEditor>(editor).Single();
        table.FocusCell(2, 1);
        await SettleMarkdownAsync(window, editor);
        var input = (TextBox)Keyboard.FocusedElement;
        var failures = new List<string>();
        async Task Step(Key key, int cell, int offset, int anchor = 2)
        {
            await SendMarkdownArrow(window, editor, key, shift: true, control: true);
            var range = Field(table, "_selection");
            var ok = cell == 7 ? range == null && input.SelectionStart == Math.Min(anchor, offset) &&
                    input.SelectionLength == Math.Abs(offset - anchor)
                : Equals(range, cell < 7 ? new TableTextRange(cell, offset, 7, anchor) : new TableTextRange(7, anchor, cell, offset));
            if (!ok || !input.IsKeyboardFocused)
                failures.Add($"{key} expected {cell}:{offset}, got {range} and {input.SelectionStart}+{input.SelectionLength}");
        }

        input.CaretIndex = 9;
        var before = GC.GetTotalAllocatedBytes(true);
        var watch = System.Diagnostics.Stopwatch.StartNew();
        await Step(Key.Right, 8, 0, 9);
        await Step(Key.Right, 8, 8, 9);
        watch.Stop();
        var bytes = GC.GetTotalAllocatedBytes(true) - before;
        var visible = Descendants<FrameworkElement>(table).Count(e => e.IsVisible);
        Console.WriteLine($"WordSelection,{watch.Elapsed.TotalMilliseconds:F3},{bytes},{visible},{failures.Count == 0}");
        Capture(window, Path.Combine(output, "table-word.png"));
        await Step(Key.Left, 8, 0, 9);
        await Step(Key.Left, 7, 9, 9);
        input.CaretIndex = 2;
        await Step(Key.Right, 7, 5);
        await Step(Key.Right, 7, 9);
        await Step(Key.Right, 8, 0);
        await Step(Key.Right, 8, 8);
        await Step(Key.Left, 8, 0);
        await Step(Key.Left, 7, 9);
        await Step(Key.Left, 7, 5);
        await Step(Key.Left, 7, 0);
        await Step(Key.Left, 6, 10);
        await Step(Key.Left, 6, 6);
        await Step(Key.Left, 6, 0);
        await Step(Key.Right, 6, 6);
        await Step(Key.Right, 6, 10);
        await Step(Key.Right, 7, 0);
        await Step(Key.Right, 7, 5);
        await Step(Key.Right, 7, 9);
        await Step(Key.Right, 8, 0);
        await Step(Key.Right, 8, 8);
        await Step(Key.Right, 8, 11);
        foreach (var offset in new[] { 0, 2, 4, 5, 8, 9, 21, 23, 25 }) await Step(Key.Right, 9, offset);
        Capture(window, Path.Combine(output, "table-word-row.png"));
        if (failures.Count > 0 || editor.Text != source || editor.Document.UndoStack.CanUndo)
            throw new Exception("Ctrl+Shift word selection: " + string.Join("; ", failures.Take(5)));
        await SendMarkdownArrow(window, editor, Key.Right);
        if (!Equals((input.Parent as Border)?.Tag, (3, 0)) || input.CaretIndex != 25 || input.SelectionLength != 0)
            throw new Exception("Word selection did not collapse at the endpoint");
    }

    private static async Task CheckTableCellShortcutsAsync(MainWindow window, string output)
    {
        const string source = "Intro\n\n| Head1 | Head2 | Head3 |\n| --- | --- | --- |\n" +
            "| Alpha one | Bravo two | Charlie three |\n| Delta four | Echo five | Foxtrot six |\n" +
            "| Golf seven | Hotel eight | India nine |\n\nEnd";
        var path = Path.Combine(output, "cell-shortcuts.md");
        File.WriteAllText(path, source);
        var editor = await OpenMarkdownFixtureAsync(window, path, source);
        var table = Descendants<MarkdownTableEditor>(editor).Single();
        var failures = new List<string>();
        async Task Check(int start, Key key, int expected, int offset, int length = 0, int expand = 0)
        {
            table.FocusCell(start / 3, start % 3);
            await SettleMarkdownAsync(window, editor);
            var input = (TextBox)Keyboard.FocusedElement;
            input.Select(2, length);
            if (expand != 0)
            {
                input.CaretIndex = expand > 0 ? input.Text.Length : 0;
                for (int i = 0; i < Math.Abs(expand); i++)
                    await SendMarkdownArrow(window, editor, expand > 0 ? Key.Right : Key.Left, shift: true);
            }
            var range = Field(table, "_selection");
            if (expand != 0 && range == null) throw new Exception("Expected a cross-cell selection");
            var startBytes = GC.GetTotalAllocatedBytes(true);
            var clock = System.Diagnostics.Stopwatch.StartNew();
            await SendMarkdownArrow(window, editor, key, alt: true, control: true);
            clock.Stop();
            var bytes = GC.GetTotalAllocatedBytes(true) - startBytes;
            var visible = Descendants<FrameworkElement>(editor).Count(e => e.IsVisible);
            var active = Keyboard.FocusedElement as TextBox;
            var tag = (active?.Parent as Border)?.Tag;
            var ok = Equals(tag, (expected / 3, expected % 3)) && active?.SelectionStart == offset &&
                active.SelectionLength == (expected == start ? length : 0) &&
                Equals(Field(table, "_selection"), expected == start ? range : null);
            Console.WriteLine($"CellJump,{start},{key},{length},{expand},{clock.Elapsed.TotalMilliseconds:F3},{bytes},{visible},{ok}");
            if (!ok) failures.Add($"{start} {key} expand={expand} got {tag} {active?.SelectionStart}+{active?.SelectionLength}");
        }
        await Check(7, Key.Right, 8, 0);
        await Check(7, Key.Left, 6, 10, 2);
        await Check(2, Key.Right, 3, 0);
        await Check(3, Key.Left, 2, 5);
        await Check(8, Key.Right, 9, 0);
        await Check(9, Key.Left, 8, 11);
        await Check(0, Key.Left, 0, 2, 2);
        await Check(11, Key.Right, 11, 2, 2);
        await Check(7, Key.Right, 9, 0, expand: 2);
        await Check(7, Key.Left, 5, 13, expand: -2);
        await Check(7, Key.Right, 7, 9, expand: 1);
        if (editor.Text != source || editor.Document.UndoStack.CanUndo || failures.Count != 0)
            throw new Exception("Ctrl+Alt cell navigation failed " + string.Join("; ", failures));
        Console.WriteLine("PASS: Ctrl+Alt arrows from mid-word, cell selection, header, row edges and range endpoints.");
    }

    private static async Task CheckCellGlyphPositionAsync(MainWindow window, string output)
    {
        const string label = "Echo 参数 five";
        var wrapped = string.Join(" ", Enumerable.Repeat(label, 5));
        var source = $"Intro\n\n| {label} | {label} | {label} |\n| :--- | :---: | ---: |\n" +
            $"| {label} | {label} | {label} |\n| {wrapped} | {wrapped} | {wrapped} |\n\nEnd";
        var path = Path.Combine(output, "cell-glyphs.md");
        File.WriteAllText(path, source);
        var editor = await OpenMarkdownFixtureAsync(window, path, source);
        var table = Descendants<MarkdownTableEditor>(editor).Single();
        var root = (FrameworkElement)window.Content;
        var errors = new List<string>();
        Rect Ink(Border cell)
        {
            // Isolate glyphs from the selection, cell backgrounds and grid lines.
            var child = cell.Child;
            if (child is TextBox input)
            {
                input.CaretBrush = System.Windows.Media.Brushes.Transparent;
                input.Foreground = System.Windows.Media.Brushes.Magenta;
            }
            else ((TextBlock)child).Foreground = System.Windows.Media.Brushes.Magenta;
            root.UpdateLayout();
            var bitmap = new System.Windows.Media.Imaging.RenderTargetBitmap((int)root.ActualWidth, (int)root.ActualHeight,
                96, 96, System.Windows.Media.PixelFormats.Pbgra32);
            bitmap.Render(root);
            var p = cell.TranslatePoint(new Point(), root);
            var rect = new Int32Rect((int)p.X, (int)p.Y, (int)cell.ActualWidth, (int)cell.ActualHeight);
            var pixels = new byte[rect.Width * rect.Height * 4];
            bitmap.CopyPixels(rect, pixels, rect.Width * 4, 0);
            var bounds = Rect.Empty;
            for (int i = 0; i < pixels.Length; i += 4)
                if (pixels[i] - pixels[i + 1] > 90 && pixels[i + 2] - pixels[i + 1] > 90)
                    bounds.Union(new Point(rect.X + i / 4 % rect.Width, rect.Y + i / 4 / rect.Width));
            if (bounds.IsEmpty) throw new Exception($"No glyphs in {cell.Tag}");
            return bounds;
        }
        for (int row = 0; row < 3; row++)
        for (int col = 0; col < 3; col++)
        {
            var cell = table.Children.OfType<Border>().Single(b => Equals(b.Tag, (row, col)));
            var preview = Ink(cell);
            if (row == 2 && preview.Height < 40) throw new Exception("Cell did not wrap");
            var start = GC.GetTotalAllocatedBytes(true);
            var timer = System.Diagnostics.Stopwatch.StartNew();
            table.FocusCell(row, col, 0);
            await SettleMarkdownAsync(window, editor);
            timer.Stop();
            var bytes = GC.GetTotalAllocatedBytes(true) - start;
            var visible = Descendants<FrameworkElement>(editor).Count(e => e.IsVisible);
            var edit = Ink(cell);
            var shift = new[] { edit.Left - preview.Left, edit.Top - preview.Top, edit.Right - preview.Right, edit.Bottom - preview.Bottom };
            Console.WriteLine($"CellInk,{row},{col},{timer.Elapsed.TotalMilliseconds:F3},{bytes},{visible},{string.Join(",", shift)}");
            if (shift.Any(d => Math.Abs(d) > 1)) errors.Add($"{cell.Tag} {preview} -> {edit}");
        }
        if (editor.Text != source || errors.Count > 0) throw new Exception("Moving cell glyphs " + string.Join("; ", errors));
    }

    private static async Task CheckTableMoveSelectionAsync(MainWindow window, string output)
    {
        var failures = new List<string>();
        foreach (var same in new[] { false, true })
        {
            var source = same
                ? "Intro\n\n| A | A |\n| --- | --- |\n| Echo five | Echo five |\n| Echo five | Echo five |\n\nEnd"
                : "Intro\n\n| A | B |\n| --- | --- |\n| Echo five | Bravo |\n| Delta | Golf |\n\nEnd";
            var path = Path.Combine(output, $"move-{same}.md");
            File.WriteAllText(path, source);
            var editor = await OpenMarkdownFixtureAsync(window, path, source);
            var table = Descendants<MarkdownTableEditor>(editor).Single();
            table.FocusCell(1, 0, 2);
            await SettleMarkdownAsync(window, editor);
            var initial = editor.Document.UndoStack.CanUndo;
            foreach (var (key, row, col, length) in new[] {
                (Key.Right, 1, 1, 0), (Key.Down, 2, 1, 0), (Key.Left, 2, 0, 2), (Key.Up, 1, 0, 2) })
            {
                ((TextBox)Keyboard.FocusedElement).Select(2, length);
                var start = GC.GetTotalAllocatedBytes(true);
                var timer = System.Diagnostics.Stopwatch.StartNew();
                await SendMarkdownArrow(window, editor, key, alt: true);
                timer.Stop();
                var bytes = GC.GetTotalAllocatedBytes(true) - start;
                var visible = Descendants<FrameworkElement>(editor).Count(e => e.IsVisible);
                var input = (TextBox)Keyboard.FocusedElement;
                var tag = (input.Parent as Border)?.Tag;
                var ok = Equals(tag, (row, col)) && input.Text == "Echo five" &&
                    input.SelectionStart == 2 && input.SelectionLength == length;
                Console.WriteLine($"MoveCell,{same},{key},{timer.Elapsed.TotalMilliseconds:F3},{bytes},{visible},{ok}");
                if (!ok) failures.Add($"same={same}, Alt+{key} at {tag}, selection {input.SelectionStart}+{input.SelectionLength}");
                if (key == Key.Left && !same) Capture(window, Path.Combine(output, "moved-selection.png"));
            }
            if (editor.Text != source || same && initial != editor.Document.UndoStack.CanUndo)
                throw new Exception("Moving equal cells changed the undo state or round trip lost source");
        }
        if (failures.Count != 0) throw new Exception(string.Join(Environment.NewLine, failures));

        const string multiline = "Intro\r\n\r\n| A | B |\r\n| --- | --- |\r\n| 首行<br />Echo five | Bravo |\r\n\r\nEnd";
        var file = Path.Combine(output, "move-break.md");
        File.WriteAllText(file, multiline);
        var document = await OpenMarkdownFixtureAsync(window, file, multiline);
        Descendants<MarkdownTableEditor>(document).Single().FocusCell(1, 0);
        await SettleMarkdownAsync(window, document);
        var active = (TextBox)Keyboard.FocusedElement;
        active.Select(active.Text.IndexOf("Echo", StringComparison.Ordinal), 4);
        await SendMarkdownArrow(window, document, Key.Right, alt: true);
        if (Keyboard.FocusedElement is not TextBox { SelectedText: "Echo" } ||
            !document.Text.Contains("| Bravo | 首行<br />Echo five |"))
            throw new Exception("Column move lost the selection after a cell break");
        document.Document.UndoStack.Undo();
        await SettleMarkdownAsync(window, document);
        if (document.Text != multiline) throw new Exception("One undo did not restore the original row");
        Console.WriteLine("PASS: Alt+arrow preserves caret and selection, identical cells, multiline selection and undo.");
    }

    private static async Task CheckTableStructureAsync(MainWindow window, string output)
    {
        var path = Path.Combine(Directory.CreateDirectory(Path.Combine(output, "table-fixture")).FullName, "table.md");
        const string before = "表格之前\r\n\r\n";
        const string after = "\r\n\r\n表格之后";
        const string tableText = "| 项目 | 编号 | 说明 |\r\n| :--- | :---: | ---: |\r\n| 左\\|右 | 1 | $x^2$ |\r\n| [链接](a.md) | 2 | 文字 |";
        var original = before + tableText + after;
        foreach (var nl in new[] { "\r\n", "\n" })
        {
            void CheckFormat(string[] lines, string[] expected)
            {
                var source = string.Join(nl, lines);
                var formatted = string.Join(nl, expected);
                foreach (var input in new[] { source, formatted })
                    if (MarkdownTableLayout.Parse(input)?.Change(TableAction.Format, 1, 1)?.Markdown != formatted)
                        throw new Exception($"Table formatting mismatch: {MarkdownTableLayout.Parse(input)?.Change(TableAction.Format, 1, 1)?.Markdown}");
            }
            CheckFormat(["| 名称 | 数量 | 单位 |", "| :--- | ---: | :---: |", @"| 苹果\|果 | 12 | 个 |", "| 梨 | 3 | `abc` |"],
                ["| 名称     | 数量 | 单位  |", "| :------- | ---: | :---: |", @"| 苹果\|果 |   12 |  个   |", "| 梨       |    3 | `abc` |"]);
            CheckFormat(["| A | B | C | D |", "| --- | :--- | ---: | :---: |", "| a | b | c | d |", "| | z | 1 | zz |"],
                ["| A    | B    |    C |  D   |", "| ---- | :--- | ---: | :--: |", "| a    | b    |    c |  d   |", "|      | z    |    1 |  zz  |"]);
            var headerOnly = "| A | B |" + nl + "| --- | :--- |";
            if (MarkdownTableLayout.Parse(headerOnly) is { } header &&
                header.Change(TableAction.Format, 0, 0)?.Markdown != "| A    | B    |" + nl + "| ---- | :--- |")
                throw new Exception("Header-only format duplicated its divider");
            var head = "项目  | 详细 " + nl + ":------|-----:";
            var one = @"甲\|乙 |  纸<br />笔  ";
            var two = "| 丙   | $x^2$  |";
            var sample = head + nl + one + nl + two;
            var parsed = MarkdownTableLayout.Parse(sample) ?? throw new Exception("Missing irregular table");
            var added = parsed.Change(TableAction.InsertBelow, 1, 1);
            if (added?.Markdown != head + nl + one + nl + "|  |  |" + nl + two ||
                MarkdownTableLayout.Parse(added.Value.Markdown)?.Change(TableAction.DeleteRow, 2, 1)?.Markdown != sample ||
                parsed.Change(TableAction.MoveRow, 1, 1, 2)?.Markdown != head + nl + two + nl + one)
                throw new Exception($"Row action rewrote untouched Markdown: {added?.Markdown}");
        }
        File.WriteAllText(path, original);
        var editor = await OpenMarkdownFixtureAsync(window, path, original);
        editor.CaretOffset = 1;
        await SettleMarkdownAsync(window, editor);
        MarkdownTableEditor Table() => Descendants<MarkdownTableEditor>(editor).Single();
        MarkdownTableLayout Model() => MarkdownTableLayout.Parse(Table().Source)!;
        async Task Act(TableAction action, int row, int column, int target = 0, int width = 0)
        {
            var old = editor.Text;
            Table().Execute(action, target, width);
            await SettleMarkdownAsync(window, editor);
            if (old == editor.Text || !editor.Text.StartsWith(before) || !editor.Text.EndsWith(after))
                throw new Exception($"Table command {action} didn't preserve surroundings or didn't run");
            if (action == TableAction.DeleteTable) return;
            var input = Descendants<TextBox>(Table()).SingleOrDefault();
            if (input?.IsKeyboardFocused != true || input.Parent is not Border cell || !Equals(cell.Tag, (row, column)))
                throw new Exception($"Cell focus lost after {action}, active={Keyboard.FocusedElement}, cell={(input?.Parent as Border)?.Tag}");
        }
        Task Arrow(Key key, bool alt = false) => SendMarkdownArrow(window, editor, key, alt);
        TextBox RequireCell(int row, int column, bool end = false)
        {
            if (Keyboard.FocusedElement is not TextBox input || input.Parent is not Border cell ||
                !Equals(cell.Tag, (row, column)) || input.SelectionLength > 0 || input.CaretIndex != (end ? input.Text.Length : 0))
                throw new Exception($"Expected {(row, column)}, end={end}, got {Keyboard.FocusedElement}");
            return input;
        }
        editor.CaretOffset = 4;
        await Arrow(Key.Right);
        var headerInput = RequireCell(0, 0);
        var navigationErrors = new List<string>();
        async Task ControlKey(Key key, int row, int column, bool end, int documentOffset = -1)
        {
            Table().EnterFromEdge(false);
            await SettleMarkdownAsync(window, editor);
            await Arrow(Key.Down);
            var firstBody = RequireCell(1, 0);
            firstBody.CaretIndex = firstBody.Text.Length;
            await Arrow(Key.Right);
            var input = RequireCell(1, 1);
            input.CaretIndex = key == Key.Right ? input.Text.Length : 0;
            var bytes = GC.GetTotalAllocatedBytes(true);
            var clock = System.Diagnostics.Stopwatch.StartNew();
            await SendMarkdownArrow(window, editor, key, control: true);
            clock.Stop();
            var allocated = GC.GetTotalAllocatedBytes(true) - bytes;
            Console.WriteLine($"TableCtrl,{key},{clock.Elapsed.TotalMilliseconds:F2},{allocated},{Descendants<FrameworkElement>(editor).Count(x => x.IsVisible)}");
            var actual = Keyboard.FocusedElement as TextBox;
            var tag = (actual?.Parent as Border)?.Tag;
            if (editor.Text != original || (documentOffset >= 0
                ? !editor.TextArea.IsKeyboardFocused || editor.CaretOffset != documentOffset
                : actual == null || !Equals(tag, (row, column)) || actual.CaretIndex != (end ? actual.Text.Length : 0)))
                navigationErrors.Add($"Ctrl+{key} got {tag} at {actual?.CaretIndex}, outer {editor.CaretOffset}");
            if (key is Key.Down or Key.End) Capture(window, Path.Combine(output, $"table-ctrl-{key}.png"));
        }
        await ControlKey(Key.Left, 1, 0, true);
        await ControlKey(Key.Right, 1, 2, false);
        await ControlKey(Key.Up, 1, 0, true);
        await ControlKey(Key.Down, 1, 2, false);
        await ControlKey(Key.Home, -1, -1, false, 0);
        await ControlKey(Key.End, -1, -1, false, original.Length);
        if (navigationErrors.Count > 0) throw new Exception(string.Join(Environment.NewLine, navigationErrors));
        Table().EnterFromEdge(false);
        await SettleMarkdownAsync(window, editor);
        headerInput = RequireCell(0, 0);
        headerInput.SelectAll();
        var collapse = CreateKey(window, Key.Right, Keyboard.PreviewKeyDownEvent);
        headerInput.RaiseEvent(collapse);
        if (collapse.Handled || !headerInput.IsKeyboardFocused) throw new Exception("Arrow hijacked selection");
        headerInput.Select(headerInput.Text.Length, 0);
        await Arrow(Key.Right);
        RequireCell(0, 1);
        await Arrow(Key.Down);
        RequireCell(1, 1);
        await Arrow(Key.Left);
        RequireCell(1, 0, true);
        await Arrow(Key.Up);
        RequireCell(0, 0, true);
        await Arrow(Key.Up);
        if (!editor.TextArea.IsKeyboardFocused || editor.CaretOffset != 4) throw new Exception("Up missed preceding paragraph");
        editor.CaretOffset = original.Length - 4;
        await Arrow(Key.Left);
        await Arrow(Key.Right);
        if (!editor.TextArea.IsKeyboardFocused || editor.CaretOffset != original.Length - 4)
            throw new Exception("Right missed following paragraph");
        var edgeText = "The preceding text\r\n\r\n" + tableText.Replace("项目", "Echo five") + after;
        editor.Document.Text = edgeText;
        editor.CaretOffset = 0;
        await SettleMarkdownAsync(window, editor);
        Table().EnterFromEdge(false);
        await SettleMarkdownAsync(window, editor);
        var wordCell = RequireCell(0, 0);
        wordCell.CaretIndex = 2;
        await SendMarkdownArrow(window, editor, Key.Right, control: true);
        if (!wordCell.IsKeyboardFocused || wordCell.CaretIndex != 5) throw new Exception("Ctrl+Right skipped cell word");
        wordCell.CaretIndex = 1;
        var edgeView = editor.TextArea.TextView;
        var cellX = wordCell.TranslatePoint(wordCell.GetRectFromCharacterIndex(1).TopLeft, edgeView).X;
        await SendMarkdownArrow(window, editor, Key.Up, control: true);
        var exitX = edgeView.GetVisualPosition(editor.TextArea.Caret.Position, ICSharpCode.AvalonEdit.Rendering.VisualYPosition.LineMiddle).X;
        if (!editor.TextArea.IsKeyboardFocused || editor.TextArea.Caret.Line != 1 || Math.Abs(cellX - exitX) > 12)
            throw new Exception($"Ctrl+Up left table at {exitX} instead of {cellX}");
        Table().EnterFromEdge(true);
        await SettleMarkdownAsync(window, editor);
        await SendMarkdownArrow(window, editor, Key.Down, control: true);
        if (!editor.TextArea.IsKeyboardFocused || editor.CaretOffset != edgeText.Length || editor.Text != edgeText)
            throw new Exception("Ctrl+Down missed following paragraph end");
        editor.Document.Text = tableText;
        editor.CaretOffset = 0;
        await SettleMarkdownAsync(window, editor);
        Table().EnterFromEdge(false);
        await SettleMarkdownAsync(window, editor);
        await SendMarkdownArrow(window, editor, Key.Left, control: true);
        RequireCell(0, 0);
        await SendMarkdownArrow(window, editor, Key.End, control: true);
        RequireCell(2, 2, true);
        await SendMarkdownArrow(window, editor, Key.Right, control: true);
        RequireCell(2, 2, true);
        await SendMarkdownArrow(window, editor, Key.Home, control: true);
        if (!editor.TextArea.IsKeyboardFocused || editor.CaretOffset != 0 || editor.Text != tableText)
            throw new Exception("Ctrl+Home failed at a table-only document");
        var mixed = before + tableText + "\r\n\r\n~~~js\r\nabc\r\ndef\r\n~~~" + after;
        editor.Document.Text = mixed;
        editor.CaretOffset = mixed.Length - 4;
        await SettleMarkdownAsync(window, editor);
        await Arrow(Key.Up);
        var body = Descendants<MarkdownCodeEditor>(editor).Single().Body;
        if (!body.TextArea.IsKeyboardFocused || body.CaretOffset != "~~~js\r\nabc\r\ndef\r\n~~~".Length) throw new Exception("Up missed code end");
        body.CaretOffset = 0;
        await Arrow(Key.Left);
        RequireCell(2, 2, true);
        await Arrow(Key.Down);
        if (!body.TextArea.IsKeyboardFocused || body.CaretOffset != 0) throw new Exception("Down missed code start");
        body.CaretOffset = body.Document.TextLength;
        await Arrow(Key.Down);
        if (editor.Text != mixed || !editor.TextArea.IsKeyboardFocused || editor.CaretOffset != mixed.Length - 4)
            throw new Exception("Leaving code lost paragraph or changed Markdown");
        var wrapped = new string('甲', 110);
        var longCode = string.Join("\r\n", Enumerable.Range(1, 100).Select(n => $"let x{n} = {n};"));
        var tall = mixed.Replace("项目", wrapped).Replace("abc\r\ndef", longCode);
        editor.Document.Text = tall;
        editor.CaretOffset = 4;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        await Arrow(Key.Down);
        var multi = RequireCell(0, 0);
        if (multi.LineCount < 2) throw new Exception("Expected a wrapped header");
        await Arrow(Key.Down);
        if (!multi.IsKeyboardFocused || multi.CaretIndex == 0) throw new Exception("Skipped a wrapped line");
        multi.CaretIndex = multi.Text.Length;
        await Arrow(Key.Down);
        RequireCell(1, 0);
        await Arrow(Key.Down);
        RequireCell(2, 0);
        await Arrow(Key.Down);
        body = Descendants<MarkdownCodeEditor>(editor).Single().Body;
        void VisibleCode(int offset)
        {
            var view = body.TextArea.TextView;
            var outer = editor.TextArea.TextView;
            var p = view.GetVisualPosition(body.TextArea.Caret.Position, ICSharpCode.AvalonEdit.Rendering.VisualYPosition.LineMiddle);
            var y = view.TranslatePoint(p - view.ScrollOffset, outer).Y;
            if (!body.TextArea.IsKeyboardFocused || body.CaretOffset != offset || y < 0 || y >= outer.ActualHeight)
                throw new Exception($"Code caret {body.CaretOffset} expected {offset}, y={y}, viewport={outer.ActualHeight}");
        }
        VisibleCode(0);
        Capture(window, Path.Combine(output, "arrow-entry.png"));
        await Arrow(Key.Down);
        VisibleCode(body.Document.GetLineByNumber(2).Offset);
        Keyboard.Focus(editor.TextArea);
        editor.CaretOffset = tall.Length - 4;
        editor.TextArea.Caret.BringCaretToView();
        await SettleMarkdownAsync(window, editor);
        await Arrow(Key.Up);
        body = Descendants<MarkdownCodeEditor>(editor).Single().Body;
        VisibleCode(("~~~js\r\n" + longCode + "\r\n~~~").Length);
        Capture(window, Path.Combine(output, "arrow-back.png"));
        await Arrow(Key.Right);
        if (editor.Text != tall || !editor.TextArea.IsKeyboardFocused || editor.CaretOffset != tall.Length - 4)
            throw new Exception("Navigation changed the document or missed the last paragraph");
        var wide = before + MarkdownTableLayout.EmptyTable(32, 10, "\r\n") + after;
        editor.Document.Text = wide;
        editor.CaretOffset = wide.Length - 4;
        editor.TextArea.Caret.BringCaretToView();
        await SettleMarkdownAsync(window, editor);
        async Task EnterCorner(Key key, int row, int column)
        {
            await Arrow(key);
            var corner = RequireCell(row, column);
            var outer = editor.TextArea.TextView;
            var bounds = corner.TransformToAncestor(outer).TransformBounds(new Rect(corner.RenderSize));
            if (bounds.Left < -1 || bounds.Right > outer.ActualWidth + 1 || bounds.Top < -1 || bounds.Bottom > outer.ActualHeight + 1)
                throw new Exception($"Arrow reached offscreen cell {row},{column} at {bounds}, viewport={outer.RenderSize}");
        }
        await EnterCorner(Key.Up, 31, 9);
        await EnterCorner(Key.Left, 31, 8);
        await EnterCorner(Key.Up, 30, 8);
        Capture(window, Path.Combine(output, "arrow-wide.png"));
        Keyboard.Focus(editor.TextArea);
        editor.CaretOffset = 4;
        editor.TextArea.Caret.BringCaretToView();
        await SettleMarkdownAsync(window, editor);
        await EnterCorner(Key.Down, 0, 0);
        await EnterCorner(Key.Right, 0, 1);
        if (editor.Text != wide) throw new Exception("Arrows edited empty cells");
        Keyboard.Focus(editor.TextArea);
        editor.Document.Text = original;
        editor.CaretOffset = 1;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        Console.WriteLine("PASS: arrow traversal of table, adjacent numbered fence and prose.");
        await CheckMarkdownEmphasisAsync(window, editor, output);
        await CheckTableRangeAsync(window, editor, output);
        Keyboard.Focus(editor.TextArea);
        editor.Document.Text = original;
        editor.CaretOffset = 1;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        await MarkdownDragAsync(window, Table(), new Point(40, 2), new Vector(Table().ActualWidth * 2 / 3, 0), null);
        await SettleMarkdownAsync(window, editor);
        if (Model().Rows[0].Cells[2].Text != "项目") throw new Exception("Column edge drag failed");
        editor.Document.UndoStack.Undo();
        await SettleMarkdownAsync(window, editor);
        await MarkdownDragAsync(window, Table(), new Point(3, 55), new Vector(0, 37), null);
        await SettleMarkdownAsync(window, editor);
        if (Model().Rows[2].Cells[1].Text != "1") throw new Exception("Row edge drag failed");
        editor.Document.UndoStack.Undo();
        await SettleMarkdownAsync(window, editor);
        Table().FocusCell(1, 0);
        await SettleMarkdownAsync(window, editor);
        async Task InvokeMenu(string title)
        {
            var toolbar = Descendants<MarkdownTableEditor.TableTools>(window).Single();
            var button = Descendants<Button>(toolbar).Single(b => b.ToolTip as string == "更多表格操作");
            button.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            await SettleMarkdownAsync(window, editor);
            var menu = PresentationSource.CurrentSources.OfType<HwndSource>()
                .Where(s => s.Dispatcher == window.Dispatcher && s.RootVisual != null)
                .SelectMany(s => Descendants<ContextMenu>(s.RootVisual))
                .Single(m => m.PlacementTarget == button && m.IsOpen);
            var command = menu.Items.OfType<MenuItem>().Single(m => m.Header as string == title);
            if (!command.IsEnabled || !command.IsVisible) throw new Exception($"Table menu unavailable: {title}");
            if (title == "复制表格")
            {
                var bitmap = new System.Windows.Media.Imaging.RenderTargetBitmap((int)Math.Ceiling(menu.ActualWidth),
                    (int)Math.Ceiling(menu.ActualHeight), 96, 96, System.Windows.Media.PixelFormats.Pbgra32);
                bitmap.Render(menu);
                var encoder = new System.Windows.Media.Imaging.PngBitmapEncoder();
                encoder.Frames.Add(System.Windows.Media.Imaging.BitmapFrame.Create(bitmap));
                using var file = File.Create(Path.Combine(output, "table-menu.png"));
                encoder.Save(file);
            }
            command.RaiseEvent(new RoutedEventArgs(MenuItem.ClickEvent));
            menu.IsOpen = false;
            await SettleMarkdownAsync(window, editor);
        }
        var table = Table();
        string? copied = null;
        void Inspect(object sender, DataObjectCopyingEventArgs args)
        {
            args.CancelCommand();
            copied = args.DataObject.GetData(DataFormats.UnicodeText) as string;
        }
        DataObject.AddCopyingHandler(table, Inspect);
        try { await InvokeMenu("复制表格"); }
        finally { DataObject.RemoveCopyingHandler(table, Inspect); }
        if (copied != tableText || editor.Text != original) throw new Exception($"Copy table changed content: {copied}");
        await InvokeMenu("格式化表格源码");
        if (editor.Text == original || !editor.Text.StartsWith(before) || !editor.Text.EndsWith(after) ||
            Keyboard.FocusedElement is not TextBox { Parent: Border active } || !Equals(active.Tag, (1, 0)))
            throw new Exception("Format lost cell focus or document context");
        if (Model().Rows[2].Cells[0].Markdown != "[链接](a.md)" || Model().Rows[1].Cells[2].Markdown != "$x^2$")
            throw new Exception("Format lost markup");
        editor.Document.UndoStack.Undo();
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != original) throw new Exception("Format undo lost source");
        Table().FocusCell(1, 0);
        await SettleMarkdownAsync(window, editor);
        foreach (var (key, row, col) in new[] { (Key.Up, 1, 0), (Key.Left, 1, 0), (Key.Down, 2, 0), (Key.Right, 2, 1), (Key.Up, 1, 1), (Key.Left, 1, 0) })
        {
            await Arrow(key, true);
            if (Model().Rows[row].Cells[col].Markdown != @"左\|右" ||
                Keyboard.FocusedElement is not TextBox { Parent: Border parent } || !Equals(parent.Tag, (row, col)))
                throw new Exception($"Alt+{key} lost cell content or focus");
        }
        if (editor.Text != original) throw new Exception("Moving rows and columns did not round trip");
        Capture(window, Path.Combine(output, "table-tools.png"));
        var tools = Descendants<MarkdownTableEditor.TableTools>(window).Single();
        var align = Descendants<Button>(tools).Single(b => b.ToolTip as string == "居中对齐");
        var hit = window.InputHitTest(align.TranslatePoint(new Point(align.ActualWidth / 2, align.ActualHeight / 2), window));
        if (hit is not DependencyObject node || node != align && !align.IsAncestorOf(node))
            throw new Exception($"Toolbar alignment button obscured by {hit}");
        align.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        await SettleMarkdownAsync(window, editor);
        if (Model().Columns[0] != TableColumnAlign.Center) throw new Exception("Alignment was not written");
        await Act(TableAction.MoveColumn, 1, 2, 2);
        if (Model().Columns[2] != TableColumnAlign.Center || Model().Rows[1].Cells[2].Markdown != @"左\|右" ||
            Model().Rows[2].Cells[2].Markdown != "[链接](a.md)") throw new Exception("Moved column lost markup or alignment");
        await Act(TableAction.MoveRow, 2, 2, 2);
        if (Model().Rows[2].Cells[1].Markdown != "$x^2$") throw new Exception("Moved row lost math");
        var beforeInsert = editor.Text;
        Table().FocusCell(1, 2);
        await SettleMarkdownAsync(window, editor);
        Descendants<TextBox>(Table()).Single().Select(0, 0);
        RequireCell(1, 2);
        await InsertTableRowAsync(window, editor);
        RequireCell(2, 0);
        SendUnicodeInput(GetFocus(), 0x0102, '新', 1);
        await SettleMarkdownAsync(window, editor);
        if (Model().Rows.Count != 4 || Model().Rows[2].Cells[0].Text != "新" ||
            Model().Rows[3].Cells[1].Markdown != "$x^2$") throw new Exception("Ctrl+Enter overwrote an adjacent row");
        Capture(window, Path.Combine(output, "table-insert-key.png"));
        editor.Document.UndoStack.Undo();
        await SettleMarkdownAsync(window, editor);
        editor.Document.UndoStack.Undo();
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != beforeInsert) throw new Exception("Ctrl+Enter undo changed original table");
        Table().FocusCell(2, 2);
        await SettleMarkdownAsync(window, editor);
        RevisionShortcut(window, Descendants<TextBox>(Table()).Single(), Key.Enter);
        await SettleMarkdownAsync(window, editor);
        if (Model().Rows.Count != 4) throw new Exception("Ctrl+Enter failed to add a row");
        RequireCell(3, 0);
        SendUnicodeInput(GetFocus(), 0x0102, '新', 1);
        await SettleMarkdownAsync(window, editor);
        if (Model().Rows[3].Cells[0].Text != "新" || Model().Rows[3].Cells[2].Text != "")
            throw new Exception("Text following Ctrl+Enter missed the first cell");
        editor.Document.UndoStack.Undo();
        await SettleMarkdownAsync(window, editor);
        editor.Document.UndoStack.Undo();
        await SettleMarkdownAsync(window, editor);
        Table().FocusCell(2, 2);
        await Act(TableAction.InsertAbove, 2, 2);
        await Act(TableAction.InsertRight, 2, 3);
        await Act(TableAction.DeleteColumn, 2, 2);
        await Act(TableAction.DeleteRow, 2, 2);
        await Act(TableAction.Resize, 2, 2, 4, 12);
        Table().FocusCell(3, 11);
        await SettleMarkdownAsync(window, editor);
        var scroll = Descendants<ScrollViewer>(editor).Single(v => v.Content == Table());
        if (scroll.HorizontalOffset <= 0) throw new Exception("Last cell not brought into view");
        Capture(window, Path.Combine(output, "table-wide.png"));
        foreach (var right in new[] { true, false })
        {
            var prior = scroll.HorizontalOffset;
            await MarkdownDragAsync(window, scroll, new Point(scroll.ViewportWidth * .42, 52), new Vector(56, 0), right);
            await SettleMarkdownAsync(window, editor);
            if (Math.Abs(scroll.HorizontalOffset - prior + 56) > 1)
                throw new Exception($"Wide table chord: {prior} -> {scroll.HorizontalOffset}");
        }
        Table().FocusCell(3, 11);
        await SettleMarkdownAsync(window, editor);
        var tab = CreateKey(window, Key.Tab, Keyboard.PreviewKeyDownEvent);
        Descendants<TextBox>(Table()).Single().RaiseEvent(tab);
        await SettleMarkdownAsync(window, editor);
        if (!tab.Handled || Model().Rows.Count != 5 || Descendants<TextBox>(Table()).Single().Parent is not Border first ||
            !Equals(first.Tag, (4, 0))) throw new Exception("Last Tab did not create and focus the next row");
        await Act(TableAction.DeleteTable, 0, 0);
        if (editor.Text != before + after) throw new Exception("Whole table deletion affected adjacent text");
        for (var i = 0; i < 10; i++) editor.Document.UndoStack.Undo();
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != original) throw new Exception("Undo did not restore original bytes");
        editor.Document.Text = "";
        Keyboard.Focus(editor.TextArea);
        await SettleMarkdownAsync(window, editor);
        var choose = window.Dispatcher.InvokeAsync(() =>
        {
            var dialog = window.OwnedWindows.OfType<TableSizeWindow>().Single();
            try
            {
                dialog.UpdateLayout();
                var fields = Descendants<TextBox>(dialog).ToArray();
                fields[0].Text = "7";
                fields[1].Text = "11";
                dialog.UpdateLayout();
                Capture(dialog, Path.Combine(output, "table-size.png"));
                Descendants<Button>(dialog).Single(button => button.IsDefault).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            }
            finally { if (dialog.IsVisible) dialog.Close(); }
        }, System.Windows.Threading.DispatcherPriority.ApplicationIdle);
        RevisionShortcut(window, editor.TextArea, Key.T);
        await choose;
        await SettleMarkdownAsync(window, editor);
        if (Model().Rows.Count != 12 || Model().Columns.Count != 7) throw new Exception("Ctrl+T custom size failed");
        editor.Document.Text = "| 类型 | 内容 |";
        editor.CaretOffset = editor.Document.TextLength;
        Keyboard.Focus(editor.TextArea);
        await SettleMarkdownAsync(window, editor);
        var enter = CreateKey(window, Key.Enter, Keyboard.PreviewKeyDownEvent);
        editor.TextArea.RaiseEvent(enter);
        await SettleMarkdownAsync(window, editor);
        if (!enter.Handled || Model().Rows.Count != 2 || Model().Columns.Count != 2)
            throw new Exception("Header + Enter did not create table");
        RevisionShortcut(window, Descendants<TextBox>(Table()).Single(), Key.S);
        await WaitUntilAsync(() => File.ReadAllText(path) == editor.Text.ReplaceLineEndings("\r\n"),
            "Ctrl+S did not write the new table to disk.");
        Console.WriteLine("PASS: Markdown table creation, toolbar, alignment, insert/delete/move, resize, last Tab, scroll, focus and undo.");
    }
}
