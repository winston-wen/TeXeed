using Markdig.Extensions.Mathematics;
using Markdig.Helpers;
using Markdig.Parsers;
using Markdig.Syntax;

namespace TeXeed.App.Controls;

// Parse before Markdown backslash escapes. Preserve offsets into the original
// document, including CRLF and the actual delimiter chosen by the author.
internal sealed class DocumentFormulaInlineParser : InlineParser
{
    public DocumentFormulaInlineParser() => OpeningCharacters = ['$', '\\'];

    public override bool Match(InlineProcessor processor, ref StringSlice slice)
    {
        var start = slice.Start;
        if (start >= slice.End) return false;
        var text = slice.Text;
        var closer = (text[start], text[start + 1]) switch
        {
            ('\\', '(') => @"\)",
            ('\\', '[') => @"\]",
            ('$', '$') => "$$",
            ('$', _) => "$",
            _ => null
        };
        if (closer == null) return false;
        var first = start + closer.Length;
        if (first > slice.End || closer == "$" && char.IsWhiteSpace(text[first])) return false;
        for (var i = first; i <= slice.End; i++)
        {
            // Markdig limits this slice to one Markdown leaf. Dollar math can
            // span its soft breaks, but never a paragraph or block boundary.
            if (text[start] != '$' && text[i] is '\r' or '\n') return false;
            if (text.AsSpan(i, slice.End - i + 1).StartsWith(closer))
            {
                var end = i + closer.Length - 1;
                if (i == first || closer == "$" && (char.IsWhiteSpace(text[i-1]) ||
                    end < slice.End && char.IsAsciiDigit(text[end + 1]))) return false;
                processor.Inline = new MathInline
                {
                    Delimiter = text[start], DelimiterCount = closer.Length,
                    Span = new SourceSpan(processor.GetSourcePosition(start), processor.GetSourcePosition(end)),
                    Content = new StringSlice(text, first, i - 1)
                };
                slice.Start = end + 1;
                return true;
            }
            if (text[i] == '\\' && i < slice.End && text[i + 1] is '\\' or '$') i++;
        }
        return false;
    }
}

internal sealed class DocumentFormulaBlock(BlockParser parser, string close, int contentStart) : LeafBlock(parser)
{
    public int QuoteDepth { get; init; }
    public System.Text.StringBuilder? ContainerBody { get; init; }
    public string CloseMarker { get; } = close;
    public int ContentStart { get; } = contentStart;
    public int ContentEnd { get; set; }
}

internal sealed class DocumentFormulaBlockParser : BlockParser
{
    public DocumentFormulaBlockParser() => OpeningCharacters = ['$', '\\'];

    public override BlockState TryOpen(BlockProcessor processor)
    {
        if (processor.IsCodeIndent) return BlockState.None;
        int depth = 0;
        ContainerBlock? container = processor.CurrentContainer;
        int listWidth = 0;
        while (container is QuoteBlock or ListItemBlock or ListBlock)
        {
            if (container is QuoteBlock) depth++;
            // After dedenting Markdig can still point at the closed inner item.
            if (container is ListItemBlock { IsOpen: true } item) listWidth += item.ColumnWidth;
            container = container.Parent;
        }
        if (container is not MarkdownDocument) return BlockState.None;
        var line = processor.Line;
        var marker = line.AsSpan().TrimEnd();
        var close = marker.SequenceEqual("$$") ? "$$" : marker.SequenceEqual(@"\[") ? @"\]" : null;
        if (close == null) return BlockState.None;
        // During typing an unmatched opener must not turn every later paragraph into math.
        var remaining = line.Text.AsSpan(line.End + 1);
        if (remaining.StartsWith("\r\n")) remaining = remaining[2..];
        else if (!remaining.IsEmpty) remaining = remaining[1..];
        var found = false;
        foreach (var following in remaining.EnumerateLines())
        {
            var trimmed = following.TrimEnd();
            if (depth > 0 || listWidth > 0)
            {
                if (!ConsumeContainers(processor.CurrentContainer, ref trimmed)) break;
                trimmed = trimmed.TrimStart();
            }
            if (trimmed.EndsWith(close)) { found = true; break; }
            if (trimmed.TrimStart().SequenceEqual(marker)) break;
        }
        if (!found) return BlockState.None;
        processor.NewBlocks.Push(new DocumentFormulaBlock(this, close, line.End + 1)
        {
            QuoteDepth = depth, ContainerBody = depth > 0 || listWidth > 0 ? new() : null,
            Span = new SourceSpan(line.Start, line.End),
            Line = processor.LineIndex, Column = processor.Column
        });
        return BlockState.ContinueDiscard;
    }

    // Follow the same outer-to-inner order as Markdig. Spaces before a quoted
    // list continuation belong to the list and cannot also count as quote padding.
    private static bool ConsumeContainers(ContainerBlock? block, ref ReadOnlySpan<char> line)
    {
        if (block is MarkdownDocument) return true;
        if (block == null || !ConsumeContainers(block.Parent, ref line)) return false;
        if (block is QuoteBlock)
        {
            int width = MarkdownDocumentLayout.QuotePrefixLength(line, 1);
            if (width == 0) return false;
            line = line[width..];
        }
        else if (block is ListItemBlock { IsOpen: true } item && !line.IsEmpty)
        {
            if (line.Length - line.TrimStart().Length < item.ColumnWidth) return false;
            line = line[item.ColumnWidth..];
        }
        return true;
    }

    public override BlockState TryContinue(BlockProcessor processor, Block block)
    {
        var formula = (DocumentFormulaBlock)block;
        var line = processor.Line;
        var content = line.AsSpan().TrimEnd();
        var closes = content.EndsWith(formula.CloseMarker);
        // Markdig has consumed this line's container prefixes, including optional spaces.
        if (formula.ContainerBody is { } body)
            body.Append(closes ? content[..^formula.CloseMarker.Length] : line.AsSpan()).Append('\n');
        if (!closes) return BlockState.ContinueDiscard;
        formula.ContentEnd = line.Start + content.Length - formula.CloseMarker.Length;
        formula.Span.End = line.End;
        return BlockState.BreakDiscard;
    }
}
