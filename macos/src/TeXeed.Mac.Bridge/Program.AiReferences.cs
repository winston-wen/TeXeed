using TeXeed.App.AI;
using TeXeed.App.Controls;
using TeXeed.Core;

namespace TeXeed.Mac.Bridge;

internal static partial class Program
{
    private const int MaximumQuoteLength = 40_000;
    private const int MaximumReferenceImageBytes = 8_000_000;

    private sealed record MacAnswerSelection(string TurnId, string SegmentId, int Offset, int Length, string Quote, string Revision);
    private sealed record MacSourceQuote(string File, int StartLine, int EndLine, int Offset, string Text, string Revision);
    private sealed record MacBookmarkPosition(double X, double Y);
    private sealed record MacAnnotation(string Kind, MacAnswerSelection? Answer, MacSourceQuote[]? Sources, AiPdfBlock[]? PdfBlocks,
        string? PdfRevision, AiPastedImage[]? Images, string? PdfPath, string? SourceConversationId = null, bool MarkedSource = false);
    private sealed record MacImageEdit(AiPastedImage? Add, int? RemoveIndex, string? ExpectedHash);
    private sealed record MacInlineReferenceDraft(string Id, string Text, AiPastedImage[]? AddedImages, bool? Selected,
        MacImageEdit[]? ImageEdits);
    private sealed record MacAnswerSegment(string Id, string Text, string Revision, Dictionary<string, int>? LinkOffsets = null,
        MacAnswerPresentation? Presentation = null, MacHiddenRange[]? Hidden = null,
        [property: System.Text.Json.Serialization.JsonIgnore] bool IsRevision = false, string Kind = "final");

