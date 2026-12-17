using Markdig.Syntax.Inlines;

namespace TeXeed.App.Controls;

// Match only literal tags within one inline container. Formatting between
// the two tags can span siblings, but code, URLs and escaped tags stay opaque.
internal readonly record struct MarkdownUnderline(LiteralInline Literal, int Offset, bool Opening)
{
    internal int Length => Opening ? 3 : 4;
    internal int Position => Literal.Span.End + 1 - Literal.Content.Length + Offset;

    internal static List<MarkdownUnderline>? Find(ContainerInline container)
    {
        List<MarkdownUnderline>? tags = null;
        MarkdownUnderline? pending = null;
        foreach (var inline in container)
        {
            if (inline is LineBreakInline) pending = null;
            if (inline is not LiteralInline literal) continue;
            var text = literal.Content.AsSpan();
            int cursor = literal.IsFirstCharacterEscaped ? 1 : 0;
            while (cursor < text.Length)
            {
                int distance = text[cursor..].IndexOf('<');
                if (distance < 0) break;
                cursor += distance;
                if (text[cursor..].StartsWith("<u>"))
                    pending = new(literal, cursor, true);
                else if (pending is { } open && text[cursor..].StartsWith("</u>"))
                {
                    (tags ??= []).Add(open);
                    tags.Add(new(literal, cursor, false));
                    pending = null;
                }
                cursor++;
            }
        }
        return tags;
    }
}
