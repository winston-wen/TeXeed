using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using TeXeed.App;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static async Task CheckInlinePictureKeysAsync(MainWindow window, string output)
    {
        var image = Path.Combine(output, "key.png");
        WriteMarkdownSampleImage(image, 180);
        var pixels = File.ReadAllBytes(image);
        const string a = "![甲图](key.png)";
        const string b = "![乙图](key.png)";
        const string fixture = "甲" + a + b + "乙\n\n结束。";
        var path = Path.Combine(output, "picture-keys.md");
        File.WriteAllText(path, fixture);
        var editor = await OpenMarkdownFixtureAsync(window, path, fixture);
        var area = editor.TextArea;
        window.Activate();
        Keyboard.Focus(area);
        async Task Ready()
        {
            await SettleMarkdownAsync(window, editor);
            await WaitForMarkdownAssetsAsync(window, editor);
            await SettleMarkdownAsync(window, editor);
        }

        int cases = 0;
        async Task Check(string input, string expected, string selected, params (Key Key, ModifierKeys Mods)[] keys)
        {
            var number = ++cases;
            var source = input.Replace("|", "");
            var initial = input.IndexOf('|');
            editor.Text = source;
            editor.Select(initial, 0);
            editor.ScrollToHome();
            await Ready();
            if (!area.IsKeyboardFocused || editor.CaretOffset != initial ||
                !Descendants<MarkdownPicture>(editor).Any(p => p.IsVisible && p.Child is Image { Source: not null }))
                throw new Exception($"Picture keys setup {number}");
            foreach (var (key, mods) in keys)
                await SendMarkdownArrow(window, editor, key, shift: (mods & ModifierKeys.Shift) != 0,
                    control: (mods & ModifierKeys.Control) != 0);
            await Ready();
            if (editor.SelectedText != selected)
                throw new Exception($"Picture selection {number} [{editor.SelectedText}] vs [{selected}]");
            if (selected == a + b || selected == a && source == "甲" + a + b + "乙")
            {
                var boxes = Descendants<MarkdownPicture>(editor).Where(p => p.IsVisible)
                    .OrderBy(p => p.TranslatePoint(default, editor).X).ToArray();
                if (boxes.Length != 2 || boxes[0].Opacity >= 1 || (boxes[1].Opacity < 1) != (selected == a + b))
                    throw new Exception($"Incorrect picture highlight {number}");
                string? copied = null;
                void InspectCopy(object sender, DataObjectCopyingEventArgs e)
                {
                    e.CancelCommand();
                    copied = e.DataObject.GetData(DataFormats.UnicodeText) as string;
                }
                DataObject.AddCopyingHandler(area, InspectCopy);
                try { ApplicationCommands.Copy.Execute(null, area); }
                finally { DataObject.RemoveCopyingHandler(area, InspectCopy); }
                if (copied != selected || editor.SelectedText != selected)
                    throw new Exception($"Incomplete picture copy {number}");
                Capture(window, Path.Combine(output, $"picture-selection-{number}.png"));
            }
            var deleted = editor.Text != source;
            area.PerformTextInput("Z");
            await Ready();
            if (editor.Text != expected || editor.CaretOffset != expected.IndexOf('Z') + 1 || editor.SelectionLength != 0)
                throw new Exception($"Picture key {number} got [{editor.Text}] at {editor.CaretOffset}, expected [{expected}]");
            if (!editor.Undo() || deleted && !editor.Undo() || editor.Text != source ||
                !editor.Redo() || deleted && !editor.Redo() || editor.Text != expected)
                throw new Exception($"Picture key undo/redo {number}");
        }

        var shift = ModifierKeys.Shift;
        var ctrl = ModifierKeys.Control;
        var right = (Key.Right, ModifierKeys.None);
        var left = (Key.Left, ModifierKeys.None);
        var next = (Key.Right, shift);
        var previous = (Key.Left, shift);
        var run = (Key.Right, ctrl | shift);
        var retract = (Key.Left, ctrl | shift);
        try
        {
            foreach (var gap in new[] { "", " ", "  ", "，", "-", "和", "a", "1" })
            {
                var pair = a + gap + b;
                var rest = gap is "和" or "a" or "1" ? gap + b : "";
                var before = "甲|" + pair + "乙";
                await Check(before, "甲Z" + rest + "乙", "", (Key.Delete, ctrl));
                await Check(before, "甲Z" + rest + "乙", rest.Length == 0 ? pair : a, run);
                await Check(before, "甲Z" + pair + "乙", "", run, retract);
            }
            const string front = "甲|" + a + b + "乙";
            const string back = "甲" + a + b + "|乙";
            const string after = "甲" + a + b + "Z乙";
            await Check(front, "甲Z" + b + "乙", a, next);
            await Check(front, "甲Z乙", a + b, next, next);
            await Check(front, "甲Z" + b + "乙", a, run, previous);
            await Check(front, "甲Z" + a + b + "乙", "", next, previous);
            await Check(front, "甲" + a + "Z" + b + "乙", "", right);
            await Check(front, after, "", (Key.Right, ctrl));
            await Check(front, after, "", run, right);
            await Check(front, "甲Z" + a + b + "乙", "", run, left);
            await Check(back, after, "", previous);
            await Check(back, after, "", retract, run);
            await Check(back, after, "", (Key.Back, ctrl));
            await Check(back, after, "", left, right);
            await Check(back, "甲" + a + b[..^1] + "Z)乙", "", left, left);
            await Check(back, "甲" + a + b[..^1] + "Z)乙", "", (Key.Left, ctrl));
            await Check(back, "甲" + a + b[..^1] + "Z乙", "", (Key.Back, ModifierKeys.None));
            await Check(front, "甲Z" + a[1..] + b + "乙", "", (Key.Delete, ModifierKeys.None));
            await Check("甲![甲|图](key.png)乙", "甲![甲Z](key.png)乙", "图", next);
            await Check("甲![甲图](key.|png)乙", "甲![甲图](key.Zng)乙", "p", next);
            await Check("> 甲|" + a + "乙", "> 甲Z乙", a, next);
            await Check("- 甲|" + a + "乙", "- 甲Z乙", a, run);
            await Check("开头\r\n\r\n甲|" + a + "乙", "开头\r\n\r\n甲Z乙", a, next);
            await Check("甲|" + a + "[链接](note.md)", "甲Z[链接](note.md)", a, run);
            await Check("甲|" + a + "$x$", "甲Z$x$", a, run);
            await Check("甲|" + a + "乙\n\n后文", "甲" + a + "乙\n\nZ后文", "", next, run, (Key.Right, ctrl));
            await Check("甲|" + a + "乙\r\n\r\n后文", "甲" + a + "乙Z\r\n\r\n后文", "", next, next, right);
            if (!pixels.SequenceEqual(File.ReadAllBytes(image)) || File.ReadAllText(path) != fixture)
                throw new Exception("Inline picture keys changed a file");
        }
        finally
        {
            editor.Text = fixture;
            editor.Select(0, 0);
            await Ready();
        }
        Console.WriteLine($"PASS: {cases} inline picture key sequences, selection tint, typing, cancellation by reversal and history.");
    }
}
