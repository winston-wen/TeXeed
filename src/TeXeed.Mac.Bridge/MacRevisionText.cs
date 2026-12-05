using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using Markdig.Syntax;
using TeXeed.App.AI;
using TeXeed.App.Controls;

namespace TeXeed.Mac.Bridge;

internal static class MacRevisionText
{
    private sealed record SourceReference(string Id, string Label, AiAnswerAnchor Anchor, string? Before, string? After);

    internal static AiRevisionDraft Begin(AiNotebook book, AiConversation conversation, AiTurn turn)
    {
        var segments = AiRevisionText.Segments(turn).ToArray();
        var latest = turn.RevisionHistory?.LastOrDefault();
        var rows = latest is null ? segments.SelectMany(s => AiRevisionText.Parse(s.Id, s.Text)).ToList() : AiRevisionText.Clone(latest.Rows);
        if (rows.Count == 0 && segments.FirstOrDefault() is { } empty)
            rows.Add(new(empty.Id + "/0", empty.Id, "", 0, false, []));
        var references = References(book, conversation, turn).DistinctBy(item => item.Id).ToDictionary(item => item.Id);
        var assigned = new HashSet<string>(StringComparer.Ordinal);
        foreach (var row in rows)
        {
            row.Links.RemoveAll(link => !references.ContainsKey(link.Id));
            for (var index = 0; index < row.Links.Count; index++)
            {
                var link = row.Links[index];
                row.Links[index] = link with { Label = references[link.Id].Label };
                assigned.Add(link.Id);
            }
        }
        foreach (var reference in references.Values.Where(item => !assigned.Contains(item.Id)))
        {
            var candidates = rows.Where(row => row.SegmentId == reference.Anchor.SegmentId).ToArray();
            if (candidates.Length == 0) continue;
            var (row, offset) = Locate(candidates, reference, latest is not null);
            row.Links.Add(new(reference.Id, offset, reference.Label));
        }
        for (var index = 0; index < rows.Count; index++)
            rows[index] = rows[index] with { Links = rows[index].Links.OrderBy(link => link.Offset).ToList() };
        var sourceVersion = AiRevisionText.SourceVersion(turn, segments);
        var linkVersion = AiStorage.Hash(JsonSerializer.Serialize(rows.SelectMany(row => row.Links).Select(link => link.Id)));
        return new(turn.Id, sourceVersion + "/" + linkVersion, rows);
    }

    private static IEnumerable<SourceReference> References(AiNotebook book, AiConversation conversation, AiTurn turn)
    {
        foreach (var branch in book.Conversations.Where(item => item.ParentConversationId == conversation.Id && item.BranchAnchor?.TurnId == turn.Id))
            yield return new(branch.Id, branch.Title, branch.BranchAnchor!, branch.BranchContextBefore, branch.BranchContextAfter);

        var sourceNumber = conversation.Turns.FindIndex(item => item.Id == turn.Id);
        var globallyUnique = book.Conversations.Count(item => item.Turns.Any(candidate => candidate.Id == turn.Id)) == 1;
        if (sourceNumber >= 0)
        {
            for (var index = sourceNumber + 1; index < conversation.Turns.Count; index++)
            {
                var target = conversation.Turns[index];
                for (var entryIndex = 0; entryIndex < target.SentAnnotations.Count; entryIndex++)
                {
                    var entry = target.SentAnnotations[entryIndex];
                    if (entry.AnswerAnchor is not { } anchor || anchor.TurnId != turn.Id) continue;
                    var before = anchor.PreviewBefore;
                    var after = anchor.PreviewAfter;
                    if (entry.AdditionalData?.ContainsKey(AiSessionExcerptReferences.MetadataKey) == true)
                    {
                        if (!AiSessionExcerptReferences.TryRead(entry, out var reference) || reference!.SourceConversationId != conversation.Id) continue;
                        before = reference.ContextBefore ?? before;
                        after = reference.ContextAfter ?? after;
                    }
                    else if (!globallyUnique) continue;
                    yield return new($"turn:{target.Id}:{entryIndex}", $"[{index + 1}]", anchor, before, after);
                }
            }
        }

        foreach (var bookmark in conversation.Bookmarks.Where(item => item.Anchor?.TurnId == turn.Id &&
                     !item.Anchor.SegmentId.StartsWith("@question:", StringComparison.Ordinal)))
            yield return new("bookmark:" + bookmark.Id, bookmark.Label, bookmark.Anchor!, bookmark.ContextBefore, bookmark.ContextAfter);
    }

