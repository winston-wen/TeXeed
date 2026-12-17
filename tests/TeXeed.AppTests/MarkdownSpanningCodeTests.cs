using System.IO;
using System.Windows;
using System.Windows.Media.Imaging;
using System.Windows.Input;
using ICSharpCode.AvalonEdit.Rendering;
using TeXeed.App;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static async Task CheckSpanningCodeAsync(MainWindow window, string output)
    {
        var file = Path.Combine(output, "spanning-code.md");
        const string original = "前文\r\n\r\n甲`abc\r\ndef`乙\r\n\r\n后文";
        File.WriteAllText(file, original);
        var editor = await OpenMarkdownFixtureAsync(window, file, original);
        var area = editor.TextArea;
        var view = area.TextView;
        async Task Ready()
        {
            await SettleMarkdownAsync(window, editor);
            await WaitForMarkdownAssetsAsync(window, editor);
            await SettleMarkdownAsync(window, editor);
        }
        VisualLine Row(int n) => view.GetOrConstructVisualLine(editor.Document.GetLineByNumber(n));
        int Parts(int n, string type) => Row(n).Elements.Count(e => e.GetType().Name == type);
        void CheckRows(bool editing, int last)
        {
            for (int i = 3; i <= last; i++)
            {
                var markers = !editing && (i == 3 || i == last) ? 1 : 0;
                if (Parts(i, "InlineCodeText") != 1 || Parts(i, "HiddenMarker") != markers ||
                    Row(i).TextLines.Count != 1 || Math.Abs(Row(i).Height - 27) > .1)
                    throw new Exception($"Inline code row {i} editing={editing}, height={Row(i).Height}: " +
                        string.Join(", ", Row(i).Elements.Select(e => e.GetType().Name)));
            }
        }
        window.Activate();
        Keyboard.Focus(area);
        foreach (var nl in new[] { "\r\n", "\n" })
        foreach (var sample in new[]
        {
            "甲`abc\ndef`乙", "甲``abc\nq\ndef``乙", "> 甲`abc\n> def`乙",
            "- 甲`abc\n  def`乙", "> - 甲`abc\n>   def`乙", "- > 甲`abc\n  > def`乙"
        })
        {
            var source = ("前文\n\n" + sample + "\n\n后文").ReplaceLineEndings(nl);
            var last = 3 + sample.Count(c => c == '\n');
            editor.Text = source;
            editor.Select(0, 0);
            editor.ScrollToHome();
            await Ready();
            CheckRows(false, last);
            if (last == 5 && nl == "\r\n")
                Capture(window, Path.Combine(output, "spanning-code-three.png"));
            foreach (var word in new[] { "def", "abc" })
            {
                var pos = source.IndexOf(word, StringComparison.Ordinal) + 1;
                editor.Select(pos, 0);
                await Ready();
                CheckRows(true, last);
                area.PerformTextInput("X");
                await Ready();
                if (editor.Text != source.Insert(pos, "X") || !editor.Undo() || editor.Text != source)
                    throw new Exception("Code insertion or undo changed a delimiter or prefix");
                await Ready();
                editor.Select(0, 0);
                await Ready();
                CheckRows(false, last);
            }
        }
        foreach (var soft in new[] { false, true })
        {
            editor.Text = original;
            editor.Select(0, 0);
            await Ready();
            await Task.Delay(510);
            var point = view.GetVisualPosition(new ICSharpCode.AvalonEdit.TextViewPosition(4, 2),
                VisualYPosition.LineMiddle) - view.ScrollOffset;
            await MarkdownDragAsync(window, view, point, default, null);
            await SendMarkdownArrow(window, editor, Key.Home);
            await SendMarkdownArrow(window, editor, Key.Right);
            CheckRows(true, 4);
            if (editor.CaretOffset != original.IndexOf("ef", StringComparison.Ordinal))
                throw new Exception("Caret on the second row of inline code");
            if (!soft) Capture(window, Path.Combine(output, "spanning-code-edit.png"));
            await SendMarkdownArrow(window, editor, Key.Enter, shift: soft);
            await Ready();
            var expected = original.Replace("def", soft ? "d`\r\n`ef" : "d`\r\n\r\n`ef");
            if (editor.Text != expected || !editor.Undo() || editor.Text != original)
                throw new Exception($"Code split or undo (soft={soft}): {editor.Text}");
        }
        foreach (var (source, selection, paste, expected) in new[]
        {
            ("甲`abc`乙", "abc", "\n\r\n  x  \r\n", "  x  "),
            ("甲`abc`乙", "b", "\rx\ny\n", "x\r\ny"),
            ("甲`abc`乙", "abc", "\r\n", ""),
            ("甲``abc\r\ndef``乙", "bc\r\nde", "\nZ\n", "Z"),
            ("甲`abc\r\ndef`乙", "ef", "Z\n", "Z")
        })
        {
            var text = "前文\r\n\r\n" + source + "\r\n\r\n后文";
            editor.Text = text;
            var start = text.IndexOf(selection, StringComparison.Ordinal);
            editor.Select(start, selection.Length);
            await Ready();
            var data = new DataObject(DataFormats.UnicodeText, paste);
            var evt = new DataObjectPastingEventArgs(data, false, DataFormats.UnicodeText);
            area.RaiseEvent(evt);
            await Ready();
            if (!evt.CommandCancelled || editor.Text != text.Replace(selection, expected) ||
                editor.CaretOffset != start + expected.Length || !editor.Undo() || editor.Text != text ||
                editor.SelectedText != selection)
                throw new Exception($"Pasting into inline code: {source} / {editor.Text}");
        }
        editor.Text = "甲`a\r\n\r\nb`乙";
        editor.Select(0, 0);
        await Ready();
        if (Parts(1, "InlineCodeText") + Parts(3, "InlineCodeText") != 0)
            throw new Exception("Inline code crossed a paragraph boundary");
        editor.Text = "前文\r\n\r\n甲$x+y$ 乙 `ABC()` 丙。\r\n\r\n甲$x+\r\ny$ 乙 `ABC()` 丙。";
        editor.Select(0, 0);
        await Ready();
        if (Row(5).LastDocumentLine.LineNumber != 6 || Parts(5, "InlineCodeText") != 1)
            throw new Exception("Missing code following a spanning formula");
        var image = Path.Combine(output, "spanning-code-frame.png");
        Capture(window, image);
        // The final visual row can span two document lines. Compare the
        // painted right padding with the same expression on one source line.
        using (var stream = File.OpenRead(image))
        {
            var pixels = BitmapFrame.Create(stream, BitmapCreateOptions.None, BitmapCacheOption.OnLoad);
            int[] Padding(int number)
            {
                var row = Row(number);
                var code = row.Elements.Single(e => e.GetType().Name == "InlineCodeText");
                var hit = new System.Windows.Media.TextFormatting.CharacterHit(code.VisualColumn + code.VisualLength - 1, 1);
                var x = row.TextLines.Single().GetDistanceFromCharacterHit(hit);
                var point = view.TranslatePoint(new Point(x, row.VisualTop + row.Height / 2) - view.ScrollOffset,
                    (FrameworkElement)window.Content);
                var region = new Int32Rect((int)Math.Round(point.X) + 1, (int)Math.Round(point.Y) - 3, 2, 6);
                var sample = new int[12];
                pixels.CopyPixels(region, sample, 8, 0);
                return sample;
            }
            if (!Padding(3).SequenceEqual(Padding(5)))
                throw new Exception("Inline code lost right padding after a multiline formula");
        }
        editor.Text = original;
        editor.Select(0, 0);
        await Ready();
        Console.WriteLine("PASS: spanning code, caret, split, paste and undo.");
    }
}
