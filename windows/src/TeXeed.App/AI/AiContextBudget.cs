namespace TeXeed.App.AI;

/// <summary>Local token estimate with output headroom; actual API usage overrides it when available.</summary>
internal sealed class AiContextBudget(long? window, int? characterLimit = null)
{
    internal long? Window { get; } = window;
    internal int Limit { get; } = characterLimit ?? (int)Math.Clamp((window ?? 128000) * .75, 1024, int.MaxValue);
    // One unit is one third of an estimated token, shared with the summary packer.
    internal static long TextCost(string text)
    {
        long units = 0;
        foreach (var rune in text.EnumerateRunes()) units += rune.IsAscii ? 1 : 6;
        return units;
    }
    internal int Size(string text)
    {
        // Explicit character budgets remain available for deterministic migration tests.
        if (characterLimit is not null) return text.Length;
        // Reserve space for message framing and estimate token use by character class.
        return (int)Math.Min(int.MaxValue, (TextCost(text) + 2) / 3 + 512);
    }
}
