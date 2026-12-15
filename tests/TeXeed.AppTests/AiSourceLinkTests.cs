using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Threading;
using ICSharpCode.AvalonEdit;
using TeXeed.App;
using TeXeed.App.AI;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static async Task CheckAiSourceLinksAsync(MainWindow window, string output)
    {
        var root = Directory.CreateDirectory(Path.Combine(output, "Security")).FullName;
        var main = Path.Combine(root, "main.tex");
        var local = Path.Combine(root, "ledger-rng.md");
        File.WriteAllText(main, @"\documentclass{article}\begin{document}Test\end{document}");
        File.WriteAllText(local, "# Notes\nsecond line\nthird line");
        File.WriteAllText(Path.Combine(output, "outside.md"), "outside");
        var book = new AiNotebook { Draft = "keep this draft" };
        string[] references = ["ledger-rng.md", "./LEDGER-RNG.MD:2–3", @"notes\part.tex:2", "part.tex",
            "shared.md", "bad/part.tex", "./part.tex", "../outside.md", "later.md", "other.md", "main.tex"];
        book.Turns.Add(new AiTurn("检查文件", string.Join("，", references.Select(r => "`" + r + "`"))));
        AiStorage.Save(main, book);
        await CallAsync(window, "OpenAsync", main);
        var panel = (AiPanel)Field(window, "_aiPanel")!;
        var status = (TextBlock)panel.FindName("StatusText");
        var composer = (TextBox)panel.FindName("Composer");
        await CallAsync(window, "OpenAiConversationAsync", panel.ConversationId);
        var layers = (Dictionary<MarkdownView, AiAnnotationLayer>)Field(panel, "_answerLayers")!;
        async Task Idle()
        {
            await window.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            window.UpdateLayout();
        }
        Hyperlink? Link(string reference) => layers.Keys.Where(view => view.IsVisible)
            .SelectMany(view => view.Document.Blocks.OfType<Paragraph>())
            .SelectMany(p => p.Inlines.OfType<Span>()).SelectMany(s => s.Inlines.OfType<Hyperlink>())
            .FirstOrDefault(link => link.Inlines.OfType<Run>().Any(run => run.Text == reference));
        Window? Preview() => window.OwnedWindows.Cast<Window>().SingleOrDefault(w => w.Content is TextEditor);
        async Task Click(string reference, string? expected, string? error = null, string? selection = null)
        {
            await Idle();
            var link = Link(reference) ?? throw new Exception("Missing file link: " + reference);
            link.RaiseEvent(new RoutedEventArgs(Hyperlink.ClickEvent));
            await WaitUntilAsync(() => Preview() != null || status.Text.Contains(error ?? "当前项目未找到"),
                "File link did not respond: " + reference + " / " + status.Text);
            await Idle();
            var preview = Preview();
            Console.WriteLine($"link {reference}, preview={preview != null}, status={status.Text}");
            if (expected is null)
            {
                if (preview != null || error == null || !status.Text.Contains(error)) throw new Exception("Wrong error: " + reference);
                return;
            }
            if (preview?.Content is not TextEditor { IsReadOnly: true } editor || editor.Text != expected ||
                selection != null && editor.SelectedText != selection || status.Text.Contains("当前项目未找到"))
                throw new Exception("Incorrect file preview: " + reference + " / " + status.Text);
            if (selection != null) Capture(preview, Path.Combine(output, "source-preview.png"));
            preview.Close();
            await Idle();
        }
        await WaitUntilAsync(() => Link("ledger-rng.md") != null, "Initial answer did not render");
        bool Loaded() => panel.ProjectFiles!().Any(f => f.Path == local);
        if (Loaded()) throw new Exception("Detached Markdown was already loaded");
        await Click("ledger-rng.md", File.ReadAllText(local));
        if (Loaded()) throw new Exception("Preview added an unreferenced file to the project");
        var notes = Directory.CreateDirectory(Path.Combine(root, "notes")).FullName;
        File.WriteAllText(Path.Combine(notes, "ledger-rng.md"), "not the root");
        File.WriteAllText(Path.Combine(notes, "part.tex"), "first\nsecond");
        File.WriteAllText(Path.Combine(notes, "shared.md"), "one");
        var other = Directory.CreateDirectory(Path.Combine(root, "other")).FullName;
        File.WriteAllText(Path.Combine(other, "shared.md"), "two");
        await Click("ledger-rng.md", File.ReadAllText(local));
        await Click(@"notes\part.tex:2", "first\nsecond", selection: "second");
        await Click("part.tex", "first\nsecond");
        await Click("shared.md", null, "同名");
        await Click("bad/part.tex", null, "未找到");
        await Click("./part.tex", null, "未找到");
        await Click("../outside.md", null, "相对");
        await Click("later.md", null, "未找到");
        File.WriteAllText(Path.Combine(root, "later.md"), "now available");
        await Click("later.md", "now available");
        await Click("main.tex", File.ReadAllText(main));
        await Click("other.md", null, "未找到");
        var late = Path.Combine(root, "other.md");
        File.WriteAllText(late, "opened in tree");
        await CallAsync(window, "OpenExplorerFileAsync", late);
        if (status.Text.Contains("未找到")) throw new Exception("File tree open left the stale error");
        await CallAsync(window, "OpenExplorerFileAsync", local);
        if (!Loaded()) throw new Exception("File tree did not register the Markdown tab");
        await CallAsync(window, "OpenAiConversationAsync", panel.ConversationId);
        var changes = (Dictionary<string, string>)Field(window, "_changes")!;
        changes[local] = "local draft\nunsaved line";
        try
        {
            await Click("./LEDGER-RNG.MD:2–3", changes[local], selection: "unsaved line");
            status.Text = "unrelated status";
            await Click("ledger-rng.md", changes[local]);
            if (status.Text != "unrelated status" || composer.Text != "keep this draft" || File.ReadAllText(local).Contains("unsaved"))
                throw new Exception("Preview altered another status, draft or source");
        }
        finally { changes.Remove(local); }
        Console.WriteLine("PASS: detached project files, open buffers, line numbers, ambiguity, path boundaries, stale errors and drafts.");
    }
}
