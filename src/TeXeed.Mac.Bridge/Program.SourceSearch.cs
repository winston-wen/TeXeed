using System.Diagnostics;
using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;

namespace TeXeed.Mac.Bridge;

internal static partial class Program
{
    private sealed record SourceSearchOptions(bool CaseSensitive = false, bool WholeWords = false, bool Regex = false);
    private sealed record SourceSearchMatch(int Offset, int Length, string? Replacement);
    private sealed record SourceSearchResult(SourceSearchMatch[] Matches, string? Error = null);

    private static readonly TimeSpan SourceMatchTimeout = TimeSpan.FromMilliseconds(250);
    private static readonly TimeSpan SourceSearchTimeout = TimeSpan.FromSeconds(2);
    private static readonly UTF8Encoding StrictSourceEncoding = new(false, true);
    private const string SourceSearchTimeoutMessage = "查找超时，请简化正则表达式后重试。";

    private static SourceSearchResult FindSourceMatches(BridgeRequest request, CancellationToken ct)
    {
        var text = Required(request.Text, "text");
        var query = Required(request.Query, "query");
        if (query.Length == 0) return new([]);

        var options = request.SourceSearchOptions ?? new();
        var regexOptions = RegexOptions.Multiline;
        if (!options.CaseSensitive) regexOptions |= RegexOptions.IgnoreCase;
        Regex search;
        try
        {
            search = new Regex(options.Regex ? query : Regex.Escape(query), regexOptions, SourceMatchTimeout);
        }
        catch (ArgumentException error)
        {
            return new([], $"查找表达式无效：{error.Message}");
        }

        var results = new List<SourceSearchMatch>();
        var replacement = request.SourceSearchReplacement;
        var start = Stopwatch.GetTimestamp();
        try
        {
            for (var match = search.Match(text); match.Success; match = match.NextMatch())
            {
                ct.ThrowIfCancellationRequested();
                if (options.Regex && Stopwatch.GetElapsedTime(start) > SourceSearchTimeout)
                    return new([], SourceSearchTimeoutMessage);
                if (options.WholeWords && (!IsSourceWordBorder(text, match.Index) || !IsSourceWordBorder(text, match.Index + match.Length)))
                    continue;
                var expanded = options.Regex && replacement is not null ? match.Result(replacement) : replacement;
                if (options.Regex && expanded is not null)
                    _ = StrictSourceEncoding.GetByteCount(expanded);
                results.Add(new(match.Index, match.Length, expanded));
            }
        }
        catch (RegexMatchTimeoutException)
        {
            return new([], SourceSearchTimeoutMessage);
        }
        catch (EncoderFallbackException)
        {
            return new([], "替换结果包含不完整的 Unicode 字符。");
        }
        catch (ArgumentException error)
        {
            return new([], $"查找或替换表达式无效：{error.Message}");
        }
        ct.ThrowIfCancellationRequested();
        return new(results.ToArray());
    }

    private enum SourceCharacterClass { Other, Space, NewLine, Identifier, CombiningMark }

    // AvalonEdit's WordBorder is a caret stop between character classes, including punctuation
    // and newline transitions. It also excludes mid-surrogate and leading-combining positions.
    private static bool IsSourceWordBorder(string text, int offset)
    {
        if (text.Length == 0) return false;
        if (offset == 0) return !char.IsWhiteSpace(text[0]);
        if (offset == text.Length) return !char.IsWhiteSpace(text[^1]);
        if (char.IsSurrogatePair(text, offset - 1)) return false;

        var left = offset > 1 && char.IsSurrogatePair(text, offset - 2) ? offset - 2 : offset - 1;
        var rightClass = ClassifySourceCharacter(text, offset);
        return rightClass != SourceCharacterClass.CombiningMark && rightClass != ClassifySourceCharacter(text, left);
    }

    private static SourceCharacterClass ClassifySourceCharacter(string text, int offset) => text[offset] switch
    {
        '\r' or '\n' => SourceCharacterClass.NewLine,
        '_' => SourceCharacterClass.Identifier,
        _ => CharUnicodeInfo.GetUnicodeCategory(text, offset) switch
        {
            UnicodeCategory.SpaceSeparator or UnicodeCategory.LineSeparator or
                UnicodeCategory.ParagraphSeparator or UnicodeCategory.Control => SourceCharacterClass.Space,
            UnicodeCategory.UppercaseLetter or UnicodeCategory.LowercaseLetter or UnicodeCategory.TitlecaseLetter or
                UnicodeCategory.ModifierLetter or UnicodeCategory.OtherLetter or UnicodeCategory.DecimalDigitNumber => SourceCharacterClass.Identifier,
            UnicodeCategory.NonSpacingMark or UnicodeCategory.SpacingCombiningMark or UnicodeCategory.EnclosingMark => SourceCharacterClass.CombiningMark,
            _ => SourceCharacterClass.Other
        }
    };
}