    internal static AiRevisionRow? LocateQuoteRow(AiTurnRevision version, AiAnswerAnchor anchor)
    {
        var candidates = version.Rows.Where(row => row.SegmentId == anchor.SegmentId).ToArray();
        return candidates.Length == 0 ? null : Locate(candidates, new("", "", anchor, null, null), version.Id != "original").Row;
    }

    private static (AiRevisionRow Row, int Offset) Locate(AiRevisionRow[] candidates, SourceReference reference, bool revised)
    {
        var anchor = reference.Anchor;
        var quote = anchor.Quote.Trim();
        var before = reference.Before ?? anchor.PreviewBefore ?? "";
        var after = reference.After ?? anchor.PreviewAfter ?? "";
        var joined = string.Join("\n\n", candidates.Select(row => row.Text));
        var sourceOffset = Math.Clamp(anchor.TextOffset, 0, joined.Length);
        var end = !reference.Id.StartsWith("bookmark:", StringComparison.Ordinal);
        if (anchor is { PreviewKind: "formula", PreviewSource.Length: > 0 })
        {
            var matches = AiEquationIndex.Read(joined).Where(item => item.Display && item.Source == anchor.PreviewSource).ToArray();
            var exact = matches.Length == 1 ? matches : matches.Where(item => item.Number == anchor.PreviewNumber).ToArray();
            if (exact.Length == 1) return Position(exact[0].OriginalOffset + (end ? exact[0].OriginalLength : 0));
        }
        var found = Match(joined);
        if (found < 0 || joined.Contains("](", StringComparison.Ordinal) || joined.Contains("][", StringComparison.Ordinal))
        {
            var visible = candidates.Select(row => AiRevisionText.SelectionText(row.Text, revision: revised)).ToArray();
            var position = Match(string.Join("\r\n", visible.Select(item => item.Text)));
            if (position >= 0)
            {
                position += end ? quote.Length - 1 : 0;
                for (var index = 0; index < visible.Length; index++)
                {
                    var item = visible[index];
                    if (position >= 0 && position < item.Text.Length)
                        return (candidates[index], Math.Clamp(end ? item.Ends[position] : item.Starts[position], 0, candidates[index].Text.Length));
                    position -= item.Text.Length + 2;
                }
            }
        }
        return Position((found >= 0 ? found : sourceOffset) + (end ? quote.Length : 0));

        (AiRevisionRow, int) Position(int position)
        {
            foreach (var row in candidates)
            {
                if (position <= row.Text.Length) return (row, Math.Max(0, position));
                position -= row.Text.Length + 2;
            }
            return (candidates[^1], candidates[^1].Text.Length);
        }

        int Match(string text)
        {
            var best = -1;
            var score = -1;
            var nearest = int.MaxValue;
            for (var index = quote.Length == 0 ? -1 : text.IndexOf(quote, StringComparison.Ordinal); index >= 0;
                 index = text.IndexOf(quote, index + 1, StringComparison.Ordinal))
            {
                var left = 0;
                var right = 0;
                while (left < before.Length && left < index && before[^(left + 1)] == text[index - left - 1]) left++;
                while (right < after.Length && index + quote.Length + right < text.Length && after[right] == text[index + quote.Length + right]) right++;
                var distance = Math.Abs(sourceOffset - index);
                if (left + right < score || left + right == score && distance >= nearest) continue;
                score = left + right;
                nearest = distance;
                best = index;
            }
            return best;
        }
    }

    internal static object[] DescribeEditableRows(IReadOnlyList<AiRevisionRow> rows, bool showEmptyRows = false)
    {
        var locations = new Dictionary<string, (int Start, int Length)>(StringComparer.Ordinal);
        foreach (var segment in rows.GroupBy(row => row.SegmentId))
            _ = AiRevisionText.Source(segment.ToArray(), locateRow: (row, start, length) => locations[row.Id] = (start, length),
                showEmptyRows: showEmptyRows);
        return rows.Select(row => Describe(row, RevisionMathScope.Inline, locations[row.Id])).ToArray();
    }

