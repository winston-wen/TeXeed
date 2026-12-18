using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;
using TeXeed.App;
using TeXeed.App.AI;
using TeXeed.App.Controls;
using TeXeed.Core;

internal static partial class Program
{
    private static async Task CheckNewMarkdownAsync(MainWindow window, string output)
    {
        var root = Directory.CreateDirectory(Path.Combine(output, "reading")).FullName;
        var main = Path.Combine(root, "原文.md");
        var note = Path.Combine(root, "笔记.md");
        var outside = Path.Combine(output, "other.md");
        File.WriteAllText(main, "# 原文");
        var book = new AiNotebook { Draft = "未发送" };
        book.Turns.Add(new AiTurn("读到这里", "继续阅读"));
        AiStorage.Save(main, book);
        var tex = Path.Combine(root, "论文.tex");
        File.WriteAllText(tex, @"\documentclass{article}\begin{document}Paper\end{document}");
        var paper = new AiNotebook { Draft = "TeX 草稿" };
        paper.Turns.Add(new AiTurn("另一轮", "TeX 回答"));
        AiStorage.Save(tex, paper);
        var original = File.ReadAllBytes(AiStorage.NotebookPath(main));
        var settings = (AppSettings)Field(window, "_settings")!;
        window.GetType().GetField("_settings", System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Instance)!
            .SetValue(window, settings with { LivePreview = false });
        await CallAsync(window, "OpenAsync", main);
        var id = book.Active.Id;
        await CallAsync(window, "OpenAiConversationAsync", id);
        var key = TabWorkspace.AiConversationKey(id);
        var tabs = (TabWorkspace)Field(window, "_workspaceTabs")!;
        if (tabs.Owner(key) != TabSide.Right) Invoke(window, "MoveWorkspaceTab", key, TabSide.Right, 0, false);
        var store = Field(window, "_aiStore");
        async Task Settle()
        {
            await Task.Delay(400);
            await window.Dispatcher.InvokeAsync(window.UpdateLayout, DispatcherPriority.ApplicationIdle);
        }
        await Settle();
        var bytes = GC.GetTotalAllocatedBytes(true);
        var start = Stopwatch.GetTimestamp();
        await CallAsync(window, "CreateDocumentAsync", note);
        var open = Stopwatch.GetElapsedTime(start);
        await Settle();
        var total = Stopwatch.GetElapsedTime(start);
        var allocated = GC.GetTotalAllocatedBytes(true) - bytes;
        Console.WriteLine($"New MD open={open.TotalMilliseconds:F2}ms settled={total.TotalMilliseconds:F2}ms bytes={allocated} visible={Descendants<Control>(window).Count(c => c.IsVisible)}");
        Capture(window, Path.Combine(output, "new-md.png"));
        void Verify()
        {
            var current = ((Dictionary<string,AiPanel>)Field(window, "_aiPanels")!).GetValueOrDefault(id);
            if (tabs.Owner(main) == null || tabs.Active(TabSide.Left) != note || tabs.Active(TabSide.Right) != key ||
                current?.IsVisible != true || ((TextBox)current.FindName("Composer")).Text != "未发送" ||
                ((AiWorkspaceStore)Field(window, "_aiStore")!).Book.Turns.Single().Answer != "继续阅读")
                throw new Exception("New Markdown lost project, conversation or draft");
        }
        if (!ReferenceEquals(store, Field(window, "_aiStore")) || new FileInfo(note).Length != 0)
            throw new Exception("New Markdown switched AI store or did not create an empty note");
        Verify();
        await CallAsync(window, "CreateDocumentAsync", outside);
        if (!File.Exists(outside) || tabs.Owner(outside) == null || tabs.Owner(main) != null) throw new Exception("External project not created");
        await CallAsync(window, "OpenSeparateProjectAsync", main);
        await Settle();
        Verify();
        var extra = Path.Combine(root, "补充.markdown");
        File.WriteAllText(extra, "# 补充");
        foreach (var entry in new[] { tex, note, main, extra })
        {
            await CallAsync(window, "OpenSeparateProjectAsync", outside);
            if (((AiWorkspaceStore)Field(window, "_aiStore")!).Book.Conversations.Any(c => c.Id == id))
                throw new Exception("AI conversation leaked across directories");
            await CallAsync(window, "OpenSeparateProjectAsync", entry);
            await Settle();
            var shared = ((AiWorkspaceStore)Field(window, "_aiStore")!).Book;
            if (tabs.Owner(entry) == null || tabs.Owner(key) == null ||
                shared.Conversations.Single(c => c.Id == id).Turns.Single().Answer != "继续阅读" ||
                shared.Conversations.Single(c => c.Id == paper.Active.Id).Turns.Single().Answer != "TeX 回答" ||
                shared.Conversations.Single(c => c.Id == paper.Active.Id).Draft != "TeX 草稿" ||
                !original.SequenceEqual(File.ReadAllBytes(AiStorage.NotebookPath(main))))
                throw new Exception("Cross-entry restore failed: " + entry);
            Console.WriteLine("Restored both histories and drafts: " + entry);
        }
        var stale = await AiWorkspaceStore.LoadDirectoryAsync(tex);
        var live = (AiWorkspaceStore)Field(window, "_aiStore")!;
        var added = live.Book.NewConversation();
        added.Draft = "新增草稿";
        await live.SaveAsync();
        try { await stale.SaveAsync(); throw new Exception("Stale writer was accepted"); }
        catch (IOException ex) when (ex.Message.Contains("其他窗口")) { }
        if (AiStorage.Load(live.Project).Conversations.Single(c => c.Id == added.Id).Draft != added.Draft)
            throw new Exception("Concurrent save lost the new draft");

        await CallAsync(window, "OpenSeparateProjectAsync", outside);
        var moved = Path.Combine(output, "目录改名");
        Directory.Move(root, moved);
        var index = Path.Combine(moved, ".texeed", "workspace.json");
        var indexText = File.ReadAllText(index);
        if (!indexText.Contains(Path.GetFileNameWithoutExtension(AiStorage.NotebookPath(live.Project))))
            throw new Exception("Project index does not identify the notebook");
        var movedTex = Path.Combine(moved, Path.GetFileName(tex));
        await CallAsync(window, "OpenSeparateProjectAsync", movedTex);
        await Settle();
        var restored = (AiWorkspaceStore)Field(window, "_aiStore")!;
        if (restored.Book.Conversations.Single(c => c.Id == added.Id).Draft != added.Draft ||
            restored.Book.Conversations.Single(c => c.Id == id).Turns.Single().Answer != "继续阅读" ||
            tabs.Owner(Path.Combine(moved, "笔记.md")) == null || tabs.Owner(key) == null || tabs.Owner(note) != null ||
            File.ReadAllText(index) != indexText)
            throw new Exception("Renamed directory lost history, drafts or workspace paths");
        var copy = Directory.CreateDirectory(Path.Combine(output, "copy")).FullName;
        Directory.CreateDirectory(Path.Combine(copy, ".texeed"));
        File.Copy(index, Path.Combine(copy, ".texeed", "workspace.json"));
        var copyTex = Path.Combine(copy, Path.GetFileName(tex));
        File.Copy(movedTex, copyTex);
        await CallAsync(window, "OpenSeparateProjectAsync", copyTex);
        if (((AiWorkspaceStore)Field(window, "_aiStore")!).Book.Conversations.Any(c => c.Id == id))
            throw new Exception("Copied project reused private conversation history");
        await CallAsync(window, "OpenSeparateProjectAsync", Path.Combine(moved, "笔记.md"));
        await Settle();
        if (((AiWorkspaceStore)Field(window, "_aiStore")!).Book.Conversations.Single(c => c.Id == id).Draft != "未发送" ||
            tabs.Owner(movedTex) == null || tabs.Owner(key) == null)
            throw new Exception("Markdown entry lost renamed directory state");
        Console.WriteLine("PASS: renamed directory, TeX and Markdown reentry, copied index isolation, stale writer rejection");
    }
}
