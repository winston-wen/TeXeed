using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using TeXeed.App;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static async Task CheckListTableNumberAsync(MainWindow window, string output)
    {
        const string source = "Intro\n\n1. List\n2. | A | B |\n   |---|---|\n   | Alpha | Bravo |\n3. Next\n\nEnd";
        var path = Path.Combine(output, "list-numbers.md");
        File.WriteAllText(path, source);
        var editor = await OpenMarkdownFixtureAsync(window, path, source);
        editor.CaretOffset = 0;
        await SettleMarkdownAsync(window, editor);
        var view = editor.TextArea.TextView;
        byte[] Marker()
        {
            var table = Descendants<MarkdownTableEditor>(editor).Single();
            var origin = table.TranslatePoint(default, view);
            var bitmap = new System.Windows.Media.Imaging.RenderTargetBitmap((int)view.ActualWidth, (int)view.ActualHeight,
                96, 96, System.Windows.Media.PixelFormats.Pbgra32);
            bitmap.Render(view);
            var rect = new Int32Rect((int)origin.X - 33, (int)origin.Y, 32, (int)table.RowDefinitions[0].ActualHeight);
            var pixels = new byte[rect.Width * rect.Height * 4];
            bitmap.CopyPixels(rect, pixels, rect.Width * 4, 0);
            return pixels;
        }

        var expected = Marker();
        var repeated = source.Replace("2.", "1.").Replace("3.", "1.");
        editor.Document.Replace(0, source.Length, repeated);
        await SettleMarkdownAsync(window, editor);
        Capture(window, Path.Combine(output, "list-numbers.png"));
        if (editor.Text != repeated || !Marker().SequenceEqual(expected))
            throw new Exception("Repeated source markers should display the same second item");
        editor.Document.Replace(repeated.IndexOf("1.", StringComparison.Ordinal), 1, "6");
        await SettleMarkdownAsync(window, editor);
        if (Marker().SequenceEqual(expected)) throw new Exception("Number did not follow the changed list start");
        editor.Undo();
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != repeated || !Marker().SequenceEqual(expected)) throw new Exception("Marker undo");
        editor.Undo();
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != source) throw new Exception("Original numbering lost");
    }

    private static async Task CheckNestedTableSelectionAsync(MainWindow window, string output)
    {
        await CheckListTableNumberAsync(window, output);
        foreach (var (name, lead, indent, gap, nl) in new[] {
            ("bullet", "- ", "  ", "", "\r\n"),
            ("quote", "> ", "> ", ">", "\n"),
            ("ordered", "1. ", "   ", "", "\n"),
            ("deep", "- Parent\n  1. ", "     ", "", "\n"),
            ("double", "> > ", "> > ", "> >", "\r\n"),
            ("siblings", "- ", "  ", "", "\n"),
            ("digits", "9. ", "    ", "", "\r\n"),
            ("nested-items", "- Parent\n  1. ", "     ", "", "\n"),
            ("child-table", "- ", "     ", "", "\n"),
            ("four-level", "- Root\r\n  1. Branch\r\n     - ", "          ", "", "\r\n"),
            ("child-quote", "> ", "> > ", ">", "\n"),
            ("outer-quote", "> > ", "> ", ">", "\r\n"),
            ("plain-around", "", "> ", "", "\n"),
            ("quote-around", "> ", "", "", "\r\n") })
        {
            var (marker, next) = name switch
            {
                "siblings" => ("- ", "- "),
                "digits" => ("10. ", "11. "),
                "nested-items" => ("  2. ", "  3. "),
                "child-table" => ("  1. ", "- "),
                "four-level" => ("       1. ", "- "),
                "child-quote" => (indent, "> "),
                "outer-quote" => (indent, "> > "),
                "plain-around" => (indent, ""),
                "quote-around" => (indent, "> "),
                _ => (indent, indent)
            };
            var between = name is "siblings" or "child-table" or "four-level" ? nl : nl + gap + nl;
            var continuation = name switch
            {
                "digits" => "   ",
                "child-table" => "  ",
                "four-level" => "       ",
                "child-quote" or "quote-around" => "> ",
                "outer-quote" => "> > ",
                "plain-around" => "",
                _ => indent
            };
            var source = "Intro" + nl + nl + lead + "List" + between + marker + "| A | B |" + nl +
                indent + "|---|---|" + nl + indent + "| Alpha | Bravo |" + between + next + "Next" + nl + nl + "End";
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
            void CheckMarker(string phase)
            {
                var grid = Table();
                var surface = editor.TextArea.TextView;
                var bitmap = new System.Windows.Media.Imaging.RenderTargetBitmap((int)surface.ActualWidth,
                    (int)surface.ActualHeight, 96, 96, System.Windows.Media.PixelFormats.Pbgra32);
                bitmap.Render(surface);
                var top = grid.TranslatePoint(default, surface);
                int x = (int)top.X, y = (int)top.Y, height = (int)grid.RowDefinitions[0].ActualHeight;
                // Compare marker ink to the unselected second header, even while A is highlighted.
                double Center(int left, int width)
                {
                    var rect = new Int32Rect(left, y + 2, width, height - 4);
                    var pixels = new byte[rect.Width * rect.Height * 4];
                    bitmap.CopyPixels(rect, pixels, width * 4, 0);
                    int low = height, high = -1;
                    for (var i = 0; i < pixels.Length; i += 4)
                    {
                        if (Math.Abs(pixels[i + 1] - pixels[1]) < 72) continue;
                        int row = i / (4 * width);
                        low = Math.Min(low, row);
                        high = Math.Max(high, row);
                    }
                    if (high < low) throw new Exception($"{name} {phase} missing ink at {left}, {y}");
                    return (low + high) / 2d;
                }
                var delta = Center(x - 35, 34) - Center(x + (int)grid.ColumnDefinitions[1].Offset + 3, 28);
                Console.WriteLine($"TableMarker,{name},{phase},{delta}");
                if (Math.Abs(delta) > 2) throw new Exception($"{name} {phase} marker off by {delta}");
            }
            if (marker != indent)
            {
                Capture(window, Path.Combine(output, name + "-idle.png"));
                CheckMarker("idle");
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
                    if (marker != indent) CheckMarker("editing");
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
                if (editor.Text != source.Replace("List", i == 5 ? "Lis甲" + nl + continuation + "乙" : "Lis").Replace("| A |", "|  |"))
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
