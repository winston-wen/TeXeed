using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using TeXeed.App;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static async Task CheckTableTransferAsync(MainWindow window, string output)
    {
        const string table = "| 名称 | 数量 |\n| :--- | ---: |\n| 左\\|右 | 3<br>4 |";
        const string before = "导言\n\n";
        const string after = "甲乙\n\n丙丁";
        const string initial = before + table + "\n\n" + after;
        var path = Path.Combine(output, "move.md");
        File.WriteAllText(path, initial);
        var editor = await OpenMarkdownFixtureAsync(window, path, initial);
        Task Settle() => SettleMarkdownAsync(window, editor);
        MarkdownTableEditor Table() => Descendants<MarkdownTableEditor>(editor).Single();
        Button Tool(string name) => Descendants<Button>(Descendants<MarkdownTableEditor.TableTools>(window).Single())
            .Single(b => Equals(b.ToolTip, name));
        async Task Check(string expected, string stage)
        {
            await Settle();
            if (editor.Text != expected) throw new Exception(stage + ": " + editor.Text.ReplaceLineEndings("↵"));
        }
        async Task Activate()
        {
            Table().FocusCell(1, 0);
            await Settle();
        }
        await Activate();
        Capture(window, Path.Combine(output, "transfer-tools.png"));
        IDataObject? data = null;
        void Intercept(object sender, DataObjectCopyingEventArgs e)
        {
            data = e.DataObject;
            e.CancelCommand();
        }
        var control = Table();
        DataObject.AddCopyingHandler(control, Intercept);
        try { Tool("剪切表格").RaiseEvent(new RoutedEventArgs(Button.ClickEvent)); }
        finally { DataObject.RemoveCopyingHandler(control, Intercept); }
        await Check(initial, "Cancelled cut");
        if (data?.GetData(DataFormats.UnicodeText) as string != table || !data.GetDataPresent(MarkdownTableEditor.TableFormat, false))
            throw new Exception("Missing table clipboard data");
        // Keep the interactive user's clipboard intact. Accept the captured
        // payload through the same document transaction used after a real copy.
        control.CutWholeTable!(control.Source, () => true);
        await Check(before + after, "Cut");
        editor.Document.UndoStack.Undo();
        await Check(initial, "Undo cut");

        async Task Drag(int line, bool below = false, bool outside = false)
        {
            await Activate();
            var handle = Tool("拖动以移动表格");
            var view = editor.TextArea.TextView;
            var start = new Point(handle.ActualWidth / 2, handle.ActualHeight / 2);
            var y = below ? view.DocumentHeight : view.GetVisualTopByDocumentLine(line);
            var destination = new Point(outside ? -10 : 110, y - view.ScrollOffset.Y + (below ? -2 : 1));
            await MarkdownDragAsync(window, handle, start, destination - handle.TranslatePoint(start, view), null, steps: 6);
            await Settle();
        }
        await Drag(1, outside: true);
        await Check(initial, "Release outside");
        await Drag(1);
        await Check(table + "\n\n" + before + after, "Move up");
        editor.Document.UndoStack.Undo();
        await Check(initial, "Undo move up");
        await Drag(9);
        await Check(before + "甲乙\n\n" + table + "\n\n丙丁", "Move down");
        editor.Document.UndoStack.Undo();
        await Check(initial, "Undo move down");
        await Drag(9, below: true);
        await Check(before + after + "\n\n" + table, "Move to end");
        editor.Document.UndoStack.Undo();
        await Check(initial, "Undo move to end");
        Console.WriteLine("PASS: table toolbar, cancelled cut, intact source, drag before/between/after and one-step undo.");

        editor.Text = initial + "\n";
        await Settle();
        await Drag(9, below: true);
        await Check(before + after + "\n\n" + table + "\n", "Terminal newline");
        await Activate();
        Table().CutWholeTable!(Table().Source, () => true);
        await Check(before + after + "\n", "Cut last table");

        foreach (var nl in new[] { "\n", "\r\n" })
        foreach (var (position, expected) in new[]
        {
            ("|", table), ("甲\n\n\n|\n\n乙", "甲\n\n\n" + table + "\n\n乙"),
            ("|甲乙", table + "\n\n甲乙"), ("甲乙|", "甲乙\n\n" + table),
            ("甲|乙", "甲\n\n" + table + "\n\n乙"), ("甲\n\n|乙\n\n丙", "甲\n\n" + table + "\n\n乙\n\n丙")
        })
        {
            var sample = position.ReplaceLineEndings(nl);
            var original = sample.Replace("|", "");
            editor.TextArea.Focus();
            editor.Text = original;
            editor.CaretOffset = sample.IndexOf('|');
            await Settle();
            var paste = new DataObjectPastingEventArgs(data, false, DataFormats.UnicodeText);
            editor.TextArea.RaiseEvent(paste);
            if (!paste.CommandCancelled) throw new Exception("Missed table paste in " + position);
            var target = original.Contains('\n') ? expected.ReplaceLineEndings(nl) :
                expected.ReplaceLineEndings(ICSharpCode.AvalonEdit.Document.TextUtilities.GetNewLineFromDocument(editor.Document, 1));
            await Check(target, "Paste " + position);
            if (Table().Source != table.ReplaceLineEndings(target.Contains("\r\n") ? "\r\n" : "\n"))
                throw new Exception("The table was not rendered at the paste point");
            editor.Document.UndoStack.Undo();
            await Check(original, "Undo paste");
        }
        foreach (var sample in new[] { "# 标题", "- 列表", "> 引文", "文中 \u0060code\u0060", "文中 $x$" })
        {
            async Task<string> PasteText(IDataObject payload)
            {
                editor.TextArea.Focus();
                editor.Text = sample;
                editor.CaretOffset = sample.Length - 1;
                await Settle();
                var paste = new DataObjectPastingEventArgs(payload, false, DataFormats.UnicodeText);
                editor.TextArea.RaiseEvent(paste);
                if (!paste.CommandCancelled) editor.SelectedText = (string)paste.DataObject.GetData(paste.FormatToApply);
                await Settle();
                return editor.Text;
            }
            var plain = await PasteText(new DataObject(DataFormats.UnicodeText, table));
            if (plain == sample || await PasteText(data) != plain)
                throw new Exception("Expected ordinary text paste in " + sample);
        }
        editor.Text = initial;
        await Settle();
        async Task<ContextMenu> OpenMenu(FrameworkElement origin, Point hit)
        {
            await MarkdownDragAsync(window, origin, hit, default, null, contextMenu: true);
            await Settle();
            var menu = PresentationSource.CurrentSources.OfType<System.Windows.Interop.HwndSource>()
                .Where(s => s.Dispatcher == window.Dispatcher && s.RootVisual != null)
                .SelectMany(s => Descendants<ContextMenu>(s.RootVisual)).SingleOrDefault(m => m.IsOpen)
                ?? throw new Exception("No Markdown menu at " + origin);
            if (menu.Items.OfType<MenuItem>().First(i => i.IsVisible) is not { IsEnabled: true, Header: "AI 圈点" })
                throw new Exception("AI action is not first at " + origin);
            return menu;
        }
        async Task Mark(ContextMenu menu, string name = "AI 圈点")
        {
            var command = menu.Items.OfType<MenuItem>().Single(i => i.IsVisible && Equals(i.Header, name));
            menu.IsOpen = false;
            command.RaiseEvent(new RoutedEventArgs(MenuItem.ClickEvent));
            await Settle();
        }
        var panel = (AiPanel)Field(window, "_aiPanel")!;
        var composer = (TextBox)panel.FindName("Composer");
        composer.Text = "草稿";
        var layers = (Dictionary<LatexEditor, AiAnnotationLayer>)Field(window, "_sourceAnnotations")!;
        var popup = (System.Windows.Controls.Primitives.Popup)Field(layers[editor], "_popup")!;
        async Task Verify(string selected)
        {
            var entry = panel.AnnotationEntries.LastOrDefault();
            if (!popup.IsOpen || entry?.Sources.Single().Text != selected || composer.Text != "草稿" || editor.Text != initial)
                throw new Exception($"Expected {selected}, got {entry?.Sources.FirstOrDefault()?.Text}, popup={popup.IsOpen}");
            AnnotationVisuals<Button>(popup.Child).Single(b => b.Name == "AnnotationConfirm").RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            await Settle();
        }
        var view = editor.TextArea.TextView;
        (await OpenMenu(view, new Point(12, 10))).IsOpen = false;
        await Settle();
        (await OpenMenu(view, new Point(view.ActualWidth - 30, view.ActualHeight - 40))).IsOpen = false;
        await Settle();
        var menu = await OpenMenu(Table(), new Point(25, Table().ActualHeight * .75));
        CaptureOutline(menu, Path.Combine(output, "table-mark-menu.png"));
        await Mark(menu);
        if (!editor.IsAiMarking) throw new Exception("Table did not start AI marking");
        var input = (TextBox)Field(Table(), "_sourceEditor")!;
        Point At(int index)
        {
            var rect = input.GetRectFromCharacterIndex(index);
            return new Point(rect.X + 1, rect.Y + rect.Height / 2);
        }
        await MarkdownDragAsync(window, input, At(0), At(3) - At(0), null, steps: 5);
        await Settle();
        await Verify("左\\|右");
        await MarkdownDragAsync(window, Table(), new Point(2, Table().ActualHeight * .75),
            new Vector(Table().ActualWidth - 12, Table().ActualHeight * .15), null, steps: 7);
        await Settle();
        await Verify("左\\|右 | 3<br>4");
        editor.SetAiMarking(false);
        Table().FocusCell(1, 1, 0, 7);
        await Settle();
        input = (TextBox)Field(Table(), "_sourceEditor")!;
        input.SelectAll();
        await Mark(await OpenMenu(input, At(1)));
        await Verify("3<br>4");
        await Mark(await OpenMenu(Table(), new Point(30, 15)), "AI 圈点整表");
        await Verify(table);
        editor.TextArea.Focus();
        editor.Text = "前文\n\n```text\n一行代码\n```\n\n后文";
        await Settle();
        var body = Descendants<MarkdownCodeEditor>(editor).Single().Body;
        (await OpenMenu(body.TextArea.TextView, new Point(10, 30))).IsOpen = false;
        await Settle();
        editor.Text = initial;
        await Settle();
        Console.WriteLine("PASS: live Markdown prose, blank area, table and cell context menus, selection before/after marking, raw source and draft.");
        Console.WriteLine("PASS: table paste into empty, start, middle, end, LF/CRLF and fallback locations.");
    }
}
