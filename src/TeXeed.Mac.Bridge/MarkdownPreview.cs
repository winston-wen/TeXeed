using System.Globalization;
using System.Text;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using Markdig;
using Markdig.Renderers;
using Markdig.Renderers.Html.Inlines;
using Markdig.Syntax;
using Markdig.Syntax.Inlines;
using TeXeed.App.Controls;

namespace TeXeed.Mac.Bridge;

internal static class MarkdownPreview
{
    private static readonly MarkdownPipeline Pipeline = new MarkdownPipelineBuilder()
        .UsePreciseSourceLocation().UsePipeTables().UseTaskLists().UseEmphasisExtras()
        .UseCjkFriendlyEmphasis().UseAutoLinks().DisableHtml().Build();

    internal sealed record Result(string Html, IReadOnlyList<Formula> Formulas);

    internal sealed record Formula(string Id, string Source, bool Display, string? Number, string? Reference, bool Parenthesize)
    {
        [JsonIgnore] public string Original { get; init; } = "";
    }

    internal static Result Render(string markdown)
    {
        if (!markdown.Contains('$') && !markdown.Contains('\\')) return new(Markdown.ToHtml(markdown, Pipeline), []);
        var math = new ChatMath();
        math.Prepare(markdown, Pipeline);
        if (math.Tokens.Count == 0) return new(Markdown.ToHtml(markdown, Pipeline), []);

        var original = Markdown.Parse(markdown, Pipeline);
        var protectedSpans = original.Descendants<LinkInline>().SelectMany(link => new[] { link.UrlSpan, link.TitleSpan })
            .Concat(original.Descendants<AutolinkInline>().Select(link => link.Span))
            .Concat(original.Descendants<LinkReferenceDefinition>().Select(reference => reference.Span))
            .Where(span => span.Start > 0 && span.End >= span.Start).OrderBy(span => span.Start).ToArray();
        var replacements = new Dictionary<string, Formula>(StringComparer.Ordinal);
        var prepared = new StringBuilder();
        var copied = 0;
        var protectedIndex = 0;
        foreach (var (id, token) in math.Tokens.OrderBy(pair => pair.Value.OriginalOffset))
        {
            var start = token.OriginalOffset;
            var end = start + token.OriginalLength;
            while (protectedIndex < protectedSpans.Length && protectedSpans[protectedIndex].End < start) protectedIndex++;
            if (protectedIndex < protectedSpans.Length && protectedSpans[protectedIndex].Start < end) continue;
            var number = token.Reference is { } reference ? math.Labels.GetValueOrDefault(reference) : token.Number;
            replacements[id] = new Formula(id, token.Source, token.Display, number, token.Reference, token.Parenthesize)
            {
                Original = markdown[start..end]
            };
            // Keep the original block indentation; inserting display breaks here
            // would pull formulas out of nested lists and block quotes.
            prepared.Append(markdown, copied, start - copied).Append(id);
            copied = end;
        }
        if (replacements.Count == 0) return new(Markdown.ToHtml(markdown, Pipeline), []);
        prepared.Append(markdown, copied, markdown.Length - copied);

        using var writer = new StringWriter(CultureInfo.InvariantCulture);
        var renderer = new HtmlRenderer(writer);
        Pipeline.Setup(renderer);
        var formulas = new FormulaRenderer(math.Prefix, replacements);
        renderer.ObjectRenderers.Replace<LiteralInlineRenderer>(formulas);
        renderer.Render(Markdown.Parse(prepared.ToString(), Pipeline));
        return new(writer.ToString(), formulas.Rendered);
    }

    private sealed class FormulaRenderer(string prefix, Dictionary<string, Formula> formulas) : LiteralInlineRenderer
    {
        private readonly Regex markers = new(Regex.Escape(prefix) + "[0-9]+END", RegexOptions.CultureInvariant);
        internal List<Formula> Rendered { get; } = [];

        protected override void Write(HtmlRenderer renderer, LiteralInline literal)
        {
            var text = literal.Content.ToString();
            var copied = 0;
            foreach (var match in markers.EnumerateMatches(text))
            {
                var id = text.Substring(match.Index, match.Length);
                if (!formulas.TryGetValue(id, out var formula)) continue;
                renderer.WriteEscape(text.AsSpan(copied, match.Index - copied), softEscape: false);
                if (renderer.EnableHtmlForInline)
                {
                    renderer.Write("<span data-texeed-formula=\"").Write(id).Write("\"></span>");
                    Rendered.Add(formula);
                }
                // Markdig disables inline HTML inside image alternative text.
                else renderer.WriteEscape(formula.Original);
                copied = match.Index + match.Length;
            }
            if (copied == 0) base.Write(renderer, literal);
            else renderer.WriteEscape(text.AsSpan(copied), softEscape: false);
        }
    }
}
