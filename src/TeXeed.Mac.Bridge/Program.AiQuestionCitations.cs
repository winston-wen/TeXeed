using System.Text;
using System.Text.RegularExpressions;
using TeXeed.App.AI;
using TeXeed.App.Controls;

namespace TeXeed.Mac.Bridge;

internal static partial class Program
{
    private sealed record MacCitationPart(string Text, string? Formula = null, bool Display = false);
    private sealed record MacCitationRow(int Index, string Prefix, string? CopyText, MacCitationPart[] Parts);
    private sealed record MacSentQuestion(string SegmentId, string Revision, MacCitationRow[] Rows)
    {
        [System.Text.Json.Serialization.JsonIgnore]
        internal string Text => string.Concat(Rows.Select(row => row.Prefix + string.Concat(row.Parts.Select(part => part.Text)) + "\r\n"));
    }

    private static string QuestionText(AiTurn turn) =>
        turn.SentAnnotations.Count == 0 ? turn.DisplayQuestion : turn.Prompt ?? turn.DisplayQuestion;

    private static MacSentQuestion? SentQuestion(AiTurn turn)
    {
        if (turn.SentAnnotations.Count == 0) return null;
        var entries = turn.SentAnnotations;
        var summaries = entries.Select(CitationSummary).ToArray();
        // Windows keeps the old authored link labels as the question revision, independently of the
        // visible snapshot text and the placeholder Markdown used to render the list.
        var legacy = string.Join("\n", summaries.Select((label, index) =>
            $"{index + 1}. [{label.Replace("[", "\\[").Replace("]", "\\]")}](#snapshot-{index + 1})"));
        var rows = entries.Select((entry, index) =>
        {
            var copy = entry.AnswerAnchor is { } anchor
                ? anchor.Quote + (string.IsNullOrWhiteSpace(entry.Question) ? "" : " · " + entry.Question)
                : null;
            return new MacCitationRow(index, $"{index + 1}. ", copy, CitationParts(entry, summaries[index]));
        }).ToArray();
        return new(string.IsNullOrWhiteSpace(QuestionText(turn)) ? "@question:0" : "@question:1", AiStorage.Hash(legacy), rows);
    }

    private static string CitationSummary(AiEntry entry)
    {
        if (!entry.HasReference && entry.HasAttachments)
            return string.Join("、", entry.AttachmentItems.Select(item => item.DisplayPath)
                .Concat(entry.HasAttachmentImages ? ["粘贴的图片"] : Array.Empty<string>()));
        var text = string.IsNullOrWhiteSpace(entry.Question)
            ? entry.AnswerAnchor?.Quote ?? entry.Sources.FirstOrDefault()?.Text ?? entry.Title
            : entry.Question;
        return string.Concat(Regex.Replace(text, @"\s+", " ").Trim().EnumerateRunes().Take(80));
    }

