using System.IO;
using System.Reflection;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using TeXeed.App;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static async Task CheckMarkdownCodeMenuAsync(MainWindow window, LatexEditor editor, string output)
    {
        const string content = "function f(){\r\nreturn 3;\r\n}";
        const string source = "前文\r\n\r\n~~~js\r\n" + content + "\r\n~~~\r\n\r\n后文";
        Keyboard.Focus(editor.TextArea);
        editor.Document.Text = source;
        editor.CaretOffset = 1;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        var body = Descendants<MarkdownCodeEditor>(editor).Single().Body;
        body.TextArea.Focus();
        body.CaretOffset = body.Text.IndexOf("return", StringComparison.Ordinal);
        await SettleMarkdownAsync(window, editor);

        async Task Choose(string label, bool disabled = false)
        {
            var area = body.TextArea;
            var opening = (ContextMenuEventArgs)Activator.CreateInstance(typeof(ContextMenuEventArgs),
                BindingFlags.Instance | BindingFlags.NonPublic, null, new object[] { area, true }, null)!;
            opening.RoutedEvent = ContextMenuService.ContextMenuOpeningEvent;
            area.RaiseEvent(opening);
            var menu = body.ContextMenu ?? editor.ContextMenu ?? throw new Exception("No menu in code");
            if (!opening.Handled) menu.IsOpen = true;
            try
            {
                await WaitUntilAsync(() => menu.IsOpen, "Code menu did not open");
                menu.UpdateLayout();
                var action = menu.Items.OfType<MenuItem>().SingleOrDefault(i => Equals(i.Header, label));
                if (disabled)
                {
                    if (action is not { IsEnabled: false }) throw new Exception($"Expected disabled command: {label}");
                    return;
                }
                if (action is not { IsEnabled: true }) throw new Exception($"Missing or disabled code command: {label}");
                if (label == "复制代码块内容" && body.Text.StartsWith("~~~js", StringComparison.Ordinal))
                {
                    var snapshot = new System.Windows.Media.Imaging.RenderTargetBitmap(
                        (int)Math.Ceiling(menu.ActualWidth), (int)Math.Ceiling(menu.ActualHeight),
                        96, 96, System.Windows.Media.PixelFormats.Pbgra32);
                    snapshot.Render(menu);
                    var encoder = new System.Windows.Media.Imaging.PngBitmapEncoder();
                    encoder.Frames.Add(System.Windows.Media.Imaging.BitmapFrame.Create(snapshot));
                    using var file = File.Create(Path.Combine(output, "code-menu.png"));
                    encoder.Save(file);
                }
                action.RaiseEvent(new RoutedEventArgs(MenuItem.ClickEvent));
            }
            finally { menu.IsOpen = false; }
            await SettleMarkdownAsync(window, editor);
        }
        body.IsReadOnly = true;
        try { await Choose("为整个代码块调整缩进", disabled: true); }
        finally { body.IsReadOnly = false; }
        await Choose("全选");
        if (body.SelectedText != content || editor.SelectionLength != 0 || editor.Text != source)
            throw new Exception($"Code select-all targeted wrong range: document={editor.SelectionLength}, code={body.SelectionLength}");
        for (var i = 0; i < 2; i++)
        {
            RevisionShortcut(window, body.TextArea, Key.A);
            if (body.SelectedText != content) throw new Exception("Ctrl+A included the delimiters");
        }
        await Choose("全选（含定界符）");
        if (body.SelectedText != body.Text) throw new Exception("Could not select the complete fence");
        body.Select(body.Text.IndexOf("return", StringComparison.Ordinal), 6);
        string? copied = null;
        void Copy(object sender, DataObjectCopyingEventArgs e)
        {
            e.CancelCommand();
            copied = e.DataObject.GetData(DataFormats.UnicodeText) as string;
        }
        DataObject.AddCopyingHandler(body, Copy);
        try
        {
            await Choose("复制代码块内容");
            if (copied != content || body.SelectedText != "return" || editor.Text != source)
                throw new Exception("Copy code included delimiters, lost selection or changed source");
        }
        finally { DataObject.RemoveCopyingHandler(body, Copy); }
        Console.WriteLine("PASS: code menu targets only the embedded selection and exports the body without fences.");
        await Choose("为选中内容调整缩进");
        var indented = source.Replace("return 3;", "    return 3;");
        if (editor.Text != indented || body.SelectedText != "    return")
            throw new Exception($"Indenting selected line changed another line or lost selection: {editor.Text}");
        await Choose("撤销");
        if (editor.Text != source) throw new Exception("Code menu undo missed the source document");
        await Choose("重做");
        if (editor.Text != indented) throw new Exception("Code menu redo missed the source document");
        RevisionShortcut(window, body.TextArea, Key.Z);
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != source) throw new Exception("Ctrl+Z failed to undo code indentation");
        body.Select(body.Text.IndexOf("return", StringComparison.Ordinal) + 3, 0);
        await Choose("为整个代码块调整缩进");
        if (body.CaretOffset != body.Text.IndexOf("return", StringComparison.Ordinal) + 3)
            throw new Exception("Indenting the block moved the cursor away from its original text");
        if (editor.Text != indented) throw new Exception("Whole code indentation changed the fences");
        await Choose("撤销");
        if (editor.Text != source) throw new Exception("Whole code indentation was not a single undo step");

        Keyboard.Focus(editor.TextArea);
        editor.Document.Text = "a\n\n~~~js\nconst s = `one\n two`;\n~~~\n\nb";
        editor.CaretOffset = 1;
        await SettleMarkdownAsync(window, editor);
        body = Descendants<MarkdownCodeEditor>(editor).Single().Body;
        body.TextArea.Focus();
        await Choose("为整个代码块调整缩进", disabled: true);
        Keyboard.Focus(editor.TextArea);
        const string spaces = "\n  alpha  \n\n  beta \n";
        editor.Document.Text = "before\n\n~~~~txt\n" + spaces + "\n~~~~\n\nafter";
        editor.CaretOffset = 1;
        await SettleMarkdownAsync(window, editor);
        body = Descendants<MarkdownCodeEditor>(editor).Single().Body;
        body.TextArea.Focus();
        RevisionShortcut(window, body.TextArea, Key.A);
        if (body.SelectedText != spaces) throw new Exception("Code select-all trimmed whitespace");
        copied = null;
        DataObject.AddCopyingHandler(body, Copy);
        try
        {
            await Choose("复制代码块内容");
            if (copied != spaces) throw new Exception("Code block copy changed blank lines or spaces");
        }
        finally { DataObject.RemoveCopyingHandler(body, Copy); }
        Console.WriteLine("PASS: code selection and full indentation, undo/redo, four-character fences, LF, CRLF and blank lines.");
    }
}
