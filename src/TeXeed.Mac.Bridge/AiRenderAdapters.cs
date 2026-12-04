namespace TeXeed.App.Controls;

internal static class MarkdownView
{
    // Revision parsing shares the Windows Markdown pipeline and formula tokenizer.
    internal static ChatMath RevisionMath(string source, int precedingDisplayCount)
    {
        var math = new ChatMath();
        math.Prepare(source, ChatMarkdown.ReadingPipeline, precedingDisplayCount);
        return math;
    }
}

internal static class ChatTexRenderer
{
    internal sealed class TexSyntaxException(string message) : Exception(message);

    // The read-only Mac chat does not call formula validation or answer editing.
    internal static Task RenderAsync(string source, bool display) =>
        Task.FromException(new NotSupportedException("macOS AI 会话暂未接入公式排版校验。"));
}
