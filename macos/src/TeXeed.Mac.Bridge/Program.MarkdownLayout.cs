using TeXeed.App.Controls;
using TeXeed.Core;

namespace TeXeed.Mac.Bridge;

internal static partial class Program
{
    private static ProjectIndex DocumentIndex(TexProject project)
    {
        var index = LatexIndexer.Build(project.Files);
        if (!project.IsMarkdown) return index;
        var outline = project.Files.Where(file => file.Kind == ProjectFileKind.Markdown)
            .SelectMany(file => MarkdownDocumentLayout.ReadHeadings(file.Content)
                .Select(heading => new IndexEntry(heading.Title, file.Path, heading.Line, Level: heading.Level)))
            .ToArray();
        return index with { Outline = outline };
    }

    private static object ReadMarkdownLayout(string text)
    {
        Dictionary<int, string>? imageAlternativeText = null;
        var layout = MarkdownDocumentLayout.Parse(text, (offset, alternative) =>
            (imageAlternativeText ??= new())[offset] = alternative);
        var tables = new List<object>();
        foreach (var block in layout.Blocks.Where(block => block.Kind == MarkdownBlockKind.Table))
        {
            var raw = text.Substring(block.Start, block.Length);
            if (MarkdownTableLayout.Parse(block.Value ?? raw) is not { } table) continue;
            tables.Add(new
            {
                block.Start,
                Source = raw,
                table.Columns,
                Rows = table.Rows.Select(row => row.Cells.Select(MarkdownDocumentLayout.BuildLiveCell).ToArray()).ToArray()
            });
        }
        Dictionary<int, int>? mathOperators = null;
        foreach (var item in layout.Inlines)
        {
            if (item.Kind != MarkdownInlineKind.Math || item.Value is not { Length: >= 4 } body ||
                text[item.Start] != '$' || body.AsSpan().ContainsAny(" \t\r\n")) continue;
            var count = ChatInlineBreaks.SpacedOperators(body);
            if (count > 1) (mathOperators ??= new())[item.Start] = count;
        }
        return new { layout.Blocks, MathOperators = mathOperators, Inlines = layout.Inlines.ToArray(), Tables = tables, ImageAlternativeText = imageAlternativeText };
    }
}
