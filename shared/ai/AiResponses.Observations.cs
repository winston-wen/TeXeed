using System.Text.Json;
using System.Text.Json.Nodes;

namespace TeXeed.App.AI;

internal sealed partial class AiResponses
{
    // The transcript is also the user's audit log. Only project it when building
    // model input, using the same representation for replay and summarization.
    private static string HistoricalObservations(AiTurn turn)
    {
        var observations = new List<string>();
        foreach (var segment in turn.Segments)
        {
            if (segment.Kind != "activity" || segment.Details.Length == 0) continue;
            // Continuations namespace the host event ids with an attempt id.
            if (segment.Id == "failure" || segment.Id.EndsWith("-failure", StringComparison.Ordinal) ||
                segment.Id == "workspace" || segment.Id.EndsWith("-workspace", StringComparison.Ordinal) ||
                segment.Id == "context-history" || segment.Id.EndsWith("-context-history", StringComparison.Ordinal) ||
                segment.Text == "已压缩工作上下文 · 继续当前任务") continue;

            var detail = HistoricalDetail(segment.Details);
            observations.Add(detail.StartsWith(segment.Text, StringComparison.Ordinal) ? detail : segment.Text + "\n" + detail);
        }
        return string.Join("\n", observations);
    }

    // These two envelopes are written by ToolDetails, including in older projects.
    // Only reduce known machine observations. In particular, keep decisions,
    // refusals, feedback, revision results and unfamiliar formats verbatim.
    private static string HistoricalDetail(string detail)
    {
        const string shell = "\n\n命令输出\n", separator = "\n\n结果\n";
        var split = detail.IndexOf(shell, StringComparison.Ordinal);
        if (split >= 0 && detail.StartsWith("命令\n", StringComparison.Ordinal))
        {
            var offset = split + shell.Length;
            return detail.AsSpan(offset).StartsWith("Shell 退出码：")
                ? detail[..offset] + LimitHistoryText(detail[offset..], 1024, "命令输出") : detail;
        }
        var end = detail.IndexOf(separator, StringComparison.Ordinal);
        if (!detail.StartsWith("参数\n", StringComparison.Ordinal) || end < 3) return detail;
        try
        {
            if (JsonNode.Parse(detail[3..end]) is not JsonObject args) return detail;
            var result = detail[(end + separator.Length)..];
            if (args.ContainsKey("entry_file"))
                return args.ToJsonString(ContextJson) + "\n" + CompileObservation(result);
            if (args.ContainsKey("file") && (args.ContainsKey("old_text") || args.ContainsKey("content")))
            {
                // The live file may have changed again. Do not present an old patch
                // (including an unsuccessful one) as the current source.
                return "文件：" + args["file"] + "\n" + result;
            }
            if (args.ContainsKey("start_line") && args.ContainsKey("line_count") || args.ContainsKey("query") ||
                result.StartsWith("项目根目录：", StringComparison.Ordinal))
                return args.ToJsonString(ContextJson) + "\n" + LimitHistoryText(result, 320, "检索或读取结果");
        }
        catch (JsonException) { }
        return detail;
    }

    // Keep the verified target, scope, preview, engine and diagnostics, including
    // warnings not recognized by the TeX parser. Failed builds need the log itself.
    private static string CompileObservation(string result)
    {
        if (!result.StartsWith("编译成功，入口：", StringComparison.Ordinal) || result.Length <= 1024) return result;
        var lines = result.Split('\n');
        if (lines.Length < 6 || !lines[4].StartsWith("诊断范围：", StringComparison.Ordinal)) return result;
        var diagnostics = lines.Skip(5).Where(line =>
            line.StartsWith("警告 ", StringComparison.Ordinal) || line.StartsWith("错误 ", StringComparison.Ordinal) ||
            line.StartsWith('!') || line.Contains("Warning", StringComparison.OrdinalIgnoreCase) ||
            line.Contains("Overfull", StringComparison.Ordinal) || line.Contains("Underfull", StringComparison.Ordinal) ||
            line.Contains("Missing character", StringComparison.Ordinal));
        return string.Join("\n", lines.Take(5).Concat(diagnostics.Distinct(StringComparer.Ordinal))) +
            "\n[成功编译日志已节选，操作详情保留原始记录。]";
    }
}
