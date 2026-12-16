using System.Text.RegularExpressions;
using Markdig.Syntax;

namespace TeXeed.App.Controls;

// Adapt notation to the single-box renderer. Only the generated projection goes
// through ChatTexInput. The document, clipboard and undo stack retain the author's TeX.
internal static partial class MarkdownMathNotation
{
    [GeneratedRegex(@"(?<!\\)\\(?<key>label|tag)\s*\{(?<name>[\p{L}\p{N}_.: -]{1,128})\}")]
    private static partial Regex Metadata();

    [GeneratedRegex(@"(?<!\\)\\(?<key>eqref|ref)\s*\{(?<name>[\p{L}\p{N}_.: -]{1,128})\}")]
    private static partial Regex Reference();

    [GeneratedRegex(@"(?<!\\)\\Z(?![a-zA-Z])")]
    private static partial Regex Integers();

    internal static string? ReferenceKey(string source, int column = -1)
    {
        foreach (Match match in Reference().Matches(source))
            if (column < 0 || column >= match.Index && column <= match.Index + match.Length)
                return match.Groups["name"].Value;
        return null;
    }

    internal static int FindEquation(string source, string key)
    {
        foreach (var block in Markdig.Markdown.Parse(source, MarkdownDocumentLayout.Pipeline).Descendants<DocumentFormulaBlock>())
        {
            if (block.ContentEnd <= block.ContentStart) continue;
            foreach (Match match in Metadata().Matches(source[block.ContentStart..block.ContentEnd]))
                if (match.Groups["name"].Value == key) return block.Line + 1;
        }
        return 0;
    }

    internal static IReadOnlyDictionary<string, string> Prepare(List<MarkdownBlockDecoration> blocks,
        List<MarkdownInlineDecoration> inlines, IReadOnlyDictionary<string, string>? documentLabels)
    {
        Dictionary<string, string>? labels = null;
        for (var i = 0; i < blocks.Count; i++)
        {
            var block = blocks[i];
            if (block.Kind != MarkdownBlockKind.Math || block.Value is not { } value || !value.Contains('\\')) continue;
            string? label = null, tag = null;
            if (value.Contains(@"\label") || value.Contains(@"\tag"))
                value = Metadata().Replace(value, m =>
                {
                    var name = m.Groups["name"].Value;
                    if (m.Groups["key"].Value == "label") label = name;
                    else tag = name;
                    return "";
                }).Trim();
            tag ??= label;
            if (label != null && tag != null) (labels ??= new()).TryAdd(label, tag);
            if (value.Contains("{align"))
                value = value.Replace(@"\begin{align}", @"\begin{aligned}").Replace(@"\end{align}", @"\end{aligned}")
                    .Replace(@"\begin{align*}", @"\begin{aligned}").Replace(@"\end{align*}", @"\end{aligned}");
            // Blank rows in a Markdown display are spacing, not TeX paragraph breaks.
            if (value.Contains('\n')) value = string.Join("\n", value.Split('\n').Where(s => !string.IsNullOrWhiteSpace(s)));
            blocks[i] = block with { Value = value, EquationTag = tag };
        }

        string Translate(string source)
        {
            if (source.Contains(@"\Z")) source = Integers().Replace(source, @"\mathbb{Z}");
            if (!source.Contains(@"\eqref") && !source.Contains(@"\ref")) return source;
            return Reference().Replace(source, m =>
            {
                var key = m.Groups["name"].Value;
                var number = labels?.GetValueOrDefault(key) ?? documentLabels?.GetValueOrDefault(key) ?? "??";
                if (m.Groups["key"].Value == "eqref") number = "(" + number + ")";
                return @"\text{" + number.Replace("_", @"\_") + "}";
            });
        }

        for (var i = 0; i < blocks.Count; i++)
            if (blocks[i] is { Kind: MarkdownBlockKind.Math, Value: { } value })
                blocks[i] = blocks[i] with { Value = Translate(value) };
        for (var i = 0; i < inlines.Count; i++)
            if (inlines[i] is { Kind: MarkdownInlineKind.Math, Value: { } value } && value.Contains('\\'))
                inlines[i] = inlines[i] with { Value = Translate(value) };
        return labels is null ? System.Collections.ObjectModel.ReadOnlyDictionary<string, string>.Empty : labels;
    }
}
