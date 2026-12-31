using System.Collections;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using TeXeed.App;
using TeXeed.App.AI;
using TeXeed.App.Controls;
using TeXeed.Core;

internal static partial class Program
{
    private const string DailyModel = "gpt-6-luna";

    private static void PrepareLunaConnection()
    {
        var settings = AiCredentials.Load();
        var profile = settings.ActiveProfile is { Kind: AiConnectionProfile.ChatGpt } active
            ? active : settings.Profiles.SingleOrDefault(p => p.Kind == AiConnectionProfile.ChatGpt && p.IsReady)
                ?? throw new InvalidOperationException("需要 WPF 中已有的 ChatGPT 连接。");
        using var connection = new AiConnection();
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(45));
        var account = connection.ReadyAccountAsync(profile, timeout.Token).GetAwaiter().GetResult();
        var access = account.AccessToken;
        var expires = account.ExpiresAt;
        if (expires <= DateTimeOffset.UtcNow.AddMinutes(8)) throw new Exception("连接有效期不足。");
        var id = profile.Id;
        AiCredentials.ReadOnlyConnection = () => new AiCredentials
        {
            ActiveProfileId = id, Model = DailyModel,
            Profiles = [new AiConnectionProfile { Id = id, Name = "ChatGPT", Kind = AiConnectionProfile.ChatGpt,
                Model = DailyModel, Account = new AiAccount { AccessToken = access, ExpiresAt = expires } }]
        };
    }

    private static async Task CheckLunaDailyAsync(MainWindow window, string output, bool externalEdit)
    {
        const BindingFlags flags = BindingFlags.Instance | BindingFlags.NonPublic;
        var folder = Directory.CreateDirectory(Path.Combine(output, "project")).FullName;
        var main = Path.Combine(folder, "main.tex");
        var note = Path.Combine(folder, "exercise.md");
        const string original = """
            \documentclass{article}
            \newcommand{\N}{20}
            \begin{document}
            \pagestyle{empty}
            \LARGE Sum from 1 to \N: \the\numexpr\N*(\N+1)/2\relax
            \end{document}
            """;
        var revised = original.Replace("{20}", "{30}");
        File.WriteAllText(main, original);
        File.WriteAllText(note, "# 练习\n");
        await CallAsync(window, "OpenAsync", main);
        await CallAsync(window, "BuildAsync");
        async Task VerifyPdf(string value)
        {
            var pdf = Field(window, "_pdfPath") as string ?? throw new Exception("Missing compiled PDF");
            using var process = Process.Start(new ProcessStartInfo("pdftotext")
            {
                UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, ArgumentList = { pdf, "-" }
            })!;
            var text = await process.StandardOutput.ReadToEndAsync();
            await process.WaitForExitAsync();
            if (process.ExitCode != 0 || !text.Contains(value)) throw new Exception("Wrong PDF for " + value);
            Console.WriteLine("PDF verified " + value);
        }
        await VerifyPdf("210");
        var panel = (AiPanel)Field(window, "_aiPanel")!;
        await CallAsync(window, "OpenAiConversationAsync", panel.ConversationId);
        var book = (AiNotebook)Field(panel, "_book")!;
        var chatId = book.Active.Id;
        book.Active.SelectedModelId = DailyModel;
        book.Active.SelectedReasoningEffort = "";
        book.Active.Permission = AiPermission.AskBeforeShell;
        Invoke(panel, "SyncPermission");
        var create = panel.CreateToolRunner!;
        const string addition = "\n% External edit 47\n";
        var externalWritten = false;
        var blocked = false;
        var tools = new List<string>();
        panel.CreateToolRunner = () =>
        {
            var runner = create();
            return async (name, arguments, token) =>
            {
                var tool = name.Split('.').Last();
                using var json = JsonDocument.Parse(arguments);
                string Arg(string key) => json.RootElement.TryGetProperty(key, out var v) ? v.GetString() ?? "" : "";
                var old = Arg("old_text");
                if (tool switch
                {
                    "read_source" => Arg("file") == "main.tex",
                    "replace_source" => Arg("file") == "main.tex" && old.Contains("20") &&
                        old.Replace("20", "30") == Arg("new_text"),
                    "compile_project" => Arg("entry_file") is "" or "main.tex",
                    "save_project" or "list_files" or "search_source" => true,
                    _ => false
                })
                {
                    Console.WriteLine("Luna " + tool);
                    tools.Add(tool);
                    try
                    {
                        var result = await runner(name, arguments, token);
                        if (externalEdit && !externalWritten && tool == "replace_source")
                        {
                            await File.AppendAllTextAsync(main, addition, token);
                            externalWritten = true;
                        }
                        return result;
                    }
                    catch (IOException ex) when (externalWritten && ex.Message.Contains("文件已被其他程序修改"))
                    {
                        blocked = true;
                        throw;
                    }
                }
                throw new UnauthorizedAccessException("仅允许读取、修改求和上限、保存和编译 main.tex。");
            };
        };
        var tabs = (TabWorkspace)Field(window, "_workspaceTabs")!;
        await CallAsync(window, "SelectWorkspaceTabAsync", tabs.Owner(TabWorkspace.PreviewKey)!.Value, TabWorkspace.PreviewKey);
        await Task.Delay(600);
        window.UpdateLayout();
        var preview = (PdfPreview)typeof(MainWindow).GetProperty("Preview", flags)!.GetValue(window)!;
        var first = ((IEnumerable)Field(preview, "_layouts")!).Cast<object>().First();
        var left = (double)first.GetType().GetProperty("Left")!.GetValue(first)!;
        var top = (double)first.GetType().GetProperty("Top")!.GetValue(first)!;
        var size = (Size)first.GetType().GetProperty("Size")!.GetValue(first)!;
        preview.SetAiMarking(true);
        typeof(PdfPreview).GetField("_aiStart", flags)!.SetValue(preview, new Point(left+3, top+3));
        Invoke(preview, "UpdateAiSelection", new Point(left+size.Width-3, top+size.Height-3));
        Capture(window, Path.Combine(output, "selection.png"));
        await preview.ConfirmAiSelectionAsync();
        await Task.Delay(250);
        var entry = book.Entries.Single(e => e.PdfBlocks.Count > 0);
        entry.Selected = true;
        var image = entry.PdfBlocks.First().ImageBase64;
        if (entry.PdfBlocks.Count != 1 || entry.PdfBlocks[0].Height < 16) throw new Exception("Clipped annotation");
        File.WriteAllBytes(Path.Combine(output, "annotation.png"), Convert.FromBase64String(image));
        await CallAsync(window, "OpenAiConversationAsync", chatId);
        var composer = (TextBox)panel.FindName("Composer");
        composer.Text = @"根据刚才 PDF 圈选的求和式，用 read_source 读 main.tex，用 replace_source 只把 \newcommand{\N}{20} 的 20 改为 30，随后必须用 compile_project 编译 main.tex。不要用 shell。简短回答原来的和与新和。";
        if (externalEdit) composer.Text += "如果文件已被外部修改，立即停止，不要重试，简短说明冲突。";
        await panel.SubmitAsync();
        await Task.Delay(400);
        Capture(window, Path.Combine(output, "answer.png"));
        var editor = (LatexEditor)typeof(MainWindow).GetProperty("Editor", flags)!.GetValue(window)!;
        if (externalEdit)
        {
            if (!blocked || !tools.Contains("read_source") || !tools.Contains("compile_project") ||
                File.ReadAllText(main) != original + addition || !editor.Text.Contains("{30}") ||
                book.Turns.Single() is not { IsIncomplete: false, Model: DailyModel })
                throw new Exception("External change was not protected");
            editor.Undo();
            await CallAsync(window, "ReloadExternalAsync");
            if (File.ReadAllText(main) != original + addition || !editor.Text.Contains("External edit 47"))
                throw new Exception("Undo lost external changes");
            await CloseAndObserveAsync(window, "External change");
            Console.WriteLine("PASS Luna edit, external change, blocked overwrite, Undo, reload");
            return;
        }
        if (book.Turns.LastOrDefault() is not { IsIncomplete: false, Model: DailyModel } turn ||
            !turn.Answer.Contains("465") || !turn.SentAnnotations.SelectMany(e => e.PdfBlocks).Any(b => b.ImageBase64 == image) ||
            !tools.Contains("read_source") || !tools.Contains("replace_source") || !tools.Contains("compile_project") ||
            File.ReadAllText(main).ReplaceLineEndings() != revised.ReplaceLineEndings())
            throw new Exception("Luna turn, snapshot or source mismatch. Turns: " + book.Turns.Count);
        panel.ToggleBookmarkUi();
        await Task.Delay(200);
        Capture(window, Path.Combine(output, "bookmarks.png"));
        panel.ToggleBookmarkUi();
        await VerifyPdf("465");
        foreach (var undo in new[]{true,false})
        {
            if (undo) editor.Undo(); else editor.Redo();
            await CallAsync(window, "BuildAsync");
            await VerifyPdf(undo ? "210" : "465");
        }
        composer.Text = "继续检查求和";
        await panel.SaveAsync();
        await CloseAndObserveAsync(window, "Luna daily");
        foreach (var path in new[] { note, main })
        {
            var reopened = new MainWindow { Width = 1440, Height = 900, ShowActivated = false };
            reopened.Show();
            await CallAsync(reopened, "OpenAsync", path);
            await CallAsync(reopened, "OpenAiConversationAsync", chatId);
            await Task.Delay(350);
            var restored = (AiNotebook)Field(Field(reopened, "_aiPanel")!, "_book")!;
            if (restored.Active.Id != chatId || restored.Draft != "继续检查求和" ||
                restored.Turns.Single().SentAnnotations.SelectMany(e => e.PdfBlocks).First().ImageBase64 != image ||
                File.ReadAllText(main).ReplaceLineEndings() != revised.ReplaceLineEndings())
                throw new Exception("Reopen mismatch");
            Capture(reopened, Path.Combine(output, "reopen-" + Path.GetFileName(path) + ".png"));
            await CloseAndObserveAsync(reopened, "Luna reopen");
        }
        Console.WriteLine("GPT-6 Luna daily passed");
    }
}
