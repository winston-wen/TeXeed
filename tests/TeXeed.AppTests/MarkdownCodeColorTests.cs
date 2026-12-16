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
    private static async Task CheckTabbedCodeApproachAsync(MainWindow window, LatexEditor editor, string output, string lead)
    {
        const string block = "~~~c\n\tint count = 1;\n    int total = 2;\n\treturn count + total;\n~~~";
        var source = lead + block + "\n\n下文";
        Keyboard.Focus(editor.TextArea);
        editor.Text = source;
        editor.Select(0, 0);
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        editor.ScrollToLine(99);
        await SettleMarkdownAsync(window, editor);
        editor.ScrollToLine(111);
        await SettleMarkdownAsync(window, editor);
        var body = Descendants<MarkdownCodeEditor>(editor).Single().Body;
        var view = body.TextArea.TextView;
        double X(int row, int column) => view.GetVisualPosition(new TextViewPosition(row, column),
            ICSharpCode.AvalonEdit.Rendering.VisualYPosition.LineMiddle).X;
        var tab = X(2, 2) - X(2, 1);
        var spaces = X(3, 5) - X(3, 1);
        if (body.Text != block || editor.Text != source || body.SyntaxHighlighting == null ||
            !body.ShowLineNumbers || body.VerticalOffset != 0 || view.VisualLines.Count != 5 ||
            tab <= 0 || Math.Abs(tab - spaces) > 1)
            throw new Exception($"Tab and four-space indentation after scrolling: {tab} / {spaces}");
        Keyboard.Focus(body.TextArea);
        body.CaretOffset = body.Document.GetLineByNumber(2).Offset;
        await SendMarkdownArrow(window, editor, Key.Right, shift: true);
        if (body.SelectedText != "\t" || body.CaretOffset != body.Document.GetLineByNumber(2).Offset + 1)
            throw new Exception("The first tab was not selected as one character");
        Capture(window, Path.Combine(output, "code-tab-selection.png"));
        SendUnicodeInput(GetFocus(), 0x0102, ' ', 1);
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != source.Replace("\tint", " int", StringComparison.Ordinal))
            throw new Exception("Replacing the selected tab changed the wrong text");
        RevisionShortcut(window, body.TextArea, Key.Z);
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != source || Descendants<MarkdownCodeEditor>(editor).Single().Body.Text != block)
            throw new Exception("Code tab replacement did not undo in one step");
        Keyboard.Focus(editor.TextArea);
        Console.WriteLine($"PASS: tabbed C block after scroll, tab={tab:F2} DIP, four spaces={spaces:F2} DIP, selection and undo.");
    }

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
