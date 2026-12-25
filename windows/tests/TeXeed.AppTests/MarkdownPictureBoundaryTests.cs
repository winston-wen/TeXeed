using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using TeXeed.App;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static async Task CheckPictureBoundariesAsync(MainWindow window, string output)
    {
        var image = Path.Combine(output, "edge.png");
        WriteMarkdownSampleImage(image, 360);
        var original = File.ReadAllBytes(image);
        const string picture = "![小图](edge.png)";
        const string left = "文甲乙丙丁戊己";
        const string right = "另甲乙丙丁戊己庚辛壬癸";
        var path = Path.Combine(output, "picture-boundary.md");
        const string text = left + "\n\n" + picture + "\n\n" + right;
        File.WriteAllText(path, text);
        var editor = await OpenMarkdownFixtureAsync(window, path, text);
        var area = editor.TextArea;
        window.Activate();
        Keyboard.Focus(area);
        async Task Ready()
        {
            await SettleMarkdownAsync(window, editor);
            await WaitForMarkdownAssetsAsync(window, editor);
            await SettleMarkdownAsync(window, editor);
        }
        int count = 0;
        async Task Edit(Key key, bool back, bool shift, bool control, int column, string selected,
            string expected, string tail = right, bool reverse = false, string label = picture)
        {
            var gap = count++ % 2 == 0 ? "\r\n\r\n" : "\n\n";
            var source = left + gap + label + (tail == "" ? "" : gap + tail);
            var start = back ? source.Length - tail.Length + column : left.Length - column;
            editor.Text = source;
            editor.Select(start, 0);
            editor.ScrollToHome();
            await Ready();
            if (editor.CaretOffset != start || !Descendants<MarkdownPicture>(editor).Any(p => p.Child is Image { Source: not null }))
                throw new Exception($"Picture setup {count} at {editor.CaretOffset}");
            await SendMarkdownArrow(window, editor, key, shift: shift, control: control);
            await Ready();
            string Native(string value) => value.Replace("\n\n", gap);
            if (editor.SelectedText != Native(selected))
                throw new Exception($"Picture {count} {key} selected [{editor.SelectedText}] vs [{selected}]");
            if (count == 5 || count == 21 || count == 1)
                Capture(window, Path.Combine(output, $"picture-boundary-{count}.png"));
            if (reverse)
            {
                var opposite = key switch { Key.Left => Key.Right, Key.Right => Key.Left, Key.Up => Key.Down, _ => Key.Up };
                await SendMarkdownArrow(window, editor, opposite, shift: true, control: control);
                if (editor.CaretOffset != start || editor.SelectionLength != 0 || editor.Text != source)
                    throw new Exception($"Picture reversal {count} {key}: {editor.CaretOffset} vs {start}");
                await SendMarkdownArrow(window, editor, key, shift: true, control: control);
            }
            area.PerformTextInput("Z");
            await Ready();
            var result = Native(expected);
            if (editor.Text != result || editor.CaretOffset != result.IndexOf('Z') + 1 || editor.SelectionLength != 0)
                throw new Exception($"Picture {count} {key} expected [{result}], got [{editor.Text}] at {editor.CaretOffset}");
            var deletes = key is Key.Back or Key.Delete;
            if (!editor.Undo() || (deletes && !editor.Undo()) || editor.Text != source)
                throw new Exception($"Picture undo {count}: {editor.Text}");
            if (!editor.Redo() || (deletes && !editor.Redo()) || editor.Text != result)
                throw new Exception($"Picture redo {count}: {editor.Text}");
            await Ready();
        }

        const string forward = left + "Z" + picture + "\n\n" + right;
        const string backward = left + "\n\n" + picture + "Z" + right;
        const string rename = left + "\n\n![Z](edge.png)\n\n" + right;
        await Edit(Key.Delete, false, false, false, 0, "", forward);
        await Edit(Key.Back, true, false, false, 0, "", backward);
        await Edit(Key.Delete, false, false, true, 0, "", left + "Z" + right);
        await Edit(Key.Back, true, false, true, 0, "", backward);
        foreach (var ctrl in new[] { false, true })
        {
            await Edit(Key.Right, false, false, ctrl, 0, "小图", rename);
            await Edit(Key.Left, true, false, ctrl, 0, "小图", rename);
            await Edit(Key.Right, false, true, ctrl, 0, "\n\n", forward, reverse: true);
            await Edit(Key.Left, true, true, ctrl, 0, "\n\n", backward, reverse: true);
        }
        foreach (var col in new[] { 0, 2, 4 })
        {
            await Edit(Key.Down, false, false, false, col, "小图", rename);
            await Edit(Key.Up, true, false, false, col, "小图", rename);
        }
        foreach (var back in new[] { false, true })
        foreach (var col in new[] { 0, 2, 4 })
        {
            int x = back ? col : left.Length - col;
            await Edit(back ? Key.Up : Key.Down, back, true, false, col,
                left[x..] + "\n\n" + picture + "\n\n" + right[..x], left[..x] + "Z" + right[x..], reverse: true);
        }
        foreach (var (tail, content) in new[] {
            ("", ""), ("## 标题 **重**", "标题 **重**"), ("- 项目", "项目"), ("1. 有序", "有序"),
            ("- [ ] 任务", "任务"), ("> 引用", "引用"), ("![次图](edge.png)", "![次图](edge.png)") })
            await Edit(Key.Delete, false, false, true, 0, "", left + "Z" + content, tail);
        await Edit(Key.Right, false, false, false, 0, "", rename, label: "![](edge.png)");
        await Edit(Key.Left, true, false, false, 0, "图[甲]乙", rename, label: "![图[甲]乙](edge.png)");

        // Type before the long document's background layout has settled. The
        // caret, the glyphs and the middle of the newly inline image must agree.
        var view = area.TextView;
        var lead = string.Concat(Enumerable.Repeat("这是一个很长的段落。\r\n\r\n", 1500)) + "结尾\r\n\r\n之前正文";
        var end = "\r\n\r\n后续正文";
        editor.Text = lead + "\r\n\r\n" + picture + end;
        editor.Select(lead.Length, 0);
        area.Caret.BringCaretToView();
        await Ready();
        area.RaiseEvent(CreateKey(window, Key.Delete, Keyboard.PreviewKeyDownEvent));
        area.PerformTextInput("Z");
        await Ready();
        var placed = lead + "Z" + picture + end;
        var bitmap = Descendants<MarkdownPicture>(editor).Single(p => p.IsVisible);
        var y = bitmap.TranslatePoint(default, view).Y + bitmap.ActualHeight / 2;
        var caret = area.Caret.CalculateCaretRectangle();
        Capture(window, Path.Combine(output, "picture-bottom.png"));
        if (editor.Text != placed || editor.CaretOffset != lead.Length + 1 ||
            y < 10 || y > view.ActualHeight - 10 ||
            Math.Abs(caret.Top + caret.Height / 2 - view.VerticalOffset - y) > 4)
            throw new Exception($"Picture and caret diverged: y={y}, caret={caret.Top - view.VerticalOffset}, height={view.ActualHeight}");
        area.PerformTextInput("甲乙");
        await Ready();
        var moved = Descendants<MarkdownPicture>(editor).Single(p => p.IsVisible);
        if (editor.Text != placed.Insert(lead.Length + 1, "甲乙") || !ReferenceEquals(moved, bitmap))
            throw new Exception("Typing before the image lost its preview");
        area.Caret.BringCaretToView();
        await Ready();
        var box = (Border)moved.Parent;
        await MarkdownDragAsync(window, box, moved.TranslatePoint(new Point(30, 12), box), default, null);
        await Ready();
        if (editor.SelectedText != "小图" || editor.SelectionStart != lead.Length + 5)
            throw new Exception($"Picture click used the previous column: {editor.SelectedText} at {editor.SelectionStart}");
        if (!File.ReadAllBytes(image).SequenceEqual(original)) throw new Exception("Picture file changed");
        editor.Text = text;
        editor.Select(0, 0);
        await Ready();
        Console.WriteLine($"PASS: {count} standalone picture joins, label edits, selections, reversal, undo and redo.");
    }
}
