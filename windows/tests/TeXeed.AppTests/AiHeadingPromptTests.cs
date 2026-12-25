using System.Net;
using System.Net.Http;
using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Nodes;
using TeXeed.App.AI;

internal static partial class Program
{
    private static async Task CheckAiHeadingPromptAsync()
    {
        new AiCredentials { UseApiKey = true, ApiKey = "isolated-heading-test-not-a-real-key" }.Save();
        await CheckEditRemindersAsync();
        const string previous = "## 1. 已有标题（历史缺少一级）\n\n已有正文中的 $512$ 和 64。\n\n#### 1.1 已编号小节（历史跳级）\n\n原有内容。";
        var history = new[] { new AiTurn("先前的问题", previous) };
        foreach (var mode in new[] { "read", "workspace", "resume", "branch", "repair" })
        {
            using var handler = new HeadingPromptHandler(previous);
            using var connection = new AiConnection(handler);
            var output = new AiStreamBuffer();
            var checks = 0;
            AiToolRunner? tools = mode == "workspace" ? (_, _, _) => Task.FromResult("测试工作区") : null;
            Func<string, CancellationToken, Task<AiMathCheck>>? proofread = mode == "repair"
                ? (_, _) => Task.FromResult(++checks == 1 ? new AiMathCheck(1, "测试公式诊断", true) : new AiMathCheck(1)) : null;
            await new AiResponses(connection).RunAsync("test-model", [], history, [], _ => { }, _ => { }, CancellationToken.None,
                toolRunner: tools, activity: output.Add, proofread: proofread, resuming: mode == "resume", isBranch: mode == "branch");
            if (handler.Payloads.Count != (mode == "repair" ? 2 : 1)) throw new Exception($"Unexpected request count for {mode}");
            foreach (var payload in handler.Payloads)
            {
                var instruction = payload["instructions"]!.GetValue<string>();
                if (!instruction.Contains("主动在相应分句末引用本回答中给出该步骤的公式") ||
                    !instruction.Contains(@"\label{eq:receiver-w}") || !instruction.Contains(@"如公式 \eqref{eq:receiver-w} 所示") ||
                    !instruction.Contains("无对应公式时省略引用") ||
                    !instruction.Contains(@"公式 \eqref{eq:first}、\eqref{eq:second} 说明了") ||
                    !instruction.Contains("每条依据分别引用"))
                    throw new Exception($"Equation reference guidance is missing from the {mode} request.");
                if (!instruction.Contains("不要用 LaTeX 公式拼出流程图、关系图或普通表格") ||
                    !instruction.Contains("顺序流程优先用有序列表") || !instruction.Contains("前后对比和结构化数据优先用 Markdown 管道表格") ||
                    !instruction.Contains("图表中确有算式时只标记算式本身"))
                    throw new Exception($"Diagram and math guidance missing from {mode} request.");
                if (!instruction.Contains("纯数字优先直接写作普通文本") || !instruction.Contains("取 512 或 64") ||
                    !instruction.Contains("$x=512$") || !instruction.Contains("用户明确指定排版"))
                    throw new Exception($"The number-writing preference or its exceptions are missing from the {mode} system instructions.");
                if (!instruction.Contains("不要添加一个包裹全文的统一一级标题") || !instruction.Contains("保留原有标题结构"))
                    throw new Exception($"Heading policy missing from {mode} request");
                if (!instruction.Contains("新生成的分节标题只写标题文字") ||
                    !instruction.Contains("不自行添加数字、中文数字或罗马数字等标题序号") ||
                    !instruction.Contains("按层级及顺序连续编号") ||
                    !instruction.Contains("列表项编号和公式编号不受影响") ||
                    !instruction.Contains("已经写入的标题编号") || !instruction.Contains("用户明确要求时按用户要求处理"))
                    throw new Exception($"Automatic heading numbering or preservation policy missing from {mode} request");
                if (!instruction.Contains("首个分节标题必须使用 Markdown 一级标题 #") ||
                    !instruction.Contains("下级标题逐级衔接（# → ## → ###）") ||
                    !instruction.Contains("不得跳过上级") ||
                    !instruction.Contains("可以返回同级或更高层级") ||
                    !instruction.Contains("无需分节的简短回答不必添加标题") ||
                    !instruction.Contains("主题相关的一级分节可以并列"))
                    throw new Exception($"New-answer heading hierarchy policy missing from {mode} request");
                var input = payload["input"]!.ToJsonString(new JsonSerializerOptions { Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping });
                if (!input.Contains("1. 已有标题") || !input.Contains("1.1 已编号小节") || !input.Contains("已有正文中的 $512$ 和 64。"))
                    throw new Exception($"Existing numbered answer changed in {mode} request");
            }
            if (output.Snapshot().Where(s => s.Kind == "final").Single().Text != previous)
                throw new Exception($"Existing heading was rewritten in {mode} response");
            if (history[0].Answer != previous) throw new Exception($"Stored answer changed in {mode} request");
            if (mode == "repair" && !handler.Payloads[1]["instructions"]!.GetValue<string>().Contains("保持原意、推理与非公式内容"))
                throw new Exception("Math-only repair no longer preserves the existing answer");
        }
        using (var handler = new HeadingPromptHandler("压缩结果"))
        using (var connection = new AiConnection(handler))
        {
            await new AiResponses(connection).RunAsync("test-model", [], [], [], _ => { }, _ => { }, CancellationToken.None,
                instructionsOverride: "内部会话压缩", preparedInput: new JsonArray());
            var instruction = handler.Payloads.Single()["instructions"]!.GetValue<string>();
            if (instruction != "内部会话压缩") throw new Exception("User-facing heading policy leaked into internal session compaction");
        }
        Console.WriteLine("PASS: read, workspace, resume, branch and repair requests encourage prose numbers and references to the equations used; existing math and compaction are preserved.");
    }

