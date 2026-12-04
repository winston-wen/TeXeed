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

internal static partial class ChatTexRenderer
{
    internal sealed class TexSyntaxException(string message) : Exception(message);
}
