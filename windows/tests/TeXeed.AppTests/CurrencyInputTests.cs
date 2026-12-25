using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using TeXeed.App;
using TeXeed.App.AI;
using TeXeed.App.Controls;
using TeXeed.App.Services;
using TeXeed.Core;

internal static partial class Program
{
    private static async Task CheckCurrencyInputAsync(MainWindow window, string output)
    {
        static void Check(bool ok, string message) { if (!ok) throw new Exception("Currency input: " + message); }
        static void Type(TextBox target, string value)
        {
            Check(target.Focus(), "input did not take focus");
            TextCompositionManager.StartComposition(new TextComposition(InputManager.Current, target, value));
        }
        Check(!new AppSettings().ReplaceCurrencySymbols && !CurrencyInput.Enabled, "must default to off");
        var editor = new LatexEditor();
        void Show(string name, ProjectFileKind kind, string content = "")
        {
            editor.ShowFile(new ProjectFile(Path.Combine(output, name), name, kind, content), content);
            editor.Select(content.Length, 0);
        }
        var host = new Window { Owner = window, Width = 720, Height = 640, Content = editor, ShowInTaskbar = false };
        host.Show();
        Show("group.tex", ProjectFileKind.Tex);
        var typing = editor.TextArea;
        void Keys(params string[] parts) { foreach (var part in parts) typing.PerformTextInput(part); }
        Keys("你", "好", "世界", " ", "a", "b", "c");
        Check(editor.Undo() && editor.Text == "你好世界", "word undo: " + editor.Text);
        Check(editor.Undo() && editor.Text == "", "IME undo: " + editor.Text);
        Check(editor.Redo() && editor.Redo() && editor.Text == "你好世界 abc", "word redo: " + editor.Text);
        editor.CaretOffset = editor.Text.Length;
        Keys(" ", " ", "x", "y");
        Check(editor.Undo() && editor.Text.EndsWith("abc  "), "spaces before word: " + editor.Text);
        Check(editor.Undo() && editor.Text.EndsWith("abc"), "consecutive spaces: " + editor.Text);
        foreach (var (start, end) in new[] { ("(", ")"), ("[", "]") })
        {
            Show("pair" + start + ".tex", ProjectFileKind.Tex);
            Keys(@"\", start);
            var pair = @"\" + start + @"\" + end;
            Check(editor.Text == pair && editor.CaretOffset == 2, "pair: " + editor.Text);
            Keys("x", "+", "1");
            Check(editor.Undo() && editor.Text == pair, "math contents undo: " + editor.Text);
            Check(editor.Undo() && editor.Text == "", "pair undo: " + editor.Text);
            Check(editor.Redo() && editor.Text == pair && editor.CaretOffset == 2, "pair redo: " + editor.Text + " @" + editor.CaretOffset);
        }
        Show("plain.md", ProjectFileKind.Markdown);
        Keys(@"\", "[");
        Check(editor.Text == @"\[\]" && editor.CaretOffset == 2, "Markdown display pair: " + editor.Text);
        Keys("x", @"\", "]");
        Check(editor.Text == @"\[x\]" && editor.CaretOffset == 5, "duplicate closing delimiter: " + editor.Text);
        Check(editor.Undo() && editor.Text == @"\[\]", "closing delimiter left an empty undo: " + editor.Text);
        Show("deleting.tex", ProjectFileKind.Tex, "abcdef");
        typing.Focus();
        for (var i = 0; i < 3; i++) System.Windows.Documents.EditingCommands.Backspace.Execute(null, typing);
        Check(editor.Text == "abc" && editor.Undo() && editor.Text == "abcdef", "delete undo: " + editor.Text);
        Check(editor.Redo() && editor.Text == "abc", "delete redo");
        Keys("甲", "乙");
        editor.CaretOffset = 0;
        Keys("丙", "丁");
        Check(editor.Undo() && editor.Text == "abc甲乙", "caret boundary: " + editor.Text);
        Keys("改");
        Check(!editor.Document.UndoStack.CanRedo, "stale redo");
        Show("comment.tex", ProjectFileKind.Tex, "% ");
        Keys(@"\", "(");
        Check(editor.Text == @"% \(", "comment");
        Show("writing.tex", ProjectFileKind.Tex);
        editor.TextArea.PerformTextInput("￥");
        Check(editor.Text == "￥", "disabled conversion");
        await WithLayoutSettingsAsync(window, dialog =>
        {
            var toggle = (CheckBox)dialog.FindName("CurrencyBox");
            Check(toggle.IsChecked == false, "unchecked by default");
            toggle.IsChecked = true;
            ClickSettingsButton(dialog, "取消");
        });
        Check(!CurrencyInput.Enabled && !SettingsStore.Load().ReplaceCurrencySymbols, "cancel changed settings");
        async Task SetOption(bool enabled) => await WithLayoutSettingsAsync(window, dialog =>
        {
            var toggle = (CheckBox)dialog.FindName("CurrencyBox");
            Check(toggle.IsChecked == !enabled, "setting did not reopen");
            toggle.IsChecked = enabled;
            ((FrameworkElement)dialog.FindName("FontBox")).BringIntoView(); dialog.UpdateLayout();
            Capture(dialog, Path.Combine(output, "currency-setting-" + enabled + ".png"));
            ClickSettingsButton(dialog, "保存设置");
        });
        await SetOption(true);
        Check(CurrencyInput.Enabled && SettingsStore.Load().ReplaceCurrencySymbols, "enabled setting did not persist");
        host.Activate();
        const string symbols = "￥¥€£₿₩₹＄\U00011FDD";
        const string dollars = "$$$$$$$$$";
        var area = editor.TextArea;
        area.PerformTextInput(symbols + "元$😀");
        Check(editor.Text == "￥" + dollars + "元$😀", "mixed committed text or existing content: " + editor.Text);
        editor.Undo();
        Check(editor.Text == "￥", "source undo");
        editor.Redo();
        Check(editor.Text.EndsWith(dollars + "元$😀"), "source redo");
        foreach (var kind in new[] { ProjectFileKind.Style, ProjectFileKind.Bibliography })
        {
            Show(kind == ProjectFileKind.Style ? "test.sty" : "test.bib", kind);
            area.PerformTextInput(symbols);
            Check(editor.Text == symbols, "non-TeX/Markdown source was changed");
        }
        Show("notes.markdown", ProjectFileKind.Markdown);
        foreach (var mode in new[] { "即时", "源码" })
        {
            editor.Select(0, editor.Text.Length);
            foreach (var text in new[] { "设", "￥", "x", "￥", "为整数。" }) area.PerformTextInput(text);
            Check(editor.Text == "设$x$为整数。" && editor.CaretOffset == editor.Text.Length, mode + " " + editor.Text);
            editor.ToggleMarkdownSourceMode();
        }
        Show("blocks.md", ProjectFileKind.Markdown, "| A | B |\n| --- | --- |\n| 原文 | B |\n\n```txt\nabc\n```\n\n末尾");
        await Task.Delay(160); host.UpdateLayout();
        var code = Descendants<MarkdownCodeEditor>(editor).First(c => c.IsVisible);
        code.Body.Select(code.Body.Text.IndexOf("abc", StringComparison.Ordinal), 3);
        code.Body.TextArea.PerformTextInput("£");
        Check(editor.Text.Contains("\n$\n"), "code block " + editor.Text);
        code.Body.TextArea.PerformTextInput("a"); code.Body.TextArea.PerformTextInput("b");
        Check(editor.Text.Contains("\n$ab\n"), "code typed: " + editor.Text);
        editor.Document.UndoStack.Undo();
        Check(editor.Text.Contains("\nabc\n"), "code grouped undo: " + editor.Text);
        editor.Document.UndoStack.Redo();
        Check(editor.Text.Contains("\n$ab\n"), "code grouped redo: " + editor.Text);
        await Task.Delay(90); host.UpdateLayout();
        var table = Descendants<MarkdownTableEditor>(editor).First(c => c.IsVisible);
        table.FocusCell(1, 0, 2);
        await Task.Delay(60);
        var cell = Descendants<TextBox>(table).First(t => t.IsVisible);
        cell.SelectAll(); Type(cell, "€");
        Check(cell.Text == "$" && editor.Text.Contains("| $ |"), "table " + editor.Text);
        Type(cell, "好"); Type(cell, "了");
        Check(editor.Text.Contains("| $好了 |"), "cell input: " + editor.Text);
        ApplicationCommands.Undo.Execute(null, cell);
        Check(editor.Text.Contains("| 原文 |"), "cell grouped undo: " + editor.Text);
        ApplicationCommands.Redo.Execute(null, cell);
        Check(editor.Text.Contains("| $好了 |"), "cell grouped redo: " + editor.Text);
        var revision = new RevisionLineEditor(new RevisionBuffer("原文", []), null);
        host.Content = revision; host.UpdateLayout();
        revision.Select(0, 2); revision.TextArea.PerformTextInput("￥x￥");
        Check(revision.Buffer.Display == "$x$", "revision");
        using var panel = new AiPanel(new AiConnection(new AiFakeHandler()));
        host.Content = panel;
        var project = Path.Combine(output, "currency.tex");
        await panel.SetProjectAsync(project); host.UpdateLayout();
        var input = (TextBox)panel.FindName("Composer");
        foreach (var part in new[] { "连", "续", "上屏", " ", "a", "b" }) Type(input, part);
        ApplicationCommands.Undo.Execute(null, input);
        Check(input.Text == "连续上屏", "composer word undo: " + input.Text);
        ApplicationCommands.Undo.Execute(null, input);
        Check(input.Text == "", "composer first undo: " + input.Text);
        ApplicationCommands.Redo.Execute(null, input);
        ApplicationCommands.Redo.Execute(null, input);
        Check(input.Text == "连续上屏 ab", "composer redo: " + input.Text);
        for (var i = 0; i < 2; i++) System.Windows.Documents.EditingCommands.Backspace.Execute(null, input);
        Check(input.Text == "连续上屏 ", "composer delete: " + input.Text);
        ApplicationCommands.Undo.Execute(null, input);
        Check(input.Text == "连续上屏 ab", "composer grouped delete undo: " + input.Text);
        input.Text = "原文￥"; input.Select(0, 2);
        Type(input, "￥x￥");
        Check(input.Text == "$x$￥" && input.CaretIndex == 3 && input.SelectionLength == 0, "draft or caret " + input.Text);
        input.Undo(); Check(input.Text == "原文￥", "undo draft");
        input.Redo(); Check(input.Text == "$x$￥", "redo draft");
        input.SelectAll(); input.SelectedText = symbols;
        Check(input.Text == symbols, "programmatic insertion");
        var note = new AiEntry { Title = "引用", AnswerAnchor = new AiAnswerAnchor("turn", "seg", 0, 2, "原文", "v1") };
        Check(panel.AddEntry(note), "annotation not added");
        var popup = (System.Windows.Controls.Primitives.Popup)panel.FindName("EntriesPopup");
        host.Activate();
        await host.Dispatcher.InvokeAsync(() => host.UpdateLayout(), System.Windows.Threading.DispatcherPriority.ApplicationIdle);
        var entries = (Button)panel.FindName("EntriesButton");
        entries.Focus();
        entries.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        host.UpdateLayout();
        await Task.Delay(150);
        var comments = Descendants<TextBox>(popup.Child).Where(t => t.DataContext == note && !t.IsReadOnly).ToList();
        Check(comments.Count == 1, $"annotation editors {comments.Count}, popup={popup.IsOpen}, entries={((ItemsControl)panel.FindName("Entries")).Items.Count}, expander={((Expander)panel.FindName("ContextExpander")).IsExpanded}");
        var comment = comments.Single();
        Type(comment, "￥注€");
        Check(note.Question == "$注$" && input.Text == symbols, "separate annotation binding");
        Type(comment, " "); Type(comment, "甲"); Type(comment, "乙");
        ApplicationCommands.Undo.Execute(null, comment);
        Check(comment.Text == "$注$" && note.Question == "$注$" && input.Text == symbols, "annotation undo");
        ApplicationCommands.Redo.Execute(null, comment);
        Check(comment.Text == "$注$ 甲乙" && note.Question == comment.Text, "annotation redo");
        popup.IsOpen = false;
        var other = new TextBox();
        host.Content = other; host.UpdateLayout();
        Type(other, symbols);
        Check(other.Text == symbols, "unrelated text field");
        var path = Path.Combine(output, "typed-currency.md");
        File.WriteAllText(path, "已有￥。");
        var document = await OpenMarkdownFixtureAsync(window, path, "已有￥。");
        document.Select(document.Text.Length, 0);
        foreach (var part in new[] { "设", "￥", "x", "￥", "为整数。" })
            document.TextArea.PerformTextInput(part);
        const string pasted = "粘贴￥€。";
        var paste = new DataObjectPastingEventArgs(new DataObject(DataFormats.UnicodeText, pasted), false, DataFormats.UnicodeText);
        document.TextArea.RaiseEvent(paste);
        if (!paste.CommandCancelled) document.TextArea.Selection.ReplaceSelectionWithText(pasted);
        await CallAsync(window, "SaveCurrentDocumentAsync");
        Check(File.ReadAllText(path) == "已有￥。设$x$为整数。" + pasted, "saved Markdown or paste: " + File.ReadAllText(path));
        await SetOption(false);
        Check(!CurrencyInput.Enabled && !SettingsStore.Load().ReplaceCurrencySymbols, "disabled setting did not persist");
        host.Content = panel; host.Activate(); host.UpdateLayout();
        input.SelectAll(); Type(input, "￥");
        Check(input.Text == "￥", "disabled on a live composer");
        host.Close();
        Console.WriteLine("PASS: currency input scope, multi-character commits, selection, undo, redo, settings save and cancel");
    }
}
