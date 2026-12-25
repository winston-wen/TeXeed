using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media.Imaging;
using TeXeed.App;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static async Task CheckMarkdownHtmlPasteAsync(MainWindow window, string output)
    {
        var image = Path.GetFullPath(Path.Combine(output, "paste-chart.png"));
        WriteMarkdownSampleImage(image);
        var uri = new Uri(image).AbsoluteUri;
        var img = $"<img alt='图示' src='{uri}'>";
        var reference = $"![图示]({uri.Replace("(", "%28").Replace(")", "%29").Replace("[", "%5B").Replace("]", "%5D").Replace("&", "%26")})";
        var bitmap = new BitmapImage(new Uri(image));
        foreach (var nl in new[] { "\r\n", "\n" })
        {
            var id = nl.Length == 1 ? "lf" : "crlf";
            var source = $"# 试验记录{nl}{nl}比较待替换。{nl}{nl}## 参考{nl}{nl}另有 `abc` 与 $x+1$。";
            var file = Path.Combine(output, $"paste-{id}.md");
            File.WriteAllText(file, source);
            var editor = await OpenMarkdownFixtureAsync(window, file, source);
            var at = source.IndexOf("待替换", StringComparison.Ordinal);
            var html = $"<p>甲 <a href='#参考'>{img}</a> 与 <code>x + y</code>。</p>" +
                "<p>乙<strong>重点</strong><br>见<a href='sub dir/a(1).md#图'>说明</a></p>";
            var md = $"甲 [{reference}](#参考) 与 `x + y`。{nl}{nl}乙**重点**{nl}见[说明](sub%20dir/a%281%29.md#图)";
            var data = new DataObject();
            data.SetData(DataFormats.Bitmap, bitmap);
            Keyboard.ClearFocus();
            if (ApplicationCommands.Paste.CanExecute(data, editor.TextArea))
                throw new Exception("An unfocused editor must decline an explicit paste");
            foreach (var (fragment, expected) in new[]
            {
                ($"<figure>{img}<figcaption>图注</figcaption></figure>", reference + "图注"),
                (html, md),
                ("<p>按 <a href='#参考'>编号</a> 用 <code>a &#96; b</code></p>", "按 [编号](#参考) 用 ``a ` b``"),
                ($"前文{img}后文", $"前文{reference}后文")
            })
            {
                if (fragment == html) data.SetData(DataFormats.UnicodeText, "纯文本备选");
                data.SetData(DataFormats.Html, MarkdownTableClipboard.WrapHtml(fragment));
                editor.Select(at, 3);
                await SettleMarkdownAsync(window, editor);
                Keyboard.Focus(editor.TextArea);
                if (!editor.TextArea.IsKeyboardFocused) throw new Exception("Missing Markdown paste focus");
                if (!ApplicationCommands.Paste.CanExecute(data, editor.TextArea)) throw new Exception("Rich paste disabled");
                ApplicationCommands.Paste.Execute(data, editor.TextArea);
                var changed = source.Remove(at, 3).Insert(at, expected);
                await SettleMarkdownAsync(window, editor);
                await WaitForMarkdownAssetsAsync(window, editor);
                if (editor.Text != changed || editor.CaretOffset != at + expected.Length || editor.SelectionLength != 0)
                    throw new Exception($"HTML paste lost content or selection at {editor.CaretOffset}, length {editor.Text.Length} for {fragment}");
                if (fragment == html)
                {
                    if (!Descendants<MarkdownPicture>(editor).Any(p =>
                        p.Child is Image { Source: not null, ToolTip: "图示" } && p.SourceUri.LocalPath == image))
                        throw new Exception("Missing linked picture");
                    Capture(window, Path.Combine(output, $"paste-{id}.png"));
                }
                if (!editor.Undo() || editor.Text != source || editor.SelectedText != "待替换" ||
                    !editor.Redo() || editor.Text != changed || !editor.Undo() || editor.Text != source)
                    throw new Exception("Rich paste did not round-trip in one edit");
                await SettleMarkdownAsync(window, editor);
            }

            foreach (var inner in new[] { "abc", "x+1" })
            {
                editor.Select(source.IndexOf(inner, StringComparison.Ordinal) + 1, 0);
                await SettleMarkdownAsync(window, editor);
                Keyboard.Focus(editor.TextArea);
                if (!editor.TextArea.IsKeyboardFocused) throw new Exception("Missing inline source focus");
                if (editor.PasteMarkdownImage(data) || editor.Text != source) throw new Exception("Rich paste inside source");
            }
            editor.Select(at, 3);
            await SettleMarkdownAsync(window, editor);
            Keyboard.Focus(editor.TextArea);
            if (!editor.TextArea.IsKeyboardFocused) throw new Exception("Missing fallback test focus");
            foreach (var invalid in new[] { $"前文{img}<iframe></iframe>", "<b>断开</i>", "<a href='javascript:void(0)'>链接</a>",
                "<a href='file://server/private'>链接</a>", "<a href='//server/share'>链接</a>", "前文<img src='https://example.org/p.png'>" })
            {
                data.SetData(DataFormats.Html, MarkdownTableClipboard.WrapHtml(invalid));
                if (editor.PasteMarkdownImage(data) || editor.Text != source || editor.SelectedText != "待替换")
                    throw new Exception("Unsupported HTML replaced the plain-text fallback");
            }
            var partial = new DataObject(DataFormats.Bitmap, bitmap);
            partial.SetData(DataFormats.Html, MarkdownTableClipboard.WrapHtml($"前文{img}<table><tr><td>值</td></tr></table>"));
            string? error = null;
            void Report(string message) => error = message;
            editor.MarkdownPasteFailed += Report;
            try { ApplicationCommands.Paste.Execute(partial, editor.TextArea); }
            finally { editor.MarkdownPasteFailed -= Report; }
            if (error == null || editor.Text != source || editor.SelectedText != "待替换")
                throw new Exception("Incomplete bitmap fallback lost text");
        }
        Console.WriteLine("PASS: mixed HTML paste, linked image, caption, code, paragraphs, fallback, undo and redo.");
    }
}
