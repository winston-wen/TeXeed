using System.Net.Http;

namespace TeXeed.App.AI;

// Persist only local descriptions. Provider text may contain the prompt, a URL or credentials.
internal static class AiFailureNotice
{
    internal static AiStreamEvent Record(Exception error)
    {
        var message = error.Message;
        var lines = message.Split('\n', 3);
        var code = lines.Length > 1 && lines[0].StartsWith("AI 请求未完成", StringComparison.Ordinal)
            ? lines[1].Split(' ', 2)[0].TrimEnd() : "";
        var (reason, action) = code switch
        {
            "subscription_sharing_usage_limit_exceeded" or "insufficient_quota" =>
                ("可用额度不足", "请检查当前连接的用量额度，恢复后重试。"),
            "subscription_sharing_user_not_eligible" => ("工作区不支持此授权", "请检查账号或工作区的使用资格。"),
            "subscription_sharing_unsupported_capability" => ("连接不支持所需功能", "请检查模型和附件类型。"),
            "context_length_exceeded" => ("内容超过模型上下文窗口", "请减少附件或拆分问题。"),
            "invalid_api_key" or "invalid_token" => ("登录或密钥已失效", "请在 AI 设置中检查连接并重新登录。"),
            _ when lines[0].Contains("HTTP 401") => ("登录或密钥已失效", "请在 AI 设置中检查连接并重新登录。"),
            _ when lines[0].Contains("HTTP 403") => ("没有访问权限", "请检查当前账号的模型访问权限。"),
            _ when lines[0].Contains("HTTP 429") => ("请求受到限制", "请检查用量额度或稍后重试。"),
            _ when error is HttpRequestException or OperationCanceledException =>
                ("连接中断", "请检查网络后重试。"),
            _ => ("请求未完成", "请检查连接和请求内容后重试。")
        };
        return new("failure", "activity", "本轮未完成：" + reason, Details: action);
    }
}
