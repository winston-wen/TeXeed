using System.Runtime.InteropServices;
using Markdig.Syntax;
using TeXeed.App.Controls;

namespace TeXeed.Mac.MarkdownEdit;

internal static class NativeMarkdownDisplay
{
    // A closing dollar pair looks like an opener. Read the current snapshot
    // even when the asynchronous layout has not caught up with typing.
    [UnmanagedCallersOnly(EntryPoint = "texeed_markdown_display_allowed")]
    public static unsafe int Allowed(ushort* source, int length, int start, int end, int nested)
    {
        if (source == null || start < 0 || start > end || end > length) return 0;
        try
        {
            ContainerBlock container = Markdig.Markdown.Parse(new string((char*)source, 0, length), MarkdownDocumentLayout.Pipeline);
            while (true)
            {
                Block? match = null;
                foreach (var block in container)
                {
                    if (block.Span.Start > end) break;
                    if (block.Span.End < start) continue;
                    match = block;
                    break;
                }
                if (nested != 0 && match is ContainerBlock child && match is QuoteBlock or ListBlock or ListItemBlock)
                    container = child;
                else
                    return match is null or ParagraphBlock ? 1 : 0;
            }
        }
        catch (Exception) { return 0; }
    }
}
