using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using TeXeed.App;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static async Task CheckNestedTableSelectionAsync(MainWindow window, string output)
    {
        foreach (var (name, lead, indent, gap, nl) in new[] {
            ("bullet", "- ", "  ", "", "\r\n"),
            ("quote", "> ", "> ", ">", "\n"),
            ("ordered", "1. ", "   ", "", "\n"),
            ("deep", "- Parent\n  1. ", "     ", "", "\n"),
            ("double", "> > ", "> > ", "> >", "\r\n") })
        {
            var source = string.Join(nl, "Intro", "", lead + "List", gap, indent + "| A | B |",
                indent + "|---|---|", indent + "| Alpha | Bravo |", gap, indent + "Next", "", "End");
            var path = Path.Combine(output, "selection-" + name + ".md");
            File.WriteAllText(path, source);
            var editor = await OpenMarkdownFixtureAsync(window, path, source);
            MarkdownTableEditor Table() => Descendants<MarkdownTableEditor>(editor).Single();
            Task Shift(Key key) => SendMarkdownArrow(window, editor, key, shift: true);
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
            async Task Undo()
            {
                editor.TextArea.Focus();
                editor.Undo();
                await SettleMarkdownAsync(window, editor);
                if (editor.Text != source || editor.Document.UndoStack.CanUndo) throw new Exception(name + " mixed undo " + editor.Text);
            }
            for (int i = 0; i < 6; i++)
            {
                Table().FocusCell(0, 0, 1);
                await SettleMarkdownAsync(window, editor);
                var box = (TextBox)Keyboard.FocusedElement;
                var before = GC.GetTotalAllocatedBytes(true);
                var watch = Stopwatch.StartNew();
                for (int step = 0; step < 4; step++) await Shift(Key.Left);
                await SettleMarkdownAsync(window, editor);
                watch.Stop();
                var bytes = GC.GetTotalAllocatedBytes(true) - before;
                var count = Descendants<FrameworkElement>(editor).Count(e => e.IsVisible);
                Console.WriteLine($"NestedSelection,{name},{i},{watch.Elapsed.TotalMilliseconds:F3},{bytes},{count}");
                if (i == 0) Capture(window, Path.Combine(output, name + "-mixed.png"));
                if (editor.SelectedText != "t" || box.SelectedText != "A")
                    throw new Exception($"{name} reverse [{editor.SelectedText}] [{box.SelectedText}]");
                if (i == 0)
                {
                    if (Copy(box) != "t\r\nA") throw new Exception(name + " copy");
                    await Shift(Key.Right);
                    await Shift(Key.Right);
                    if (Copy(box) != "A") throw new Exception(name + " retract");
                    await Shift(Key.Left);
                    await Shift(Key.Left);
                }
                if (i == 5)
                    box.RaiseEvent(new DataObjectPastingEventArgs(new DataObject(DataFormats.UnicodeText, "甲\r\n乙"), false, DataFormats.UnicodeText));
                else box.RaiseEvent(CreateKey(window, Key.Delete, Keyboard.PreviewKeyDownEvent));
                await SettleMarkdownAsync(window, editor);
                if (editor.Text != source.Replace("List", i == 5 ? "Lis甲" + nl + indent + "乙" : "Lis").Replace("| A |", "|  |"))
                    throw new Exception(name + " delete " + editor.Text);
                await Undo();
            }
            Table().FocusCell(1, 1, 4);
            await SettleMarkdownAsync(window, editor);
            for (int step = 0; step < 4; step++) await Shift(Key.Right);
            if (editor.SelectedText != "N") throw new Exception(name + " forward [" + editor.SelectedText + "]");
            SendUnicodeInput(GetFocus(), 0x0102, 'X', 1);
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != source.Replace("Bravo", "BravX").Replace("Next", "ext"))
                throw new Exception(name + " replace " + editor.Text);
            await Undo();

            var anchor = source.IndexOf("List", StringComparison.Ordinal) + 3;
            editor.Select(anchor, 0);
            await SettleMarkdownAsync(window, editor);
            for (int step = 0; step < 3; step++) await Shift(Key.Right);
            if (Keyboard.FocusedElement is not TextBox from || Copy(from) != "t\r\nA")
                throw new Exception(name + " enter from prose " + editor.SelectedText);
            await Shift(Key.Left);
            await Shift(Key.Left);
            if (editor.SelectedText != "t" || !editor.TextArea.IsKeyboardFocused) throw new Exception(name + " reverse");
            editor.Select(anchor, 0);
            await SettleMarkdownAsync(window, editor);
            var view = editor.TextArea.TextView;
            var point = view.GetVisualPosition(new ICSharpCode.AvalonEdit.TextViewPosition(editor.Document.GetLocation(anchor)),
                ICSharpCode.AvalonEdit.Rendering.VisualYPosition.LineMiddle) - view.ScrollOffset;
            var table = Table();
            var row = table.RowDefinitions[0];
            var end = new Point(table.ColumnDefinitions[1].Offset + 10, row.Offset + row.ActualHeight / 2);
            await MarkdownDragAsync(window, view, point, end - view.TranslatePoint(point, table), null, steps: 12);
            await SettleMarkdownAsync(window, editor);
            if (Keyboard.FocusedElement is not TextBox dragged || Copy(dragged) != "t\r\nA\t")
                throw new Exception(name + " drag " + editor.SelectedText);
            await SendMarkdownArrow(window, editor, Key.Left);
            if (editor.CaretOffset != anchor || editor.SelectionLength != 0) throw new Exception(name + " collapse");
        }
    }
}