    private static async Task CheckEditRemindersAsync()
    {
        foreach (var file in new[] { "notes.md", "NOTES.MARKDOWN", "paper.tex" })
        {
            using var handler = new HeadingPromptHandler("完成", file);
            using var connection = new AiConnection(handler);
            await new AiResponses(connection).RunAsync("test-model", [], [], [], _ => { }, _ => { }, CancellationToken.None,
                toolRunner: (name, _, _) => Task.FromResult(name == "save_project" ? "已保存项目修改。" : "已修改 " + file));
            var instructions = handler.Payloads.First()["instructions"]!.ToString();
            if (!instructions.Contains("仅修改 Markdown 不调用 compile_project") || !instructions.Contains("主动修正本次引入的格式错误"))
                throw new Exception("Markdown policy missing");
            var tex = file.EndsWith(".tex");
            if (handler.Payloads.Count != (tex ? 3 : 2) ||
                tex && !handler.Payloads.Last()["input"]!.ToString().Contains("compile_project"))
                throw new Exception("Unexpected verification reminder for " + file);
        }
    }

    private sealed class HeadingPromptHandler(string answer, string? file = null) : HttpMessageHandler
    {
        internal List<JsonNode> Payloads { get; } = [];
        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken token)
        {
            Payloads.Add(JsonNode.Parse(await request.Content!.ReadAsStringAsync(token))!);
            if (file is not null && Payloads.Count == 1)
            {
                object Call(string name, object args) => new { type = "function_call", name, call_id = name, arguments = JsonSerializer.Serialize(args) };
                var output = new[] { Call("replace_source", new { file }), Call("save_project", new { }) };
                var calls = JsonSerializer.Serialize(new { type = "response.completed", response = new { output } });
                return new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent("data: " + calls + "\n\n", Encoding.UTF8, "text/event-stream") };
            }
            var stream = "data: " + JsonSerializer.Serialize(new { type = "response.output_text.delta", delta = answer }) +
                "\n\ndata: {\"type\":\"response.completed\",\"response\":{\"output\":[]}}\n\n";
            return new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent(stream, Encoding.UTF8, "text/event-stream") };
        }
    }
}
