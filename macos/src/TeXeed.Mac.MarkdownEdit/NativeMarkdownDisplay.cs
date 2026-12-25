using System.Runtime.InteropServices;
using Markdig.Syntax;
using TeXeed.App.Controls;

namespace TeXeed.Mac.MarkdownEdit;

internal static class NativeMarkdownDisplay
{
    [UnmanagedCallersOnly(EntryPoint = "texeed_markdown_anchor_line")]
    public static unsafe int AnchorLine(ushort* source, int length, ushort* anchor, int count)
    {
        if (source == null || length <= 0 || anchor == null || count <= 0) return 0;
        try
        {
            var text = new string((char*)source, 0, length);
            var key = new string((char*)anchor, 0, count);
            foreach (var heading in MarkdownDocumentLayout.ReadHeadings(text))
                if (heading.Title.StartsWith(key, StringComparison.OrdinalIgnoreCase) ||
                    heading.Title.Replace(' ', '-').StartsWith(key, StringComparison.OrdinalIgnoreCase))
                    return heading.Line;
            return MarkdownMathNotation.FindEquation(text, key);
        }
        catch (Exception) { return 0; }
    }

    // Resolve the whole formula on rendered math, or the exact clicked
    // command in ordinary prose. Return a one-based editor line.
    [UnmanagedCallersOnly(EntryPoint = "texeed_markdown_equation_line")]
    public static unsafe int EquationLine(ushort* source, int length, int start, int count, int column)
    {
        if (source == null || start < 0 || count <= 0 || start > length - count || length < 0) return 0;
        try
        {
            var key = MarkdownMathNotation.ReferenceKey(new string((char*)source, start, count), column);
            return key == null ? 0 : MarkdownMathNotation.FindEquation(new string((char*)source, 0, length), key);
        }
        catch (Exception) { return 0; }
    }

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
