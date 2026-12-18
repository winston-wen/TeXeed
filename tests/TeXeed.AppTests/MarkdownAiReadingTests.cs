using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Controls.Primitives;
using TeXeed.App;
using TeXeed.App.AI;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static async Task CheckMarkdownAiReadingAsync(MainWindow window, string output)
    {
        var folder = Directory.CreateDirectory(Path.Combine(output, "ai-reading", Guid.NewGuid().ToString("N"))).FullName;
        var path = Path.Combine(folder, "reading.md");
        var text = "# 阅读\n\n~~~js\nconst value = 1;\n~~~\n\n| 姓名 | 数量 |\n|---|---|\n| 纸 | 2 |\n\n" +
            string.Concat(Enumerable.Range(1, 140).Select(i => $"第 {i} 段正文，阅读期间保持原有颜色。\n\n"));
        File.WriteAllText(path, text);
        var editor = await OpenMarkdownFixtureAsync(window, path, text);
        var view = editor.TextArea.TextView;
        var toggle = new[] { "LeftMarkdownMode", "RightMarkdownMode" }
            .Select(n => (Button)window.FindName(n)).Single(b => b.IsVisible);
        var runner = window.CreateAiToolRunner(AiPermission.FullAccess);
        static string Shell(string command) => JsonSerializer.Serialize(new { command, working_directory = "", timeout_seconds = 30 });
        var ink = editor.Foreground;
        var code = Descendants<MarkdownCodeEditor>(editor).Single();
        var table = Descendants<MarkdownTableEditor>(editor).Single();
        var finish = Path.Combine(folder, "continue.test");
        var task = runner("shell", Shell("while (!(Test-Path -LiteralPath './continue.test')) { Start-Sleep -Milliseconds 30 }; " +
            "[IO.File]::AppendAllText((Join-Path (Get-Location) 'reading.md'), 'Appended by fixture')"), CancellationToken.None);
        double reached = 0;
        try
        {
            await SettleMarkdownAsync(window, editor);
            if (task.IsCompleted || !editor.IsEnabled || !editor.IsReadOnly || !code.Body.IsReadOnly || table.IsHitTestVisible ||
                !Equals(toggle.Content, "只读预览") || toggle.IsEnabled || ink != editor.Foreground || editor.Opacity != 1)
                throw new Exception($"Reading lock: {editor.IsEnabled}/{editor.IsReadOnly}, {toggle.Content}, {code.Body.IsReadOnly}, {table.IsHitTestVisible}, done={task.IsCompleted}");
            Capture(window, Path.Combine(output, "markdown-ai-reading.png"));
            editor.TextArea.PerformTextInput("不可写");
            code.Body.TextArea.PerformTextInput("不可写");
            RevisionShortcut(window, editor.TextArea, Key.Oem2);
            if (editor.Text != text || code.Body.Text.Contains("不可写") || editor.IsMarkdownSourceMode)
                throw new Exception("Read-only Markdown accepted an edit or mode switch");
            var before = view.VerticalOffset;
            view.RaiseEvent(new MouseWheelEventArgs(Mouse.PrimaryDevice, Environment.TickCount, -120)
                { RoutedEvent = Mouse.PreviewMouseWheelEvent });
            await SettleMarkdownAsync(window, editor);
            if (view.VerticalOffset <= before) throw new Exception("AI command disabled the wheel");
            var owner = ((System.Windows.Controls.Primitives.IScrollInfo)view).ScrollOwner!;
            var bar = Descendants<System.Windows.Controls.Primitives.ScrollBar>(owner)
                .First(b => b.Orientation == Orientation.Vertical && b.IsVisible);
            if (!bar.IsEnabled || !bar.IsHitTestVisible) throw new Exception("AI command disabled scrollbar");
            var thumb = Descendants<Thumb>(bar).Single();
            var prior = view.VerticalOffset;
            thumb.RaiseEvent(new DragStartedEventArgs(0, 0) { RoutedEvent = Thumb.DragStartedEvent });
            thumb.RaiseEvent(new DragDeltaEventArgs(0, 30) { RoutedEvent = Thumb.DragDeltaEvent });
            thumb.RaiseEvent(new DragCompletedEventArgs(0, 30, false) { RoutedEvent = Thumb.DragCompletedEvent });
            await SettleMarkdownAsync(window, editor);
            if (view.VerticalOffset <= prior + 1) throw new Exception("Read-only scrollbar thumb failed to move");
            owner.ScrollToVerticalOffset(900);
            await SettleMarkdownAsync(window, editor);
            reached = view.VerticalOffset;
            if (reached < 800) throw new Exception("Read-only Markdown could not scroll");
        }
        finally { File.WriteAllText(finish, "ok"); }
        var result = await task;
        await SettleMarkdownAsync(window, editor);
        if (!editor.IsEnabled || editor.IsReadOnly || !Equals(toggle.Content, "切换到源码") ||
            !editor.Text.EndsWith("Appended by fixture", StringComparison.Ordinal) || Math.Abs(view.VerticalOffset - reached) > 1)
            throw new Exception($"AI reload: {result}, {editor.IsReadOnly}, {toggle.Content}, offset {reached} -> {view.VerticalOffset}");
        editor.CaretOffset = editor.Document.TextLength;
        editor.TextArea.PerformTextInput("草稿");
        await SettleMarkdownAsync(window, editor);
        var draft = editor.Text;
        if (!draft.EndsWith("草稿", StringComparison.Ordinal) || !ApplicationCommands.Undo.CanExecute(null, editor.TextArea))
            throw new Exception("Expected an undoable draft");
        using var cancel = new CancellationTokenSource();
        var interrupted = runner("shell", Shell("Start-Sleep -Seconds 10"), cancel.Token);
        await SettleMarkdownAsync(window, editor);
        if (!editor.IsReadOnly) throw new Exception("Second command failed to lock");
        if (ApplicationCommands.Undo.CanExecute(null, editor.TextArea)) throw new Exception("Undo enabled during AI write");
        ApplicationCommands.Undo.Execute(null, editor.TextArea);
        if (editor.Text != draft) throw new Exception("Undo modified locked Markdown");
        cancel.Cancel();
        try { await interrupted; } catch (OperationCanceledException) { }
        await SettleMarkdownAsync(window, editor);
        if (editor.IsReadOnly || !editor.IsEnabled || !toggle.IsEnabled) throw new Exception("Cancellation left Markdown locked");
        if (!ApplicationCommands.Undo.CanExecute(null, editor.TextArea)) throw new Exception("Undo stayed locked");
        ApplicationCommands.Undo.Execute(null, editor.TextArea);
        if (editor.Text != draft[..^2]) throw new Exception("Cancellation lost undo history");
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        if (Descendants<MarkdownCodeEditor>(editor).Single().Body.IsReadOnly ||
            !Descendants<MarkdownTableEditor>(editor).Single().IsHitTestVisible)
            throw new Exception("Cancellation left embedded editors locked");
        var file = "reading.md";
        await runner("read_source", JsonSerializer.Serialize(new { file, start_line = 1, line_count = 20 }), CancellationToken.None);
        var original = editor.Text;
        try
        {
            await runner("replace_source", JsonSerializer.Serialize(new
            {
                file, expected_sha256 = AiStorage.Hash(original), old_text = "Appended by fixture", new_text = "~~~tex\nexample"
            }), CancellationToken.None);
            throw new Exception("Unclosed Markdown fence accepted");
        }
        catch (InvalidOperationException ex) when (ex.Message.Contains("代码围栏未闭合")) { }
        if (editor.Text != original || editor.IsReadOnly) throw new Exception("Failed preflight changed or locked the draft");
        var gate = (SemaphoreSlim)Field(window, "_saveGate")!;
        await gate.WaitAsync();
        Task<string> replacement;
        try
        {
            replacement = runner("replace_source", JsonSerializer.Serialize(new
            {
                file, expected_sha256 = AiStorage.Hash(editor.Text), old_text = "Appended by fixture", new_text = "Revised"
            }), CancellationToken.None);
            await SettleMarkdownAsync(window, editor);
            if (replacement.IsCompleted) throw new Exception("Unexpected replacement result: " + await replacement);
            if (!editor.IsEnabled || !editor.IsReadOnly || !Equals(toggle.Content, "只读预览"))
                throw new Exception("Direct Markdown edit did not retain the reading view");
        }
        finally { gate.Release(); }
        var feedback = await replacement;
        if (!feedback.Contains("save_project") || feedback.Contains("编译")) throw new Exception(feedback);
        await SettleMarkdownAsync(window, editor);
        if (editor.IsReadOnly || !editor.Text.EndsWith("Revised", StringComparison.Ordinal))
            throw new Exception("Direct Markdown edit left a stale buffer or lock");
        await runner("save_project", "{}", CancellationToken.None);
        if (File.ReadAllText(path) != editor.Text) throw new Exception("AI edit did not persist");
        Task<string> Edit(AiToolRunner taskRunner, string expected, string from, string to) =>
            taskRunner("replace_source", JsonSerializer.Serialize(new { file, expected_sha256 = expected, old_text = from, new_text = to }), CancellationToken.None);
        await Edit(runner, AiStorage.Hash(original), "Revised", "Updated");
        await Edit(runner, "", "Updated", "Final draft");
        var other = window.CreateAiToolRunner(AiPermission.FullAccess);
        await other("read_source", JsonSerializer.Serialize(new { file, start_line = 1, line_count = 20 }), CancellationToken.None);
        await Edit(other, AiStorage.Hash(editor.Text), "Final draft", "Concurrent edit");
        try
        {
            await Edit(runner, "", "Concurrent edit", "Lost edit");
            throw new Exception("Another task inherited an AI write");
        }
        catch (InvalidOperationException ex) when (ex.Message.Contains("重新 read_source")) { }
        await other("save_project", "{}", CancellationToken.None);
        if (!File.ReadAllText(path).EndsWith("Concurrent edit", StringComparison.Ordinal)) throw new Exception("Concurrent edit was lost");
        Console.WriteLine("PASS: chained Markdown replacements survive save and stop on another task's edit.");
        Console.WriteLine($"PASS: AI shell, read-only Markdown, wheel, scrollbar, reload at {reached} DIP and cancellation.");
    }
}
