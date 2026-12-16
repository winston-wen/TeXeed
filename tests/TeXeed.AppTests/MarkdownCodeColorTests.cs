using System.IO;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using ICSharpCode.AvalonEdit;
using TeXeed.App;
using TeXeed.App.Controls;
using TeXeed.App.Services;

internal static partial class Program
{
    private static async Task CheckMarkdownCodeColorsAsync(MainWindow window, LatexEditor editor, string output)
    {
        static double Luminance(Color c) => .2126 * c.ScR + .7152 * c.ScG + .0722 * c.ScB + .05;
        static Color Ink(TextEditor body, int row, int column)
        {
            var line = body.TextArea.TextView.VisualLines.Single(l => l.FirstDocumentLine.LineNumber == row);
            var element = line.Elements.Single(e => e.RelativeTextOffset <= column &&
                e.RelativeTextOffset + e.DocumentLength > column);
            return ((SolidColorBrush)element.TextRunProperties.ForegroundBrush).Color;
        }

        var original = ThemeManager.Current.Id;
        try
        {
            foreach (var (lang, code, comment) in new[]
            {
                ("ts", "const s: string = `中文`", "//"), ("go", "var s = `中文`", "//"),
                ("rust", "let s = r#\"中文\"#", "//"), ("sh", "echo \"中文\"", "#"),
                ("csharp", "string s = \"中文\";", "//"), ("cpp", "const char* s = \"中文\";", "//"),
                ("py", "print(\"中文\")", "#"), ("sql", "SELECT '中文'", "--"),
                ("asm", "MOV eax, \"中文\"", ";")
            })
            {
                var marker = lang is "sql" or "cpp" ? "~~~" : "```";
                var row = code + "  " + comment + " 说明";
                var source = $"Intro\r\n\r\n{marker}{lang}\r\n{row}\r\n{marker}\r\n\r\nEnd";
                Keyboard.Focus(editor.TextArea);
                editor.Text = source;
                editor.Select(1, 0);
                editor.ScrollToHome();
                await SettleMarkdownAsync(window, editor);
                var block = Descendants<MarkdownCodeEditor>(editor).Single();
                var body = block.Body;
                Keyboard.Focus(body.TextArea);
                body.CaretOffset = body.Document.GetLineByNumber(2).Offset + code.IndexOf('中');
                var caret = body.CaretOffset;
                foreach (var theme in new[] { "ristretto", "github-light-default" })
                {
                    if (theme != ThemeManager.Current.Id) ThemeManager.Apply(theme);
                    await SettleMarkdownAsync(window, editor);
                    var bg = Luminance(((SolidColorBrush)((Border)block.Parent).Background).Color);
                    var plain = ThemeManager.Brush("EditorForeground").Color;
                    var literal = Ink(body, 2, row.IndexOf('中'));
                    var note = Ink(body, 2, row.IndexOf('说'));
                    if (body.SyntaxHighlighting == null || Ink(body, 1, 3) != plain || Ink(body, 3, 0) != plain ||
                        literal != ThemeManager.Brush("SyntaxMath").Color || note == plain || note == literal ||
                        Ink(body, 2, 0) == plain || body.FontWeight != editor.FontWeight || body.CaretOffset != caret ||
                        body.SelectionLength != 0 || editor.Text != source)
                        throw new Exception($"Code theme {theme} {lang}: {Ink(body, 1, 3)}, {Ink(body, 2, 0)}, {literal}, {note}, {body.FontWeight}/{editor.FontWeight}, {body.CaretOffset}/{caret}");
                    foreach (var element in body.TextArea.TextView.VisualLines.SelectMany(l => l.Elements))
                    {
                        var fg = Luminance(((SolidColorBrush)element.TextRunProperties.ForegroundBrush).Color);
                        if (Math.Max(fg / bg, bg / fg) < 4.5)
                            throw new Exception($"Low contrast in {theme} {lang} at {element.RelativeTextOffset}");
                    }
                    if (lang == "ts") Capture(window, Path.Combine(output, $"code-tokens-{theme}.png"));
                }
                if (lang != "ts") continue;
                Keyboard.Focus(body.TextArea);
                SendUnicodeInput(GetFocus(), 0x0102, 'a', 1);
                await SettleMarkdownAsync(window, editor);
                if (editor.Text != source.Replace("中文", "a中文") ||
                    Ink(body, 2, code.IndexOf('中')) != ThemeManager.Brush("SyntaxMath").Color)
                    throw new Exception("Editing changed template string highlighting");
                RevisionShortcut(window, body.TextArea, Key.Z);
                await SettleMarkdownAsync(window, editor);
                if (editor.Text != source) throw new Exception("Code theme switch broke undo");
            }
        }
        finally
        {
            if (ThemeManager.Current.Id != original) ThemeManager.Apply(original);
            await SettleMarkdownAsync(window, editor);
        }
    }
}
