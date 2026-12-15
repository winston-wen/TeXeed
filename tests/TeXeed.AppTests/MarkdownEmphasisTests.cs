using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using TeXeed.App;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static async Task CheckMarkdownEmphasisAsync(MainWindow window, LatexEditor editor, string output)
    {
        var original = editor.Text;
        var rail = (FrameworkElement)window.FindName("WorkspaceRail");
        var visible = rail.IsVisible;
        async Task Format(Key key, string expected)
        {
            RevisionShortcut(window, (UIElement)Keyboard.FocusedElement, key);
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != expected || visible != rail.IsVisible)
                throw new Exception($"Markdown Ctrl+{key} expected {expected}, got {editor.Text}, rail {rail.IsVisible}");
        }
        async Task Load(string source, int start, int length = 0)
        {
            editor.TextArea.Focus();
            editor.Document.Text = source;
            editor.Select(start, length);
            editor.ScrollToHome();
            await SettleMarkdownAsync(window, editor);
        }
        const string prose = "abcdef ghi";
        await Load(prose, 2);
        await Format(Key.B, "**abcdef** ghi");
        if (editor.CaretOffset != 4 || editor.SelectionLength != 0) throw new Exception("Bold moved word caret");
        await Format(Key.B, prose);
        editor.Select(2, 2);
        await Format(Key.B, "ab**cd**ef ghi");
        await Format(Key.I, "ab***cd***ef ghi");
        if (editor.SelectedText != "cd") throw new Exception("Emphasis selected delimiters");
        await Format(Key.B, "ab*cd*ef ghi");
        await Format(Key.I, prose);
        await Load("**abcdef** ghi", 4, 2);
        await Format(Key.B, prose);
        if (editor.SelectedText != "cd") throw new Exception("Removing enclosing emphasis lost selection");
        await Load("", 0);
        await Format(Key.B, "****");
        if (editor.CaretOffset != 2) throw new Exception("Empty bold pair did not place caret inside");
        await Format(Key.B, "");
        const string blocks = "## 标题一\r\n\r\n> 引文\r\n\r\n- [ ] 练习内容";
        await Load(blocks, 0, blocks.Length - 2);
        await Format(Key.B, "## **标题一**\r\n\r\n> **引文**\r\n\r\n- [ ] **练习**内容");
        editor.Document.UndoStack.Undo();
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != blocks) throw new Exception("Multi-paragraph emphasis did not undo as one edit");
        foreach (var expression in new[] { "a `token` b", "a $token$ b", "a [x](token) b", "a <https://token.test> b", "a https://token.test b" })
        {
            await Load(expression, expression.IndexOf("token", StringComparison.Ordinal) + 2);
            await Format(Key.B, expression);
        }
        await Load("**word**", 1);
        await Format(Key.I, "**word**");
        await Load("abc-def", 2);
        await Format(Key.B, "**abc**-def");
        await Load("x_1", 2);
        await Format(Key.B, "**x_1**");
        await Load("例子：测一下", 2);
        await Format(Key.B, "**例子**：测一下");
        await Format(Key.B, "例子：测一下");
        await Load("a  bb", 2);
        await Format(Key.B, "a **** bb");
        await Format(Key.B, "a  bb");
        const string grid = "正文加粗和斜体\r\n\r\n| 姓名 | 说明 |\r\n| :--- | ---: |\r\n| abcdef | ghi |\r\n| mno | pqrstu |";
        await Load(grid, 2, 2);
        await Format(Key.B, grid.Replace("加粗", "**加粗**"));
        var bold = editor.Text;
        editor.Select(bold.IndexOf("斜体", StringComparison.Ordinal), 2);
        await Format(Key.I, bold.Replace("斜体", "*斜体*"));
        var before = editor.Text;
        MarkdownTableEditor Table() => Descendants<MarkdownTableEditor>(editor).Single();
        Table().FocusCell(1, 0, 2);
        await SettleMarkdownAsync(window, editor);
        var input = (TextBox)Keyboard.FocusedElement;
        input.Select(2, 2);
        await Format(Key.B, before.Replace("abcdef", "ab**cd**ef"));
        if (input.SelectedText != "cd") throw new Exception("Table lost selection");
        await Format(Key.I, before.Replace("abcdef", "ab***cd***ef"));
        await Format(Key.B, before.Replace("abcdef", "ab*cd*ef"));
        await Format(Key.I, before);
        input.Select(2, 2);
        await Format(Key.B, before.Replace("abcdef", "ab**cd**ef"));
        editor.TextArea.Focus();
        editor.Select(0, 0);
        await SettleMarkdownAsync(window, editor);
        Capture(window, Path.Combine(output, "markdown-emphasis.png"));
        var view = Descendants<MarkdownView>(Table()).Single();
        if (!view.Document.Blocks.OfType<System.Windows.Documents.Paragraph>()
                .SelectMany(p => p.Inlines.OfType<System.Windows.Documents.Span>())
                .Any(s => s.FontWeight == FontWeights.Bold))
            throw new Exception("Table emphasis did not render as bold");
        await Load(original, 1);
        Console.WriteLine("PASS: Markdown Ctrl+B/I word, selection, nested toggles, blocks, undo, protected syntax, focus and table.");
    }
}
