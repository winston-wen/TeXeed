using System.IO;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Controls;
using TeXeed.App;
using TeXeed.App.AI;
using TeXeed.App.Controls;
using TeXeed.App.Services;
using TeXeed.Core;

internal static partial class Program
{
    private static async Task CheckWorkspaceSafetyAsync(MainWindow window, string output)
    {
        static void Require(bool ok, string message)
        {
            if (!ok) throw new InvalidOperationException(message);
        }
        var root = Directory.CreateDirectory(Path.Combine(output, "exercise")).FullName;
        var tex = Path.Combine(root, "main.tex");
        var md = Path.Combine(root, "notes.md");
        const string original = "\\documentclass{article}\n\\begin{document}A\\end{document}\n";
        File.WriteAllText(tex, original);
        File.WriteAllText(md, "# Notes\n");

        ProjectReadingStore.Load(tex, out var first);
        ProjectReadingStore.Load(md, out var second);
        Require(first.Save(tex, new() { Sidebar = "outline" }), "First layout");
        var staleState = new ProjectReadingState { Sidebar = "files" };
        Require(!second.Save(md, staleState) && !second.Save(md, staleState), "Stale layout accepted");
        Require(ProjectReadingStore.Load(md)?.Sidebar == "outline", "Stale writer won");
        var copies = Path.Combine(output, "profile", "reading-history", "conflicts");
        Require(Directory.GetFiles(copies, "*.json", SearchOption.AllDirectories).Length == 1, "Conflict layout dedup");
        Require(first.Save(tex, new() { Sidebar = "files" }), "Current layout update");

        var source = await AiWorkspaceStore.LoadDirectoryAsync(tex);
        source.Book.Active.Turns.Add(new AiTurn("第一问", "保留本轮"));
        source.Book.Draft = "底稿";
        await source.SaveAsync();
        var stale = await AiWorkspaceStore.LoadDirectoryAsync(md);
        var conflict = await AiWorkspaceStore.LoadDirectoryAsync(tex);
        await stale.Book.Active.PrepareBodyAsync();
        stale.Book.Draft = "旧窗口新草稿";
        var pending = new AiEntry { Question = "继续看", Files = [new("a.txt", "text/plain", "YQ==")],
            Sources = [new("main.tex", 1, 1, 0, "A", "hash")] };
        stale.Book.Entries.Add(pending);
        source.Book.Draft = "最新草稿";
        await source.SaveAsync();
        try { await stale.SaveAsync(); throw new Exception("Stale autosave overwrote latest data"); }
        catch (AiRevisionConflict) { }
        Require(await stale.RecoverDraftsAsync() == 1 && await stale.RecoverDraftsAsync() == 0, "Draft recovery");
        var restored = AiStorage.Load(source.Project);
        var clone = restored.Conversations.Single(c => c.Title.StartsWith("草稿副本"));
        Require(restored.Draft == "最新草稿" && restored.Active.Turns.Single().Answer == "保留本轮" &&
            clone.Draft == "旧窗口新草稿" && clone.Id != restored.Active.Id && clone.Permission == AiPermission.ReadOnly &&
            clone.Turns.Count == 0 && clone.InheritedTurns.Count == 0 && clone.ParentConversationId is null &&
            clone.ShellApprovals.Count == 0 && AiFollowUpQueue.Load(clone).Items.Count == 0, "Draft identity or permissions");
        var item = clone.Entries.Single();
        Require(item.Id != pending.Id && !item.ReferenceSelected && !item.AttachmentSelected &&
            item.Question == pending.Question && item.Files.Count == 1 && item.Sources.Single().Text == "A", "Draft material");
        conflict.Book.Active.Turns.Add(new AiTurn("第二问", "冲突"));
        try { await conflict.RecoverDraftsAsync(); throw new Exception("Transcript conflict discarded"); }
        catch (AiRevisionConflict) { }
        Require(conflict.Book.Active.Turns.Count == 2, "Unsaved conflict was lost");
        Console.WriteLine("PASS layouts, concurrent drafts, attachment, annotation, permissions, transcript conflict");

        foreach (var (status, code, hint) in new[] { (401, "invalid_token", "登录"), (403, "", "权限"),
            (429, "insufficient_quota", "额度"), (400, "context_length_exceeded", "上下文") })
        {
            var exception = AiFailure.FromEvent(new JsonObject { ["error"] = new JsonObject
                { ["code"] = code, ["message"] = "PRIVATE_MARKER" } }, status);
            var notice = AiFailureNotice.Record(exception);
            Require(notice.Text.Contains(hint) && notice.Details.Length > 0 &&
                !JsonSerializer.Serialize(notice).Contains("PRIVATE_MARKER"), "Failure redaction");
        }
        var mixed = Directory.CreateDirectory(Path.Combine(output, "notes-first")).FullName;
        var mixedTex = Path.Combine(mixed, "main.tex");
        var mixedMd = Path.Combine(mixed, "notes.md");
        File.WriteAllText(mixedTex, original);
        File.WriteAllText(mixedMd, "# Notes");
        await CallAsync(window, "OpenAsync", mixedMd);
        await CallAsync(window, "OpenExplorerFileAsync", mixedTex);
        var mixedTabs = (TabWorkspace)Field(window, "_workspaceTabs")!;
        Eye(window, mixedTex, mixedTex, false).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        await WaitUntilAsync(() => mixedTabs.FocusedTab == TabWorkspace.PreviewKey &&
            !(bool)Field(window, "_transitioning")!, "TeX entry in Markdown workspace did not open");
        Require(mixedTabs.Owner(mixedMd) is not null, "Project switch lost notes");
        await CallAsync(window, "OpenAsync", tex);
        Invoke(window, "ActivateFile", tex);
        var tabs = (TabWorkspace)Field(window, "_workspaceTabs")!;
        Invoke(window, "CloseTabs", TabWorkspace.PreviewKey, TabCloseScope.This);
        await WaitUntilAsync(() => tabs.Owner(TabWorkspace.PreviewKey) is null, "Close last preview");
        await CallAsync(window, "SwitchProjectAsync", tex, false);
        Require(tabs.Owner(TabWorkspace.PreviewKey) is null, "Closed preview reopened on its own");
        Invoke(window, "ActivateFile", tex);
        var editor = Descendants<LatexEditor>(window).First(e => e.CurrentFilePath == tex && e.IsVisible);
        foreach (var open in new[]{false,true})
        {
            var menu = editor.ContextMenu ?? throw new Exception("Missing menu");
            menu.PlacementTarget = editor;
            menu.Placement = System.Windows.Controls.Primitives.PlacementMode.Center;
            menu.IsOpen = true;
            await Task.Delay(250);
            var action = menu.Items.OfType<MenuItem>().Single(m => Equals(m.Header, open ? "显示已打开的预览" : "打开预览"));
            Console.WriteLine($"Preview open={open} visible={action.IsVisible} enabled={action.IsEnabled} editor={editor.CurrentFilePath} target={action.ToolTip}");
            Require(action.IsVisible && action.IsEnabled && Equals(action.ToolTip, tex), "Preview item");
            CaptureOutline(menu, Path.Combine(output, open ? "reveal.png" : "open.png"));
            menu.IsOpen = false;
            action.RaiseEvent(new RoutedEventArgs(MenuItem.ClickEvent));
            await WaitUntilAsync(() => tabs.FocusedTab == TabWorkspace.PreviewKey &&
                !(bool)Field(window, "_switchingEntryPreview")!, "Preview activation");
            Invoke(window, "ActivateFile", tex);
        }
        editor.Document.Insert(0, "% Draft\n");
        var previous = root + "-previous";
        Directory.Move(root, previous);
        Directory.CreateDirectory(root);
        File.WriteAllText(tex, original);
        try
        {
            try { await CallAsync(window, "SaveAsync", false, false); throw new Exception("Root replacement accepted"); }
            catch (IOException ex) when (ex.Message.Contains("目录已被替换")) { }
            try { await window.CreateAiToolRunner()("list_files", "{}", default); throw new Exception("AI read replaced root"); }
            catch (IOException ex) when (ex.Message.Contains("目录已被替换")) { }
            Require(File.ReadAllText(tex) == original && editor.Text.StartsWith("% Draft"), "Replacement or draft mutated");
        }
        finally
        {
            Directory.Move(root, root + "-replacement");
            Directory.Move(previous, root);
        }
        await CallAsync(window, "SaveAsync", false, false);
        Require(File.ReadAllText(tex).StartsWith("% Draft"), "Save after root restored");
        Console.WriteLine("PASS failure notices, preview after close and reload, directory replacement, recovery");

        // Use actual open panels and the regular closing path as well as the store checks.
        var secondWindow = new MainWindow { ShowActivated = false, Width = 950, Height = 640 };
        secondWindow.Show();
        await CallAsync(window, "OpenAiConversationAsync", restored.Active.Id);
        await CallAsync(secondWindow, "OpenAsync", md);
        await CallAsync(secondWindow, "OpenAiConversationAsync", restored.Active.Id);
        var a = (AiPanel)Field(window, "_aiPanel")!;
        var b = (AiPanel)Field(secondWindow, "_aiPanel")!;
        ((TextBox)b.FindName("Composer")).Text = "保留另一个窗口的草稿";
        await b.SaveAsync();
        ((TextBox)a.FindName("Composer")).Text = "关闭窗口时恢复这份草稿";
        await a.StopAndSaveAsync();
        var saved = AiStorage.Load(source.Project);
        Require(saved.Conversations.Single(c => c.Id == restored.Active.Id).Draft == "保留另一个窗口的草稿" &&
            saved.Conversations.Single(c => c.Draft == "关闭窗口时恢复这份草稿").Permission == AiPermission.ReadOnly,
            "Two real panels lost a draft");
        await CloseAndObserveAsync(secondWindow, "concurrent draft");
        Console.WriteLine("PASS two WPF windows preserved both drafts");
    }
}
