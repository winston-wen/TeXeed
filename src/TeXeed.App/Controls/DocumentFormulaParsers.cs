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
            if (text[i] is '\r' or '\n') return false;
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
    public string CloseMarker { get; } = close;
    public int ContentStart { get; } = contentStart;
    public int ContentEnd { get; set; }
}

internal sealed class DocumentFormulaBlockParser : BlockParser
{
    public DocumentFormulaBlockParser() => OpeningCharacters = ['$', '\\'];

    public override BlockState TryOpen(BlockProcessor processor)
    {
        if (processor.IsCodeIndent || processor.CurrentContainer is not MarkdownDocument) return BlockState.None;
        var line = processor.Line;
        var marker = line.AsSpan().TrimEnd();
        var close = marker.SequenceEqual("$$") ? "$$" : marker.SequenceEqual(@"\[") ? @"\]" : null;
        if (close == null) return BlockState.None;
        // During typing an unmatched opener must not turn every later paragraph into math.
        var remaining = line.Text.AsSpan(line.End + 1);
        var found = false;
        foreach (var following in remaining.EnumerateLines())
        {
            var trimmed = following.TrimEnd();
            if (trimmed.EndsWith(close)) { found = true; break; }
            if (trimmed.TrimStart().SequenceEqual(marker)) break;
        }
        if (!found) return BlockState.None;
        processor.NewBlocks.Push(new DocumentFormulaBlock(this, close, line.End + 1)
        {
            Span = new SourceSpan(line.Start, line.End),
            Line = processor.LineIndex, Column = processor.Column
        });
        return BlockState.ContinueDiscard;
    }

    public override BlockState TryContinue(BlockProcessor processor, Block block)
    {
        var formula = (DocumentFormulaBlock)block;
        var line = processor.Line;
        var content = line.AsSpan().TrimEnd();
        if (!content.EndsWith(formula.CloseMarker)) return BlockState.ContinueDiscard;
        formula.ContentEnd = line.Start + content.Length - formula.CloseMarker.Length;
        formula.Span.End = line.End;
        return BlockState.BreakDiscard;
    }
}
