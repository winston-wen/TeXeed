using System.Runtime.InteropServices;

namespace TeXeed.App.Controls;

internal static class MarkdownWordBreaks
{
    // Keyboard selection takes the spaces after a word, but never a line
    // break. Double-click replacement uses the unpadded range instead.
    internal static int? Step(string text, int offset, bool backward)
    {
        static bool Space(char c) => c is not ('\r' or '\n') && char.IsWhiteSpace(c);
        if (backward)
        {
            while (offset > 0 && Space(text[offset - 1])) offset--;
            return offset == 0 ? 0 : At(text, offset - 1)?.Start;
        }
        if (offset == text.Length) return offset;
        if (At(text, offset) is not { } word) return null;
        int next = word.End;
        while (next < text.Length && Space(text[next])) next++;
        return next;
    }

    internal static unsafe (int Start, int End)? At(string text, int hit)
    {
        if (!_hasWordBreaks) return null;
        try
        {
            fixed (char* characters = text)
            {
                int status = 0;
                var iterator = ubrk_open(1 /* UBRK_WORD */, null, characters, text.Length, ref status);
                if (iterator == 0) return null;
                try
                {
                    if (status > 0) return null;
                    // A UTF-16 hit may be either half of a supplementary
                    // character. Walk back from a known complete boundary.
                    int end = ubrk_following(iterator, hit);
                    if (end <= hit) return null;
                    int start = ubrk_preceding(iterator, end);
                    return start >= 0 && start <= hit ? (start, end) : null;
                }
                finally { ubrk_close(iterator); }
            }
        }
        catch (Exception ex) when (ex is DllNotFoundException or EntryPointNotFoundException)
        {
            _hasWordBreaks = false;
            return null;
        }
    }

    private static bool _hasWordBreaks = true;
    [DllImport("icu.dll", ExactSpelling = true)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern unsafe nint ubrk_open(int type, byte* locale, char* text, int length, ref int status);
    [DllImport("icu.dll", ExactSpelling = true)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern int ubrk_following(nint iterator, int offset);
    [DllImport("icu.dll", ExactSpelling = true)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern int ubrk_preceding(nint iterator, int offset);
    [DllImport("icu.dll", ExactSpelling = true)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern void ubrk_close(nint iterator);
}
