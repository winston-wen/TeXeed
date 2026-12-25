using System.Text.Json;

namespace TeXeed.App.AI;

internal static class AiAnnotationSubmission
{
    internal static bool HasContent(AiEntry entry) =>
        HasContent(entry, entry.SentReferencePart != false, entry.SentAttachmentPart != false);

    // The reference and attachment on one entry can be checked independently.
    internal static bool HasContent(AiEntry entry, bool reference, bool attachment) =>
        attachment && entry.HasAttachments ||
        reference && (!string.IsNullOrWhiteSpace(entry.Question) || entry.Sources.Count > 0 || entry.PdfBlocks.Count > 0 ||
            entry.AnswerAnchor is not null || entry.IsPoint || entry.Images.Count > 0 && !entry.HasAttachmentImages);

    internal static bool HasReferenceContent(AiEntry entry) =>
        !string.IsNullOrWhiteSpace(entry.Question) || entry.Sources.Count > 0 || entry.PdfBlocks.Count > 0 ||
        entry.AnswerAnchor is not null || entry.IsPoint && entry.SentReferencePart != false ||
        entry.Images.Count > 0 && !entry.HasAttachmentImages;

    // Extension data can describe the origin or identity of a selected part.
    // Reference-only snapshots intentionally omit attachment and mention metadata.
    private static bool SameMetadata(AiEntry entry, AiEntry snapshot, bool reference = true, bool attachment = true)
    {
        bool Included(string key) => key switch
        {
            AiEntry.MentionTokenKey or AiAttachmentMetadataCompatibility.Key or AiFormAttachmentOrigins.Key => attachment,
            AiSessionExcerptReferences.MetadataKey or AiSessionExcerptReferences.OriginLockKey => reference,
            _ => true
        };
        var left = entry.AdditionalData;
        var right = snapshot.AdditionalData;
        if (left is null && right is null) return true;
        return (left?.Keys.Count(Included) ?? 0) == (right?.Keys.Count(Included) ?? 0) &&
            (left is null || left.All(pair => !Included(pair.Key) || right is not null &&
                right.TryGetValue(pair.Key, out var value) && JsonElement.DeepEquals(pair.Value, value)));
    }

    internal static (bool Reference, bool Attachment) AcceptedParts(AiEntry entry, AiEntry snapshot)
    {
        if (entry.Id != snapshot.Id || entry.Title != snapshot.Title) return default;
        var sameReference = entry.Question == snapshot.Question && entry.IsPoint == snapshot.IsPoint &&
            entry.PdfRevision == snapshot.PdfRevision && AiAnswerAnchor.SamePayload(entry.AnswerAnchor, snapshot.AnswerAnchor) &&
            entry.AnswerAnchor?.CapturedRevisionId == snapshot.AnswerAnchor?.CapturedRevisionId &&
            entry.Sources.SequenceEqual(snapshot.Sources) && entry.PdfBlocks.SequenceEqual(snapshot.PdfBlocks);
        var sameFiles = entry.Files.SequenceEqual(snapshot.Files);
        var sameImages = entry.Images.SequenceEqual(snapshot.Images);
        if (AiFormAttachmentOrigins.TryGet(snapshot, out _))
            return (false, !entry.HasReference && entry.HasAttachments && snapshot.SentReferencePart != true &&
                snapshot.SentAttachmentPart != false && sameFiles && sameImages && entry.PdfRevision == snapshot.PdfRevision &&
                entry.IsPoint == snapshot.IsPoint && AiFormAttachmentOrigins.MatchesPendingSnapshot(entry, snapshot));
        if (snapshot.SentReferencePart is null && snapshot.SentAttachmentPart is null)
        {
            // Older complete snapshots did not record which parts were sent.
            return sameReference && sameFiles && sameImages && SameMetadata(entry, snapshot)
                ? (entry.HasReference, entry.HasAttachments) : default;
        }
        var referenceImagesMatch = (entry.HasAttachmentImages ? 0 : entry.Images.Count) == (snapshot.HasAttachmentImages ? 0 : snapshot.Images.Count) &&
            (entry.HasAttachmentImages || snapshot.HasAttachmentImages || sameImages);
        var attachmentImagesMatch = (entry.HasAttachmentImages ? entry.Images.Count : 0) == (snapshot.HasAttachmentImages ? snapshot.Images.Count : 0) &&
            (!entry.HasAttachmentImages || sameImages);
        var reference = snapshot.SentReferencePart == true && entry.HasReference && sameReference &&
            entry.ReferenceSelected == snapshot.ReferenceSelected &&
            referenceImagesMatch && SameMetadata(entry, snapshot, attachment: false);
        var attachment = snapshot.SentAttachmentPart == true && entry.HasAttachments && sameFiles &&
            entry.AttachmentSelected == snapshot.AttachmentSelected && attachmentImagesMatch &&
            (entry.HasReference || entry.Question.Length == 0) && SameMetadata(entry, snapshot, reference: false);
        return (reference, attachment);
    }

    internal static bool Consume(AiConversation conversation, AiEntry entry, bool reference, bool attachment)
    {
        if (!reference && !attachment) return false;
        if (reference && AiSessionExcerptReferences.IsBranchOrigin(conversation, entry))
        {
            var selected = entry.ReferenceSelected;
            entry.ReferenceSelected = false; reference = false;
            if (!attachment) return selected;
        }
        var imageIsAttachment = entry.HasAttachmentImages;
        if ((!entry.HasReference || reference) && (!entry.HasAttachments || attachment))
            return conversation.Entries.Remove(entry);
        if (reference)
        {
            entry.AnswerAnchor = null; entry.Sources.Clear(); entry.PdfBlocks.Clear(); entry.PdfRevision = "";
            if (!imageIsAttachment) entry.Images.Clear();
            entry.AdditionalData?.Remove(AiSessionExcerptReferences.MetadataKey);
            entry.Question = ""; entry.EntryKind = "attachment"; entry.ReferenceSelection = false;
        }
        if (attachment)
        {
            entry.Files.Clear(); if (imageIsAttachment) entry.Images.Clear(); entry.AttachmentSelection = false;
            entry.AdditionalData?.Remove(AiEntry.MentionTokenKey);
            entry.AdditionalData?.Remove(AiFormAttachmentOrigins.Key);
        }
        return true;
    }
}
