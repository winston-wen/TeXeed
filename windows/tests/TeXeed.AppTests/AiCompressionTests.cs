using System.Collections.Concurrent;
using System.Net;
using System.Net.Http;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using TeXeed.App.AI;

internal static partial class Program
{
    private sealed class CompressionEndpoint(Func<JsonNode, CancellationToken, Task<HttpResponseMessage>> reply) : HttpMessageHandler
    {
        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken token) =>
            await reply(JsonNode.Parse(await request.Content!.ReadAsStringAsync(token))!, token);
    }

    private static async Task CheckAiCompressionAsync()
    {
        static void Require(bool ok, string error) { if (!ok) throw new Exception(error); }
        static bool Summary(JsonNode request) => request["instructions"]!.ToString().Contains("会话状态整理器");
        static string Input(JsonNode request) => UnescapeJson(request["input"]!.ToJsonString());
        static HttpResponseMessage Reply(string value, string? tool = null, int? measured = null)
        {
            var response = new JsonObject { ["output"] = new JsonArray(tool is null
                ? new JsonObject { ["type"] = "message", ["role"] = "assistant", ["phase"] = "final_answer",
                    ["content"] = new JsonArray(new JsonObject { ["type"] = "output_text", ["text"] = value }) }
                : new JsonObject { ["type"] = "function_call", ["name"] = tool, ["call_id"] = value, ["arguments"] = "{}" }) };
            if (measured is int count) response["usage"] = new JsonObject { ["input_tokens"] = count, ["output_tokens"] = 20 };
            return new(HttpStatusCode.OK) { Content = new StringContent("data: " +
                new JsonObject { ["type"] = "response.completed", ["response"] = response }.ToJsonString() + "\n\n",
                Encoding.UTF8, "text/event-stream") };
        }

        new AiCredentials { ApiKey = "fixture-never-send", UseApiKey = true }.Save();
        // Fifteen small Q/A pairs with large diagnostic transcripts. Replay
        // both a previous compression event and a resumed turn's workspace.
        var log = "编译成功，入口：main.tex，PDF 预览已更新。\n本次仅验证指定入口。\n当前 PDF 预览：main.pdf\n引擎：xelatex\n诊断范围：当前入口\n警告 main.tex:32 WARNING_32\n" +
            new string('a', 15000) + "\nRAW_LOG\nOverfull BOX_63";
        var feedback = new string('评', 500) + "FEEDBACK_END";
        var history = Enumerable.Range(1, 15).Select(i => new AiTurn("约束" + i, "ORIGINAL_" + i)
        {
            Segments = [
                new() { Kind = "activity", Id = "attempt-workspace", Text = "已查看项目目录", Details = "STALE_TREE" },
                new() { Kind = "activity", Id = "attempt-context-history", Text = "历史压缩", Details = "NESTED_NOTE" },
                new() { Kind = "activity", Text = "已压缩工作上下文 · 继续当前任务", Details = "NESTED_NOTE" },
                new() { Kind = "activity", Text = "编译成功", Details = "参数\n{\"entry_file\":\"main.tex\"}\n\n结果\n" + log },
                new() { Kind = "activity", Text = "已读取源码", Details = "参数\n{\"file\":\"main.tex\",\"start_line\":1,\"line_count\":75}\n\n结果\n" +
                    new string('中', 1500) + "STALE_SOURCE" + new string('中', 1500) },
                new() { Kind = "activity", Text = "已修改", Details = "参数\n{\"file\":\"main.tex\",\"old_text\":\"OLD_PATCH\",\"new_text\":\"STALE_PATCH\"}\n\n结果\n已修改 main.tex REV_CHECK" }]
        }).ToArray();
        history[^1].Segments.Add(new() { Kind = "activity", Text = "意见", Details = "参数\n{\"question\":\"选择\"}\n\n结果\n用户意见：" + feedback });
        var before = JsonSerializer.Serialize(history);
        var work = 0;
        using (var endpoint = new CompressionEndpoint((request, _) =>
        {
            var body = Input(request);
            Require(!Summary(request) && !body.Contains("RAW_LOG") && !body.Contains("STALE_") && !body.Contains("OLD_PATCH") && !body.Contains("NESTED_NOTE"), "Replayed bulk tools or nested summary");
            Require(body.Contains(feedback) && body.Contains("REV_CHECK") && body.Contains("WARNING_32") && body.Contains("BOX_63") &&
                body.Contains("ORIGINAL_14") && body.Contains("CURRENT_PDF") && body.Contains("约束15"), "Projection lost decision, scope or source");
            if (work > 0) Require(body.Contains("LIVE_READ"), "Lost current tool result");
            return Task.FromResult(++work <= 12 ? Reply("call-" + work, work == 7 ? "compile_project" : "read_source") : Reply("done"));
        }))
        using (var connection = new AiConnection(endpoint))
        {
            var buffer = new AiStreamBuffer();
            await new AiResponses(connection).RunAsync("fixture", [new() { Question = "继续", PdfBlocks = [new(1, 0, 0, 5, 5, "CURRENT_PDF")] }],
                history, [], _ => { }, _ => { }, CancellationToken.None, contextWindow: 272000, activity: buffer.Add,
                toolRunner: (name, _, _) => Task.FromResult(name == "compile_project" ? log : "LIVE_READ"));
            Require(work == 13 && JsonSerializer.Serialize(history) == before && buffer.Snapshot().Any(s => s.Details.Contains("RAW_LOG")), "Changed audit log or original turns");
        }

        // Force concurrent independent batches to finish out of order and retry
        // one of them. Only a complete, ordered prefix can be persisted.
        var progress = new ConcurrentQueue<string>();
        var second = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var attempts = 0;
        var messages = Enumerable.Range(1, 5).Select(i => new AiTurn("Q" + i, "BODY_" + i + new string('段', i <= 3 ? 2200 : 20))).ToArray();
        AiContextMemory? saved = null;
        using (var endpoint = new CompressionEndpoint(async (request, ct) =>
        {
            var body = Input(request);
            if (!Summary(request))
            {
                Require(body.Contains("BODY_4") && body.Contains("BODY_5") && body.Contains("CURRENT") && !body.Contains("BODY_1"), "Incorrect summary coverage");
                return Reply("ok");
            }
            Require(request["tools"]!.AsArray().Count == 0 && !body.Contains("NOTE_") && !body.Contains("CURRENT"), "Serial rewrite, tools or current message in summary");
            var index = Enumerable.Range(1, 3).Single(i => body.Contains("BODY_" + i));
            if (index == 1) await second.Task.WaitAsync(TimeSpan.FromSeconds(5), ct);
            if (index == 2)
            {
                if (Interlocked.Increment(ref attempts) == 1) return new(HttpStatusCode.ServiceUnavailable);
                second.TrySetResult();
            }
            return Reply("NOTE_" + index);
        }))
        using (var connection = new AiConnection(endpoint))
        {
            var agent = new AiResponses(connection, (_, _) => Task.CompletedTask);
            await agent.RunAsync("fixture", [new() { Question = "CURRENT" }], messages, [], _ => { }, _ => { }, CancellationToken.None,
                contextWindow: 10000, compacted: m => saved = m, activity: e => { if (e.Kind == "status") progress.Enqueue(e.Text); });
            Require(saved?.Summary == "NOTE_1\n\nNOTE_2\n\nNOTE_3" && attempts == 2 &&
                progress.Any(t => t.Contains("第 2 段") && t.Contains("重试")) &&
                Enumerable.Range(0, 3).All(i => progress.Any(t => t.Contains($"已完成 {i}/3"))), "Missing progress, retry or ordering");
            await agent.RunAsync("fixture", [new() { Question = "CURRENT" }], messages, [], _ => { }, _ => { }, CancellationToken.None,
                contextWindow: 10000, memory: saved, compacted: _ => throw new Exception("Recomputed saved prefix"));
        }

        // A long combined note needs one reduction of the notes alone.
        // Cancellation after one part must not publish partial memory.
        var merged = 0;
        using (var endpoint = new CompressionEndpoint((request, _) =>
        {
            if (!Summary(request)) return Task.FromResult(Reply("ok"));
            var body = Input(request);
            if (body.Contains("分段摘要"))
            {
                Require(!body.Contains("BODY_") && body.Contains("SECTION_1") && body.Contains("SECTION_3"), "Merge re-sent source material");
                Interlocked.Increment(ref merged);
                return Task.FromResult(Reply("MERGED"));
            }
            var index = Enumerable.Range(1, 3).Single(i => body.Contains("BODY_" + i));
            return Task.FromResult(Reply("SECTION_" + index + new string('摘', 300)));
        }))
        using (var connection = new AiConnection(endpoint))
        {
            saved = null;
            await new AiResponses(connection).RunAsync("fixture", [new() { Question = "CURRENT" }], messages, [], _ => { }, _ => { }, CancellationToken.None,
                contextWindow: 10000, compacted: m => saved = m);
            Require(saved?.Summary == "MERGED" && merged == 1, "Missing reduction or duplicate summary rewrite");
        }
        using (var stop = new CancellationTokenSource(TimeSpan.FromSeconds(8)))
        using (var endpoint = new CompressionEndpoint(async (request, ct) =>
        {
            if (Input(request).Contains("BODY_1")) return Reply("only first part");
            await Task.Delay(Timeout.Infinite, ct);
            throw new Exception("Cancellation not observed");
        }))
        using (var connection = new AiConnection(endpoint))
        {
            saved = null;
            var cancelRequested = false;
            try
            {
                await new AiResponses(connection).RunAsync("fixture", [new() { Question = "CURRENT" }], messages, [], _ => { }, _ => { }, stop.Token,
                    contextWindow: 10000, compacted: m => saved = m, activity: e =>
                    {
                        if (e.Text.Contains("已完成 1/3")) { cancelRequested = true; stop.Cancel(); }
                    });
                throw new Exception("Canceled compression continued");
            }
            catch (OperationCanceledException) when (stop.IsCancellationRequested) { }
            Require(cancelRequested && saved is null, "Partial summary was persisted or completion was never observed");
        }

        var controller = new AiSteeringController((_, _) => Task.CompletedTask, (_, _) => Task.CompletedTask);
        var round = 0;
        var olderPairs = 0;
        using (var endpoint = new CompressionEndpoint((request, _) =>
        {
            var body = Input(request);
            if (Summary(request))
            {
                if (body.Contains("OLDER_RESULT"))
                {
                    Require(body.Contains("first") && body.Contains("read_source"), "Split a tool pair across batches");
                    Interlocked.Increment(ref olderPairs);
                }
                Require(!body.Contains("CURRENT_") && !body.Contains("STEER_") && !body.Contains("LATEST_RESULT"), "Summary crossed protected inputs");
                return Task.FromResult(Reply("OLDER_NOTE"));
            }
            if (++round == 1) return Task.FromResult(Reply("first", "read_source", 100));
            if (round == 2)
            {
                Require(body.Contains("OLDER_RESULT") && !body.Contains("OLDER_NOTE"), "Ignored measured occupancy");
                return Task.FromResult(Reply("second", "read_source", 9000));
            }
            Require(body.Contains("OLDER_NOTE") && body.Contains("CURRENT_IMAGE") && body.Contains("CURRENT_PROMPT") &&
                body.Contains("LATEST_RESULT") && body.Contains("STEER_A") && body.IndexOf("STEER_A", StringComparison.Ordinal) < body.IndexOf("STEER_B", StringComparison.Ordinal) &&
                !body.Contains("OLDER_RESULT") && CountJsonValues(request["input"]!, "call_id", "second") == 2,
                "Lost latest tool pair, original input or steering");
            return Task.FromResult(Reply("done"));
        }))
        using (var connection = new AiConnection(endpoint))
        {
            await new AiResponses(connection).RunAsync("fixture", [new() { Question = "CURRENT_PROMPT", Images = new([new("CURRENT_IMAGE")]) }],
                [new("earlier", new string('前', 2300))], [], _ => { }, _ => { }, CancellationToken.None, contextWindow: 10000, steering: controller,
                toolRunner: (name, _, _) =>
                {
                    if (name == "list_files") return Task.FromResult("main.tex");
                    if (round == 1) return Task.FromResult("OLDER_RESULT" + new string('文', 1500));
                    Require(controller.TryEnqueue(new("a", "STEER_A", [])) && controller.TryEnqueue(new("b", "STEER_B", [])), "Missing steering");
                    return Task.FromResult("LATEST_RESULT");
                });
            Require(round == 3 && olderPairs == 1, "Unexpected working requests or duplicate historical tool pairs");
        }
        Console.WriteLine("PASS: projected history, diagnostic retention, independent summaries, retry progress, measured usage, current media and steering.");
    }
}