    internal static object Describe(AiRevisionRow row, RevisionMathScope scope, (int Start, int Length)? location = null)
    {
        var agentBlock = scope == RevisionMathScope.All && AiRevisionText.IsAgentEditableBlock(row.Text);
        var locked = row.Locked && !agentBlock;
        var kind = AiRevisionText.IsPipeTable(row.Text) ? "table" : AiRevisionText.IsDisplayFormula(row.Text) ? "formula" : "text";
        var parts = new List<object>();
        if (!locked)
        {
            var buffer = RevisionBuffer.From(row, scope);
            var start = 0;
            for (var index = 0; index < buffer.Atoms.Count; index++)
            {
                var atom = buffer.Atoms[index];
                if (atom.At > start) parts.Add(new { kind = "text", value = buffer.Display[start..atom.At] });
                parts.Add(new { kind = "keep", value = index.ToString(CultureInfo.InvariantCulture), source = atom.Source, references = atom.Links.Select(link => link.Label) });
                start = atom.End;
            }
            if (buffer.Display.Length > start) parts.Add(new { kind = "text", value = buffer.Display[start..] });
        }
        return new { row.Id, row.SegmentId, row.Text, row.Level, locked, kind, parts,
            SourceStart = location?.Start, SourceLength = location?.Length };
    }

    internal static List<AiRevisionRow> ApplyChanges(AiRevisionDraft draft, JsonElement changes, RevisionMathScope scope,
        bool keepEditableEmpty = false)
    {
        if (changes.ValueKind != JsonValueKind.Array || changes.GetArrayLength() > 1000)
            throw new InvalidOperationException("改稿请求须包含不超过 1000 项段落修改。");
        var edits = new Dictionary<(string Row, string Position), JsonElement>();
        foreach (var item in changes.EnumerateArray())
        {
            var row = item.GetProperty("row").GetString() ?? "";
            var position = item.GetProperty("position").GetString() ?? "";
            if (position is not ("replace" or "before" or "after") || !edits.TryAdd((row, position), item.GetProperty("paragraphs")))
                throw new InvalidOperationException("每段的同一位置只能列一次修改。");
        }
        var rows = new List<AiRevisionRow>();
        foreach (var row in draft.Rows) { ApplyAt(row, "before"); ApplyAt(row, "replace"); ApplyAt(row, "after"); }
        if (edits.Count != 0) throw new InvalidOperationException("指定的段落不属于当前稿件。");
        return rows;

        void Append(AiRevisionRow row, bool keepEmpty = false)
        {
            if (!keepEmpty && !row.Locked && string.IsNullOrWhiteSpace(row.Text))
            {
                if (row.Links.Count == 0) return;
                if (rows.Count > 0)
                {
                    var previous = rows[^1];
                    rows[^1] = previous with { Links = [.. previous.Links, .. row.Links.Select(link => link with { Offset = previous.Text.Length })] };
                    return;
                }
                row = row with { Text = "", Level = 0, Links = row.Links.Select(link => link with { Offset = 0 }).ToList() };
            }
            rows.Add(row);
        }

        void ApplyAt(AiRevisionRow original, string position)
        {
            var replacing = position == "replace";
            if (!edits.Remove((original.Id, position), out var paragraphs)) { if (replacing) rows.Add(original); return; }
            var row = replacing ? original : new AiRevisionRow(Guid.NewGuid().ToString("N"), original.SegmentId, "", 0, false, []);
            if (row.Locked && !(scope == RevisionMathScope.All && AiRevisionText.IsAgentEditableBlock(row.Text)))
                throw new InvalidOperationException("该段包含受保护的对象，无法改写。");
            var buffer = RevisionBuffer.From(row, scope);
            if (paragraphs.GetArrayLength() == 0 && buffer.Atoms.All(atom => atom.Source.Length == 0))
            {
                Append(row with { Text = "", Level = 0, Locked = false, Links = row.Links.Select(link => link with { Offset = 0 }).ToList() });
                return;
            }
            var expected = 0;
            var first = true;
            foreach (var paragraph in paragraphs.EnumerateArray())
            {
                var level = paragraph.GetProperty("level").GetInt32();
                if (level is < 0 or > 6) throw new InvalidOperationException("段落层级须为 0 至 6。");
                var text = new StringBuilder();
                var atoms = new List<RevisionAtom>();
                foreach (var part in paragraph.GetProperty("parts").EnumerateArray())
                {
                    var kind = part.GetProperty("kind").GetString();
                    var value = part.GetProperty("value").GetString() ?? throw new InvalidOperationException("请提供文字或对象编号。");
                    if (kind == "text")
                    {
                        if (value.Contains(RevisionBuffer.Marker)) throw new InvalidOperationException("请使用 keep 保留保护对象。");
                        text.Append(value);
                        continue;
                    }
                    if (kind != "keep" || expected >= buffer.Atoms.Count || value != expected.ToString(CultureInfo.InvariantCulture))
                        throw new InvalidOperationException("保护对象须按原顺序逐一保留。");
                    atoms.Add(buffer.Atoms[expected++] with { At = text.Length, Length = 1, HasObject = true });
                    text.Append(RevisionBuffer.Marker);
                }
                var updated = first ? row with { Level = level } : new AiRevisionRow(Guid.NewGuid().ToString("N"), row.SegmentId, "", level, false, [])
                    { SplitFromRow = replacing ? original.Id : null };
                updated = new RevisionBuffer(text.ToString(), atoms).Apply(updated);
                Append(updated with { Locked = scope == RevisionMathScope.All && AiRevisionText.IsAgentEditableBlock(updated.Text) },
                    keepEmpty: keepEditableEmpty);
                first = false;
            }
            if (expected != buffer.Atoms.Count) throw new InvalidOperationException("改稿缺少原段落中受保护的对象或会话引用。");
        }
    }