    private static MacCitationPart[] CitationParts(AiEntry entry, string summary)
    {
        if (entry.AnswerAnchor is null) return [new(summary)];
        var anchor = AiReferencePresentation.NormalizePreview(entry.AnswerAnchor);
        var comment = string.IsNullOrWhiteSpace(entry.Question) ? null : new MacCitationPart(" · " + summary);
        List<MacCitationPart> parts = [];
        if (anchor is { PreviewKind: "formula", PreviewSource.Length: > 0 })
            parts.Add(new(anchor.Quote, anchor.PreviewSource, true));
        else if (anchor.PreviewKind == "image")
        {
            var surrounding = string.Join(" … ", new[] { anchor.PreviewBefore?.Trim(), anchor.PreviewAfter?.Trim() }
                .Where(text => !string.IsNullOrWhiteSpace(text)));
            var label = !string.IsNullOrWhiteSpace(anchor.PreviewSource) ? anchor.PreviewSource :
                string.IsNullOrWhiteSpace(surrounding) ? "图片（无文字说明）" : surrounding;
            parts.Add(new(label));
        }
        else
        {
            var excerpt = AiReferencePresentation.Excerpt(anchor);
            if (!excerpt.Any(part => part.Formula)) return [new(summary)];
            var remaining = 120;
            var lastFormula = -1;
            for (var index = excerpt.Count - 1; index >= 0; index--)
                if (excerpt[index].Formula) { lastFormula = index; break; }
            var shown = 0;
            var omitted = false;
            for (var index = 0; index < excerpt.Count; index++)
            {
                var part = excerpt[index];
                if (part.Formula)
                {
                    if (shown < 3 || index == lastFormula)
                    {
                        parts.Add(FormulaPart(part));
                        shown++;
                    }
                    else if (!omitted) { parts.Add(new("…")); omitted = true; }
                    continue;
                }
                var text = Regex.Replace(part.Text, @"\s+", " ");
                var runes = text.EnumerateRunes().ToArray();
                if (runes.Length <= remaining)
                {
                    parts.Add(new(text));
                    remaining -= runes.Length;
                    continue;
                }
                if (remaining > 0) parts.Add(new(string.Concat(runes.Take(remaining))));
                parts.Add(new("…"));
                if (shown < 4 && lastFormula > index) parts.Add(FormulaPart(excerpt[lastFormula]));
                break;
            }
        }
        if (comment is not null) parts.Add(comment);
        return parts.ToArray();
    }

    private static MacCitationPart FormulaPart(AiReferencePresentation.ExcerptPart part)
    {
        var delimiter = part.Display ? "$$" : "$";
        return new(delimiter + (part.CopyTex ?? part.Text) + delimiter, part.Text, part.Display);
    }

    private static (AiTurn Turn, AiAnswerAnchor Anchor, string Before, string After) ResolveCitationBookmark(
        AiTurn turn, MacSentQuestion citation, MacAnswerSelection selection)
    {
        var text = citation.Text;
        var start = selection.Offset;
        if (start < 0 || selection.Length is < 1 or > MaximumQuoteLength || start > text.Length - selection.Length ||
            !text.AsSpan(start, selection.Length).SequenceEqual(selection.Quote.AsSpan()) || string.IsNullOrWhiteSpace(selection.Quote))
            throw new ArgumentException("引文选区已改变，请重新选择。");
        var end = start + selection.Length;
        var left = start;
        var right = end;
        while (left < right && char.IsWhiteSpace(text[left])) left++;
        while (right > left && char.IsWhiteSpace(text[right - 1])) right--;
        var pointer = CitationPointer(citation, start);
        var limit = CitationPointer(citation, end);
        var anchor = new AiAnswerAnchor(turn.Id, citation.SegmentId, pointer, Math.Max(1, limit - pointer), text[left..right],
            citation.Revision) { TextOffset = start };
        return (turn, anchor, text[Math.Max(0, left - 32)..left], text[right..Math.Min(text.Length, right + 32)]);
    }

    // A WPF list item's three enclosing elements precede the link, whose prefix and
    // following runs each contribute opening and closing TextPointer symbols.
    private static int CitationPointer(MacSentQuestion citation, int offset)
    {
        var textStart = 0;
        var itemStart = 1;
        foreach (var row in citation.Rows)
        {
            var pointer = itemStart + 4;
            if (offset < textStart + row.Prefix.Length) return pointer + offset - textStart;
            textStart += row.Prefix.Length;
            pointer += row.Prefix.Length + 2;
            foreach (var part in row.Parts)
            {
                if (offset <= textStart + part.Text.Length)
                {
                    var local = offset - textStart;
                    return pointer + (part.Formula is null ? local : local == 0 ? 0 : 1);
                }
                textStart += part.Text.Length;
                pointer += (part.Formula is null ? part.Text.Length : 1) + 2;
            }
            if (offset < textStart + 2) return pointer + 1;
            textStart += 2;
            itemStart = pointer + 2;
        }
        return itemStart + 1;
    }
}
