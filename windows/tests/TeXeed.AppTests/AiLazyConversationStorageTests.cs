using System.Diagnostics;
using System.IO;
using System.Security.Cryptography;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Threading;
using TeXeed.App;
using TeXeed.App.AI;
using TeXeed.App.Controls;
using TeXeed.App.Services;
using TeXeed.Core;

internal static partial class Program
{
    private sealed record ReaderAnchor(string Turn, double Y, int Paragraph, int Character, double TextX, double TextY, double Width, double Height);

    private static ReaderAnchor StorageAnchor(AiPanel panel)
    {
        var reader = (ScrollViewer)panel.FindName("MessagesScroll");
        var views = (Dictionary<string,AiTurnView>)Field(panel, "_turnViews")!;
        var view = views.Values.Where(v => v.IsVisible).Select(v => (v, top:v.TranslatePoint(new Point(),reader).Y))
            .Where(x => x.top < reader.ViewportHeight && x.top+x.v.ActualHeight > 0).OrderBy(x => x.top).First();
        var answer = view.v.Answers.First(box => box.IsVisible && box.ActualHeight > 0 &&
            box.TranslatePoint(new Point(0,box.ActualHeight), reader).Y > 0);
        var y = Math.Clamp(answer.TranslatePoint(new Point(0,answer.ActualHeight), reader).Y - 6, 8, reader.ViewportHeight / 3);
        var point = reader.TranslatePoint(new Point(reader.ViewportWidth / 2, y), answer);
        var text = answer.GetPositionFromPoint(point, true) ?? throw new Exception("Missing visible text");
        var paragraph = text.Paragraph ?? throw new Exception("Missing visible paragraph");
        var position = paragraph.ContentStart.GetOffsetToPosition(text);
        var glyph = answer.TranslatePoint(text.GetCharacterRect(System.Windows.Documents.LogicalDirection.Forward).TopLeft, reader);
        return new(view.v.Turn.Id, view.top, answer.Document.ContentStart.GetOffsetToPosition(paragraph.ContentStart), position,
            glyph.X, glyph.Y, reader.ViewportWidth, reader.ViewportHeight);
    }

    private static bool ReaderMatches(ReaderAnchor before, ReaderAnchor after) =>
        before.Turn == after.Turn && Math.Abs(before.Y - after.Y) <= 2 &&
        before.Paragraph == after.Paragraph && before.Character == after.Character &&
        Math.Abs(before.TextX - after.TextX) <= 2 && Math.Abs(before.TextY - after.TextY) <= 2;

    private static void CheckRestoredReader(AiPanel panel, string id, ReaderAnchor before, bool expectReflow = false)
    {
        if (panel.Conversation.Draft != "未发草稿" + id[^1])
            throw new Exception("Draft lost on reopen: " + id);
        var reader = (ScrollViewer)panel.FindName("MessagesScroll");
        if (expectReflow && Math.Abs(reader.ViewportWidth - before.Width) < 20)
            throw new Exception("Fixture did not reflow: " + id);
        if (Math.Abs(reader.ViewportWidth - before.Width) <= .1 && Math.Abs(reader.ViewportHeight - before.Height) <= .1)
        {
            var after = StorageAnchor(panel);
            Console.WriteLine($"{id}: {before} -> {after}");
            if (!ReaderMatches(before, after)) throw new Exception("Reading anchor moved on reopen: " + id);
            return;
        }
        // The old character need no longer be under the same horizontal hit-test point.
        var view = ((Dictionary<string,AiTurnView>)Field(panel, "_turnViews")!)[before.Turn];
        var answer = view.Answers.Single();
        var text = answer.Document.ContentStart.GetPositionAtOffset(before.Paragraph + before.Character)!;
        var glyph = answer.TranslatePoint(text.GetCharacterRect(System.Windows.Documents.LogicalDirection.Forward).TopLeft, reader);
        Console.WriteLine($"{id} after resize: {before} -> width {reader.ViewportWidth:F2} X {glyph.X:F2} Y {glyph.Y:F2}");
        if (!answer.IsVisible || !double.IsFinite(glyph.Y) || Math.Abs(glyph.Y - before.TextY) > 2)
            throw new Exception("Reflow displaced the saved character on reopen: " + id);
    }