    internal static bool SameRows(IReadOnlyList<AiRevisionRow> a, IReadOnlyList<AiRevisionRow> b) =>
        a.Count == b.Count && a.Zip(b).All(pair => pair.First.Id == pair.Second.Id && pair.First.Text == pair.Second.Text &&
            pair.First.Level == pair.Second.Level && pair.First.Locked == pair.Second.Locked && pair.First.SegmentId == pair.Second.SegmentId &&
            pair.First.Links.SequenceEqual(pair.Second.Links));

    internal static List<AiRevisionRow> Join(AiRevisionDraft baseline, IReadOnlyList<AiRevisionRow> rows, string firstRowId,
        bool keepRight = false)
    {
        var result = AiRevisionText.Clone(rows);
        var index = result.FindIndex(row => row.Id == firstRowId);
        if (index < 0 || index + 1 == result.Count) throw new InvalidOperationException("后面没有可合并的段落。");
        var left = result[index];
        var right = result[index + 1];
        if (left.SegmentId != right.SegmentId || left.Locked || right.Locked)
            throw new InvalidOperationException("只能合并同一答复片段中相邻、可编辑的段落。");
        var container = keepRight ? right : left;
        var leftBuffer = RevisionBuffer.From(left, RevisionMathScope.Inline);
        var rightBuffer = RevisionBuffer.From(right, RevisionMathScope.Inline);
        result[index] = leftBuffer.Append(rightBuffer).Apply(container);
        result.RemoveAt(index + 1);
        return AiRevisionText.Normalize(baseline, result, RevisionMathScope.Inline);
    }

    internal static List<AiRevisionRow> Delete(AiRevisionDraft baseline, IReadOnlyList<AiRevisionRow> rows, string[] rowIds)
    {
        var selected = rowIds.ToHashSet(StringComparer.Ordinal);
        if (selected.Count == 0 || selected.Any(id => !rows.Any(row => row.Id == id && !row.Locked)))
            throw new InvalidOperationException("所选段落已改变，请重新选择。");
        var kept = new List<AiRevisionRow>();
        foreach (var row in rows)
        {
            if (!selected.Contains(row.Id)) { kept.Add(row); continue; }
            var protectedRow = RevisionBuffer.From(row, RevisionMathScope.Inline).ProtectedOnly().Apply(row);
            if (protectedRow.Text.Length > 0) kept.Add(protectedRow);
            else if (kept.Count == 0 && row.Links.Count > 0) kept.Add(protectedRow with { Level = 0 });
            else if (kept.Count > 0 && row.Links.Count > 0)
            {
                var previous = kept[^1];
                kept[^1] = previous with { Links = [.. previous.Links, .. row.Links.Select(link => link with { Offset = previous.Text.Length })] };
            }
        }
        if (kept.Count == 0 && rows.FirstOrDefault() is { } empty)
            kept.Add(empty with { Text = "", Level = 0 });
        return AiRevisionText.Normalize(baseline, kept, RevisionMathScope.Inline);
    }

