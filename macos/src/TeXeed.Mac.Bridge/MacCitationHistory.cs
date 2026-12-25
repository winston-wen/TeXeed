using TeXeed.App.AI;
using TeXeed.App.Controls;

namespace TeXeed.Mac.Bridge;

internal sealed record MacCitationHistory(string TurnId, int TurnNumber, string? VersionId, string RowId)
{
    public IReadOnlyList<AiSelectionPart>? Excerpt { get; init; }

    internal static MacCitationHistory? Resolve(AiConversation source, AiAnswerAnchor anchor, string? linkId)
    {
        var index = source.Turns.FindIndex(turn => turn.Id == anchor.TurnId);
        if (index < 0 || source.Turns[index].RevisionHistory is not { Count: > 1 } history) return null;
        var latest = history[^1];
        if (latest.Id == anchor.CapturedRevisionId || !latest.Sources.TryGetValue(anchor.SegmentId, out var current)) return null;
        var prior = history.Where(version => anchor.CapturedRevisionId is not null
            ? version.Id == anchor.CapturedRevisionId
            : version.Sources.TryGetValue(anchor.SegmentId, out var text) && AiStorage.Hash(text) == anchor.Revision).ToArray();
        if (prior.Length == 0 || !prior[0].Sources.TryGetValue(anchor.SegmentId, out var captured) || captured == current) return null;

        var owner = Owner(prior[0], linkId) ?? MacRevisionText.LocateQuoteRow(prior[0], anchor);
        if (owner is null || !ChangedExcerpt(anchor, owner, prior[0], latest, linkId)) return null;
        // Old anchors identify the segment only. Show the immutable quote when the turn's historical version is ambiguous.
        return new(anchor.TurnId, index + 1, prior.Length == 1 ? prior[0].Id : null, owner.Id)
        {
            Excerpt = prior.Length > 1 ? AiReferencePresentation.Excerpt(anchor)
                .Select(part => new AiSelectionPart(part.Formula ? "formula" : "text", part.Text)
                    { Display = part.Formula ? part.Display : null, CopyTex = part.CopyTex }).ToArray() : null
        };
    }

    private static AiRevisionRow? Owner(AiTurnRevision version, string? linkId) => linkId is null ? null :
        version.Rows.FirstOrDefault(row => row.Links.Any(link => link.Id == linkId));

    private static bool ChangedExcerpt(AiAnswerAnchor anchor, AiRevisionRow owner, AiTurnRevision captured,
        AiTurnRevision latest, string? linkId)
    {
        var currentOwner = Owner(latest, linkId) ?? latest.Rows.FirstOrDefault(row => row.Id == owner.Id);
        var normalized = AiReferencePresentation.NormalizePreview(anchor);
        if (normalized is { PreviewKind: "formula", PreviewSource: { Length: > 0 } formula })
        {
            if (currentOwner?.Text == owner.Text) return false;
            if (currentOwner is null) return true;
            if (AiRevisionText.IsDisplayFormula(currentOwner.Text))
                return !AiEquationIndex.Read(currentOwner.Text).Any(token => token.Display && token.Source == formula);
            return !MarkdownView.RevisionMath(currentOwner.Text, 0).Tokens.Values.Any(token => token.Reference is null && token.Source == formula);
        }

        var quote = anchor.Quote.Trim().ReplaceLineEndings("\n");
        if (quote.Length == 0) return false;
        if (Visible(owner).Contains(quote, StringComparison.Ordinal))
        {
            if (currentOwner is null) return true;
            if (currentOwner.Text == owner.Text) return false;
            if (currentOwner.Links.FirstOrDefault(link => link.Id == linkId) is { } end)
            {
                var visible = AiRevisionText.SelectionText(currentOwner.Text);
                var boundary = visible.Ends.FindLastIndex(sourceEnd => sourceEnd <= end.Offset) + 1;
                return !visible.Text[..boundary].ReplaceLineEndings("\n").TrimEnd().EndsWith(quote, StringComparison.Ordinal);
            }
            return !Visible(currentOwner).Contains(quote, StringComparison.Ordinal);
        }
        return Joined(captured).Contains(quote, StringComparison.Ordinal) && !Joined(latest).Contains(quote, StringComparison.Ordinal);

        static string Visible(AiRevisionRow row) => AiRevisionText.SelectionText(row.Text).Text.ReplaceLineEndings("\n");
        string Joined(AiTurnRevision version) => string.Join("\n", version.Rows.Where(row => row.SegmentId == anchor.SegmentId).Select(Visible));
    }
}

internal static partial class Program
{
    private static object ReadRevisionHistory(string root, BridgeRequest request)
    {
        var conversation = FindConversation(AiStorage.Load(root), Required(request.ConversationId, "conversationId"));
        var turnId = Required(request.TurnId, "turnId");
        var index = conversation.Turns.FindIndex(turn => turn.Id == turnId);
        if (index < 0) throw new InvalidOperationException("找不到指定轮次。");
        var turn = conversation.Turns[index];
        var versions = turn.RevisionHistory is { Count: > 0 } ? turn.RevisionHistory : [Original()];
        var selected = request.RevisionHistoryVersion is { } versionId
            ? versions.LastOrDefault(version => version.Id == versionId) ?? throw new InvalidOperationException("找不到批注时的版本。")
            : versions[^1];
        var source = selected.Sources.Count > 0 ? string.Join("\n\n", selected.Sources.Values) : AiRevisionText.Source(selected.Rows);
        var segment = ReadingSegments([new MacAnswerSegment("history", source, selected.Id, IsRevision: selected.Id != "original")])[0];
        if (selected.EquationPreviews is { } previews && segment.Presentation is { } layout)
        {
            var formulas = layout.Formulas.Select(formula => formula.Reference is not null &&
                previews.TryGetValue(formula.Start, out var preview) && preview.Reference == formula.Reference
                ? formula with
                {
                    Number = preview.Caption,
                    HistoricalPreview = preview,
                    Target = layout.Formulas.FirstOrDefault(item => item.Display && item.Start == preview.LocalOffset &&
                                                                     item.Source == preview.Source) is { } target
                        ? new(turn.Id, segment.Id, target.Start, target.Length) : null
                }
                : formula).ToArray();
            segment = segment with { Presentation = layout with { Formulas = formulas } };
        }
        MacHiddenRange? row = null;
        if (request.RevisionHistoryRow is { } rowId)
        {
            var matched = AiRevisionText.DisplayRanges(source, selected.Rows).FirstOrDefault(item => item.Row.Id == rowId);
            if (matched.Row is not null) row = new(matched.Start, matched.End - matched.Start);
        }
        return new { TurnId = turn.Id, TurnNumber = index + 1, VersionId = selected.Id, Segment = segment, Row = row,
            Versions = versions.AsEnumerable().Reverse().Select(version => new { version.Id, version.At, version.Author }) };

        AiTurnRevision Original()
        {
            var segments = AiRevisionText.Segments(turn).ToArray();
            return new("original", "ai", turn.AnsweredAt ?? turn.CreatedAt, segments.SelectMany(item => AiRevisionText.Parse(item.Id, item.Text)).ToList())
                { Sources = segments.ToDictionary(item => item.Id, item => item.Text), EquationPreviews = AiRevisionEquationLinks.Capture(conversation, turn) };
        }
    }
}
