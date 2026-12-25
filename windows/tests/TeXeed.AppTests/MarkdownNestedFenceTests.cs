using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Input;
using TeXeed.App;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static async Task CheckNestedFencesAsync(MainWindow window, string output)
    {
        const string original = "前文\n\n> 引用\n>\n> ~~~js\n> let x = 1;\n>x++;\n> ~~~\n\n- 列表\n\n  ~~~\n  first\n  second\n  ~~~\n\n后文";
        var path = Path.Combine(output, "nested-fences.md");
        File.WriteAllText(path, original);
        var editor = await OpenMarkdownFixtureAsync(window, path, original);
        editor.CaretOffset = 0;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        var view = editor.TextArea.TextView;
        for (int i = 0; i < 8; i++)
        {
            var before = GC.GetTotalAllocatedBytes(true);
            var watch = Stopwatch.StartNew();
            view.Redraw();
            await SettleMarkdownAsync(window, editor);
            watch.Stop();
            var bytes = GC.GetTotalAllocatedBytes(true) - before;
            var visible = Descendants<FrameworkElement>(editor).Count(e => e.IsVisible);
            Console.WriteLine($"NestedFence,{i},{watch.Elapsed.TotalMilliseconds:F3},{bytes},{visible}");
        }
        Capture(window, Path.Combine(output, "nested-fences.png"));
        var bodies = Descendants<MarkdownCodeEditor>(editor).Select(c => c.Body).ToArray();
        if (bodies.Length != 2) throw new Exception($"Nested editors: {bodies.Length}");
        foreach (var body in bodies)
        {
            bool quote = body.Text.Contains("let x");
            string expected = quote ? "~~~js\nlet x = 1;\nx++;\n~~~" : "~~~\nfirst\nsecond\n~~~";
            if (body.Text != expected) throw new Exception("Unexpected code: " + body.Text);
            var control = Descendants<MarkdownCodeEditor>(editor).Single(c => ReferenceEquals(c.Body, body));
            var from = editor.MarkdownCodeOffset(control, body.Document.GetLineByNumber(2).Offset);
            var to = editor.MarkdownCodeOffset(control, body.Document.GetLineByNumber(3).EndOffset);
            if (from < 0 || editor.Text[from..to] != (quote ? "let x = 1;\n>x++;" : "first\n  second"))
                throw new Exception("Nested selection mapped to the wrong source");
            body.TextArea.Focus();
            body.Select(0, 3);
            if (body.SelectedText != "~~~") throw new Exception("Opening fence selection");
            body.Select(body.Text.Length - 3, 3);
            if (body.SelectedText != "~~~") throw new Exception("Closing fence selection");
            body.Select(body.Document.GetLineByNumber(2).EndOffset, 0);
            body.CaretOffset = body.Document.GetLineByNumber(2).EndOffset;
            body.TextArea.PerformTextInput("\nmore");
            await SettleMarkdownAsync(window, editor);
            var changed = quote ? original.Replace("1;\n>", "1;\n> more\n>") : original.Replace("first", "first\n  more");
            if (editor.Text != changed) throw new Exception("Nested source: " + editor.Text);
            editor.Undo();
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != original) throw new Exception("Nested edit undo");
        }
        foreach (var (lead, prefix, nl) in new[] { ("", "> ", "\r\n"), ("", "> > ", "\n"), ("- 列表\n\n", "  ", "\n") })
        foreach (var marker in new[] { "~~~", "```" })
        {
            var start = "前文" + nl + nl + lead + prefix;
            var tail = nl + prefix + "正文" + nl + prefix + marker + nl + prefix + "later" + nl + prefix + marker + nl + nl + "末尾";
            // A blank indentation-only line between paragraphs is a separator.
            // Insert at the start of actual list text and leave that text after the new block.
            editor.Text = start + (lead.Length == 0 ? tail : tail[(nl.Length + prefix.Length)..]);
            editor.TextArea.Focus();
            editor.CaretOffset = start.Length;
            await SettleMarkdownAsync(window, editor);
            foreach (var ch in marker + "js") editor.TextArea.PerformTextInput(ch.ToString());
            await SettleMarkdownAsync(window, editor);
            bool Later() => Descendants<MarkdownCodeEditor>(editor).Any(c => c.Body.Text == marker + nl + "later" + nl + marker);
            if (!Later() || editor.CaretOffset != start.Length + 5) throw new Exception("Draft captured later fence: " + editor.Text);
            editor.TextArea.RaiseEvent(CreateKey(window, Key.Enter, Keyboard.PreviewKeyDownEvent));
            await SettleMarkdownAsync(window, editor);
            var expected = start + marker + "js" + nl + prefix + nl + prefix + marker + tail;
            if (!Later() || editor.Text != expected) throw new Exception("Nested completion: " + editor.Text);
            var created = Descendants<MarkdownCodeEditor>(editor).Single(c => c.Body.Text.StartsWith(marker + "js")).Body;
            if (!created.TextArea.IsKeyboardFocused || created.TextArea.Caret.Line != 2)
                throw new Exception("Nested completion focus");
            created.TextArea.PerformTextInput("ok");
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != expected.Insert(start.Length + 5 + nl.Length + prefix.Length, "ok"))
                throw new Exception("Nested typing offset");
        }
        foreach (var label in new[] { "- ", "1. " })
        {
            string start = "前文\n\n" + label;
            editor.Text = start;
            editor.TextArea.Focus();
            editor.CaretOffset = start.Length;
            await SettleMarkdownAsync(window, editor);
            editor.TextArea.PerformTextInput("~~~js");
            editor.TextArea.RaiseEvent(CreateKey(window, Key.Enter, Keyboard.PreviewKeyDownEvent));
            await SettleMarkdownAsync(window, editor);
            var indent = new string(' ', label.Length);
            if (editor.Text != start + "~~~js\n" + indent + "\n" + indent + "~~~" ||
                !Descendants<MarkdownCodeEditor>(editor).Single().Body.TextArea.IsKeyboardFocused)
                throw new Exception("Direct list fence: " + editor.Text);
            Capture(window, Path.Combine(output, "list-fence-" + label.Length + ".png"));
        }
        var tall = "Intro\n\n> > ~~~js\n" +
            string.Concat(Enumerable.Repeat("> > const x = '" + new string('x', 190) + "';\n", 60)) +
            "> > ~~~\n\nEnd";
        editor.TextArea.Focus();
        editor.Text = tall;
        editor.CaretOffset = 0;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        var wide = Descendants<MarkdownCodeEditor>(editor).Single().Body;
        foreach (var right in new[] { false, true })
        {
            editor.ScrollToHome();
            wide.ScrollToHome();
            await SettleMarkdownAsync(window, editor);
            var top = wide.TranslatePoint(default, editor).Y;
            await MarkdownDragAsync(window, wide, new Point(180,115), new Vector(-64,-35), right, steps:6);
            await SettleMarkdownAsync(window, editor);
            var dy = top - wide.TranslatePoint(default, editor).Y;
            if (Math.Abs(wide.HorizontalOffset - 64) > 1 || Math.Abs(dy - 35) > 1 ||
                wide.VerticalOffset != 0 || wide.SelectionLength != 0 || editor.Text != tall)
                throw new Exception($"Nested pan: {wide.HorizontalOffset}, {dy}, {wide.VerticalOffset}");
        }
        Capture(window, Path.Combine(output, "nested-pan.png"));
        editor.TextArea.Focus();
        editor.Text = original;
        editor.CaretOffset = 0;
        await SettleMarkdownAsync(window, editor);
    }
}
