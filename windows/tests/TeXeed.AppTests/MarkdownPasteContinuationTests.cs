using System.IO;
using System.Windows;
using System.Windows.Input;
using ICSharpCode.AvalonEdit.Editing;
using TeXeed.App;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static async Task CheckPasteContinuationAsync(MainWindow window, string output)
    {
        var file = Path.Combine(output, "continue-paste.md");
        var image = Path.GetFullPath(Path.Combine(output, "wide-paste.png"));
        WriteMarkdownSampleImage(image, 720);
        var original = File.ReadAllBytes(image);
        var uri = new Uri(image).AbsoluteUri;
        const string pair = "![甲](wide-paste.png) ![乙](wide-paste.png)";
        const string marker = "待插图";
        var path = uri.Replace("(", "%28").Replace(")", "%29").Replace("[", "%5B").Replace("]", "%5D").Replace("&", "%26");
        var link = $"![wide-paste]({path})";
        var source = "# 周报\r\n\r\n" + string.Concat(Enumerable.Repeat("记录一次独立更新，保留已有正文和选区。\r\n\r\n", 800)) +
                     "附录" + marker + "上文\r\n\r\n普通正文";
        File.WriteAllText(file, source);
        var editor = await OpenMarkdownFixtureAsync(window, file, source);
        var area = editor.TextArea;
        var view = area.TextView;
        window.Activate();
        Keyboard.Focus(area);
        async Task Ready()
        {
            await SettleMarkdownAsync(window, editor);
            await WaitForMarkdownAssetsAsync(window, editor);
            await SettleMarkdownAsync(window, editor);
        }

        void Paste(string format, string text)
        {
            if (!area.IsKeyboardFocused) throw new Exception("Paste lost focus");
            if (format == DataFormats.UnicodeText)
            {
                var data = new DataObject(format, text);
                var e = new DataObjectPastingEventArgs(data, false, format);
                area.RaiseEvent(e);
                if (!e.CommandCancelled)
                {
                    area.Selection.ReplaceSelectionWithText(text);
                    area.Caret.BringCaretToView();
                }
            }
            else
            {
                var data = format == DataFormats.FileDrop ? new DataObject(format, new[] { image, image })
                    : new DataObject(format, MarkdownTableClipboard.WrapHtml(text));
                ApplicationCommands.Paste.Execute(data, area);
            }
        }

        int at = source.IndexOf(marker, StringComparison.Ordinal);
        async Task Place(bool reverse, int length)
        {
            area.Caret.Offset = reverse ? at : at + length;
            area.Selection = Selection.Create(area, reverse ? at + length : at, area.Caret.Offset);
            for (var n = 0; n < 3; n++)
            {
                area.Caret.BringCaretToView();
                await Ready();
            }
            editor.ScrollToVerticalOffset(area.Caret.CalculateCaretRectangle().Bottom - view.ActualHeight + 6);
            await Ready();
            if (Math.Abs(area.Caret.CalculateCaretRectangle().Bottom - view.VerticalOffset - view.ActualHeight + 6) > 1 ||
                editor.SelectionLength != length || !area.IsKeyboardFocused)
                throw new Exception("Paste must begin at a visible selection near the bottom");
        }

        void Verify(string name, string expected, int end, bool images)
        {
            var rect = area.Caret.CalculateCaretRectangle();
            if (editor.Text != expected || editor.CaretOffset != end || editor.SelectionLength != 0 ||
                rect.Y < view.VerticalOffset || rect.Bottom > view.VerticalOffset + view.ActualHeight)
                throw new Exception($"{name}: caret {editor.CaretOffset}/{end}, selection {editor.SelectionLength}, " +
                    $"bottom {rect.Bottom - view.VerticalOffset}/{view.ActualHeight}, source match {editor.Text == expected}");
            if (!images) return;
            var pictures = Descendants<MarkdownPicture>(editor).Where(p => p.IsVisible)
                .OrderBy(p => p.TranslatePoint(default, view).Y).ToArray();
            if (pictures.Length != 2 || pictures[1].TranslatePoint(default, view).Y <= pictures[0].TranslatePoint(default, view).Y ||
                pictures[1].TranslatePoint(default, view).Y + pictures[1].ActualHeight > view.ActualHeight + 1)
                throw new Exception($"{name}: wrapped picture clipped or missing");
        }

        var count = 0;
        try
        {
            foreach (var reverse in new[] { false, true })
            foreach (var (name, format, text, expected, images) in new[]
            {
                ("text", DataFormats.UnicodeText, "进度已更新", "进度已更新", false),
                ("lines", DataFormats.UnicodeText, "第一行\r\n第二行", "第一行\r\n第二行", false),
                ("html", DataFormats.Html, "<p><strong>保留</strong>正文</p>", "**保留**正文", false),
                ("picture", DataFormats.UnicodeText, pair, pair, true),
                ("files", DataFormats.FileDrop, "", link + link, true),
                ("html-image", DataFormats.Html, $"<img src='{uri}' alt='甲'> <img src='{uri}' alt='乙'>",
                    $"![甲]({path}) ![乙]({path})", true)
            })
            {
                await Place(reverse, marker.Length);
                Paste(format, text);
                await Ready();
                var changed = source.Replace(marker, expected);
                var end = at + expected.Length;
                Verify(name, changed, end, images);
                await SendMarkdownArrow(window, editor, Key.Z, control: true);
                await Ready();
                if (editor.Text != source || editor.SelectedText != marker || editor.CaretOffset != (reverse ? at : at + marker.Length))
                    throw new Exception($"Undo failed to restore {name}, reverse {reverse}, caret {editor.CaretOffset - at}");
                await SendMarkdownArrow(window, editor, Key.Y, control: true);
                await Ready();
                Verify(name + " redo", changed, end, images);
                var top = view.VerticalOffset;
                area.PerformTextInput("Z");
                await Ready();
                Verify(name + " type", changed.Insert(end, "Z"), end + 1, images);
                if (images && Math.Abs(top - view.VerticalOffset) > 1) throw new Exception("Typing after paste moved the row");
                if (images && reverse) Capture(window, Path.Combine(output, "continue-" + name + ".png"));
                if (!editor.Undo() || editor.Text != changed || !editor.Undo() || editor.Text != source)
                    throw new Exception($"Undoing {name} and subsequent text lost a change");
                await Ready();
                count++;
            }

            await Place(false, 0);
            Paste(DataFormats.UnicodeText, pair);
            area.PerformTextInput("Z");
            await Ready();
            Verify("Immediate input", source.Insert(at, pair + "Z"), at + pair.Length + 1, true);
            if (!editor.Undo() || !editor.Undo() || editor.Text != source) throw new Exception("Immediate paste undo");
            await Ready();
            await Place(false, marker.Length);
            Paste(DataFormats.UnicodeText, pair);
            var wheel = new MouseWheelEventArgs(Mouse.PrimaryDevice, Environment.TickCount, 240)
                { RoutedEvent = Mouse.PreviewMouseWheelEvent };
            view.RaiseEvent(wheel);
            await Ready();
            await Task.Delay(150);
            await Ready();
            if (!wheel.Handled || area.Caret.CalculateCaretRectangle().Bottom - view.VerticalOffset <= view.ActualHeight ||
                !editor.Undo() || editor.Text != source) throw new Exception("Delayed paste layout overrode the user's wheel");
            if (!original.SequenceEqual(File.ReadAllBytes(image)) || File.ReadAllText(file) != source)
                throw new Exception("Paste changed the original files");
        }
        finally
        {
            editor.Text = source;
            editor.Select(0, 0);
            await Ready();
        }
        Console.WriteLine($"PASS: {count} paste replacements, selection direction, redo, typing, immediate input and wheel priority.");
    }
}