    internal static AiTurn Save(AiConversation conversation, AiTurn original, AiRevisionDraft baseline, List<AiRevisionRow> rows,
        string author, string? operationId)
    {
        var changed = !SameRows(baseline.Rows, rows);
        if (!changed && original.UserRevisionDraft is null) return original;
        if (!changed)
        {
            original.UserRevisionDraft = null;
            return original;
        }

        var segments = AiRevisionText.Segments(original).ToArray();
        var sources = segments.ToDictionary(segment => segment.Id, segment => segment.Text);
        var current = new Dictionary<string, string>(sources);
        foreach (var segment in segments)
        {
            var prior = baseline.Rows.Where(row => row.SegmentId == segment.Id);
            var next = rows.Where(row => row.SegmentId == segment.Id).ToList();
            if (prior.Select(row => (row.Id, row.Text, row.Level)).SequenceEqual(next.Select(row => (row.Id, row.Text, row.Level)))) continue;
            var leading = Regex.Match(segment.Text, @"\A(?:[ \t]*\r?\n)+").Value;
            var trailing = Regex.Match(segment.Text, @"(?:\r?\n[ \t]*)+\z", RegexOptions.RightToLeft).Value;
            var text = AiRevisionText.Source(next, includeMargins: false);
            current[segment.Id] = text.Length == 0 ? "" : leading + text + trailing;
        }
        var history = original.RevisionHistory?.ToList() ?? [];
        if (history.Count == 0) history.Add(new("original", "ai", original.AnsweredAt ?? original.CreatedAt, AiRevisionText.Clone(baseline.Rows))
            { Sources = sources, EquationPreviews = AiRevisionEquationLinks.Capture(conversation, original) });
        var now = DateTimeOffset.UtcNow;
        history.Add(new(Guid.NewGuid().ToString("N"), author, now, rows) { Sources = current, OperationId = operationId });
        var newSegments = (original.Segments.Count == 0 ? segments.AsEnumerable() : original.Segments).Select(segment =>
        {
            var copy = segment.Snapshot();
            if (current.TryGetValue(copy.Id, out var text)) copy.Text = text;
            return copy;
        }).ToList();
        var textChanged = current.Any(item => item.Value != sources[item.Key]);
        var answer = textChanged ? string.Join("\n\n", newSegments.Where(segment => current.ContainsKey(segment.Id) && segment.Text.Length > 0).Select(segment => segment.Text)) : original.Answer;
        var updated = original with { Answer = answer, Segments = newSegments, RevisionHistory = history,
            CollapsedSections = FoldKeys(original, segments, baseline.Rows, rows, current), UserRevisionDraft = null, Incomplete = original.IsIncomplete };
        IReadOnlyList<AiRevisionEquationLinks.AliasChange> aliases = [];
        if (textChanged)
        {
            if (author == "ai" && !AiForms.HasSameControls(original, updated))
                throw new InvalidOperationException("修改须保留原有表单控件的位置次序和可填写状态。");
            aliases = AiRevisionEquationLinks.Prepare(conversation, original, updated);
            if (author == "ai") AiRevisionMath.CheckReferences(conversation, original, updated);
        }
        history[^1] = history[^1] with { EquationPreviews = AiRevisionEquationLinks.Capture(conversation, updated) };
        conversation.Turns[conversation.Turns.FindIndex(turn => turn.Id == updated.Id)] = updated;
        conversation.UpdatedAt = now;
        foreach (var alias in aliases) alias.Owner.EquationReferenceAliases = alias.After;
        return updated;
    }

    private static Dictionary<string, bool> FoldKeys(AiTurn turn, AiSegment[] segments, List<AiRevisionRow> before,
        List<AiRevisionRow> after, Dictionary<string, string> sources)
    {
        var result = new Dictionary<string, bool>(turn.CollapsedSections);
        if (result.Count == 0) return result;
        foreach (var segment in segments.Where(segment => segment.Text != sources[segment.Id]))
        {
            Dictionary<string, string> Keys(string source, IEnumerable<AiRevisionRow> rows)
            {
                var math = new ChatMath();
                var prepared = math.Prepare(source, ChatMarkdown.ReadingPipeline);
                var document = ChatMarkdown.Parse(prepared, ChatMarkdown.ReadingPipeline, out _);
                return rows.Where(row => row.Level > 0 && row.SegmentId == segment.Id)
                    .Zip(document.Descendants<HeadingBlock>(), (row, heading) => (row.Id, Key: segment.Id + ":" + heading.Span.Start))
                    .ToDictionary(item => item.Id, item => item.Key);
            }
            var previous = Keys(segment.Text, before);
            var next = Keys(sources[segment.Id], after);
            foreach (var key in previous.Values) result.Remove(key);
            foreach (var (id, key) in previous)
                if (turn.CollapsedSections.TryGetValue(key, out var folded) && next.TryGetValue(id, out var newKey)) result[newKey] = folded;
        }
        return result;
    }
}
