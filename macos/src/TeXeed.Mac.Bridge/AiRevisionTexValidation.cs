using System.Diagnostics;
using System.Text;
using System.Text.RegularExpressions;
using TeXeed.Core;

namespace TeXeed.App.Controls;

internal static partial class ChatTexRenderer
{
    private static readonly SemaphoreSlim RevisionWorkers = new(2);
    private static readonly Regex UnicodeMath = new(@"\\mathbb\s*(?:\{[^{}]*[a-z0-9][^{}]*\}|[a-z0-9])", RegexOptions.CultureInvariant);
    private const string CjkPreamble = """
        \usepackage[CJKmath=true]{xeCJK}
        \newcommand{\texeedcjkfont}[1]{\setCJKmainfont{#1}\setCJKsansfont{#1}\setCJKmonofont{#1}}
        \IfFontExistsTF{Source Han Serif SC}{\texeedcjkfont{Source Han Serif SC}}{%
          \IfFontExistsTF{Noto Serif CJK SC}{\texeedcjkfont{Noto Serif CJK SC}}{%
            \IfFontExistsTF{Songti SC}{\texeedcjkfont{Songti SC}}{\texeedcjkfont{FandolSong-Regular.otf}}}}
        """;

    // The shared Windows revision validators call this adapter without a token.
    // Scope it to the bridge request so a cancelled request also reaps its TeX process.
    internal static AsyncLocal<CancellationToken> RevisionCancellation { get; } = new();

    internal static async Task RenderAsync(string source, bool display)
    {
        try { ChatTexInput.Validate(source); }
        catch (ArgumentException error) { throw new TexSyntaxException(error.Message); }

        var cancellationToken = RevisionCancellation.Value;
        await RevisionWorkers.WaitAsync(cancellationToken);
        try { await CheckAsync(source, display, cancellationToken); }
        finally { RevisionWorkers.Release(); }
    }

    private static async Task CheckAsync(string source, bool display, CancellationToken cancellationToken)
    {
        var cjk = source.EnumerateRunes().Any(rune => rune.Value is >= 0x2E80 and <= 0xD7AF or >= 0xF900 and <= 0xFAFF or >= 0x20000 and <= 0x323AF);
        var unicode = UnicodeMath.IsMatch(source);
        var engine = cjk || unicode ? "xelatex" : "latex";
        var executable = CompileService.FindAuxiliaryTool(engine) ?? throw new InvalidOperationException($"未找到 {engine}。请在 TeX Live 中安装此引擎。");
        var work = Directory.CreateTempSubdirectory("texeed-revision-");
        try
        {
            var input = new StringBuilder("\\documentclass{article}\n\\usepackage{amsmath,amssymb}\n");
            if (cjk) input.AppendLine(CjkPreamble);
            if (unicode) input.Append("\\usepackage{unicode-math}\n\\setmathfont{Latin Modern Math}\n");
            input.Append("\\tracinglostchars=2\n\\begin{document}\n$").Append(display ? @"\displaystyle" : @"\textstyle")
                .Append('\n').Append(source).Append("\n$\n\\typeout{TEXEED-REVISION-CHECKED}\n\\end{document}\n");
            await File.WriteAllTextAsync(Path.Combine(work.FullName, "formula.tex"), input.ToString(), new UTF8Encoding(false), cancellationToken);

            var start = new ProcessStartInfo(executable)
            {
                WorkingDirectory = work.FullName, UseShellExecute = false, CreateNoWindow = true,
                RedirectStandardOutput = true, RedirectStandardError = true
            };
            foreach (var argument in new[] { "-no-shell-escape", "-interaction=nonstopmode", "-halt-on-error", "-file-line-error" }) start.ArgumentList.Add(argument);
            if (cjk || unicode) start.ArgumentList.Add("-no-pdf");
            if (executable.Contains("miktex", StringComparison.OrdinalIgnoreCase)) start.ArgumentList.Add("--disable-installer");
            start.ArgumentList.Add("formula.tex");
            start.Environment["openin_any"] = "p";
            start.Environment["openout_any"] = "p";
            start.Environment["shell_escape"] = "f";
            start.Environment["TEXINPUTS"] = "";
            start.Environment["TEXMFOUTPUT"] = work.FullName;
            using var process = Process.Start(start) ?? throw new IOException("无法启动公式排版程序。");
            var stdout = process.StandardOutput.ReadToEndAsync();
            var stderr = process.StandardError.ReadToEndAsync();
            using var deadline = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
            deadline.CancelAfter(TimeSpan.FromSeconds(25));
            try { await process.WaitForExitAsync(deadline.Token); }
            catch (OperationCanceledException)
            {
                try { if (!process.HasExited) process.Kill(entireProcessTree: true); } catch (InvalidOperationException) { }
                await process.WaitForExitAsync(CancellationToken.None);
                await Task.WhenAll(stdout, stderr);
                cancellationToken.ThrowIfCancellationRequested();
                throw new InvalidOperationException("LaTeX 公式排版超时，已保留整理稿。");
            }
            var output = await stdout + "\n" + await stderr;
            var lines = output.Split('\n');
            var glyph = lines.FirstOrDefault(line => line.Contains("Missing character:", StringComparison.Ordinal));
            if (glyph is not null) throw new TexSyntaxException("公式缺少字形：" + glyph.Trim());
            if (process.ExitCode != 0 || !output.Contains("TEXEED-REVISION-CHECKED", StringComparison.Ordinal))
            {
                var diagnostic = lines.FirstOrDefault(line => line.StartsWith('!') || line.Contains("formula.tex:", StringComparison.Ordinal))
                    ?? "公式语法错误或缺少宏包";
                var message = "LaTeX 公式校验失败：" + diagnostic.Replace(work.FullName + Path.DirectorySeparatorChar, "", StringComparison.Ordinal).Trim();
                if (output.Contains("not found", StringComparison.OrdinalIgnoreCase)) throw new InvalidOperationException(message);
                throw new TexSyntaxException(message);
            }
        }
        finally
        {
            try { work.Delete(recursive: true); } catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
        }
    }
}