    private static async Task<object> ExecuteAiReferenceAsync(string root, BridgeRequest request, CancellationToken ct)
    {
        using var access = await OpenNotebookLockAsync(root, ct);
        var book = AiStorage.Load(root);
        var conversation = FindConversation(book, Required(request.ConversationId, "conversationId"));
        switch (request.Command)
        {
            case BridgeCommand.AiAnnotationDetail:
            {
                var entry = FindReferenceEntry(conversation, request.ReferenceId);
                return new { Reference = ReferenceSnapshot(book, conversation, entry), EntryVersion = EntryVersion(entry),
                    Images = entry.HasAttachmentImages ? [] : entry.Images.ToArray(),
                    PdfPreviewImage = entry.PdfBlocks.FirstOrDefault()?.ImageBase64,
                    AdditionalPdfPreviews = entry.PdfBlocks.Skip(1).Select(block => block.ImageBase64).ToArray() };
            }
            case BridgeCommand.AiBranch:
                conversation = CreateAiBranch(root, book, conversation, Required(request.AnswerSelection, "answerSelection"));
                break;
            case BridgeCommand.AiBookmarkAdd:
            {
                var label = request.Text?.Trim();
                if (string.IsNullOrEmpty(label) || label.Length > 120) throw new ArgumentException("请输入有效的标签名称。");
                var selection = Required(request.AnswerSelection, "answerSelection");
                var (_, anchor, before, after) = selection.SegmentId.StartsWith("@question:", StringComparison.Ordinal)
                    ? ResolveQuestionBookmark(conversation, selection)
                    : ResolveAnswerSelection(root, conversation, selection, includeImagePreview: false);
                conversation.Bookmarks.Add(new() { Label = label, Anchor = anchor, ContextBefore = before, ContextAfter = after });
                break;
            }
            case BridgeCommand.AiBookmarkUpdate:
            {
                if (request.BookmarkSort is { } sort)
                {
                    if (sort is not ("document" or "alphabetical")) throw new ArgumentException("请选择有效的书签排序。");
                    conversation.BookmarkSort = sort;
                }
                if (request.BookmarkPosition is { } position)
                {
                    if (!double.IsFinite(position.X) || !double.IsFinite(position.Y)) throw new ArgumentException("书签按钮位置无效。");
                    conversation.BookmarkBallX = Math.Clamp(position.X, 0, 1);
                    conversation.BookmarkBallY = Math.Clamp(position.Y, 0, 1);
                }
                if (request.BookmarkId is { } id) conversation.Bookmarks.RemoveAll(bookmark => bookmark.Id == id);
                break;
            }
            case BridgeCommand.AiEntriesSelectAll:
                foreach (var entry in conversation.Entries)
                {
                    entry.Selected = true;
                    entry.ReferenceSelected = true;
                    entry.AttachmentSelected = true;
                }
                break;
            case BridgeCommand.AiEntriesClearDone:
                conversation.Entries.RemoveAll(entry => entry.State == "已完成" && !AiSessionExcerptReferences.IsBranchOrigin(conversation, entry));
                break;
            case BridgeCommand.AiAnnotationAdd:
            {
                if (conversation.Entries.Count >= 100) throw new ArgumentException("请先提交或整理待发送条目。");
                var annotation = Required(request.Annotation, "annotation");
                var source = annotation.Kind == "answer" && annotation.SourceConversationId is { } sourceId
                    ? FindConversation(book, sourceId) : conversation;
                var entry = await CreateAnnotationAsync(root, source, annotation, ct);
                entry.Question = ValidateDraft(request.Text ?? "");
                conversation.Entries.Add(entry);
                break;
            }
            case BridgeCommand.AiAnnotationUpdate:
            {
                if (request.ReferenceDrafts is { Length: > 0 } drafts)
                {
                    if (drafts.Length > 100 || drafts.Select(draft => draft.Id).Distinct().Count() != drafts.Length)
                        throw new ArgumentException("批注写入包含重复或过多的条目。");
                    // Validate the whole batch before changing the persisted notebook.
                    var edits = drafts.Select(draft =>
                    {
                        var target = FindReferenceEntry(conversation, draft.Id);
                        AiPastedImage[]? images = null;
                        if (draft.AddedImages is { Length: > 0 } || draft.ImageEdits is { Length: > 0 })
                        {
                            var next = target.HasAttachmentImages ? new List<AiPastedImage>() : target.Images.ToList();
                            if (draft.AddedImages is { } added) next.AddRange(added);
                            foreach (var change in draft.ImageEdits ?? [])
                            {
                                if (change.RemoveIndex is { } index)
                                {
                                    if (change.Add is not null || index < 0 || index >= next.Count ||
                                        Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(
                                            System.Text.Encoding.UTF8.GetBytes(next[index].ImageBase64))) != change.ExpectedHash)
                                        throw new ArgumentException("批注图片已经变化，请重新打开引用列表。");
                                    next.RemoveAt(index);
                                }
                                else next.Add(change.Add ?? throw new ArgumentException("缺少批注图片。"));
                            }
                            images = ValidateReferenceImages([.. next]);
                        }
                        return (Target: target, Text: ValidateDraft(draft.Text), Images: images, draft.Selected);
                    }).ToArray();
                    foreach (var edit in edits)
                    {
                        edit.Target.Question = edit.Text;
                        if (edit.Images is not null)
                        {
                            // Legacy references can also own independent attachments. Keep their selection and order.
                            if (edit.Target.HasAttachmentImages && edit.Images.Length > 0)
                            {
                                var original = edit.Target;
                                var attachment = new AiEntry
                                {
                                    Title = original.Title, EntryKind = "attachment", Selected = original.Selected,
                                    AttachmentSelection = original.AttachmentSelection,
                                    Images = new(original.Images), Files = [.. original.Files],
                                    AdditionalData = original.AdditionalData is null ? null : new(original.AdditionalData)
                                };
                                conversation.Entries.Insert(conversation.Entries.IndexOf(original) + 1, attachment);
                                original.Files.Clear();
                                original.EntryKind = "reference";
                                original.AttachmentSelection = false;
                            }
                            if (!edit.Target.HasAttachmentImages) edit.Target.Images = new(edit.Images);
                        }
                        if (edit.Selected is { } selection) edit.Target.ReferenceSelected = selection;
                    }
                    break;
                }
                var entry = FindReferenceEntry(conversation, request.ReferenceId);
                CheckEntryVersions(conversation, request, all: false);
                if (request.Text is { } text) entry.Question = ValidateDraft(text);
                if (request.ReferenceSelected is { } selected) entry.ReferenceSelected = selected;
                if (request.Annotation?.Images is { } images)
                {
                    if (entry.HasAttachmentImages) throw new ArgumentException("请在附件列表中管理独立图片。");
                    entry.Images = new(ValidateReferenceImages(images));
                }
                break;
            }
            case BridgeCommand.AiAnnotationRemove:
            {
                var entry = FindReferenceEntry(conversation, request.ReferenceId);
                if (AiSessionExcerptReferences.IsBranchOrigin(conversation, entry)) throw new InvalidOperationException("无法删除追问出处。");
                RemoveReferencePart(conversation, entry);
                break;
            }
            case BridgeCommand.AiPermission:
                conversation.Permission = request.Permission ?? throw new ArgumentException("请选择会话权限。");
                break;
        }
        if (request.PreserveActiveConversation != true) book.ActiveConversationId = conversation.Id;
        conversation.UpdatedAt = DateTimeOffset.UtcNow;
        AiStorage.Save(root, book);
        if (request.Command == BridgeCommand.AiBranch)
        {
            var rendered = request.PreserveActiveConversation == true ? request.ConversationId : conversation.Id;
            return NotebookSnapshot(book, rendered, branchConversationId: conversation.Id);
        }
        return NotebookSnapshot(book, conversation.Id, selectedBodyOnly: request.SelectedBodyOnly == true);
    }

    private static AiEntry FindReferenceEntry(AiConversation conversation, string? id) =>
        conversation.Entries.FirstOrDefault(entry => entry.Id == id && entry.HasReference)
        ?? throw new InvalidOperationException("找不到该批注。");

    private static AiConversation CreateAiBranch(string root, AiNotebook book, AiConversation parent, MacAnswerSelection selection)
    {
        var (turn, anchor, before, after) = ResolveAnswerSelection(root, parent, selection);
        var position = parent.Turns.IndexOf(turn);
        var branch = new AiConversation
        {
            ParentConversationId = parent.Id,
            Title = string.Concat(anchor.Quote.EnumerateRunes().Take(16)),
            BranchAnchor = anchor,
            BranchContextBefore = before,
            BranchContextAfter = after,
            SelectedModelId = parent.SelectedModelId,
            SelectedReasoningEffort = parent.SelectedReasoningEffort,
            ModelPreferenceExplicit = parent.ModelPreferenceExplicit,
            Permission = parent.Permission,
            InheritedTurns = parent.InheritedTurns.Concat(parent.Turns.Take(position + 1))
                .Select(item => item.Snapshot() with { UserRevisionDraft = null, RevisionRequest = null }).ToList(),
            Entries = [AiSessionExcerptReferences.Create(parent.Id, anchor, before, after, protectOrigin: true)]
        };
        book.Conversations.Add(branch);
        return branch;
    }

    private static async Task<AiEntry> CreateAnnotationAsync(string root, AiConversation conversation, MacAnnotation input, CancellationToken ct)
    {
        AiEntry entry;
        switch (input.Kind)
        {
            case "note":
                entry = new AiEntry();
                break;
            case "answer":
            {
                var (_, anchor, before, after) = ResolveAnswerSelection(root, conversation, Required(input.Answer, "annotation.answer"));
                entry = AiSessionExcerptReferences.Create(conversation.Id, anchor, before, after);
                entry.Title = "AI 回答批注";
                break;
            }
            case "source":
            {
                var sources = input.Sources ?? [];
                if (sources.Length == 0 || sources.Length > 32 || sources.Sum(source => (long)source.Text.Length) > MaximumQuoteLength)
                    throw new ArgumentException("请选择不超过 4 万字符的源码。");
                var service = new ProjectService();
                entry = new AiEntry();
                foreach (var source in sources)
                {
                    if (string.IsNullOrWhiteSpace(source.Text) || source.Offset < 0 || source.StartLine < 1 || source.EndLine < source.StartLine ||
                        !IsHash(source.Revision)) throw new ArgumentException("源码选区无效。");
                    var file = await service.ReadEditableFileAsync(root, source.File, ct);
                    entry.Sources.Add(new(file.RelativePath, source.StartLine, source.EndLine, source.Offset, source.Text, source.Revision));
                }
                var first = entry.Sources[0];
                var line = input.MarkedSource ? $":{first.StartLine}" : "";
                entry.Title = $"{Path.GetFileName(first.File)}{line} · 源码批注";
                break;
            }
            case "pdf":
            {
                var blocks = input.PdfBlocks ?? [];
                if (blocks.Length == 0 || blocks.Length > 16 || blocks.Select(block => block.Page).Distinct().Count() > 3 ||
                    !IsHash(input.PdfRevision))
                    throw new ArgumentException("请选择不超过 3 页、16 个区块的 PDF 区域。");
                var total = 0;
                foreach (var block in blocks)
                {
                    if (block.Page <= 0 || !double.IsFinite(block.X) || !double.IsFinite(block.Y) ||
                        !double.IsFinite(block.Width) || !double.IsFinite(block.Height) || block.Width <= 0 || block.Height <= 0)
                        throw new ArgumentException("PDF 区域无效。");
                    total += PngLength(block.ImageBase64, MaximumReferenceImageBytes - total);
                }
                entry = new AiEntry { Title = $"PDF 第 {blocks.Min(block => block.Page)}–{blocks.Max(block => block.Page)} 页 · 区域",
                    PdfRevision = input.PdfRevision!, PdfBlocks = [.. blocks] };
                if (input.PdfPath is { Length: > 0 } path)
                {
                    var relative = Path.GetRelativePath(root, Path.GetFullPath(path, root));
                    if (!Path.IsPathRooted(relative) && relative != ".." && !relative.StartsWith(".." + Path.DirectorySeparatorChar, StringComparison.Ordinal))
                        entry.AdditionalData = new() { ["__texeed_mac_pdf_source_v1"] = System.Text.Json.JsonSerializer.SerializeToElement(relative) };
                }
                break;
            }
            default: throw new ArgumentException("未知的批注来源。");
        }
        entry.ReferenceSelected = true;
        if (input.Images is { } images) entry.Images = new(ValidateReferenceImages(images));
        return entry;
    }

    private static AiPastedImage[] ValidateReferenceImages(AiPastedImage[] images)
    {
        long encoded = 0;
        foreach (var image in images)
        {
            var bytes = PngLength(image.ImageBase64, 8 * 1024 * 1024);
            if (encoded + bytes * 4 / 3 > 16 * 1024 * 1024)
                throw new ArgumentException("单张图片最多 8 MB，一条批注的图片合计最多约 12 MB。");
            encoded += image.ImageBase64.Length;
        }
        return images;
    }

    private static int PngLength(string base64, int maximum)
    {
        if (maximum < 8 || base64.Length > ((long)maximum + 2) / 3 * 4)
            throw new ArgumentException("批注的截图过大，请缩小选区。");
        var bytes = Convert.FromBase64String(base64);
        if (bytes.Length > maximum || !bytes.AsSpan().StartsWith(new byte[] { 137, 80, 78, 71, 13, 10, 26, 10 }))
            throw new ArgumentException("批注图片必须为有效的 PNG，且在规定大小内。");
        return bytes.Length;
    }

    private static bool IsHash(string? hash) => hash?.Length == 64 && hash.All(Uri.IsHexDigit);

    private static (AiTurn Turn, AiAnswerAnchor Anchor, string Before, string After) ResolveQuestionBookmark(
        AiConversation conversation, MacAnswerSelection selection)
    {
        var turn = conversation.Turns.FirstOrDefault(item => item.Id == selection.TurnId)
            ?? throw new InvalidOperationException("找不到该提问。");
        if (SentQuestion(turn) is { } citation && citation.SegmentId == selection.SegmentId &&
            citation.Revision == selection.Revision)
            return ResolveCitationBookmark(turn, citation, selection);
        if (selection.SegmentId != "@question:0")
            throw new ArgumentException("引文选区已改变，请重新选择。");
        var source = QuestionText(turn);
        var legacy = turn.Prompt ?? turn.Question;
        if (AiStorage.Hash(legacy) == selection.Revision) source = legacy;
        var revision = AiStorage.Hash(source);
        var start = selection.Offset;
        if (selection.Revision != revision || start < 0 || selection.Length is < 1 or > MaximumQuoteLength ||
            start > source.Length - selection.Length || string.IsNullOrWhiteSpace(selection.Quote) ||
            !source.AsSpan(start, selection.Length).SequenceEqual(selection.Quote.AsSpan()))
            throw new ArgumentException("提问选区已改变，请重新选择。");
        var end = start + selection.Length;
        var anchor = new AiAnswerAnchor(turn.Id, selection.SegmentId, start, selection.Length, selection.Quote, revision)
            { TextOffset = start };
        return (turn, anchor, source[Math.Max(0, start - 48)..start], source[end..Math.Min(source.Length, end + 48)]);
    }

    private static bool HasStoppedAnswer(AiTurn turn) =>
        turn.EndedAt is not null && turn.EndReason is ("user" or "program") && turn.InputAttemptId is null;

    private static (AiTurn Turn, AiAnswerAnchor Anchor, string Before, string After) ResolveAnswerSelection(string root, AiConversation conversation,
        MacAnswerSelection selection, bool includeImagePreview = true)
    {
        var turn = conversation.Turns.FirstOrDefault(item => item.Id == selection.TurnId &&
                       (!item.IsIncomplete || HasStoppedAnswer(item)))
            ?? throw new InvalidOperationException("请在已保存的回答中选择文字。");
        var part = AnswerSegments(turn).FirstOrDefault(segment => segment.Id == selection.SegmentId)
            ?? throw new InvalidOperationException("回答的来源段落已改变，请重新选择。");
        if (part.Revision != selection.Revision || selection.Offset < 0 || selection.Length is < 1 or > MaximumQuoteLength ||
            selection.Offset > part.Text.Length - selection.Length ||
            !part.Text.AsSpan(selection.Offset, selection.Length).SequenceEqual(selection.Quote.AsSpan()) ||
            string.IsNullOrWhiteSpace(selection.Quote))
            throw new ArgumentException("回答选区已改变，请重新选择。");

        var (semanticText, starts, ends) = AiRevisionText.SelectionText(part.Text);
        var rawStart = selection.Offset;
        var rawEnd = selection.Offset + selection.Length;
        var linkDocument = part.Text.AsSpan(rawStart, selection.Length).StartsWith("![", StringComparison.Ordinal)
            ? Markdig.Markdown.Parse(part.Text, ChatMarkdown.ReadingPipeline) : null;
        var image = linkDocument is null ? null : ReadingLinks(part.Text, linkDocument)?.FirstOrDefault(link =>
            link.ImageAlternative is not null && link.Start == rawStart && link.Length == selection.Length);
        if (image is not null && ReadingImageUri(root, image.Destination) is { } uri)
        {
            var imageBefore = part.Text[Math.Max(0, rawStart - 32)..rawStart];
            var imageAfter = part.Text[rawEnd..Math.Min(part.Text.Length, rawEnd + 32)];
            var imageAnchor = new AiAnswerAnchor(turn.Id, part.Id, rawStart, selection.Length,
                ("[图片] " + image.ImageAlternative).Trim(), part.Revision)
            {
                TextOffset = ends.FindIndex(end => end > rawStart),
                CapturedRevisionId = includeImagePreview ? turn.RevisionHistory?.LastOrDefault()?.Id ?? "original" : null,
                PreviewBefore = includeImagePreview ? imageBefore : null,
                PreviewAfter = includeImagePreview ? imageAfter : null,
                PreviewKind = includeImagePreview ? "image" : null,
                PreviewSource = includeImagePreview ? image.ImageAlternative?.Trim() : null,
                PreviewImageUri = includeImagePreview ? uri.AbsoluteUri : null
            };
            return (turn, imageAnchor, imageBefore, imageAfter);
        }
        var tokens = ReadingMath(part.Text, linkDocument);
        var formulas = tokens.Where(token => token.Reference is null &&
            token.OriginalOffset < rawEnd && token.OriginalOffset + token.OriginalLength > rawStart).ToArray();
        foreach (var formula in formulas)
        {
            rawStart = Math.Min(rawStart, formula.OriginalOffset);
            rawEnd = Math.Max(rawEnd, formula.OriginalOffset + formula.OriginalLength);
        }
        if (rawEnd - rawStart > MaximumQuoteLength) throw new ArgumentException("含完整公式的引文超过长度限制，请缩小选区。");
        var semanticOffset = ends.FindIndex(end => end > rawStart);
        var selectedTable = ReadingTables(part.Text, tokens)
            .FirstOrDefault(item => rawStart >= item.Start && rawEnd <= item.Start + item.Length);
        string Visible(int start, int end)
        {
            if (selectedTable is not null) return TableExcerpt(part.Text, selectedTable, start, end);
            var first = ends.FindIndex(at => at > start);
            if (first < 0) return part.Text[start..end];
            var last = starts.FindIndex(at => at >= end);
            return semanticText[first..(last < 0 ? semanticText.Length : Math.Max(first, last))];
        }

        var soleFormula = formulas.Length == 1 && formulas[0].OriginalLength == rawEnd - rawStart ? formulas[0] : null;
        var quote = soleFormula switch
        {
            { Display: true } display => "$$" + display.Source + (display.Label is null ? "" : @"\label{" + display.Label + "}") + @"\tag{" + display.Number + "}$$",
            { } inline => "$" + inline.Source + "$",
            _ => Visible(rawStart, rawEnd)
        };
        if (string.IsNullOrWhiteSpace(quote)) quote = part.Text[rawStart..rawEnd];
        var before = part.Text[Math.Max(0, rawStart - 48)..rawStart];
        var after = part.Text[rawEnd..Math.Min(part.Text.Length, rawEnd + 48)];
        var table = soleFormula is null && selectedTable is not null && IsWholeTableSelection(selectedTable, rawStart, rawEnd)
            ? selectedTable : null;
        var tableMarkup = table is null ? null : part.Text.Substring(table.Start, table.Length);
        List<AiSelectionPart>? preview = null;
        if (table is null && soleFormula is null && formulas.Length > 0)
        {
            preview = [];
            var at = rawStart;
            foreach (var formula in formulas)
            {
                if (formula.OriginalOffset > at)
                    preview.Add(new("text", Visible(at, formula.OriginalOffset)));
                preview.Add(new("formula", formula.Source)
                {
                    Display = formula.Display,
                    CopyTex = formula.CopyTex == formula.Source ? null : formula.CopyTex
                });
                at = formula.OriginalOffset + formula.OriginalLength;
            }
            if (at < rawEnd) preview.Add(new("text", Visible(at, rawEnd)));
        }
        var anchor = new AiAnswerAnchor(turn.Id, part.Id, rawStart, rawEnd - rawStart, quote.Trim(), part.Revision)
        {
            TextOffset = semanticOffset, CapturedRevisionId = turn.RevisionHistory?.LastOrDefault()?.Id ?? "original",
            PreviewBefore = before, PreviewAfter = after,
            PreviewKind = soleFormula is null ? null : "formula", PreviewSource = soleFormula?.Source, PreviewNumber = soleFormula?.Number,
            PreviewTableMarkdown = tableMarkup, PreviewParts = preview
        };
        return (turn, anchor, before, after);
    }

    // Map the selected raw ranges to the cells before parsing their local inline
    // text. Markdig table literals can use their own temporary text buffers.
    private static string TableExcerpt(string source, MacReadingTable table, int start, int end)
    {
        var cells = table.Rows.SelectMany(row => row);
        var fragments = new List<string>();
        foreach (var cell in cells)
        {
            var low = Math.Max(start, cell.Start);
            var high = Math.Min(end, cell.Start + cell.Length);
            if (high <= low) continue;
            var fragment = source[low..high];
            var body = fragment.Trim();
            if (body.Length == 0) { fragments.Add(fragment); continue; }
            var leading = fragment.Length - fragment.TrimStart().Length;
            var trailing = fragment.Length - fragment.TrimEnd().Length;
            var picture = body.StartsWith("![", StringComparison.Ordinal)
                ? ReadingLinks(body, Markdig.Markdown.Parse(body, ChatMarkdown.ReadingPipeline))?
                    .FirstOrDefault(link => link.Start == 0 && link.Length == body.Length && link.ImageAlternative is not null)
                : null;
            var visible = picture is not null ? ("[图片] " + picture.ImageAlternative).Trim()
                : AiRevisionText.SelectionText(body).Text;
            fragments.Add(fragment[..leading] + (visible.Length > 0 ? visible : body) + fragment[(fragment.Length - trailing)..]);
        }
        return fragments.Count > 0 ? string.Join("\r\n", fragments) : source[start..end];
    }

    private static MacAnswerSegment? DraftBranchTablePreview(AiConversation conversation)
    {
        if (conversation.Turns.Count != 0 || conversation.LastSentAt is not null || conversation.ParentConversationId is null ||
            conversation.BranchAnchor is not { PreviewTableMarkdown: { Length: > 0 } markdown } anchor ||
            markdown.Length > MaximumQuoteLength) return null;
        var segment = ReadingSegments([new MacAnswerSegment("@draft-origin-table", markdown, anchor.Revision)])[0];
        return segment.Presentation?.Tables.Length > 0 ? segment : null;
    }

    private static bool IsWholeTableSelection(MacReadingTable table, int start, int end)
    {
        if (start < table.Start || end > table.Start + table.Length) return false;
        var visible = table.Rows.SelectMany(row => row).Where(cell => cell.Length > 0).ToArray();
        return visible.Length > 0 && start <= visible[0].Start && end >= visible[^1].Start + visible[^1].Length;
    }

    private static MacAnswerSegment[] AnswerSegments(AiTurn turn)
    {
        var segments = AiRevisionText.Segments(turn).ToArray();
        var version = AiRevisionText.SourceVersion(turn, segments);
        var revised = turn.RevisionHistory?.LastOrDefault()?.Rows;
        return revised is null
            ? segments.Where(segment => segment.Kind is "text" or "final")
                .Select(segment => new MacAnswerSegment(segment.Id, segment.Text, version, Kind: segment.Kind)).ToArray()
            : RevisionAnswerSegments(revised, version, segments);
    }

    private static MacAnswerSegment[] RevisionAnswerSegments(IReadOnlyList<AiRevisionRow> rows, string version,
        IReadOnlyList<AiSegment> segments, bool showEmptyRows = false) => rows.GroupBy(row => row.SegmentId).Select(group =>
    {
        var segmentRows = group.ToArray();
        var source = AiRevisionText.Source(segmentRows, showEmptyRows: showEmptyRows);
        var links = new Dictionary<string, int>(StringComparer.Ordinal);
        foreach (var (row, start, end) in AiRevisionText.DisplayRanges(source, segmentRows))
        {
            var index = AiRevisionText.Markup(row).IndexOf(row.Text, StringComparison.Ordinal);
            foreach (var link in row.Links)
                links.TryAdd(link.Id, Math.Clamp(start + Math.Max(0, index) + link.Offset, start, end));
        }
        var kind = segments.FirstOrDefault(segment => segment.Id == group.Key)?.Kind ?? "final";
        return new MacAnswerSegment(group.Key, source, version, links, IsRevision: true, Kind: kind);
    }).ToArray();

    private static string CurrentAnswer(AiTurn turn) => turn.RevisionHistory is { Count: > 0 }
        ? string.Join("\n\n", AnswerSegments(turn).Select(segment => segment.Text)) : turn.Answer;

    private static object PendingDocumentAnnotations(AiConversation conversation) => new
    {
        ConversationId = conversation.Id,
        Entries = conversation.Entries.Select((entry, index) => (entry, number: index + 1))
            .Where(item => item.entry.State is not ("已完成" or "提交中") &&
                (item.entry.Sources.Count > 0 || item.entry.PdfBlocks.Count > 0))
            .Select(item => new
            {
                item.entry.Id, item.number, item.entry.Sources,
                PdfRevision = item.entry.PdfBlocks.Count > 0 ? item.entry.PdfRevision : null,
                PdfRegion = item.entry.PdfBlocks.FirstOrDefault() is { } block
                    ? new { block.Page, block.X, block.Y, block.Width, block.Height, block.PointX, block.PointY }
                    : null
            })
    };

    private static object ReferenceSnapshot(AiNotebook book, AiConversation conversation, AiEntry entry, string? ownerId = null,
        bool includeHistory = false, int? readingNumber = null, int? entryNumber = null)
    {
        AiSessionExcerptReferences.TryResolve(book, entry, out var source, out _, out _);
        var origin = AiSessionExcerptReferences.IsBranchOrigin(conversation, entry);
        var citationHistory = includeHistory && source is not null && entry.AnswerAnchor is { } anchor
            ? MacCitationHistory.Resolve(source, anchor, source.Id == conversation.Id ? ownerId : origin ? conversation.Id : null)
            : null;
        string? pdfPath = entry.AdditionalData?.TryGetValue("__texeed_mac_pdf_source_v1", out var stored) == true &&
            stored.ValueKind == System.Text.Json.JsonValueKind.String ? stored.GetString() : null;
        return new
        {
            entry.Id, entry.Title, entry.State, Text = entry.Question, Selected = entry.ReferenceSelected, Protected = origin,
            AttachmentOnly = !entry.HasReference && entry.HasAttachments, HasReferenceContent = AiAnnotationSubmission.HasReferenceContent(entry),
            OwnerId = ownerId, ReadingNumber = readingNumber, EntryNumber = entryNumber,
            SelectionLocked = false, SourceConversationId = source?.Id,
            entry.AnswerAnchor, CitationHistory = citationHistory, entry.Sources, PdfPath = pdfPath,
            PdfRevision = entry.PdfBlocks.Count > 0 ? entry.PdfRevision : null,
            PdfBlocks = entry.PdfBlocks.Select(block => new { block.Page, block.X, block.Y, block.Width, block.Height, block.PointX, block.PointY }),
            ImageCount = entry.HasAttachmentImages ? 0 : entry.Images.Count
        };
    }

    private static object[] BranchLinks(AiNotebook book, AiConversation conversation)
    {
        var links = book.Conversations.Where(item => item.ParentConversationId == conversation.Id && item.BranchAnchor != null)
            .Select(item => (object)new { item.Id, item.Title, Anchor = item.BranchAnchor! }).ToList();
        for (var number = 0; number < conversation.Turns.Count; number++)
        {
            var turn = conversation.Turns[number];
            for (var index = 0; index < turn.SentAnnotations.Count; index++)
            {
                var item = turn.SentAnnotations[index];
                if (item.AnswerAnchor is not { } anchor ||
                    !AiSessionExcerptReferences.TryResolve(book, item, out var source, out _, out _) || source?.Id != conversation.Id ||
                    !conversation.Turns.Take(number).Any(candidate => candidate.Id == anchor.TurnId)) continue;
                links.Add(new { Id = $"turn:{turn.Id}:{index}", Title = $"[{number + 1}]", Anchor = anchor, TargetTurnId = turn.Id });
            }
        }
        return links.ToArray();
    }

    private static AiEntry MakeSubmissionSnapshot(AiEntry entry, bool reference, bool attachment, int number)
    {
        var snapshot = entry.Snapshot(number);
        snapshot.SentReferencePart = reference;
        snapshot.SentAttachmentPart = attachment;
        if (!attachment)
        {
            snapshot.Files.Clear();
            if (entry.HasAttachmentImages) snapshot.Images.Clear();
            snapshot.AdditionalData?.Remove(AiAttachmentMetadataCompatibility.Key);
            snapshot.AdditionalData?.Remove(AiEntry.MentionTokenKey);
        }
        if (!reference)
        {
            snapshot.AnswerAnchor = null;
            snapshot.Sources.Clear();
            snapshot.PdfBlocks.Clear();
            snapshot.PdfRevision = "";
            if (!entry.HasAttachmentImages) snapshot.Images.Clear();
            snapshot.EntryKind = "attachment";
            snapshot.Question = attachment ? AiFormAttachmentOrigins.Description(snapshot) : "";
        }
        return snapshot;
    }

    private static void RemoveReferencePart(AiConversation conversation, AiEntry entry)
    {
        if (!entry.HasAttachments) { conversation.Entries.Remove(entry); return; }
        if (!entry.HasAttachmentImages) entry.Images.Clear();
        entry.AnswerAnchor = null;
        entry.Sources.Clear();
        entry.PdfBlocks.Clear();
        entry.PdfRevision = "";
        entry.Question = "";
        entry.EntryKind = "attachment";
        entry.ReferenceSelected = false;
    }

    private static void ConsumeSubmission(AiConversation conversation, IReadOnlyList<AiEntry> submitted)
    {
        foreach (var snapshot in submitted)
        {
            var entry = conversation.Entries.FirstOrDefault(item => item.Id == snapshot.Id);
            if (entry is null) continue;
            AiAnnotationSubmission.Consume(conversation, entry, snapshot.SentReferencePart == true, snapshot.SentAttachmentPart == true);
        }
    }
}
