using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using ICSharpCode.AvalonEdit.Rendering;
using TeXeed.App;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static async Task CheckInlinePicturesAsync(MainWindow window, string output)
    {
        var file = Path.Combine(output, "inline-picture.md");
        WriteMarkdownSampleImage(Path.Combine(output, "line.png"), 536);
        const string image = "![进度图](line.png)";
        const string text = $"开头\n\n甲{image}乙\n\n- 列表 {image} 末尾\n\n前文 [{image}](#说明) 后文\n\n# 说明\n\n结束。";
        File.WriteAllText(file, text);
        var editor = await OpenMarkdownFixtureAsync(window, file, text);
        var view = editor.TextArea.TextView;
        var width = editor.MaxWidth;
        async Task Ready()
        {
            await SettleMarkdownAsync(window, editor);
            await WaitForMarkdownAssetsAsync(window, editor);
            await SettleMarkdownAsync(window, editor);
        }
        Image[] Verify()
        {
            var pictures = Descendants<MarkdownPicture>(editor).Where(p => p.IsVisible)
                .OrderBy(p => p.TranslatePoint(default, view).Y).ToArray();
            // AvalonEdit reports the longest formatted row plus 3 DIP, even
            // when horizontal scrolling is disabled. Check actual line ends.
            var rows = view.VisualLines.SelectMany(line => line.TextLines).ToArray();
            var right = rows.Max(row => row.Start + row.Width);
            var withSpaces = rows.Max(row => row.Start + row.WidthIncludingTrailingWhitespace);
            var extent = ((IScrollInfo)view).ExtentWidth;
            if (pictures.Length != 3 || view.HorizontalOffset != 0 || right > view.ActualWidth + .01 ||
                Math.Abs(extent - withSpaces - 3) > .01)
                throw new Exception($"Inline pictures {pictures.Length}, right {right}, with spaces {withSpaces}, extent {extent} vs {view.ActualWidth}");
            var images = new Image[3];
            for (int i = 0; i < pictures.Length; i++)
            {
                var p = pictures[i];
                var host = (Border)p.Parent;
                var inset = p.TranslatePoint(default, host).X;
                var indent = i == 1 ? 36 : 0;
                var expected = Math.Min(536, view.ActualWidth - indent - 14);
                if (p.Child is not Image { Source: not null } pic ||
                    Math.Abs(inset - 2) > .5 || Math.Abs(host.ActualWidth - p.ActualWidth - inset - 4) > .5 ||
                    Math.Abs(pic.ActualWidth - expected) > 1 || Math.Abs(pic.ActualHeight - expected * 60 / 536) > 1 ||
                    pic.TranslatePoint(default, view).X < indent + 1 ||
                    host.TranslatePoint(new Point(host.ActualWidth, 0), view).X > view.ActualWidth + .01)
                    throw new Exception($"Inline picture {i}, width {p.ActualWidth} vs {expected}, inset {inset}");
                images[i] = pic;
            }
            return images;
        }
        try
        {
            editor.MaxWidth = 820;
            editor.Select(0, 0);
            await Ready();
            Verify();
            Capture(window, Path.Combine(output, "inline-picture-wide.png"));
            editor.MaxWidth = 470;
            await Ready();
            var target = Verify()[0];
            var row = view.GetOrConstructVisualLine(editor.Document.GetLineByNumber(3));
            if (row.TextLines.Count != 3 || Math.Abs(row.TextLines[1].Height - target.ActualHeight) > 1 ||
                Math.Abs(row.TextLines[0].Height - 27) > 1 || Math.Abs(row.TextLines[2].Height - 27) > 1)
                throw new Exception("Expected text, wrapped image and text on three rows");
            Capture(window, Path.Combine(output, "inline-picture-narrow.png"));
            await MarkdownDragAsync(window, view, target.TranslatePoint(new Point(40, 16), view), default, null);
            await Ready();
            var bitmap = target.Source;
            if (editor.SelectedText != "进度图" || Verify()[0].Source != bitmap)
                throw new Exception($"Inline image activation lost selection or bitmap: {editor.SelectedText}");
            editor.TextArea.PerformTextInput("更新");
            await Ready();
            if (editor.Text != text.Remove(text.IndexOf("进度图", StringComparison.Ordinal), 3).Insert(text.IndexOf("进度图", StringComparison.Ordinal), "更新") || Verify()[0].ToolTip as string != "更新")
                throw new Exception("Inline image edit changed surrounding text or lost the preview");
            editor.MaxWidth = 623;
            await Ready();
            Verify();
            editor.MaxWidth = 748;
            await Ready();
            Verify();
            Capture(window, Path.Combine(output, "inline-picture-edge.png"));
            editor.MaxWidth = 820;
            await Ready();
            Verify();
            Capture(window, Path.Combine(output, "inline-picture-edit.png"));
            if (!editor.Undo() || editor.Text != text) throw new Exception("Image edit undo");
            editor.Select(0, 0);
            await Ready();
            var linked = Verify()[2];
            var keys = new byte[256];
            if (!GetKeyboardState(keys)) throw new Exception("Cannot read keyboard state");
            try
            {
                var ctrl = new byte[256];
                ctrl[0x11] = ctrl[0xa2] = 128;
                if (!SetKeyboardState(ctrl)) throw new Exception("Cannot set Ctrl");
                await MarkdownDragAsync(window, view, linked.TranslatePoint(new Point(20, 20), view), default, null);
            }
            finally { SetKeyboardState(keys); }
            await Ready();
            if (editor.CaretOffset != text.IndexOf("# 说明", StringComparison.Ordinal) || editor.Text != text)
                throw new Exception($"Linked picture did not open heading at {editor.CaretOffset}");
        }
        finally { editor.MaxWidth = width; }
        Console.WriteLine("PASS: inline image width, list indent, padding, wrapping, edit, resize, undo and link.");
    }
}
