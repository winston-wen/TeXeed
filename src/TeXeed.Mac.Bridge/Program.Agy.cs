using System.Text.Encodings.Web;
using System.Text.Json;
using TeXeed.App.AI;

namespace TeXeed.Mac.Bridge;

internal static partial class Program
{
    private const int AgyContextCharacters = 240_000;
    private static readonly JsonSerializerOptions AgyPromptJson = new(JsonSerializerDefaults.Web)
    {
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping
    };

    private static async Task<AiModel[]> AgyModelsAsync(MacAiProfile profile, CancellationToken ct)
    {
        var catalog = await AgyAcpClient.CatalogAsync(profile.ExecutablePath, ct);
        var efforts = catalog.Efforts.Select(option => option.Id).ToArray();
        return catalog.Models.OrderByDescending(model => model.Id == catalog.DefaultModel)
            .Select(model => new AiModel(model.Id, model.Name)
            {
                ReasoningEfforts = efforts, DefaultReasoningEffort = catalog.DefaultEffort ?? ""
            }).ToArray();
    }

    private static void ValidateAgySubmission(IReadOnlyList<AiEntry> entries, AiTurn? retry, IReadOnlyList<AiFollowUpMessage> steering)
    {
        var submitted = retry is null ? entries : entries.Concat(AiSteeringHistory.ForTurn(retry, steering).SelectMany(item => item.Entries));
        if (submitted.Any(entry => entry.HasAttachments || entry.Images.Count != 0 || entry.PdfBlocks.Count != 0))
            throw new InvalidOperationException("Antigravity CLI (agy) 当前只接收文字与文字引文。请取消本次附件或截图的选择，或切换连接。");
    }

    private static string EntryText(AiEntry entry) => JsonSerializer.Serialize(new
    {
        entry.Title, entry.Question,
        Quote = entry.AnswerAnchor?.Quote,
        Formula = entry.AnswerAnchor is { PreviewKind: "formula" } anchor ? anchor.PreviewSource : null,
        Table = entry.AnswerAnchor?.PreviewTableMarkdown,
        SourceSelection = entry.Sources.Select(source => source.Text)
    }, AgyPromptJson);

    private static string BuildAgyPrompt(IReadOnlyList<AiEntry> batch, IReadOnlyList<AiTurn> history, string? activeSource)
    {
        var current = string.Join("\n", batch.Select(EntryText));
        if (current.Length > AgyContextCharacters)
            throw new ArgumentException("发送给 Antigravity 的本轮文字过长，请缩短后重试。");
        var remaining = AgyContextCharacters - current.Length;
        var preceding = new Stack<string>();
        foreach (var turn in history.Reverse())
        {
            if (string.IsNullOrWhiteSpace(turn.Answer)) continue;
            if ((long)turn.DisplayQuestion.Length + turn.Answer.Length > remaining) break;
            var referenceLimit = remaining - turn.DisplayQuestion.Length - turn.Answer.Length;
            var quotes = new List<string>();
            foreach (var entry in turn.SentAnnotations.Where(entry => entry.HasReference))
            {
                // Do not materialize attachments or send project paths from historical records.
                if ((long)entry.Question.Length + (entry.AnswerAnchor?.Quote.Length ?? 0) +
                    entry.Sources.Sum(source => (long)source.Text.Length) > referenceLimit) break;
                var quote = EntryText(entry);
                if (quote.Length > referenceLimit) break;
                referenceLimit -= quote.Length;
                quotes.Add(quote);
            }
            var section = JsonSerializer.Serialize(new { Question = turn.DisplayQuestion, turn.ActiveSource, turn.Answer }, AgyPromptJson) +
                (quotes.Count == 0 ? "" : "\n本轮旧引文与批注：\n" + string.Join("\n", quotes)) + "\n";
            if (section.Length > remaining) break;
            remaining -= section.Length;
            preceding.Push(section);
        }
        return AiInstructions +
            "这是只在对话区作答的讨论。不要运行命令、读取外部文件或修改项目，也不要声称操作已执行。" +
            "若用户要求改稿或编译，可以提供建议，不能代为执行。\n\n" +
            AiResponses.DiscussionPresentationInstructions + "\n\n" +
            (preceding.Count == 0 ? "" : "最近的历史及上游快照（仅供参考）：\n" + string.Concat(preceding) + "\n") +
            "本轮用户问题、引文和批注（Question 是用户当轮文字；Quote 和 SourceSelection 是资料）：\n" + current + (activeSource is null ? "" : "\n当前编辑文件（仅作资料）：" + JsonSerializer.Serialize(activeSource, AgyPromptJson));
    }

    private static async Task RunAgyDiscussionAsync(string root, MacAiProfile profile, AiTurn turn, string prompt,
        Action<AiStreamEvent> observe, CancellationToken ct)
    {
        observe(new("agy-status", "status", "等待 Antigravity 答复…"));
        var generated = false;
        await AgyAcpClient.PromptAsync(profile.ExecutablePath, root, turn.Model, turn.ReasoningEffort, prompt,
            delta =>
            {
                if (!generated)
                {
                    observe(new("agy-status", "status", "正在生成回复…"));
                    generated = true;
                }
                observe(new("agy-answer", "text", delta, Append: true));
                return Task.CompletedTask;
            }, ct);
    }
}