    private static async Task VerifyStorageInFreshWindow(MainWindow window, string output)
    {
        var project = Path.Combine(output, "five", "main.md");
        await CallAsync(window, "OpenAsync", project);
        await Task.Delay(1000);
        await window.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
        var expected = System.Text.Json.JsonSerializer.Deserialize<Dictionary<string, ReaderAnchor>>(File.ReadAllText(Path.Combine(output, "anchors.json")))!;
        var panels = (Dictionary<string,AiPanel>)Field(window, "_aiPanels")!;
        Capture(window, Path.Combine(output, "fresh-process.png"));
        foreach (var (id, before) in expected) CheckRestoredReader(panels[id], id, before);
        Console.WriteLine("PASS: a fresh application process restored both visible characters and their screen coordinates");
    }

    private static async Task CheckLazyConversationStorageAsync(MainWindow window, string output)
    {
        var project = Path.Combine(Directory.CreateDirectory(Path.Combine(output,"five")).FullName, "main.md");
        var other = Path.Combine(Directory.CreateDirectory(Path.Combine(output,"other")).FullName, "main.md");
        File.WriteAllText(project, "# Multi-conversation test"); File.WriteAllText(other, "# Other project");
        var book = new AiNotebook();
        for (var k = 1; k <= 5; k++)
        {
            var c = book.NewConversation();
            c.Id = "chat-" + k; c.Title = "会话" + k; c.Draft = "未发草稿" + k;
            for (var i = 1; i <= 100; i++)
            {
                var para = ($"会话{k}第{i}轮。" + string.Concat(Enumerable.Repeat("逐段核对推导和阅读位置。", 20)))[..200];
                var body = string.Join("\n\n", Enumerable.Repeat(para, 5));
                c.Turns.Add(new AiTurn($"第{i}问", body) { Id = $"{k}-{i}", Segments = [new() { Id = $"seg-{i}", Kind = "final", Text = body }] });
            }
        }
        // Opening a citation must not read its closed source to decide whether to show a revision badge.
        var source = book.Conversations[4].Turns[0];
        var segment = source.Segments[0].Id;
        var oldText = "旧句原文" + source.Answer[4..];
        AiTurnRevision Revision(string id, string text) => new(id, "user", DateTimeOffset.UtcNow,
            [new("row", segment, text, 0, false, [])]) { Sources = new() { [segment] = text } };
        book.Conversations[4].Turns[0] = source with { RevisionHistory = [Revision("original",oldText), Revision("edited",source.Answer)] };
        var entry = AiSessionExcerptReferences.Create("chat-5", new(source.Id, segment, 0, 4, "旧句原文", AiStorage.Hash(oldText))
            { CapturedRevisionId = "original" }, null, null);
        var first = book.Conversations[0].Turns[0];
        book.Conversations[0].Turns[0] = first with { Prompt = first.Question, SentAnnotations = [entry] };
        book.ActiveConversationId = "chat-5";
        AiStorage.Save(AiStorage.DirectoryKey(project), book);
        // A large write can spill SQLite's page cache before the first comparison
        // of a new quotation. Its source must remain closed throughout the save.
        var spillKey = AiStorage.DirectoryKey(Path.Combine(Directory.CreateDirectory(Path.Combine(output, "spill")).FullName, "main.md"));
        var spillBook = new AiNotebook();
        var closed = book.Conversations[4].Snapshot();
        spillBook.Conversations.Add(closed);
        var writer = spillBook.NewConversation();
        AiStorage.Save(spillKey, spillBook);
        var lazy = AiStorage.Load(spillKey, lazy: true);
        var unloaded = lazy.Conversations.Single(c => c.Id == closed.Id);
        var large = new AiTurn("large", new string('a', 4 * 1024 * 1024)) { SentAnnotations = [entry] };
        lazy.Conversations.Single(c => c.Id == writer.Id).Turns.Add(large);
        AiStorage.Save(spillKey, lazy);
        if (unloaded.DeferredBody is null || !AiStorage.HasChangedQuotation(spillKey, writer.Id, large.Id, entry.Id) ||
            AiStorage.Load(spillKey, lazy: true).Conversations.Single(c => c.Id == writer.Id).Turns.Single().Answer != large.Answer)
            throw new Exception("Large save lost its answer, opened a closed source or missed the revision badge");
        Console.WriteLine("PASS: large write and closed-source quotation comparison in one transaction");
        // Compare both persisted formats on the identical five-conversation fixture, with warm filesystem caches.
        var legacyProject = Path.Combine(output, "legacy-perf.md");
        File.WriteAllText(AiStorage.LegacyPath(legacyProject), System.Text.Json.JsonSerializer.Serialize(book));
        foreach (var (label, path, count) in new[] { ("旧格式",legacyProject,0), ("新目录",project,0), ("打开两个",project,2) })
        {
            var times = new List<double>();
            var bytes = new List<long>();
            for (var sample=0; sample<6; sample++)
            {
                var allocated = GC.GetAllocatedBytesForCurrentThread();
                var stamp = Stopwatch.GetTimestamp();
                var read = AiStorage.Load(path == project ? AiStorage.DirectoryKey(path) : path, lazy:true);
                foreach (var c in read.Conversations.Take(count)) c.Materialize();
                if (sample==0) continue;
                times.Add(Stopwatch.GetElapsedTime(stamp).TotalMilliseconds);
                bytes.Add(GC.GetAllocatedBytesForCurrentThread()-allocated);
            }
            Console.WriteLine(System.Text.Json.JsonSerializer.Serialize(new { label, times, bytes }));
            Console.WriteLine($"Storage read {label}: median {times.Order().ElementAt(2):F2} ms, {bytes.Order().ElementAt(2):N0} managed bytes");
        }
        if (!AiStorage.HasChangedQuotation(AiStorage.DirectoryKey(project),"chat-1",first.Id,entry.Id))
            throw new Exception("Missing revision badge for a closed source");
        var database = AiStorage.NotebookPath(AiStorage.DirectoryKey(project));
        // Deliberately fail SQL evaluation of off-limits bodies, even if their result would be discarded.
        void Allow(params string[] ids)
        {
            using var db = new AiNotebookDatabase(database, true);
            db.Execute("DELETE FROM allowed");
            foreach (var id in ids) db.Execute("INSERT INTO allowed VALUES(?)", id);
        }
        using (var db = new AiNotebookDatabase(database, true))
        {
            db.Execute("ALTER TABLE transcripts RENAME TO stored");
            db.Execute("CREATE TABLE allowed(id TEXT PRIMARY KEY)");
            db.Execute("CREATE VIEW transcripts AS SELECT id,digest,CASE WHEN id IN (SELECT id FROM allowed) THEN body ELSE abs(-9223372036854775808) END AS body FROM stored");
            db.Execute("CREATE TRIGGER allowDelete INSTEAD OF DELETE ON transcripts BEGIN DELETE FROM stored WHERE id=OLD.id; END");
            db.Execute("CREATE TRIGGER allowWrite INSTEAD OF INSERT ON transcripts BEGIN INSERT OR REPLACE INTO stored VALUES(NEW.id,NEW.digest,NEW.body); END");
            try { db.Read("SELECT body FROM transcripts LIMIT 1"); throw new Exception("Inactive body read guard failed"); }
            catch (IOException ex) when (ex.Message.Contains("overflow")) { }
        }
        Task Idle() => window.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle).Task;
        AiWorkspaceStore Store() => (AiWorkspaceStore)Field(window, "_aiStore")!;
        void Loaded(params string[] expected)
        {
            var actual = Store().Book.Conversations.Where(c => c.DeferredBody == null).Select(c => c.Id).Order().ToArray();
            if (!actual.SequenceEqual(expected.Order())) throw new Exception("Loaded transcripts: " + string.Join(",", actual));
        }
        await CallAsync(window, "OpenAsync", project);
        await Idle(); Loaded();
        Console.WriteLine("PASS: source-only project opened while all five transcripts were forbidden");
        await CallAsync(window, "OpenAsync", other);
        var left = TabWorkspace.AiConversationKey("chat-1"); var right = TabWorkspace.AiConversationKey("chat-3");
        ProjectReadingStore.Save(project, new ProjectReadingState { LeftTabs = [project, left], LeftActive = left, RightTabs = [right], RightActive = right });
        Allow("chat-1", "chat-3");
        var start = Stopwatch.GetTimestamp();
        await CallAsync(window, "OpenAsync", project); await Idle();
        var elapsed = Stopwatch.GetElapsedTime(start).TotalMilliseconds;
        Loaded("chat-1", "chat-3");
        AiPanel Panel(string id) => ((Dictionary<string,AiPanel>)Field(window, "_aiPanels")!)[id];
        ScrollViewer Reader(string id) => (ScrollViewer)Panel(id).FindName("MessagesScroll");
        async Task Scroll(string id, int distance)
        {
            var reader = Reader(id);
            for (var i=0;i<distance;i++)
            {
                reader.RaiseEvent(new MouseWheelEventArgs(Mouse.PrimaryDevice, Environment.TickCount,-360) { RoutedEvent=Mouse.PreviewMouseWheelEvent });
                await Idle();
            }
        }
        await Task.Delay(1050); await Idle();
        if (Environment.GetCommandLineArgs().Contains("--match-reader-viewport"))
        {
            // Compare with the 0.6.42 reader even when the composer occupies a different height.
            var narrow = Environment.GetCommandLineArgs().Contains("--narrow-reader");
            var (width, height) = narrow ? (429d, 513.08) : (549d, 639.08);
            var leftReader = Reader("chat-1");
            window.Height += height - leftReader.ViewportHeight;
            await Idle();
            if (Math.Abs(leftReader.ViewportHeight - height) > .1 || Math.Abs(leftReader.ViewportWidth - width) > .1)
                throw new Exception("This display cannot reproduce the 0.6.42 reading viewport");
            Console.WriteLine($"Matched reader {width} x {height} in window {window.Width} x {window.Height}");
        }
        string Fingerprint() => Convert.ToHexString(SHA256.HashData(File.ReadAllBytes(database)));
        var original = Fingerprint(); var modified = File.GetLastWriteTimeUtc(database);
        await Scroll("chat-1",115); await Scroll("chat-3",206);
        await Task.Delay(1100); await Idle();
        var a = StorageAnchor(Panel("chat-1")); var b = StorageAnchor(Panel("chat-3"));
        foreach (var id in new[] {"chat-1","chat-3"})
            if (!File.Exists(AiStorage.PositionPath(AiStorage.DirectoryKey(project),id))) throw new Exception("Missing saved position for " + id);
        if (original != Fingerprint() || modified != File.GetLastWriteTimeUtc(database)) throw new Exception("Scrolling wrote the conversation database");
        Console.WriteLine($"PASS: 321 wheel events, separate positions, unchanged database hash and modification time. Before reopen: {a}, {b}. Open {elapsed:F1} ms");
        Capture(window, Path.Combine(output, "before-switch.png"));
        await CallAsync(window, "OpenAsync", other);
        var positions = new[] { "chat-1", "chat-3" }.Select(id => AiStorage.PositionPath(AiStorage.DirectoryKey(project), id))
            .ToDictionary(path => path, File.ReadAllBytes);
        var state = ProjectReadingStore.Load(project)!;
        if (Environment.GetCommandLineArgs().Contains("--measure-reading-restore"))
        {
            var samples = new List<object>();
            var matched = 0;
            for (var i = -2; i < 7; i++)
            {
                foreach (var (path, data) in positions) File.WriteAllBytes(path, data);
                await Idle();
                var allocated = GC.GetAllocatedBytesForCurrentThread();
                var stamp = Stopwatch.GetTimestamp();
                await CallAsync(window, "OpenAsync", project);
                await Idle();
                var ms = Stopwatch.GetElapsedTime(stamp).TotalMilliseconds;
                var bytes = GC.GetAllocatedBytesForCurrentThread() - allocated;
                Loaded("chat-1","chat-3");
                if (Field(Panel("chat-1"), "_restoringReading") is true || Field(Panel("chat-3"), "_restoringReading") is true)
                    throw new Exception("The restore benchmark missed queued positioning work");
                var controls = Descendants<Control>(window).Count(c => c.IsVisible && VisibleBounds(c, window) is { Width: > 0, Height: > 0 });
                var restored = ReaderMatches(a, StorageAnchor(Panel("chat-1"))) && ReaderMatches(b, StorageAnchor(Panel("chat-3")));
                await Scroll("chat-1", 1);
                allocated = GC.GetAllocatedBytesForCurrentThread();
                stamp = Stopwatch.GetTimestamp();
                await CallAsync(Panel("chat-1"), "FlushPositionAsync");
                await Idle();
                var saveMs = Stopwatch.GetElapsedTime(stamp).TotalMilliseconds;
                var saveBytes = GC.GetAllocatedBytesForCurrentThread() - allocated;
                if (i >= 0)
                {
                    samples.Add(new { ms, bytes, controls, restored, saveMs, saveBytes });
                    if (restored) matched++;
                }
                await CallAsync(window, "OpenAsync", other);
            }
            var measurements = System.Text.Json.JsonSerializer.Serialize(new { a, b, matched, samples });
            File.WriteAllText(Path.Combine(output, "restore.json"), measurements);
            Console.WriteLine(measurements);
            if (matched != samples.Count) throw new Exception("Reopen benchmark failed to restore both readers");
            return;
        }
        File.WriteAllText(Path.Combine(output, "anchors.json"), System.Text.Json.JsonSerializer.Serialize(new Dictionary<string, ReaderAnchor> { ["chat-1"]=a, ["chat-3"]=b }));
        var launch = new ProcessStartInfo(Environment.ProcessPath!) { UseShellExecute=false, CreateNoWindow=true };
        launch.ArgumentList.Add("--ai-storage-reopen"); launch.ArgumentList.Add("--output"); launch.ArgumentList.Add(output);
        if (Environment.GetCommandLineArgs().Contains("--narrow-reader")) launch.ArgumentList.Add("--narrow-reader");
        using (var child = Process.Start(launch)!)
        {
            await child.WaitForExitAsync().WaitAsync(TimeSpan.FromMinutes(2));
            Console.Write(File.ReadAllText(Path.Combine(output, "fresh.log")));
            if (child.ExitCode != 0) throw new Exception("New-process restore failed");
        }
        await CallAsync(window, "OpenAsync", project); await Task.Delay(1000); await Idle();
        Loaded("chat-1", "chat-3");
        Capture(window, Path.Combine(output, "restored-readers.png"));
        foreach (var (id, before) in new[]{("chat-1",a),("chat-3",b)}) CheckRestoredReader(Panel(id), id, before);
        async Task ResizeAndReopen(double targetWidth, string screenshot)
        {
            await CallAsync(window, "OpenAsync", other);
            foreach (var (path, data) in positions) File.WriteAllBytes(path, data);
            ProjectReadingStore.Save(project, state with { WindowWidth = targetWidth });
            await CallAsync(window, "OpenAsync", project); await Task.Delay(1000); await Idle();
            Loaded("chat-1", "chat-3");
            Capture(window, Path.Combine(output, screenshot));
            foreach (var (id, before) in new[]{("chat-1",a),("chat-3",b)}) CheckRestoredReader(Panel(id), id, before, expectReflow: true);
        }
        await ResizeAndReopen(state.WindowWidth - 160, "narrower-readers.png");
        if (state.WindowWidth + 160 <= SystemParameters.VirtualScreenWidth)
            await ResizeAndReopen(state.WindowWidth + 160, "wider-readers.png");
        await CallAsync(window, "OpenAsync", other);
        ProjectReadingStore.Save(project, state);
        foreach (var (path, data) in positions)
        {
            var old = System.Text.Json.Nodes.JsonNode.Parse(data)!.AsObject();
            if (!old.Remove("Text")) throw new Exception("Missing text position: " + path);
            File.WriteAllText(path, old.ToJsonString());
        }
        await CallAsync(window, "OpenAsync", project); await Task.Delay(1000); await Idle();
        Loaded("chat-1", "chat-3");
        foreach (var (id, before) in new[]{("chat-1",a),("chat-3",b)}) CheckRestoredReader(Panel(id), id, before);
        Console.WriteLine("PASS: resized readers retained the original text Y and legacy position files reopened at their original width");
        Allow("chat-1","chat-2","chat-3");
        await CallAsync(window,"OpenAiConversationAsync","chat-2"); await Idle();
        Loaded("chat-1","chat-2","chat-3");
        Console.WriteLine("PASS: selective open, restored both reading anchors and drafts; opening another tab loads only its transcript.");
    }
}
