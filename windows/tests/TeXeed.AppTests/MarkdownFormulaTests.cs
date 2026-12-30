using TeXeed.App.Controls;
using TeXeed.App;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using ICSharpCode.AvalonEdit.Rendering;

internal static partial class Program
{
    private static async Task CheckListMathBoundaryAsync(MainWindow window, string output)
    {
        // A dedent can close just the inner list, leaving the outer item or quote open.
        foreach (var (source, level) in new[]
        {
            ("- item\n$$\nx\n$$", 0),
            ("1. item\r\n\r\n\\[\r\nx\\]", 0),
            ("1. outer\n   - inner\n\n   $$\n   x\n   $$", 1),
            ("> 1. item\n>\n> $$\n> x\n> $$", 1)
        })
        {
            var block = MarkdownDocumentLayout.Parse(source).Blocks.Single(b => b.Kind == MarkdownBlockKind.Math);
            if (block.Level != level || block.Value != "x")
                throw new Exception($"Wrong formula indentation after list: {source}");
        }

        const string body = "\\begin{aligned}\na&=\\left\\lfloor\\frac{t}{8}\\right\\rfloor,\\\\\nb&=t\\bmod 8.\n\\end{aligned}";
        const string tail = "\n\n\n$$\n" + body + "\n$$\n\n下文";
        const string original = "1." + tail;
        var file = Path.Combine(output, "list-math.md");
        File.WriteAllText(file, original);
        var editor = await OpenMarkdownFixtureAsync(window, file, original);
        editor.CaretOffset = 2;
        await SettleMarkdownAsync(window, editor);
        await WaitForMarkdownAssetsAsync(window, editor);
        var view = editor.TextArea.TextView;
        double TextTop() => view.GetOrConstructVisualLine(editor.Document.GetLineByNumber(editor.Document.LineCount)).VisualTop;
        var top = TextTop();
        var host = Descendants<ChatFormulaHost>(editor).Single();
        void CheckPreview()
        {
            if (Descendants<ChatFormulaHost>(editor).SingleOrDefault() != host || host.Formula.Asset == null ||
                host.Formula.Source != body || Math.Abs(TextTop() - top) > .1)
                throw new Exception($"Typing above display math disturbed the preview: {host.Formula.Error}");
        }

        var prefix = "1.";
        foreach (var input in new[] { " ", "标题", "续写" })
        {
            editor.TextArea.PerformTextInput(input);
            prefix += input;
            window.UpdateLayout();
            CheckPreview();
            await SettleMarkdownAsync(window, editor);
            CheckPreview();
            if (editor.Text != prefix + tail || editor.CaretOffset != prefix.Length)
                throw new Exception("List input changed the following formula or moved the caret");
        }
        Capture(window, Path.Combine(output, "list-math.png"));
        editor.Text = original;
        await SettleMarkdownAsync(window, editor);
    }

    private static async Task CheckQuotedMathAsync(MainWindow window, string output)
    {
        var sum = string.Join("+", Enumerable.Repeat("x^2", 52));
        var original = "Intro\r\n\r\n> 公式\r\n>\r\n> $$\r\n>x^2+\r\n> y^2\r\n> $$\r\n>\r\n> 末尾\r\n\r\nEnd";
        var file = Path.Combine(output, "quoted-math.md");
        File.WriteAllText(file, original);
        var editor = await OpenMarkdownFixtureAsync(window, file, original);
        foreach (var nested in new[] { false, true })
        {
            var source = nested ? "Intro\n\n> > 公式\n> >\n> > \\[\n>> " + sum + "\\]\n> >\n> > 末尾\n\nEnd" : original;
            editor.Text = source;
            editor.CaretOffset = 0;
            editor.ScrollToHome();
            await SettleMarkdownAsync(window, editor);
            await WaitForMarkdownAssetsAsync(window, editor);
            var view = editor.TextArea.TextView;
            var name = nested ? "nested-math" : "quoted-math";
            for (int i = 0; i < 6; i++)
            {
                var before = GC.GetTotalAllocatedBytes(true);
                var watch = System.Diagnostics.Stopwatch.StartNew();
                view.Redraw();
                await SettleMarkdownAsync(window, editor);
                watch.Stop();
                var bytes = GC.GetTotalAllocatedBytes(true) - before;
                var visible = Descendants<FrameworkElement>(editor).Count(e => e.IsVisible);
                Console.WriteLine($"QuotedMath,{name},{i},{watch.Elapsed.TotalMilliseconds:F3},{bytes},{visible}");
            }
            Capture(window, Path.Combine(output, name + ".png"));
            var host = Descendants<ChatFormulaHost>(editor).SingleOrDefault();
            if (host == null || host.Formula.Asset == null ||
                host.Formula.Source.Replace("\r","").Replace("\n","") != (nested ? sum : "x^2+y^2"))
                throw new Exception($"Quoted display math: {host?.Formula.Source}, asset={host?.Formula.Asset != null}, error={host?.Formula.Error}");
            if (nested)
            {
                if (host.Child is not ScrollViewer { ScrollableWidth: > 60 } viewer) throw new Exception("No quoted overflow");
                await MarkdownDragAsync(window, viewer, new Point(140, 10), new Vector(-46, 0), true);
                if (Math.Abs(viewer.HorizontalOffset - 46) > 1) throw new Exception("Quoted formula drag");
            }
            var left = host.TranslatePoint(default, editor).X;
            await MarkdownDragAsync(window, (Border)host.Parent, new Point(host.ActualWidth / 2, 12), default, null);
            await SettleMarkdownAsync(window, editor);
            Capture(window, Path.Combine(output, name + "-active.png"));
            var active = Descendants<ChatFormulaHost>(editor).Single();
            if (Math.Abs(active.TranslatePoint(default, editor).X - left) > 1)
                throw new Exception($"Quoted formula shifted from {left} to {active.TranslatePoint(default, editor).X}");
            if (editor.CaretOffset != source.IndexOf("x^", StringComparison.Ordinal))
                throw new Exception($"Quoted formula caret {editor.CaretOffset}");
            editor.TextArea.RaiseEvent(CreateKey(window, Key.Enter, Keyboard.PreviewKeyDownEvent));
            await SettleMarkdownAsync(window, editor);
            var split = nested ? source.Replace(">> x^", ">> \n>> x^") : source.Replace(">x^", ">\r\n> x^");
            if (editor.Text != split) throw new Exception("Quoted math line split: " + editor.Text);
            editor.Undo();
            editor.CaretOffset = 0;
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != source || !Descendants<ChatFormulaHost>(editor).Any()) throw new Exception("Quoted math exit");
        }
        foreach (var (marker, close) in new[] { ("$$", "$$"), (@"\[", @"\]") })
        {
            var start = "Intro\n\n> > " + marker;
            editor.Text = start;
            editor.CaretOffset = start.Length;
            await SettleMarkdownAsync(window, editor);
            editor.TextArea.RaiseEvent(CreateKey(window, Key.Enter, Keyboard.PreviewKeyDownEvent));
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != start + "\n> > \n> > " + close || editor.CaretOffset != start.Length + 5)
                throw new Exception("Quoted math completion: " + editor.Text);
            editor.Undo();
            if (editor.Text != start) throw new Exception("Quoted completion undo");
        }
        editor.Text = original;
        await SettleMarkdownAsync(window, editor);
    }

    private static async Task CheckProseSpacingAsync(MainWindow window, LatexEditor editor, string output)
    {
        const string chinese = "在同一段里，正文应当顺着栏宽自然折行。看完这一行再往下读，仍然能找到上一句说到的地方。";
        const string latin = "A second line keeps the same font and leaves room for the next sentence. ";
        const string mixed = "正文包含 `example(x)` 和 **加粗文字**，相邻的行应该容易分辨。";
        var source = string.Join("\n\n", new[] { chinese, latin, mixed, chinese, mixed }.Select(x => x + x + x));
        editor.Text = source;
        editor.CaretOffset = 0;
        editor.ScrollToHome();
        var view = editor.TextArea.TextView;
        await SettleMarkdownAsync(window, editor);
        for (int i = 0; i < 12; i++)
        {
            var before = GC.GetTotalAllocatedBytes(true);
            var watch = System.Diagnostics.Stopwatch.StartNew();
            view.Redraw();
            await SettleMarkdownAsync(window, editor);
            watch.Stop();
            var bytes = GC.GetTotalAllocatedBytes(true) - before;
            var visible = Descendants<FrameworkElement>(editor).Count(e => e.IsVisible);
            Console.WriteLine($"ProseSpacing,{i},{watch.Elapsed.TotalMilliseconds:F3},{bytes},{visible}");
        }
        Capture(window, Path.Combine(output, "prose-spacing.png"));
        for (var number = 1; number <= 5; number++)
        {
            var line = view.GetOrConstructVisualLine(editor.Document.GetLineByNumber(number));
            var gap = number % 2 == 0;
            if (!gap && line.TextLines.Count < 2 || line.TextLines.Any(row => Math.Abs(row.Height - (gap ? 24 : 27)) > .1))
                throw new Exception($"Unexpected Markdown line spacing on line {number}: {line.Height}");
        }
        if (editor.Text != source) throw new Exception("Paragraph spacing changed source");
    }

    private static async Task CheckInlineCodeFrameAsync(MainWindow window, LatexEditor editor, string output)
    {
        const string example = "正文`x`，调用`example(x)`和``a`b``。";
        var source = "开头\n\n" + string.Concat(Enumerable.Repeat(example + "\n\n", 60));
        editor.Text = source;
        editor.CaretOffset = 0;
        editor.ScrollToHome();
        var view = editor.TextArea.TextView;
        await SettleMarkdownAsync(window, editor);
        for (var i = 0; i < 12; i++)
        {
            var before = GC.GetTotalAllocatedBytes(true);
            var watch = System.Diagnostics.Stopwatch.StartNew();
            view.Redraw();
            await SettleMarkdownAsync(window, editor);
            watch.Stop();
            var bytes = GC.GetTotalAllocatedBytes(true) - before;
            var visible = Descendants<FrameworkElement>(editor).Count(e => e.IsVisible);
            Console.WriteLine($"InlineFrame,{i},{watch.Elapsed.TotalMilliseconds:F3},{bytes},{visible}");
        }
        Capture(window, Path.Combine(output, "inline-frame.png"));
        var line = editor.Document.GetLineByNumber(3);
        var visual = view.GetOrConstructVisualLine(line);
        double X(int offset) => view.GetVisualPosition(new ICSharpCode.AvalonEdit.TextViewPosition(
            editor.Document.GetLocation(line.Offset + offset)), VisualYPosition.LineMiddle).X;
        var left = X(3) - X(2);
        var right = X(5) - X(4);
        Console.WriteLine($"InlinePadding,{left:F2},{right:F2}");
        if (left < 3 || right < 3 || Math.Abs(left - right) > .5 || visual.TextLines.Count != 1)
            throw new Exception("Inline code needs balanced space inside its rounded frame");
        editor.CaretOffset = line.Offset + 3;
        await SettleMarkdownAsync(window, editor);
        Capture(window, Path.Combine(output, "inline-frame-active.png"));
        editor.TextArea.PerformTextInput("y");
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != source.Insert(line.Offset + 3, "y")) throw new Exception("Inline padding changed caret mapping");
        editor.Undo();
        editor.CaretOffset = 0;
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != source || Math.Abs(X(3) - X(2) - left) > .1) throw new Exception("Inline undo changed padding");

        var wrapped = "开头\n\n前文`" + string.Concat(Enumerable.Repeat("example(x).", 34)) + "`后文\n\n" + example;
        editor.Text = wrapped;
        editor.CaretOffset = 0;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        var rows = view.GetOrConstructVisualLine(editor.Document.GetLineByNumber(3)).TextLines;
        if (rows.Count < 3 || editor.Text != wrapped) throw new Exception("Missing middle row in wrapped inline code");
        Capture(window, Path.Combine(output, "inline-frame-wrap.png"));
    }

    private static async Task CheckDenseInlineAsync(MainWindow window, LatexEditor editor, string output)
    {
        const string prefix = "段首\n\n";
        const string group = "看 **示例** $x$、`a.b` 和 [说明](a.md)，";
        const int count = 36;
        var paragraph = string.Concat(Enumerable.Repeat(group, count));
        var source = prefix + paragraph + "\n\n末尾";
        Keyboard.Focus(editor.TextArea);
        editor.Document.Text = source;
        editor.CaretOffset = 0;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        await WaitForMarkdownAssetsAsync(window, editor);
        var view = editor.TextArea.TextView;
        void Check(int active = -1)
        {
            var visual = view.GetOrConstructVisualLine(editor.Document.GetLineByNumber(3));
            var positions = visual.Elements.OfType<InlineObjectElement>().Where(e => e.Element is Border { Child: ChatFormula })
                .Select(e => e.RelativeTextOffset).ToArray();
            var expected = Enumerable.Range(0, count).Where(i => i != active)
                .Select(i => i * group.Length + group.IndexOf('$'));
            if (!positions.SequenceEqual(expected) || visual.TextLines.Count < 2)
                throw new Exception($"Dense paragraph at {active} lost or repeated a formula: {string.Join(",", positions)}");
        }
        Check();
        Capture(window, Path.Combine(output, "dense-inline.png"));
        foreach (var index in new[] { count - 1, 0, count / 2 })
        {
            editor.CaretOffset = prefix.Length + index * group.Length + group.IndexOf('$') + 1;
            await SettleMarkdownAsync(window, editor);
            Check(index);
        }
        editor.Select(prefix.Length, paragraph.Length);
        await SettleMarkdownAsync(window, editor);
        if (editor.SelectedText != paragraph) throw new Exception("Dense selection lost source delimiters");
        editor.Select(1, 0);
        editor.TextArea.PerformTextInput("新");
        await SettleMarkdownAsync(window, editor);
        Check();
        editor.Undo();
        await SettleMarkdownAsync(window, editor);
        Check();
        if (editor.Text != source) throw new Exception("Dense paragraph changed after undo");
        Console.WriteLine("PASS: dense mixed inline offsets, first/middle/last caret, selection and undo.");
    }

    private static async Task CheckRepeatPanAsync(MainWindow window, LatexEditor editor)
    {
        Keyboard.Focus(editor.TextArea);
        var source = string.Concat(Enumerable.Repeat("first second third fourth fifth sixth\r\n\r\n", 140));
        editor.Text = source;
        editor.CaretOffset = 0;
        await SettleMarkdownAsync(window, editor);
        var view = editor.TextArea.TextView;
        foreach (var blank in new[] { true, false })
        {
            if (blank) editor.ScrollToEnd();
            else editor.ScrollToVerticalOffset(editor.ExtentHeight * .55);
            await SettleMarkdownAsync(window, editor);
            var point = new Point(blank ? view.ActualWidth - 18 : 80, view.ActualHeight * .25);
            for (int i = 0; i < 6; i++)
            {
                var anchor = view.VisualLines.MinBy(l => Math.Abs(l.VisualTop - view.VerticalOffset - view.ActualHeight * .4))!;
                var origin = anchor.VisualTop - view.VerticalOffset;
                var number = anchor.FirstDocumentLine.LineNumber;
                await MarkdownDragAsync(window, view, point, new Vector(0, 56), i % 2 == 0, steps: 4);
                await SettleMarkdownAsync(window, editor);
                var line = view.GetVisualLine(number);
                if (line == null || Math.Abs(line.VisualTop - view.VerticalOffset - origin - 56) > 1 ||
                    editor.SelectionLength != 0 || editor.Text != source)
                    throw new Exception($"Repeat pan {i}, blank={blank}, selected={editor.SelectionLength}, line={number}");
            }
        }
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        Point At(int column) => view.GetVisualPosition(new ICSharpCode.AvalonEdit.TextViewPosition(1, column),
            VisualYPosition.LineMiddle) - view.ScrollOffset;
        var word = At(10);
        // Start the next click sequence at the exact point where the chord began.
        await MarkdownDragAsync(window, view, word, new Vector(0, -1), true);
        await MarkdownDragAsync(window, view, word, default, null);
        if (editor.CaretOffset != 9 || editor.SelectionLength != 0) throw new Exception("Single click after pan missed caret");
        await MarkdownDragAsync(window, view, word, default, null);
        if (editor.SelectedText != "second") throw new Exception($"Double click after pan selected '{editor.SelectedText}'");
        await MarkdownDragAsync(window, view, word, default, null);
        if (editor.SelectedText != "first second third fourth fifth sixth")
            throw new Exception($"Triple click after pan selected '{editor.SelectedText}'");
        await MarkdownDragAsync(window, view, At(2), default, null);
        await MarkdownDragAsync(window, view, At(14), At(19) - At(14), null, steps: 4);
        if (editor.SelectedText != "third") throw new Exception($"Ordinary drag after pan selected '{editor.SelectedText}'");
        const string chinese = "请检查公式编号 对照结果";
        editor.Text = string.Concat(Enumerable.Repeat(chinese + "\r\n\r\n", 80));
        editor.Select(0, 0);
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        foreach (var rightFirst in new[] { true, false })
        {
            await MarkdownDragAsync(window, view, At(2), default, null);
            var target = At(5) + new Vector(4, 0);
            await MarkdownDragAsync(window, view, target, new Vector(0, -1), rightFirst);
            await MarkdownDragAsync(window, view, target, default, null);
            if (editor.SelectionLength != 0) throw new Exception("Single click selected text after two-button pan");
            await MarkdownDragAsync(window, view, target, default, null);
            if (editor.SelectedText != "公式") throw new Exception($"Chinese double click after pan selected '{editor.SelectedText}'");
            await MarkdownDragAsync(window, view, target, default, null);
            if (editor.SelectedText != chinese) throw new Exception("Chinese triple click after pan missed the line");
        }
        Console.WriteLine("PASS: alternating repeat pan over text and trailing space, click, word, line and drag selection.");
    }

    private static async Task CheckPanSelectionAsync(MainWindow window, LatexEditor editor, string output)
    {
        var source = string.Concat(Enumerable.Repeat("相邻文字 abcdef\r\n\r\n", 40));
        editor.Text = source;
        var area = editor.TextArea;
        var view = area.TextView;
        foreach (var raw in new[] { false, true })
        {
            if (raw) editor.ToggleMarkdownSourceMode();
            foreach (var rightFirst in new[] { false, true })
            foreach (var reverse in new[] { false, true })
            {
                Keyboard.Focus(area);
                editor.ScrollToHome();
                var start = editor.Document.GetLineByNumber(reverse ? 7 : 1).Offset + 1;
                area.Caret.Offset = reverse ? start : start + 3;
                area.Selection = ICSharpCode.AvalonEdit.Editing.Selection.Create(area, reverse ? start + 3 : start, area.Caret.Offset);
                await SettleMarkdownAsync(window, editor);
                double Y(int line) => view.GetVisualPosition(new(line, 1), VisualYPosition.LineMiddle).Y - view.VerticalOffset;
                var y = Y(9);
                await MarkdownDragAsync(window, view, new Point(100, Y(11)), new Vector(0, -84), rightFirst, steps: 12);
                await SettleMarkdownAsync(window, editor);
                if (!area.IsKeyboardFocused || editor.CaretOffset != (reverse ? start : start + 3) ||
                    editor.SelectedText != "邻文字" || editor.Text != source || Math.Abs(y - Y(9) - 84) > 1)
                    throw new Exception($"Pan changed selection or location: source={raw}, right={rightFirst}, reverse={reverse}");
                if (reverse && !rightFirst) Capture(window, Path.Combine(output, raw ? "pan-source.png" : "pan-live.png"));
                SendUnicodeInput(GetFocus(), 0x0102, 'Z', 1);
                await SettleMarkdownAsync(window, editor);
                if (editor.Text != source.Remove(start, 3).Insert(start, "Z") || !editor.Undo() || editor.Text != source)
                    throw new Exception("Typing after a pan missed the original selection or failed to undo");
            }
            // Observe the real right-click route after the editor resolves its
            // annotation target, without executing commands on the clipboard.
            var menus = 0;
            void ObserveMenu(object sender, ContextMenuEventArgs e) { menus++; e.Handled = true; }
            editor.ContextMenuOpening += ObserveMenu;
            try
            {
                foreach (var inside in new[] { true, false })
                {
                    editor.ScrollToHome();
                    editor.Select(editor.Document.GetLineByNumber(7).Offset + 1, 3);
                    await SettleMarkdownAsync(window, editor);
                    var hit = view.GetVisualPosition(new(inside ? 7 : 9, 3), VisualYPosition.LineMiddle) - view.ScrollOffset;
                    await MarkdownDragAsync(window, view, hit, default, null, contextMenu: true);
                    await SettleMarkdownAsync(window, editor);
                    if (menus != (inside ? 1 : 2) || editor.SelectedText != (inside ? "邻文字" : ""))
                        throw new Exception($"Right-click selection mismatch, source={raw}, inside={inside}");
                }
            }
            finally { editor.ContextMenuOpening -= ObserveMenu; }
            if (raw) editor.ToggleMarkdownSourceMode();
        }
        await SettleMarkdownAsync(window, editor);
        Console.WriteLine("PASS: live and source pans keep forward and reverse selections, input and undo.");
    }

    private static async Task CheckColdDragAsync(MainWindow window, LatexEditor editor)
    {
        const int distance = 56;
        var view = editor.TextArea.TextView;
        foreach (var rightFirst in new[] { false, true })
        {
            Keyboard.Focus(editor.TextArea);
            var source = string.Concat(Enumerable.Range(1, 100).Select(i =>
                $"## Section {i} {rightFirst}\r\n\r\n" + string.Concat(Enumerable.Repeat("long paragraph ", 12)) + "\r\n\r\n"));
            editor.Text = source;
            editor.CaretOffset = 0;
            await SettleMarkdownAsync(window, editor);
            editor.ScrollToVerticalOffset(editor.ExtentHeight * .65);
            await SettleMarkdownAsync(window, editor);
            // Keep the caret above the viewport on the first press and cross unmeasured rows.
            var changes = 0;
            for (var i = 0; i < 12; i++)
            {
                var line = view.VisualLines.MinBy(l => Math.Abs(l.VisualTop - view.VerticalOffset - view.ActualHeight * .4))!;
                var number = line.FirstDocumentLine.LineNumber;
                var offset = view.VerticalOffset;
                var origin = line.VisualTop - offset;
                var start = new Point(80 + 16 * (i % 4), view.ActualHeight * .25);
                await MarkdownDragAsync(window, view, start, new Vector(0, distance), rightFirst, steps: 4);
                await SettleMarkdownAsync(window, editor);
                if (view.GetVisualLine(number) is not { } after) throw new Exception($"Lost dragged paragraph {number}");
                var moved = after.VisualTop - view.VerticalOffset - origin;
                if (Math.Abs(moved - distance) > 1 || editor.Text != source || editor.CaretOffset != 0)
                    throw new Exception($"Cold drag {i} right first={rightFirst}: line {number} moved {moved:F3} DIP");
                if (Math.Abs(offset - view.VerticalOffset - distance) > 1) changes++;
            }
            if (changes == 0) throw new Exception("Drag fixture missed newly measured paragraphs");
            Console.WriteLine($"PASS: 12 cold drags, right first={rightFirst}, height corrections={changes}");
        }
    }

    private static async Task CheckMarkdownMiddleAsync(MainWindow window, LatexEditor editor, string output,
        FrameworkElement target, Point point, ScrollViewer? horizontal = null)
    {
        var text = editor.Text;
        var offset = editor.CaretOffset;
        await MarkdownDragAsync(window, target, point, default, null, middle: true);
        if (Field(editor, "_markdownAutoScroll") is not AutoScrollController { IsActive: true } auto ||
            Mouse.Captured is not ScrollViewer viewport)
            throw new Exception($"Markdown middle button failed to capture: {Mouse.Captured}");
        var origin = (Point)Field(auto, "_anchor")!;
        var start = horizontal?.HorizontalOffset ?? viewport.VerticalOffset;
        auto.UpdatePointer(origin + new Vector(6, 6));
        auto.Advance(TimeSpan.FromMilliseconds(100));
        window.UpdateLayout();
        if ((horizontal?.HorizontalOffset ?? viewport.VerticalOffset) != start)
            throw new Exception("Middle button drift inside dead zone");
        CaptureWithAdorners(window, viewport, Path.Combine(output, horizontal == null ? "middle-prose.png" : "middle-formula.png"));
        auto.UpdatePointer(origin + (horizontal == null ? new Vector(0, 92) : new Vector(92, 0)));
        auto.Advance(TimeSpan.FromMilliseconds(100));
        auto.UpdatePointer(origin);
        await SettleMarkdownAsync(window, editor);
        var moved = (horizontal?.HorizontalOffset ?? viewport.VerticalOffset) - start;
        if (Math.Abs(moved - 32) > 1 || !auto.IsActive || editor.CaretOffset != offset || editor.Text != text)
            throw new Exception($"Middle scrolling changed content, focus or distance: {moved}");
        if (horizontal != null) await MarkdownDragAsync(window, target, point, default, null, middle: true);
        else
        {
            viewport.RaiseEvent(CreateKey(window, Key.Escape, Keyboard.PreviewKeyDownEvent));
            if (auto.IsActive || Mouse.Captured != null) throw new Exception("Esc left middle scrolling active");
            await MarkdownDragAsync(window, target, point, new Vector(0, 60), null, middle: true);
        }
        if (auto.IsActive || Mouse.Captured != null) throw new Exception("Middle scrolling did not release");
        Console.WriteLine($"PASS: middle scroll horizontal={horizontal != null}, movement={moved} DIP.");
    }

    private static async Task CheckColdPictureAsync(MainWindow window, LatexEditor editor, string output)
    {
        const string file = "picture-upward.png";
        WriteMarkdownSampleImage(Path.Combine(Path.GetDirectoryName(editor.CurrentFilePath!)!, file), 860, 500);
        var body = string.Concat(Enumerable.Range(1, 80).Select(i => $"第 {i} 段文字。\r\n\r\n"));
        var source = body + $"![图]({file})\r\n\r\n图后第一段\r\n\r\n图后第二段\r\n\r\n图后标记\r\n\r\n" + body;
        var previous = editor.Text;
        editor.ScrollToHome();
        editor.Text = source;
        editor.Select(0, 0);
        Keyboard.Focus(editor.TextArea);
        await SettleMarkdownAsync(window, editor);
        var view = editor.TextArea.TextView;
        int marker = editor.Document.GetLineByOffset(source.IndexOf("图后标记", StringComparison.Ordinal)).LineNumber;
        editor.ScrollToLine(marker + 38);
        await SettleMarkdownAsync(window, editor);
        double tick = SystemParameters.WheelScrollLines * view.DefaultLineHeight;
        if (tick <= 0 || tick >= view.ActualHeight * .35)
        {
            Console.WriteLine("Cold picture wheel check requires line scrolling below 35% of the viewport.");
            return;
        }
        async Task Wheel(int delta)
        {
            view.RaiseEvent(new MouseWheelEventArgs(Mouse.PrimaryDevice, Environment.TickCount, delta)
                { RoutedEvent = Mouse.PreviewMouseWheelEvent });
            await Task.Delay(20);
            await SettleMarkdownAsync(window, editor);
        }

        // Start with the marker just inside the top edge. The preceding
        // picture has never entered the viewport from either direction.
        for (int i = 0; i < 40 && view.GetVisualLine(marker) == null; i++) await Wheel(120);
        var first = view.GetVisualLine(marker) ?? throw new Exception("Picture caption missing");
        double origin = first.VisualTop - view.VerticalOffset;
        if (Descendants<MarkdownPicture>(editor).Any(p => p.IsVisible))
            throw new Exception("Expected an unseen image above the caption");
        double expected = origin, peak = 0;
        int frames = 0;
        void Frame(object? sender, EventArgs e)
        {
            if (!view.VisualLinesValid) return;
            var row = view.GetVisualLine(marker);
            frames++;
            peak = row == null ? double.PositiveInfinity :
                Math.Max(peak, Math.Abs(row.VisualTop - view.VerticalOffset - expected));
        }
        System.Windows.Media.CompositionTarget.Rendering += Frame;
        try
        {
            int count = Math.Max(1, (int)(view.ActualHeight * .47 / tick));
            for (int i = 0; i < count; i++) { expected += tick; await Wheel(120); }
            await WaitForMarkdownAssetsAsync(window, editor);
            await SettleMarkdownAsync(window, editor);
            await Task.Delay(100);
            if (!Descendants<MarkdownPicture>(editor).Any(p => p.IsVisible && p.Child is Image && p.ActualHeight > 150))
                throw new Exception("Large picture not visible after wheel");
            Capture(window, Path.Combine(output, "picture-from-below.png"));
            for (int i = 0; i < count; i++) { expected -= tick; await Wheel(-120); }
            await Task.Delay(100);
        }
        finally { System.Windows.Media.CompositionTarget.Rendering -= Frame; }
        var last = view.GetVisualLine(marker);
        if (last == null || Math.Abs(last.VisualTop - view.VerticalOffset - origin) > 1 ||
            frames < 2 || peak > 1 || editor.Text != source)
            throw new Exception($"Cold image displaced caption, frames={frames}, peak={peak:F3} DIP, origin={origin:F2}");
        editor.Text = previous;
        editor.Select(0, 0);
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        Console.WriteLine($"PASS: cold image from below, {frames} frames, caption peak error {peak:F3} DIP.");
    }

    private static async Task CheckColdWheelFramesAsync(MainWindow window, LatexEditor editor)
    {
        Keyboard.Focus(editor.TextArea);
        editor.Text = string.Concat(Enumerable.Range(1, 100).Select(i =>
            $"## Heading {i}\r\n\r\n" + string.Concat(Enumerable.Repeat("long paragraph ", 12)) + "\r\n\r\n"));
        editor.CaretOffset = 0;
        // Skip the middle so the first upward wheel encounters unmeasured paragraphs.
        editor.ScrollToEnd();
        await SettleMarkdownAsync(window, editor);
        editor.ScrollToEnd();
        await SettleMarkdownAsync(window, editor);
        var view = editor.TextArea.TextView;
        var step = SystemParameters.WheelScrollLines < 0 ? view.ActualHeight :
            SystemParameters.WheelScrollLines * view.DefaultLineHeight;
        if (step <= 0 || step >= view.ActualHeight * .4)
        {
            Console.WriteLine("Cold wheel frame check requires line scrolling below 40% of the viewport.");
            return;
        }
        double maxError = 0;
        int frames = 0, changes = 0;
        for (int i = 0; i < 48; i++)
        {
            var anchor = view.VisualLines.MinBy(l => Math.Abs(l.VisualTop - view.VerticalOffset - view.ActualHeight * .4))!;
            var id = anchor.FirstDocumentLine.LineNumber;
            var origin = anchor.VisualTop - view.VerticalOffset;
            var offset = view.VerticalOffset;
            // Inspect every presented layout, including any transient overshoot before idle.
            void Frame(object? sender, EventArgs args)
            {
                if (!view.VisualLinesValid) return;
                if (view.GetVisualLine(id) is not { } line)
                {
                    maxError = double.PositiveInfinity;
                    return;
                }
                frames++;
                var delta = line.VisualTop - view.VerticalOffset - origin;
                maxError = Math.Max(maxError, Math.Abs(delta - step));
            }
            System.Windows.Media.CompositionTarget.Rendering += Frame;
            try
            {
                // Several high-resolution inputs can arrive before the next layout.
                int[] deltas = i < 24 ? [120] : i % 2 == 0 ? [30, 30, 30, 30] : [60, 90, -30];
                foreach (var delta in deltas)
                    view.RaiseEvent(new MouseWheelEventArgs(Mouse.PrimaryDevice, Environment.TickCount, delta)
                        { RoutedEvent = Mouse.PreviewMouseWheelEvent });
                await Task.Delay(24);
                await SettleMarkdownAsync(window, editor);
                if (Math.Abs(view.VerticalOffset - offset + step) > 1) changes++;
            }
            finally { System.Windows.Media.CompositionTarget.Rendering -= Frame; }
        }
        Console.WriteLine($"Cold wheel frames={frames} height changes={changes} peak error={maxError:F3} DIP");
        if (frames == 0 || changes == 0 || maxError > 1)
            throw new Exception($"Cold wheel frame check failed: {frames} frames, {changes} corrections, {maxError:F3} DIP peak error");
    }

    private static async Task CheckCodeSpacingAsync(MainWindow window, LatexEditor editor, string output)
    {
        const string start = "前文\r\n\r\n";
        const string first = "~~~js\r\nconst first = 1;\r\n~~~";
        const string second = "~~~js\r\nconst second = 2;\r\n~~~";
        const string end = "\r\n\r\n后文";
        var source = start + first + "\r\n\r\n" + second + end;
        var split = start.Length + first.Length + 2;
        Keyboard.Focus(editor.TextArea);
        editor.Text = source;
        editor.CaretOffset = split;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        var view = editor.TextArea.TextView;

        (double First, double Second) CheckFrames(string stage, string expected, bool prose, int minGap)
        {
            var blocks = Descendants<MarkdownCodeEditor>(editor).OrderBy(b => b.TranslatePoint(default, view).Y).ToArray();
            if (editor.Text != expected || blocks.Length != 2 ||
                blocks[0].Body.Text != first || blocks[1].Body.Text != second)
                throw new Exception($"Code contents changed at {stage}: {editor.Text}");
            var top = (Border)blocks[0].Parent;
            var bottom = (Border)blocks[1].Parent;
            var startY = top.TranslatePoint(new Point(0, top.ActualHeight), view).Y;
            var endY = bottom.TranslatePoint(default, view).Y;
            Console.WriteLine($"Code gap {stage} {endY - startY:F2} DIP");
            if (endY - startY < minGap - .5) throw new Exception($"Adjoining code frames at {stage}");
            if (prose)
            {
                var text = view.GetVisualLine(editor.Document.GetLineByOffset(split + 2).LineNumber)!;
                if (text.VisualTop - view.VerticalOffset < startY - .5 ||
                    text.VisualTop + text.Height - view.VerticalOffset > endY + .5)
                    throw new Exception($"Code frame intruded into prose at {stage}");
            }
            return (blocks[0].TranslatePoint(default, view).Y, blocks[1].TranslatePoint(default, view).Y);
        }

        var original = CheckFrames("blank", source, false, 9);
        editor.TextArea.PerformTextInput("中间文字");
        await SettleMarkdownAsync(window, editor);
        var typed = CheckFrames("typed", source.Insert(split, "\r\n中间文字\r\n"), true, 0);
        if (Math.Abs(typed.First - original.First) > 1) throw new Exception("Typing moved the preceding code");
        Capture(window, Path.Combine(output, "code-spacing-typed.png"));
        editor.Document.UndoStack.Undo();
        await SettleMarkdownAsync(window, editor);
        var restored = CheckFrames("undo", source, false, 9);
        if (Math.Abs(restored.First - original.First) > 1 || Math.Abs(restored.Second - original.Second) > 1)
            throw new Exception("Undo moved neighboring code");
        editor.Document.Remove(split, 2);
        await SettleMarkdownAsync(window, editor);
        var direct = CheckFrames("direct", source.Remove(split, 2), false, 4);
        if (Math.Abs(direct.First - original.First) > 1 ||
            Math.Abs(original.Second - direct.Second - view.DefaultLineHeight) > 1)
            throw new Exception("Removing the separator shifted code by more than its own line");
        Capture(window, Path.Combine(output, "code-spacing-direct.png"));
        var body = Descendants<MarkdownCodeEditor>(editor).Single(b => b.Body.Text == first).Body;
        body.TextArea.Focus();
        body.Select(first.Length - 3, 3);
        await SettleMarkdownAsync(window, editor);
        if (!body.TextArea.IsKeyboardFocused || body.SelectedText != "~~~")
            throw new Exception("Adjacent code blocked closing delimiter selection");
        Keyboard.Focus(editor.TextArea);
        editor.Document.UndoStack.Undo();
        await SettleMarkdownAsync(window, editor);
        CheckFrames("restored", source, false, 9);
        foreach (var nl in new[] { "\r\n", "\n" })
        foreach (var above in new[] { true, false })
        {
            var fence = first.ReplaceLineEndings(nl);
            var prefix = above ? "上段" : fence;
            var suffix = above ? fence : "下段";
            var src = prefix + nl + nl + suffix;
            editor.Text = src;
            editor.CaretOffset = 0;
            await SettleMarkdownAsync(window, editor);
            var slot = prefix.Length + nl.Length;
            var point = view.GetVisualPosition(new ICSharpCode.AvalonEdit.TextViewPosition(
                editor.Document.GetLocation(slot)), VisualYPosition.LineMiddle) - view.ScrollOffset;
            await MarkdownDragAsync(window, view, point + new Vector(50, 0), default, null);
            await SettleMarkdownAsync(window, editor);
            if (editor.CaretOffset != slot || editor.Text != src)
                throw new Exception($"Fence slot unavailable above={above}, caret={editor.CaretOffset} vs {slot}");
            editor.TextArea.PerformTextInput("新");
            editor.TextArea.PerformTextInput("段");
            await SettleMarkdownAsync(window, editor);
            var expected = prefix + nl + nl + "新段" + nl + nl + suffix;
            if (editor.Text != expected || editor.CaretOffset != expected.IndexOf("新段", StringComparison.Ordinal) + 2)
                throw new Exception($"Fence paragraph lost separation above={above}: {editor.Text}");
            var prose = view.GetVisualLine(editor.TextArea.Caret.Line)!;
            var frame = (Border)Descendants<MarkdownCodeEditor>(editor).Single().Parent;
            var frameTop = frame.TranslatePoint(default, view).Y;
            var proseTop = prose.VisualTop - view.VerticalOffset;
            var distance = above ? frameTop - proseTop - prose.Height : proseTop - frameTop - frame.ActualHeight;
            Console.WriteLine($"Fence paragraph above={above}, gap={distance:F2} DIP");
            if (distance < view.DefaultLineHeight - 7.5) throw new Exception("Missing visible paragraph gap");
            Capture(window, Path.Combine(output, above ? "code-above.png" : "code-below.png"));
            editor.Undo();
            if (editor.Text != src) editor.Undo();
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != src) throw new Exception("Fence slot undo lost spacing");
        }
    }

    private static async Task CheckNeighboringCodeAsync(MainWindow window, LatexEditor editor, string output)
    {
        Keyboard.Focus(editor.TextArea);
        var gap = string.Concat(Enumerable.Repeat("正文\n\n", 45));
        var first = "~~~js\n" + string.Concat(Enumerable.Repeat("const value = 1;\n", 28)) + "~~~";
        const string second = "~~~js\nconst second = 2;\n~~~";
        const string third = "~~~js\nconst third = 3;\n~~~";
        var source = gap + first + "\n\n" + second + "\n\n" + third + "\n\n" + gap;
        editor.Text = source;
        editor.CaretOffset = 0;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        var state = Field(editor, "_markdown")!;
        var view = editor.TextArea.TextView;
        // Both look-ahead rows are inside the first fence, which AvalonEdit
        // displays as one visual object. Walk through it at normal wheel speed.
        var prepared = new List<MarkdownCodeEditor>();
        for (var i = 0; i < 70; i++)
        {
            editor.ScrollToVerticalOffset(view.VerticalOffset + 3 * view.DefaultLineHeight);
            await SettleMarkdownAsync(window, editor);
            if (view.VisualLines[^1].LastDocumentLine.LineNumber < 120) continue;
            if (Descendants<MarkdownCodeEditor>(editor).Count() > 1) break;
            for (var item = Field(state, "_pendingCode"); item != null; item = Field(item, "Next"))
            {
                if (Field(item, "Editor") is MarkdownCodeEditor code && !code.IsLoaded &&
                    code.Body.TextArea.TextView.VisualLinesValid &&
                    code.Body.TextArea.TextView.VisualLines.Count == 3 && !prepared.Contains(code))
                    prepared.Add(code);
            }
            if (prepared.Count == 2) break;
        }
        if (prepared.Count != 2 || prepared[0].Body.Text != second || prepared[1].Body.Text != third)
            throw new Exception($"Expected both upcoming code blocks in document order, got {prepared.Count}");
        editor.ScrollToLine(126);
        await SettleMarkdownAsync(window, editor);
        if (prepared.Any(code => !code.IsLoaded || !Descendants<MarkdownCodeEditor>(editor).Contains(code)) ||
            Field(state, "_pendingCode") != null || editor.Text != source)
            throw new Exception("Neighboring code blocks were recreated or changed when mounted");
        Capture(window, Path.Combine(output, "code-neighbors.png"));
        Console.WriteLine("PASS: consecutive short code blocks prepared behind one visible fence and reused in order.");
    }

    private static async Task CheckMarkdownBlockReturnAsync(MainWindow window, LatexEditor editor, string output)
    {
        Keyboard.Focus(editor.TextArea);
        var gap = string.Concat(Enumerable.Repeat("正文\n\n", 40));
        string Pair(int i)
        {
            var language = i switch { 3 => "cs", 13 => "", _ => "js" };
            // The second block is taller. Keep all start lines 88 rows apart.
            var extra = i == 1 ? "\n" : "";
            return $"~~~{language}\nconst value = {i};{extra}\n~~~\n\n| A | B |\n|---|---|\n| 第{i}项 | 乙 |\n\n" +
                (i == 1 ? gap[..^1] : gap);
        }
        var source = string.Concat(Enumerable.Range(0, 14).Select(Pair));
        editor.Text = source;
        editor.CaretOffset = 0;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        var presentation = Field(editor, "_markdown")!;
        Border?[] Cache(string key) => (Border?[])Field(presentation, key)!;
        async Task Visit(int i)
        {
            editor.ScrollToLine(1 + i * 88);
            await SettleMarkdownAsync(window, editor);
            var code = Descendants<MarkdownCodeEditor>(editor).Single();
            var table = Descendants<MarkdownTableEditor>(editor).Single();
            if (!code.Body.Text.Contains($"value = {i};") || !table.Source.Contains($"第{i}项"))
                throw new Exception($"Incorrect content on returning to block {i}");
        }
        await Visit(0);
        var protectedCode = Descendants<MarkdownCodeEditor>(editor).Single();
        protectedCode.Body.TextArea.Focus();
        protectedCode.Body.Select(7, 3);
        Keyboard.Focus(editor.TextArea);
        await Visit(1);
        var taller = Descendants<MarkdownCodeEditor>(editor).Single();
        await Visit(2);
        await Visit(3);
        var passive = Descendants<MarkdownCodeEditor>(editor).Single();
        var previous = passive.Body.Document;
        if (passive.Body.SyntaxHighlighting == null) throw new Exception("C# highlighting missing before reuse");
        for (int i = 4; i < 14; i++) await Visit(i);
        if (taller.Body.Document.LineCount != 4 || !taller.Body.Text.Contains("value = 1;"))
            throw new Exception("Different height code frames should not be exchanged");
        if (protectedCode.Body.SelectionLength != 3 || !protectedCode.Body.Text.Contains("value = 0;"))
            throw new Exception("Recycling consumed an edited or selected block");
        if (Descendants<MarkdownCodeEditor>(editor).Single() != passive || passive.Body.Document == previous ||
            passive.Body.SelectionLength != 0 || passive.Body.Document.UndoStack.CanUndo ||
            passive.Body.SyntaxHighlighting != null || editor.Text != source)
            throw new Exception("A passive code frame did not transfer cleanly to an unhighlighted block");
        previous.Insert(0, "detached");
        await Visit(3);
        if (Descendants<MarkdownCodeEditor>(editor).Single() == passive || editor.Text != source)
            throw new Exception("The old source retained the recycled editor");
        await Visit(13);
        passive.Body.TextArea.Focus();
        passive.Body.RaiseEvent(CreateKey(window, Key.Escape, Keyboard.PreviewKeyDownEvent));
        await SettleMarkdownAsync(window, editor);
        // Escape lands before the table, skipping the non-editable separator.
        if (!editor.TextArea.IsKeyboardFocused || editor.TextArea.Caret.Line != 5 + 13 * 88 ||
            editor.CaretOffset != editor.Document.GetLineByNumber(5 + 13 * 88).Offset)
            throw new Exception($"Escape from recycled code reached line {editor.TextArea.Caret.Line}");
        Console.WriteLine("PASS: passive code frame reuse, independent document, language reset, protected selection and exit.");
        var codeFrames = Cache("_recentCode");
        var tableFrames = Cache("_recentTables");
        if (codeFrames.Length != 12 || codeFrames.Any(f => f == null) ||
            tableFrames.Length != 6 || tableFrames.Any(f => f == null))
            throw new Exception("Unexpected size of the recent Markdown block cache");
        var codeFrame = codeFrames[0]!;
        var tableFrame = tableFrames[0]!;
        editor.ScrollToEnd();
        await SettleMarkdownAsync(window, editor);
        if (codeFrame.IsLoaded || tableFrame.IsLoaded ||
            Descendants<MarkdownCodeEditor>(editor).Any() || Descendants<MarkdownTableEditor>(editor).Any())
            throw new Exception("Offscreen blocks remained mounted");
        await Visit(11);
        await Visit(13);
        if (codeFrames[0] != codeFrame || tableFrames[0] != tableFrame ||
            !codeFrame.IsLoaded || !tableFrame.IsLoaded)
            throw new Exception("Revisiting a recent Markdown block recreated its frame");
        Capture(window, Path.Combine(output, "markdown-return.png"));
        var body = Descendants<MarkdownCodeEditor>(editor).Single().Body;
        body.TextArea.Focus();
        body.CaretOffset = body.Text.IndexOf("13;", StringComparison.Ordinal);
        body.TextArea.PerformTextInput("2");
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != source.Replace("value = 13;", "value = 213;"))
            throw new Exception("Returning to code changed the wrong block");
        editor.Document.UndoStack.Undo();
        Keyboard.Focus(editor.TextArea);
        await SettleMarkdownAsync(window, editor);
        await Visit(13);
        var shown = Descendants<MarkdownTableEditor>(editor).Single();
        shown.FocusCell(1, 0);
        await SettleMarkdownAsync(window, editor);
        if (Keyboard.FocusedElement is not TextBox { Text: "第13项" } input)
            throw new Exception("Returned cell failed to focus");
        input.Text = "改";
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != source.Replace("第13项", "改"))
            throw new Exception("Wrong table updated after returning");
        input.RaiseEvent(CreateKey(window, Key.Escape, Keyboard.PreviewKeyDownEvent));
        editor.Document.UndoStack.Undo();
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != source) throw new Exception("Undo did not restore both blocks");
        Keyboard.Focus(editor.TextArea);
        editor.ScrollToEnd();
        await SettleMarkdownAsync(window, editor);
        editor.Document.Insert(editor.Text.Length, "末段");
        await SettleMarkdownAsync(window, editor);
        if (Cache("_recentCode").Any(f => f != null) || Cache("_recentTables").Any(f => f != null))
            throw new Exception("Editing away from visible blocks retained obsolete editors");
        await Visit(8);
        RevisionShortcut(window, editor.TextArea, Key.Oem2);
        await SettleMarkdownAsync(window, editor);
        if (!editor.IsMarkdownSourceMode || Field(presentation, "_recentCode") != null ||
            Field(presentation, "_recentTables") != null)
            throw new Exception("Source mode retained recent Markdown editors");
        RevisionShortcut(window, editor.TextArea, Key.Oem2);
        await SettleMarkdownAsync(window, editor);
        if (editor.IsMarkdownSourceMode || editor.Text != source + "末段")
            throw new Exception("Returning from source lost Markdown edits");
        await Visit(8);
        Console.WriteLine("PASS: bounded Markdown block retention, detachment, return, edits and undo.");
    }

    private static async Task CheckCodeEmojiAsync(MainWindow window, LatexEditor editor, string output)
    {
        using (var stream = typeof(EmojiSprite).Assembly.GetManifestResourceStream("TeXeed.App.Assets.Emoji.index.json")!)
        using (var index = System.Text.Json.JsonDocument.Parse(stream))
        {
            var total = 0;
            foreach (var property in index.RootElement.EnumerateObject())
            {
                if (!FixedGridUnicode.MayHaveEmoji(property.Name))
                    throw new Exception($"Grid skipped indexed emoji {property.Name}");
                total++;
            }
            if (total == 0 || new[] { "…", "—", "「", "」", "→", "∑", "⟨", "⟩", "★", "e\u0301", "𠀀", "❤\uFE0E" }.Any(s => FixedGridUnicode.MayHaveEmoji(s)))
                throw new Exception("Ordinary text triggers an emoji index lookup");
            Console.WriteLine($"PASS: grid includes all {total} bundled emoji and skips ordinary punctuation.");
        }
        const string icons = "⌚ 1️⃣ 👩🏽‍💻 🇨🇳 ❤️";
        var mixedCode = "前文\n\n短段 \x60" + icons + "\x60 后文\n\n" +
            "长段 \x60… — → ∑ 「」 e\u0301 𠀀 " + icons + " " + new string('m', 134) + "\x60 后文";
        var clock = System.Diagnostics.Stopwatch.StartNew();
        editor.Text = mixedCode;
        editor.CaretOffset = 0;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        foreach (var number in new[] { 3, 5 })
        {
            var line = editor.TextArea.TextView.GetOrConstructVisualLine(editor.Document.GetLineByNumber(number));
            var embedded = line.TextLines.SelectMany(row => row.GetTextRunSpans()).Select(span => span.Value)
                .OfType<LatexEditor.FixedGridRun>().ToArray();
            var painting = new System.Windows.Media.DrawingGroup();
            using (var context = painting.Open())
                foreach (var run in embedded) run.Draw(context, new Point(), false, false);
            static IEnumerable<System.Windows.Media.ImageDrawing> Images(System.Windows.Media.DrawingGroup group)
            {
                foreach (var child in group.Children)
                    if (child is System.Windows.Media.ImageDrawing image) yield return image;
                    else if (child is System.Windows.Media.DrawingGroup nested)
                        foreach (var item in Images(nested)) yield return item;
            }
            var top = line.VisualTop;
            var height = line.Height;
            var loads = embedded.Select(run => run.SpriteLoad).OfType<Task>().ToArray();
            var measured = clock.Elapsed.TotalMilliseconds;
            await Task.WhenAll(loads).WaitAsync(TimeSpan.FromSeconds(10));
            Console.WriteLine($"Line {number}: measured at {measured:F2} ms, {loads.Length} deferred images finished by {clock.Elapsed.TotalMilliseconds:F2} ms");
            await SettleMarkdownAsync(window, editor);
            if (line != editor.TextArea.TextView.GetOrConstructVisualLine(editor.Document.GetLineByNumber(number)) ||
                top != line.VisualTop || height != line.Height) throw new Exception("Emoji replaced a measured line");
            var drawn = Images(painting).Select(i => i.ImageSource).ToArray();
            var expected = icons.Split(' ').Select(EmojiSprite.BitmapFor).ToArray();
            Console.WriteLine($"Code line {number}: {drawn.Length} emoji images, {line.TextLines.Count} rows");
            if (expected.Any(i => i == null) || !drawn.SequenceEqual(expected) || (number == 3) != (line.TextLines.Count == 1))
                throw new Exception($"Emoji changed with code wrapping on line {number}");
        }
        Capture(window, Path.Combine(output, "inline-icons.png"));
        if (editor.Text != mixedCode) throw new Exception("Inline code altered graphemes");
    }

    private static async Task CheckDocumentCodeBlockAsync(MainWindow window, string output)
    {
        var path = Path.Combine(Directory.CreateDirectory(Path.Combine(output, "code-fixture")).FullName, "code.md");
        var lines = string.Join("\r\n", Enumerable.Range(1, 100).Select(n => $"const x{n} = {n};"));
        var text = "前文 Code 0123 [链接](https://example.org)\r\n\r\n`" + new string('x', 140) + "`\r\n\r\n~~~js\r\n" + lines + "\r\n~~~\r\n\r\n结束";
        text += string.Concat(Enumerable.Repeat("\r\n\r\n普通段落", 60));
        File.WriteAllText(path, text);
        var editor = await OpenMarkdownFixtureAsync(window, path, text);
        editor.CaretOffset = 1;
        await SettleMarkdownAsync(window, editor);
        if (editor.VerticalScrollBarVisibility != ScrollBarVisibility.Visible)
            throw new Exception("Long Markdown must keep a stable wrapping width");
        var originalWidth = window.Width;
        window.Width -= 80;
        await SettleMarkdownAsync(window, editor);
        editor.Document.Replace(0, editor.Document.TextLength, "短文");
        await SettleMarkdownAsync(window, editor);
        if (editor.VerticalScrollBarVisibility != ScrollBarVisibility.Auto || editor.ExtentHeight > editor.ViewportHeight + 1)
            throw new Exception("Short Markdown retained the long document gutter");
        editor.Undo();
        window.Width = originalWidth;
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != text || editor.VerticalScrollBarVisibility != ScrollBarVisibility.Visible)
            throw new Exception("Restoring the long document lost the stable gutter");
        editor.CaretOffset = 1;
        editor.TextArea.RaiseEvent(CreateKey(window, Key.Enter, Keyboard.PreviewKeyDownEvent));
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != text.Insert(1, "\r\n\r\n") || editor.CaretOffset != 5)
            throw new Exception("Enter did not create a new Markdown paragraph");
        editor.Undo();
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != text) throw new Exception("Paragraph undo changed the document");
        var code = Descendants<MarkdownCodeEditor>(editor).Single();
        var body = code.Body;
        var fenced = "~~~js\r\n" + lines + "\r\n~~~";
        if (body.Text != fenced || !body.ShowLineNumbers || body.FontFamily != editor.FontFamily ||
            body.FontWeight != editor.FontWeight || body.FontSize != editor.FontSize) throw new Exception("Code presentation mismatch");
        if (editor.TextArea.TextView.GetOrConstructVisualLine(editor.Document.GetLineByNumber(3)).TextLines.Count < 2)
            throw new Exception("Inline code did not wrap.");
        async Task<double> Scroll(UIElement target, int delta, int count)
        {
            editor.ScrollToVerticalOffset(0);
            await SettleMarkdownAsync(window, editor);
            await WaitUntilAsync(() => editor.TextArea.TextView.VerticalOffset == 0 && editor.VerticalOffset == 0, "Wheel start not at top");
            var view = editor.TextArea.TextView;
            double CodeY() => body.TranslatePoint(new Point(), editor).Y;
            var codeY = CodeY();
            var origin = view.GetVisualPosition(new ICSharpCode.AvalonEdit.TextViewPosition(3, 1), VisualYPosition.LineMiddle).Y - view.ScrollOffset.Y;
            var watch = System.Diagnostics.Stopwatch.StartNew();
            for (var i = 0; i < count; i++)
            {
                var wheel = new MouseWheelEventArgs(Mouse.PrimaryDevice, Environment.TickCount, delta) { RoutedEvent = Mouse.PreviewMouseWheelEvent };
                target.RaiseEvent(wheel);
                if (!wheel.Handled) { wheel.RoutedEvent = Mouse.MouseWheelEvent; target.RaiseEvent(wheel); }
            }
            var immediate = view.VerticalOffset;
            await SettleMarkdownAsync(window, editor);
            await WaitUntilAsync(() => editor.VerticalOffset == view.VerticalOffset && view.VisualLinesValid, "Scrollbar did not follow the visible text");
            var moved = origin - (view.GetVisualPosition(new ICSharpCode.AvalonEdit.TextViewPosition(3, 1), VisualYPosition.LineMiddle).Y - view.ScrollOffset.Y);
            if (Math.Abs(codeY - CodeY() - moved) > 1)
                throw new Exception($"Code moved {codeY - CodeY()} while text moved {moved}");
            if (Math.Abs(moved - editor.VerticalOffset) > 1) throw new Exception("Wheel offset and text disagree");
            Console.WriteLine($"Wheel immediate={immediate} view={editor.TextArea.TextView.VerticalOffset} {target.GetType().Name} {count} x {delta}: outer={editor.VerticalOffset:F2} inner={body.VerticalOffset:F2} {watch.Elapsed.TotalMilliseconds:F2}ms");
            return editor.VerticalOffset;
        }
        var whole = await Scroll(editor.TextArea.TextView, -120, 1);
        var partial = await Scroll(editor.TextArea.TextView, -30, 4);
        var overCode = await Scroll(body.TextArea.TextView, -120, 1);
        if (body.ActualHeight <= editor.ViewportHeight) throw new Exception("Long code must exceed the outer viewport");
        body.TextArea.TextView.RaiseEvent(new MouseWheelEventArgs(Mouse.PrimaryDevice, Environment.TickCount, 120)
            { RoutedEvent = Mouse.PreviewMouseWheelEvent });
        await SettleMarkdownAsync(window, editor);
        if (editor.TextArea.TextView.VerticalOffset != 0 || body.VerticalOffset != 0)
            throw new Exception("Reversing the wheel over code did not return to the starting paragraph");
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        if (whole <= 0 || Math.Abs(whole - partial) > 1 || Math.Abs(whole - overCode) > 1 || body.VerticalOffset != 0)
            throw new Exception($"Wheel mismatch {whole}/{partial}/{overCode}");
        await Scroll(body.TextArea.TextView, -120, 3);
        var startOffset = editor.VerticalOffset;
        foreach (var delta in new[] { 120, -120 })
            body.TextArea.TextView.RaiseEvent(new MouseWheelEventArgs(Mouse.PrimaryDevice, Environment.TickCount, delta)
                { RoutedEvent = Mouse.PreviewMouseWheelEvent });
        await SettleMarkdownAsync(window, editor);
        if (Math.Abs(editor.VerticalOffset - startOffset) > 1)
            throw new Exception("An older wheel adjustment overrode immediate reversal");
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        if (body.ExtentHeight > body.ViewportHeight + 1 || Descendants<Button>(code).Any())
            throw new Exception("Expected fully expanded code without folding controls");
        foreach (var right in new[] { true, false })
        {
            editor.ScrollToHome();
            await SettleMarkdownAsync(window, editor);
            var before = body.TranslatePoint(new Point(), editor).Y;
            var selection = body.SelectedText;
            await MarkdownDragAsync(window, body, new Point(120, 115), new Vector(0, -35), right);
            await SettleMarkdownAsync(window, editor);
            if (body.SelectedText != selection)
                throw new Exception($"Code pan selected text {body.SelectedText}, right first {right}");
            var distance = before - body.TranslatePoint(new Point(), editor).Y;
            if (Math.Abs(editor.VerticalOffset - 35) > 1 || Math.Abs(distance - 35) > 1 || body.VerticalOffset != 0)
                throw new Exception($"Code drag missed outer document: {editor.VerticalOffset}, right first {right}");
        }
        Capture(window, Path.Combine(output, "code-expanded.png"));
        foreach (var right in new[] { true, false })
        {
            foreach (var owner in new ICSharpCode.AvalonEdit.TextEditor[] { editor, body })
            {
                editor.ScrollToHome();
                Keyboard.Focus(owner.TextArea);
                var start = owner == editor ? 1 : body.Document.GetLineByNumber(2).Offset;
                owner.Select(start, 3);
                var selected = owner.SelectedText;
                await SettleMarkdownAsync(window, editor);
                await MarkdownDragAsync(window, body, new Point(120, 115), new Vector(0, -35), right, steps: 4);
                await SettleMarkdownAsync(window, editor);
                if (selected.Length != 3 || owner.SelectedText != selected || !owner.TextArea.IsKeyboardFocused ||
                    owner.CaretOffset != start + 3 || Math.Abs(editor.VerticalOffset - 35) > 1 || editor.Text != text)
                    throw new Exception($"Code pan lost focus or selection: owner={owner.GetType().Name}, right first={right}");
                owner.Select(start, 0);
            }
        }
        await SettleMarkdownAsync(window, editor);
        var margin = body.TextArea.LeftMargins.OfType<ICSharpCode.AvalonEdit.Editing.LineNumberMargin>().Single();
        var labels = GlyphRuns(System.Windows.Media.VisualTreeHelper.GetDrawing(margin)).ToArray();
        if (labels.Length != 100) throw new Exception($"Expected body lines 1–100 without fences, got {labels.Length}");
        for (var i = 0; i < labels.Length; i++)
        {
            var label = labels[i];
            var expected = (i + 1).ToString(System.Globalization.CultureInfo.InvariantCulture);
            var row = body.TextArea.TextView.VisualLines[i + 1];
            if (!label.GlyphIndices.SequenceEqual(expected.Select(c => label.GlyphTypeface.CharacterToGlyphMap[c])) ||
                Math.Abs(label.BaselineOrigin.X + label.AdvanceWidths.Sum() - margin.ActualWidth) > 1 ||
                Math.Abs(label.BaselineOrigin.Y - (row.VisualTop + row.TextLines[0].Baseline - body.VerticalOffset)) > 1)
                throw new Exception($"Code label {expected} is incorrect or misaligned");
        }
        if (code.Parent is not Border { CornerRadius.TopLeft: >= 8 } || body.Margin.Left < 12)
            throw new Exception("Expected rounded code block with insets");
        window.Activate();
        Keyboard.Focus(body.TextArea);
        if (!body.TextArea.IsKeyboardFocused || GetFocus() == 0) throw new Exception("Code missing native focus");
        // Start a fresh insertion after the pointer test.
        var contentEnd = body.Document.GetLineByNumber(101).EndOffset;
        body.Select(contentEnd, 0);
        body.CaretOffset = contentEnd;
        await SettleMarkdownAsync(window, editor);
        if (body.SelectionLength != 0 || body.CaretOffset != contentEnd || !body.TextArea.IsKeyboardFocused)
            throw new Exception($"Code insertion point {body.CaretOffset}, selection {body.SelectionLength}, focus {Keyboard.FocusedElement}");
        SendUnicodeInput(GetFocus(), 0x0102, '字', 1);
        await SettleMarkdownAsync(window, editor);
        if (body.Text != fenced.Replace(lines, lines + "字") || editor.Text != text.Replace(lines, lines + "字")) throw new Exception($"Code character input failed, body={body.Text}, document={editor.Text}, focus={Keyboard.FocusedElement}, caret={body.CaretOffset}");
        editor.Document.UndoStack.Undo();
        await SettleMarkdownAsync(window, editor);
        body.Document.Insert(contentEnd, "\r\n// 新行");
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != text.Replace(lines, lines + "\r\n// 新行") || !body.IsKeyboardFocusWithin)
            throw new Exception($"Editing code lost text or focus {body.IsKeyboardFocusWithin} {editor.Text}");
        editor.Document.UndoStack.Undo();
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != text || body.Text != fenced) throw new Exception("Code undo failed");
        var prose = string.Concat(Enumerable.Repeat("段落文字\r\n\r\n", 8));
        editor.Text = prose + "~~~js\r\nconst name = '" + new string('x', 240) + "';\r\n~~~\r\n\r\n" + prose;
        editor.CaretOffset = 0;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        var wide = Descendants<MarkdownCodeEditor>(editor).Single();
        var bar = Descendants<System.Windows.Controls.Primitives.ScrollBar>(wide.Body)
            .Single(b => b.Orientation == Orientation.Horizontal && b.IsVisible);
        Capture(window, Path.Combine(output, "wide-code.png"));
        Console.WriteLine($"Horizontal code bar {bar.ActualHeight} DIP");
        if (bar.ActualHeight <= 0 || bar.ActualHeight > 8) throw new Exception("Code scrollbar not compact");
        var outer = editor.TextArea.TextView;
        var gap = wide.TranslatePoint(new Point(), outer).Y + outer.VerticalOffset -
            outer.GetVisualPosition(new ICSharpCode.AvalonEdit.TextViewPosition(15, 1), VisualYPosition.LineMiddle).Y;
        double drift = 0;
        int frames = 0;
        void CheckFrame(object? sender, EventArgs args)
        {
            if (!outer.VisualLinesValid || !wide.IsVisible) return;
            var row = outer.GetVisualPosition(new ICSharpCode.AvalonEdit.TextViewPosition(15, 1), VisualYPosition.LineMiddle);
            drift = Math.Max(drift, Math.Abs(wide.TranslatePoint(new Point(), outer).Y - (row.Y - outer.VerticalOffset) - gap));
            frames++;
        }
        System.Windows.Media.CompositionTarget.Rendering += CheckFrame;
        try
        {
            foreach (var delta in new[] { -120, -120, -120, 120, 120, 120 })
            {
                wide.Body.TextArea.TextView.RaiseEvent(new MouseWheelEventArgs(Mouse.PrimaryDevice, Environment.TickCount, delta)
                    { RoutedEvent = Mouse.PreviewMouseWheelEvent });
                await Task.Delay(24);
            }
            await SettleMarkdownAsync(window, editor);
        }
        finally { System.Windows.Media.CompositionTarget.Rendering -= CheckFrame; }
        Console.WriteLine($"Code wheel frames={frames} max drift={drift:F2} DIP");
        if (drift > 1 || outer.VerticalOffset > 1) throw new Exception("Text and code scrolled out of sync");
        static double Baseline(ICSharpCode.AvalonEdit.TextEditor target, int row, UIElement root)
        {
            var view = target.TextArea.TextView;
            var position = view.GetVisualPosition(new ICSharpCode.AvalonEdit.TextViewPosition(row, 1), VisualYPosition.Baseline);
            return view.TranslatePoint(position - view.ScrollOffset, root).Y;
        }
        var barY = bar.TranslatePoint(new Point(0, bar.ActualHeight / 2), editor).Y;
        var closingY = Baseline(wide.Body, 3, editor);
        Console.WriteLine($"Bar center {barY}, closing baseline {closingY}");
        if (Math.Abs(barY - closingY) > wide.Body.TextArea.TextView.DefaultLineHeight / 2)
            throw new Exception("Bar and closing delimiter are on different rows");
        var hit = editor.InputHitTest(bar.TranslatePoint(new Point(bar.ActualWidth / 2, bar.ActualHeight / 2), editor)) as DependencyObject;
        while (hit != null && !ReferenceEquals(hit, bar)) hit = System.Windows.Media.VisualTreeHelper.GetParent(hit);
        if (hit == null) throw new Exception("Horizontal code bar is not hit-testable");
        Keyboard.Focus(editor.TextArea);
        var open = "前文\n\n~~~js\nfirst\nsecond\n~~";
        editor.Text = open;
        editor.CaretOffset = editor.Text.Length;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        var positionBefore = Baseline(editor, 4, editor);
        var lastBefore = Baseline(editor, 5, editor);
        Capture(window, Path.Combine(output, "before-closure.png"));
        editor.TextArea.PerformTextInput("~");
        await SettleMarkdownAsync(window, editor);
        var closedBody = Descendants<MarkdownCodeEditor>(editor).Single().Body;
        var firstDelta = Baseline(closedBody, 2, editor) - positionBefore;
        var lastDelta = Baseline(closedBody, 3, editor) - lastBefore;
        Console.WriteLine($"Closing code drift {firstDelta:F2} / {lastDelta:F2} DIP");
        Capture(window, Path.Combine(output, "after-closure.png"));
        if (Math.Abs(firstDelta) > 1 || Math.Abs(lastDelta) > 1) throw new Exception("Closing a code block shifted existing lines");
        closedBody.TextArea.Focus();
        closedBody.Select(closedBody.Document.TextLength - 1, 1);
        closedBody.SelectedText = "";
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != open || Descendants<MarkdownCodeEditor>(editor).Any() ||
            !editor.TextArea.IsKeyboardFocused || editor.CaretOffset != open.Length || Math.Abs(Baseline(editor, 4, editor) - positionBefore) > 1)
            throw new Exception($"Unclosing fence lost position or focus {editor.CaretOffset}, {Keyboard.FocusedElement}");
        Rect OutsideCaret()
        {
            var view = editor.TextArea.TextView;
            var layer = view.Layers.OfType<UIElement>().Single(l => l.GetType().Name == "CaretLayer");
            var rect = editor.TextArea.Caret.CalculateCaretRectangle();
            rect.Offset(-view.HorizontalOffset, -view.VerticalOffset);
            return layer.RenderTransform.TransformBounds(rect);
        }

        void CheckOutside(Rect prior, string scenario)
        {
            var typed = OutsideCaret();
            Console.WriteLine($"Outside {scenario}: {prior} -> {typed}");
            if (Math.Abs(prior.Left) > 1 || Math.Abs(prior.Height - AiChatTypography.FontSize) > .1 ||
                Math.Abs(prior.Top - typed.Top) > 1 || Math.Abs(prior.Height - typed.Height) > .1 ||
                prior.Top < -1 || prior.Bottom > editor.TextArea.TextView.ActualHeight + 1)
                throw new Exception($"Outside caret displaced at {scenario}: {prior} -> {typed}");
        }
        Keyboard.Focus(editor.TextArea);
        editor.Text = fenced;
        editor.CaretOffset = 0;
        editor.ScrollToEnd();
        await SettleMarkdownAsync(window, editor);
        var finalCode = Descendants<MarkdownCodeEditor>(editor).Single().Body;
        finalCode.TextArea.Focus();
        finalCode.CaretOffset = finalCode.Document.TextLength;
        finalCode.TextArea.Caret.BringCaretToView();
        await SettleMarkdownAsync(window, editor);
        var endOfCode = finalCode.TranslatePoint(new Point(0, finalCode.ActualHeight), outer).Y;
        editor.ScrollToVerticalOffset(outer.VerticalOffset + endOfCode - outer.ActualHeight + 48);
        await SettleMarkdownAsync(window, editor);
        var lastCodeY = finalCode.TranslatePoint(new Point(0, finalCode.ActualHeight), outer).Y;
        if (Math.Abs(lastCodeY - outer.ActualHeight + 48) > 2)
            throw new Exception($"Long code fixture failed to position last row: {lastCodeY}/{outer.ActualHeight}");
        finalCode.TextArea.RaiseEvent(CreateKey(window, Key.Down, Keyboard.PreviewKeyDownEvent));
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != fenced || editor.CaretOffset != fenced.Length || !editor.TextArea.IsKeyboardFocused)
            throw new Exception("Exiting long code changed the document or did not return focus");
        var belowLongBlock = OutsideCaret();
        if (Math.Abs(finalCode.TranslatePoint(new Point(0, finalCode.ActualHeight), outer).Y - lastCodeY) > 1)
            throw new Exception("Leaving a visible code block jumped the document");
        Capture(window, Path.Combine(output, "markdown-long-code-exit.png"));
        editor.TextArea.PerformTextInput("正文");
        await SettleMarkdownAsync(window, editor);
        CheckOutside(belowLongBlock, "long code");
        if (editor.Text != fenced + "\r\n\r\n正文") throw new Exception("Long fence exit did not retain source");
        editor.Document.UndoStack.Undo();
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != fenced) throw new Exception("Long fence exit undo failed");
        editor.CaretOffset = 0;
        editor.ScrollToHome();
        foreach (var marker in new[] { "\x60\x60\x60", "~~~~" })
        {
            var nl = marker[0] == '~' ? "\n" : "\r\n";
            var header = marker + "js title=example";
            var before = "前文" + nl + nl + header + nl + nl + "后文";
            Keyboard.Focus(editor.TextArea);
            editor.Text = before;
            editor.CaretOffset = before.IndexOf(header, StringComparison.Ordinal) + header.Length;
            await SettleMarkdownAsync(window, editor);
            editor.TextArea.RaiseEvent(CreateKey(window, Key.Enter, Keyboard.PreviewKeyDownEvent));
            await SettleMarkdownAsync(window, editor);
            var created = before.Replace(header, header + nl + nl + marker);
            if (editor.Text != created) throw new Exception("Fence completion: " + editor.Text);
            code = Descendants<MarkdownCodeEditor>(editor).Single();
            if (!code.Body.TextArea.IsKeyboardFocused || code.Body.Text != header + nl + nl + marker || code.Body.CaretOffset != header.Length + nl.Length)
                throw new Exception("New code block was not ready for typing");
            SendUnicodeInput(GetFocus(), 0x0102, 'x', 1);
            await SettleMarkdownAsync(window, editor);
            var typed = created.Replace(header + nl, header + nl + "x");
            if (editor.Text != typed) throw new Exception("First code character lost");
            code.Body.SelectAll();
            if (code.Body.SelectedText != header + nl + "x" + nl + marker)
                throw new Exception("Selection did not include both delimiters");
            code.Body.Select(marker.Length, 2);
            code.Body.SelectedText = "xml";
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != typed.Replace("js", "xml") || !code.Body.TextArea.IsKeyboardFocused ||
                code.Body.SyntaxHighlighting?.Name != "XML") throw new Exception("Language change failed " + editor.Text);
            Capture(window, Path.Combine(output, "code-language.png"));
            editor.Document.UndoStack.Undo();
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != typed || !code.Body.Text.StartsWith(header, StringComparison.Ordinal)) throw new Exception("Language undo failed");
            editor.Document.UndoStack.Undo();
            editor.Document.UndoStack.Undo();
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != before) throw new Exception("Fence undo failed");

            var intro = "前文" + nl + nl + "  " + header + nl;
            foreach (var tail in new[] { "", nl + nl })
            {
                var content = "const a = 1;" + nl + "const b = 2;" + tail;
                editor.Text = intro + content;
                editor.CaretOffset = 0;
                editor.ScrollToHome();
                await SettleMarkdownAsync(window, editor);
                if (Descendants<MarkdownCodeEditor>(editor).Any() || editor.Text != intro + content)
                    throw new Exception("Unclosed fence should remain editable in the document");
                Keyboard.Focus(editor.TextArea);
                editor.CaretOffset = editor.Text.Length;
                SendUnicodeInput(GetFocus(), 0x0102, '字', 1);
                await SettleMarkdownAsync(window, editor);
                if (editor.Text != intro + content + "字" || !editor.TextArea.IsKeyboardFocused)
                    throw new Exception($"Open fence input lost last line: {editor.Text}");
                Capture(window, Path.Combine(output, "code-open.png"));
                editor.Document.UndoStack.Undo();
                await SettleMarkdownAsync(window, editor);
                if (editor.Text != intro + content) throw new Exception("Open fence undo failed");
                Keyboard.Focus(editor.TextArea);
            }
            editor.Text = "前文" + nl + nl + nl + nl + "后文";
            editor.CaretOffset = "前文".Length + 2 * nl.Length;
            foreach (var ch in header)
            {
                editor.TextArea.PerformTextInput(ch.ToString());
                await SettleMarkdownAsync(window, editor);
                if (Descendants<MarkdownCodeEditor>(editor).Any()) throw new Exception("Fence took over following prose before Enter");
            }
            editor.TextArea.RaiseEvent(CreateKey(window, Key.Enter, Keyboard.PreviewKeyDownEvent));
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != created || !Descendants<MarkdownCodeEditor>(editor).Single().Body.TextArea.IsKeyboardFocused)
                throw new Exception($"Typing an opener damaged the following prose: {editor.Text}");
            Keyboard.Focus(editor.TextArea);
            var following = nl + nl + "中间正文" + nl + nl + marker + nl + "existing" + nl + marker;
            var beforeFence = "前文" + nl + nl;
            editor.Text = beforeFence + following;
            editor.CaretOffset = beforeFence.Length;
            await SettleMarkdownAsync(window, editor);
            foreach (var ch in marker + "js")
            {
                var expected = editor.CaretOffset + 1;
                editor.TextArea.PerformTextInput(ch.ToString());
                await SettleMarkdownAsync(window, editor);
                var previews = Descendants<MarkdownCodeEditor>(editor).ToArray();
                if (editor.CaretOffset != expected || previews.Length != 1 || previews[0].Body.Text != marker + nl + "existing" + nl + marker)
                    throw new Exception($"New fence paired with existing block at {editor.CaretOffset}, expected {expected}, blocks={previews.Length}");
            }
            var draftOffset = editor.CaretOffset;
            editor.CaretOffset = 0;
            await SettleMarkdownAsync(window, editor);
            void CheckDraft(string stage)
            {
                var blocks = Descendants<MarkdownCodeEditor>(editor).ToArray();
                if (blocks.Length != 1 || blocks[0].Body.Text != marker + nl + "existing" + nl + marker)
                    throw new Exception($"Draft fence consumed following prose after {stage}: {string.Join("/", blocks.Select(b => b.Body.Text))}");
            }
            CheckDraft("leaving opener");
            editor.CaretOffset = draftOffset;
            await SettleMarkdownAsync(window, editor);
            CheckDraft("returning");
            editor.TextArea.RaiseEvent(CreateKey(window, Key.Enter, Keyboard.PreviewKeyDownEvent));
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != beforeFence + marker + "js" + nl + nl + marker + following ||
                Descendants<MarkdownCodeEditor>(editor).Count() != 2 ||
                !Descendants<MarkdownCodeEditor>(editor).Single(c => c.Body.Document.GetLineByNumber(2).Length == 0).Body.TextArea.IsKeyboardFocused)
                throw new Exception("New fence insertion displaced an existing block");
            Keyboard.Focus(editor.TextArea);
            editor.Document.UndoStack.Undo();
            await SettleMarkdownAsync(window, editor);
            CheckDraft("undo");
            editor.Document.UndoStack.Redo();
            await SettleMarkdownAsync(window, editor);
            if (Descendants<MarkdownCodeEditor>(editor).Count() != 2)
                throw new Exception("Fence redo damaged following block");
            foreach (var tail in new[] { "已有正文", "已有 `code` 和 $x$" })
            {
                Keyboard.Focus(editor.TextArea);
                editor.Text = beforeFence + tail + following;
                editor.CaretOffset = beforeFence.Length;
                await SettleMarkdownAsync(window, editor);
                foreach (var ch in marker + "js")
                {
                    editor.TextArea.PerformTextInput(ch.ToString());
                    await SettleMarkdownAsync(window, editor);
                    CheckDraft("typing before existing prose");
                }
                var draft = beforeFence + marker + "js" + tail + following;
                if (editor.Text != draft || editor.CaretOffset != beforeFence.Length + marker.Length + 2)
                    throw new Exception("Caret moved into the original paragraph while typing an opener");
                editor.TextArea.RaiseEvent(CreateKey(window, Key.Enter, Keyboard.PreviewKeyDownEvent));
                await SettleMarkdownAsync(window, editor);
                var inserted = marker + "js" + nl + nl + marker;
                if (editor.Text != beforeFence + inserted + nl + tail + following ||
                    Descendants<MarkdownCodeEditor>(editor).Count() != 2 ||
                    !Descendants<MarkdownCodeEditor>(editor).Single(c => c.Body.Text == inserted).Body.TextArea.IsKeyboardFocused)
                    throw new Exception("Opening fence at paragraph start consumed existing text: " + editor.Text);
                Keyboard.Focus(editor.TextArea);
                editor.Document.UndoStack.Undo();
                await SettleMarkdownAsync(window, editor);
                if (editor.Text != draft) throw new Exception("Inserted block undo lost paragraph");
                CheckDraft("undo before existing prose");
            }
            Keyboard.Focus(editor.TextArea);
            editor.Text = beforeFence + "  原段落";
            editor.CaretOffset = beforeFence.Length + 2;
            await SettleMarkdownAsync(window, editor);
            foreach (var ch in marker) editor.TextArea.PerformTextInput(ch.ToString());
            await SettleMarkdownAsync(window, editor);
            editor.CaretOffset = 0;
            await SettleMarkdownAsync(window, editor);
            editor.CaretOffset = beforeFence.Length + 2 + marker.Length;
            await SettleMarkdownAsync(window, editor);
            editor.TextArea.RaiseEvent(CreateKey(window, Key.Enter, Keyboard.PreviewKeyDownEvent));
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != beforeFence + "  " + marker + nl + nl + "  " + marker + nl + "原段落" ||
                !Descendants<MarkdownCodeEditor>(editor).Single().Body.TextArea.IsKeyboardFocused)
                throw new Exception("Returning to an indented opener lost the paragraph: " + editor.Text);
            Console.WriteLine("PASS: fence insertion before prose, following block, undo, indent and caret return.");
            Keyboard.Focus(editor.TextArea);
            // Replace a placeholder on its own source line. A paragraph separator
            // no longer provides an insertion point for a fence opener.
            editor.Text = beforeFence + "x" + nl + "manual" + nl + following;
            editor.Select(beforeFence.Length, 1);
            await SettleMarkdownAsync(window, editor);
            foreach (var ch in marker + "js") editor.TextArea.PerformTextInput(ch.ToString());
            editor.CaretOffset = editor.Text.IndexOf("manual", StringComparison.Ordinal) + "manual".Length + nl.Length;
            await SettleMarkdownAsync(window, editor);
            CheckDraft("moving to manual closer");
            double MiddleY() => Baseline(editor, editor.Document.GetLineByOffset(
                editor.Text.IndexOf("中间正文", StringComparison.Ordinal)).LineNumber, editor);
            var manualY = Baseline(editor, 4, editor);
            var middleY = MiddleY();
            Capture(window, Path.Combine(output, "fence-draft-" + nl.Length + ".png"));
            foreach (var ch in marker) editor.TextArea.PerformTextInput(ch.ToString());
            await SettleMarkdownAsync(window, editor);
            var manual = Descendants<MarkdownCodeEditor>(editor).Select(c => c.Body.Text).ToArray();
            if (manual.Length != 2 || !manual.Contains(marker + "js" + nl + "manual" + nl + marker) ||
                !manual.Contains(marker + nl + "existing" + nl + marker))
                throw new Exception("Manual fence closure consumed a following block: " + editor.Text);
            var finished = Descendants<MarkdownCodeEditor>(editor).Single(b => b.Body.Text.Contains("manual"));
            var codeShift = Baseline(finished.Body, 2, editor) - manualY;
            var proseShift = MiddleY() - middleY;
            Console.WriteLine($"Draft closure: code {codeShift:F2}, prose {proseShift:F2} DIP");
            if (Math.Abs(codeShift) > 1 || Math.Abs(proseShift) > 1)
                throw new Exception("Closing draft above existing code shifted rows");
            Capture(window, Path.Combine(output, "fence-closed-" + nl.Length + ".png"));
            Keyboard.Focus(editor.TextArea);
            foreach (var direction in new[] { Key.Up, Key.Left, Key.Down, Key.Right, Key.Escape })
            {
                bool beforeBlock = direction is Key.Up or Key.Left;
                var original = marker + "js" + nl + "abc" + nl + marker;
                Keyboard.Focus(editor.TextArea);
                editor.Text = original;
                editor.CaretOffset = 0;
                await SettleMarkdownAsync(window, editor);
                var bodyAtEdge = Descendants<MarkdownCodeEditor>(editor).Single().Body;
                bodyAtEdge.TextArea.Focus();
                bodyAtEdge.CaretOffset = beforeBlock ? 0 : original.Length;
                await SettleMarkdownAsync(window, editor);
                if (!bodyAtEdge.TextArea.IsKeyboardFocused) throw new Exception("Edge code focus");
                bodyAtEdge.TextArea.RaiseEvent(CreateKey(window, direction, Keyboard.PreviewKeyDownEvent));
                await SettleMarkdownAsync(window, editor);
                if (editor.Text != original || !editor.TextArea.IsKeyboardFocused ||
                    editor.CaretOffset != (beforeBlock ? 0 : original.Length))
                    throw new Exception($"Leaving with {direction} changed source or position");
                var outside = OutsideCaret();
                if (direction == Key.Down) Capture(window, Path.Combine(output, "code-before-edge.png"));
                editor.TextArea.PerformTextInput("正文");
                await SettleMarkdownAsync(window, editor);
                if (!beforeBlock) CheckOutside(outside, direction.ToString());
                var expectedEdge = beforeBlock ? "正文" + nl + nl + original : original + nl + nl + "正文";
                if (editor.Text != expectedEdge || editor.CaretOffset != (beforeBlock ? 2 : expectedEdge.Length) ||
                    Descendants<MarkdownCodeEditor>(editor).Single().Body.Text != original)
                    throw new Exception($"Typing after {direction} damaged fence: {editor.Text}");
                if (direction == Key.Down) Capture(window, Path.Combine(output, "code-after-edge.png"));
                editor.Document.UndoStack.Undo();
                await SettleMarkdownAsync(window, editor);
                if (editor.Text != original) throw new Exception("Undo left an extra outside row");
                editor.CaretOffset = beforeBlock ? 0 : original.Length;
                Keyboard.Focus(editor.TextArea);
                if (direction is Key.Left or Key.Right)
                {
                    var data = new DataObject(DataFormats.UnicodeText, "甲\n乙");
                    var paste = new DataObjectPastingEventArgs(data, false, DataFormats.UnicodeText);
                    editor.TextArea.RaiseEvent(paste);
                    var chunk = "甲" + nl + "乙";
                    if (!paste.CommandCancelled || editor.Text != (beforeBlock ? chunk + nl + nl + original : original + nl + nl + chunk))
                        throw new Exception($"Paste after {direction} failed: {editor.Text}");
                }
                else
                {
                    editor.TextArea.RaiseEvent(CreateKey(window, Key.Enter, Keyboard.PreviewKeyDownEvent));
                    editor.TextArea.PerformTextInput("正文");
                    if (editor.Text != expectedEdge) throw new Exception("Enter introduced a duplicate line: " + editor.Text);
                }
                await SettleMarkdownAsync(window, editor);
            }
            Console.WriteLine("PASS: code at file edges, arrows, Esc, typing, paste, Enter and undo.");
            var edgeTable = "| A | B |" + nl + "|---|---|" + nl + "| 1 | 2 |";
            Keyboard.Focus(editor.TextArea);
            editor.Text = edgeTable;
            editor.CaretOffset = 0;
            await SettleMarkdownAsync(window, editor);
            var lastTable = Descendants<MarkdownTableEditor>(editor).Single();
            lastTable.FocusCell(1, 1);
            await SettleMarkdownAsync(window, editor);
            if (Keyboard.FocusedElement is not TextBox { Text: "2" } lastCell)
                throw new Exception("Cannot enter table at EOF");
            lastCell.RaiseEvent(CreateKey(window, Key.Escape, Keyboard.PreviewKeyDownEvent));
            await SettleMarkdownAsync(window, editor);
            if (!editor.TextArea.IsKeyboardFocused || editor.Text != edgeTable || editor.CaretOffset != edgeTable.Length)
                throw new Exception("Exiting table at EOF changed selection or source");
            var afterTable = OutsideCaret();
            editor.TextArea.PerformTextInput("表后");
            await SettleMarkdownAsync(window, editor);
            CheckOutside(afterTable, "table");
            if (editor.Text != edgeTable + nl + nl + "表后" ||
                Descendants<MarkdownTableEditor>(editor).Single().Source != edgeTable)
                throw new Exception("Text became part of the last table row: " + editor.Text);
            editor.Document.UndoStack.Undo();
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != edgeTable) throw new Exception("Table edge undo failed");
            editor.CaretOffset = 0;
            Keyboard.Focus(editor.TextArea);
            editor.TextArea.PerformTextInput("表前");
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != "表前" + nl + nl + edgeTable || editor.CaretOffset != 2 ||
                Descendants<MarkdownTableEditor>(editor).Single().Source != edgeTable)
                throw new Exception("Text became part of a table header");
            Console.WriteLine("PASS: typing before and after a table without touching its cells.");
            var longTail = following + nl + nl + new string('文', 17000);
            editor.Text = beforeFence + longTail;
            editor.CaretOffset = beforeFence.Length;
            await SettleMarkdownAsync(window, editor);
            foreach (var ch in marker + "js") editor.TextArea.PerformTextInput(ch.ToString());
            editor.CaretOffset = 0;
            await SettleMarkdownAsync(window, editor);
            CheckDraft("leaving during asynchronous parse");
            editor.TextArea.PerformTextInput("新");
            await SettleMarkdownAsync(window, editor);
            CheckDraft("editing before opener");
            editor.CaretOffset = draftOffset + 1;
            editor.TextArea.RaiseEvent(CreateKey(window, Key.Enter, Keyboard.PreviewKeyDownEvent));
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != "新" + beforeFence + marker + "js" + nl + nl + marker + longTail ||
                Descendants<MarkdownCodeEditor>(editor).Count() != 2)
                throw new Exception("Returning to shifted draft damaged following code");
            Keyboard.Focus(editor.TextArea);
            editor.Text = beforeFence + longTail;
            editor.CaretOffset = beforeFence.Length;
            await SettleMarkdownAsync(window, editor);
            foreach (var ch in marker) editor.TextArea.PerformTextInput(ch.ToString());
            editor.TextArea.RaiseEvent(CreateKey(window, Key.Enter, Keyboard.PreviewKeyDownEvent));
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != beforeFence + marker + nl + nl + marker + longTail ||
                !Descendants<MarkdownCodeEditor>(editor).Single(c => c.Body.Document.GetLineByNumber(2).Length == 0).Body.TextArea.IsKeyboardFocused)
                throw new Exception("Fast opener completion before background layout failed");
            Keyboard.Focus(editor.TextArea);
            editor.Text = "前文" + nl + nl + "  " + header;
            editor.CaretOffset = editor.Text.Length;
            await SettleMarkdownAsync(window, editor);
            editor.TextArea.RaiseEvent(CreateKey(window, Key.Enter, Keyboard.PreviewKeyDownEvent));
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != "前文" + nl + nl + "  " + header + nl + nl + "  " + marker)
                throw new Exception($"Indented opener completion failed: {editor.Text}");
        }
        Keyboard.Focus(editor.TextArea);
        var nestedCode = string.Join("\n", "前文", "", "> ~~~js", "> let x = 1;", "> x++;", "> ~~~", "",
            "- 列表", "", "  ~~~", "  first", "  second", "  ~~~", "", "    普通列表续段", "", "列表之外", "", "    alpha", "    beta", "", "后文");
        editor.Text = nestedCode;
        editor.CaretOffset = 0;
        await SettleMarkdownAsync(window, editor);
        Capture(window, Path.Combine(output, "code-nested.png"));
        if (editor.TextArea.TextView.GetVisualPosition(new ICSharpCode.AvalonEdit.TextViewPosition(15, 1),
            VisualYPosition.LineMiddle).X > 1) throw new Exception("List continuation acquired code numbers");
        var nestedEditors = Descendants<MarkdownCodeEditor>(editor).ToArray();
        if (nestedEditors.Length != 2) throw new Exception("Missing quoted or list code editor");
        foreach (var nestedEditor in nestedEditors)
        {
            var textView = nestedEditor.Body.TextArea.TextView;
            foreach (var row in new[] { 2, 3 })
            {
                var point = textView.GetVisualPosition(new ICSharpCode.AvalonEdit.TextViewPosition(row, 1), VisualYPosition.LineMiddle);
                var left = textView.TranslatePoint(point, editor.TextArea.TextView).X;
                if (left < (nestedEditor.Body.Text.Contains("let x") ? 85 : 18) || !nestedEditor.Body.ShowLineNumbers)
                    throw new Exception($"Missing nested code gutter at {row}: {left}");
            }
        }
        foreach (var row in new[] { 19, 20 })
        {
            var left = editor.TextArea.TextView.GetVisualPosition(new ICSharpCode.AvalonEdit.TextViewPosition(row, 1),
                VisualYPosition.LineMiddle).X;
            if (left < 18) throw new Exception($"No code number gutter at {row}: {left}");
        }
        var quotedBody = nestedEditors.Single(code => code.Body.Text.Contains("let x")).Body;
        quotedBody.TextArea.Focus();
        quotedBody.CaretOffset = quotedBody.Document.GetLineByNumber(2).EndOffset;
        System.Windows.Documents.EditingCommands.EnterParagraphBreak.Execute(null, quotedBody.TextArea);
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != nestedCode.Replace("> x++;", "> \n> x++;")) throw new Exception("Quoted code lost its prefix");
        editor.Undo();
        if (editor.Text != nestedCode) throw new Exception("Nested code undo failed");
        // Cross the look-ahead line, then edit beyond the prepared prefix before
        // revealing the fence. Only the live document may supply text and colors.
        var lead = string.Concat(Enumerable.Repeat("前文\n\n", 49)) +
            string.Concat(Enumerable.Repeat(new string('文', 220) + "\n", 12));
        var snippet = "~~~c\n/* " + new string('x', 160) + "\n*/\nint original;\n~~~";
        editor.Text = lead + snippet;
        editor.CaretOffset = 0;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        editor.ScrollToLine(99);
        await SettleMarkdownAsync(window, editor);
        if (Descendants<MarkdownCodeEditor>(editor).Any())
            throw new Exception("The approach to a code block attached an offscreen editor");
        editor.Document.Replace(lead.Length + snippet.IndexOf("original", StringComparison.Ordinal), 8, "changed");
        editor.ScrollToLine(111);
        await SettleMarkdownAsync(window, editor);
        var liveCode = Descendants<MarkdownCodeEditor>(editor).Single().Body;
        if (liveCode.Text != snippet.Replace("original", "changed") ||
            liveCode.TextArea.TextView.GetService(typeof(ICSharpCode.AvalonEdit.Highlighting.IHighlighter))
                is not ICSharpCode.AvalonEdit.Highlighting.IHighlighter highlighter ||
            !highlighter.HighlightLine(4).Sections.Any(s => s.Offset == liveCode.Document.GetLineByNumber(4).Offset && s.Length == 3))
            throw new Exception("C code did not highlight the current source after a multiline comment");
        Capture(window, Path.Combine(output, "code-approach.png"));

        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        var tallFence = "~~~c\n" + string.Concat(Enumerable.Repeat("int counter;\n", 100)) + "~~~";
        editor.Text = lead + tallFence;
        editor.CaretOffset = 0;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        editor.ScrollToLine(99);
        await SettleMarkdownAsync(window, editor);
        editor.ScrollToLine(101);
        await SettleMarkdownAsync(window, editor);
        var presentation = Field(editor, "_markdown")!;
        if (Field(presentation, "_pendingCode") is not { } pending ||
            Field(pending, "Editor") is not MarkdownCodeEditor detached || detached.IsLoaded ||
            !detached.Body.TextArea.TextView.VisualLinesValid)
            throw new Exception($"Expected a partially measured editor near the fence: {editor.VisibleSourceRange}");
        var measured = detached.Body.TextArea.TextView.VisualLines.ToArray();
        if (measured.Length is < 1 or > 34)
            throw new Exception($"Unexpected speculative line count: {measured.Length}");
        editor.ScrollToLine(111);
        await SettleMarkdownAsync(window, editor);
        var attached = Descendants<MarkdownCodeEditor>(editor).Single();
        var full = attached.Body.TextArea.TextView;
        if (attached != detached || full.VisualLines.Count != 102 ||
            !full.VisualLines.Intersect(measured).Any() || attached.Body.VerticalOffset != 0 ||
            attached.Body.Text != tallFence || Field(presentation, "_pendingCode") != null)
            throw new Exception($"Failed to reuse a partial code layout: rows {full.VisualLines.Count}, retained {full.VisualLines.Intersect(measured).Count()}");
        Console.WriteLine($"Prepared {measured.Length} rows, reused {full.VisualLines.Intersect(measured).Count()} of them in a {full.VisualLines.Count}-line fence.");
        Capture(window, Path.Combine(output, "code-staged.png"));
        if (Field(presentation, "_recentCode") is Border?[] recent && recent.Any(f => f?.Child == attached))
            throw new Exception("Tall Markdown editor was retained as a short fence");
        await CheckTabbedCodeApproachAsync(window, editor, output, lead);
        await CheckNeighboringCodeAsync(window, editor, output);
        await CheckCodeSpacingAsync(window, editor, output);
        await CheckColdPictureAsync(window, editor, output);
        await CheckColdWheelFramesAsync(window, editor);
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        await CheckMarkdownMiddleAsync(window, editor, output, editor.TextArea.TextView, new Point(180, 100));
        await CheckColdDragAsync(window, editor);
        await CheckRepeatPanAsync(window, editor);
        await CheckPanSelectionAsync(window, editor, output);
        await CheckLongMarkdownOutlineAsync(window, editor, output);
        await CheckProseSpacingAsync(window, editor, output);
        await CheckInlineCodeFrameAsync(window, editor, output);
        await CheckDenseInlineAsync(window, editor, output);
        await CheckMarkdownCodeMenuAsync(window, editor, output);
        await CheckCodePairsAsync(window, editor, output);
        await CheckMarkdownCodeColorsAsync(window, editor, output);
        await CheckMarkdownBlockReturnAsync(window, editor, output);
        await CheckCodeEmojiAsync(window, editor, output);
        var prefix = "普通文本普通文本普通文本普通文本普通文本 ";
        var token = "a.b(" + new string('m', 125) + ").foo(123456789);";
        var middle = "前文\n\n" + prefix + "\x60" + token + "\x60 后文\n\n代码与链接 \u0060example(x)\u0060 和 [示例](https://example.org)\n\n末尾";
        editor.Text = middle;
        editor.CaretOffset = 0;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        var view = editor.TextArea.TextView;
        var wrapped = view.GetOrConstructVisualLine(editor.Document.GetLineByNumber(3));
        Capture(window, Path.Combine(output, "inline-break.png"));
        var first = wrapped.TextLines[0];
        Console.WriteLine($"Inline code first line {first.Length}, width {first.WidthIncludingTrailingWhitespace:F2} of {view.ActualWidth:F2}");
        if (wrapped.TextLines.Count < 2 || first.WidthIncludingTrailingWhitespace < view.ActualWidth - editor.GridCellWidth * 2)
            throw new Exception("Inline code moved a word to the next line leaving a visible gap");
        // Validate the actual runs passed to WPF, including the transition between
        // directly drawn letters and punctuation which may need outline fitting.
        var runs = wrapped.TextLines.SelectMany(row => row.GetTextRunSpans())
            .Select(span => span.Value).OfType<System.Windows.Media.TextFormatting.TextEmbeddedObject>()
            .Where(run => run.GetType().Name == "FixedGridRun").ToArray();
        if (runs.Length != token.Length) throw new Exception($"Inline identifier had {runs.Length} runs for {token.Length} characters");
        var props = runs[0].Properties;
        var reference = new System.Windows.Media.FormattedText(token, props.CultureInfo, FlowDirection.LeftToRight,
            props.Typeface, props.FontRenderingEmSize, props.ForegroundBrush, System.Windows.Media.VisualTreeHelper.GetDpi(view).PixelsPerDip);
        var metrics = runs.Cast<LatexEditor.FixedGridRun>().Select(run => run.GlyphMetrics).ToArray();
        if (runs.Any(run => Math.Abs(run.Format(view.ActualWidth).Height - 27) > .05 ||
                            Math.Abs(run.Format(view.ActualWidth).Baseline - 20) > .05))
            throw new Exception("Wrapped Markdown code lost the body line height");
        var baselineError = metrics.Max(m => Math.Abs(m.Baseline - reference.Baseline));
        var heightError = metrics.Max(m => Math.Abs(m.Height - reference.Height));
        Console.WriteLine($"Inline grid reference {reference.Baseline:F3}/{reference.Height:F3}, max deviations {baselineError:F3}/{heightError:F3} DIP");
        if (baselineError > .05 || heightError > .05 || metrics.Any(m => Math.Abs(m.Width - editor.GridCellWidth) > .01))
            throw new Exception("Inline code changed the editor font metrics or cell advance");
        var selectedStart = middle.IndexOf(token, StringComparison.Ordinal) + 45;
        editor.Select(selectedStart, 55);
        await SettleMarkdownAsync(window, editor);
        if (editor.SelectedText != token.Substring(45, 55)) throw new Exception("Wrapped code selection changed source");
        Capture(window, Path.Combine(output, "inline-selection.png"));
        editor.Select(0, 0);
        editor.CaretOffset = 0;
        await SettleMarkdownAsync(window, editor);
        async Task ClickText(int position)
        {
            var location = editor.Document.GetLocation(position);
            var point = view.GetVisualPosition(new ICSharpCode.AvalonEdit.TextViewPosition(location), VisualYPosition.LineMiddle) - view.ScrollOffset;
            await MarkdownDragAsync(window, view, point + new Vector(1, 0), new Vector(), null);
            await SettleMarkdownAsync(window, editor);
            if (editor.CaretOffset != position) throw new Exception($"Inline click expected {position}, got {editor.CaretOffset}");
        }
        var insertion = middle.IndexOf(").foo", StringComparison.Ordinal);
        await ClickText(insertion);
        SendUnicodeInput(GetFocus(), 0x0102, 'z', 1);
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != middle.Insert(insertion, "z")) throw new Exception("Wrong insertion on wrapped code");
        editor.Undo();
        await SettleMarkdownAsync(window, editor);
        var example = middle.IndexOf("example(x)", StringComparison.Ordinal);
        var link = middle.IndexOf("示例", StringComparison.Ordinal);
        double Width() => view.GetOrConstructVisualLine(editor.Document.GetLineByNumber(5)).TextLines.Sum(row => row.WidthIncludingTrailingWhitespace);
        var closed = Width();
        await ClickText(example + 4);
        var codeWidth = Width();
        if (codeWidth <= closed || codeWidth > closed + editor.FontSize * 2) throw new Exception($"Code marker reveal {closed} -> {codeWidth}");
        Capture(window, Path.Combine(output, "inline-active.png"));
        await ClickText(link + 1);
        if (Width() < closed + 80) throw new Exception("Link target not visible");
        Capture(window, Path.Combine(output, "inline-link.png"));
        editor.CaretOffset = 0;
        await SettleMarkdownAsync(window, editor);
        if (Math.Abs(Width() - closed) > 0.1 || editor.Text != middle) throw new Exception("Inline exit changed source or width");
        var from = view.GetVisualPosition(new ICSharpCode.AvalonEdit.TextViewPosition(editor.Document.GetLocation(example + 1)),
            VisualYPosition.LineMiddle) - view.ScrollOffset;
        var to = view.GetVisualPosition(new ICSharpCode.AvalonEdit.TextViewPosition(editor.Document.GetLocation(example + 7)),
            VisualYPosition.LineMiddle) - view.ScrollOffset;
        await MarkdownDragAsync(window, view, from + new Vector(1, 0), to - from, null);
        await SettleMarkdownAsync(window, editor);
        if (editor.SelectedText != "xample") throw new Exception($"Marker reveal moved selection to '{editor.SelectedText}'");
        editor.TextArea.ClearSelection();
        var glyphs = string.Concat(Enumerable.Repeat("e\u0301👩‍💻汉字 ", 35));
        editor.Text = "前文\n\n\u0060" + glyphs + "\u0060\n\n后文";
        editor.CaretOffset = 0;
        await SettleMarkdownAsync(window, editor);
        wrapped = view.GetOrConstructVisualLine(editor.Document.GetLineByNumber(3));
        var boundaries = System.Globalization.StringInfo.ParseCombiningCharacters(glyphs).ToHashSet();
        var end = 0;
        foreach (var row in wrapped.TextLines.Take(wrapped.TextLines.Count - 1))
        {
            end += row.Length;
            var relative = wrapped.GetRelativeOffset(end) - 1;
            if (!boundaries.Contains(relative)) throw new Exception($"Split grapheme at {relative}");
        }
        if (end == 0) throw new Exception("Long combined text did not wrap");
        await ClickText(editor.Document.GetLineByNumber(3).Offset + 1 + "e\u0301👩‍💻".Length);
        Capture(window, Path.Combine(output, "inline-graphemes.png"));
        void CheckQuoteGuides(double firstText, double nestedText, bool nestedBlock)
        {
            var dpi = System.Windows.Media.VisualTreeHelper.GetDpi(view);
            var width = (int)(nestedText * dpi.DpiScaleX);
            var bitmap = new System.Windows.Media.Imaging.RenderTargetBitmap(width,
                (int)(view.ActualHeight * dpi.DpiScaleY), dpi.PixelsPerInchX, dpi.PixelsPerInchY, System.Windows.Media.PixelFormats.Pbgra32);
            bitmap.Render(view);
            var color = ((System.Windows.Media.SolidColorBrush)view.FindResource("Guide")).Color;
            var pixels = new byte[width * bitmap.PixelHeight * 4];
            bitmap.CopyPixels(new Int32Rect(0, 0, width, bitmap.PixelHeight), pixels, width * 4, 0);
            bool Ink(int x, int y)
            {
                var p = (y * width + x) * 4;
                return Math.Abs(pixels[p] - color.B) <= 3 && Math.Abs(pixels[p + 1] - color.G) <= 3 &&
                    Math.Abs(pixels[p + 2] - color.R) <= 3;
            }
            int Middle(int line)
            {
                var visual = view.GetOrConstructVisualLine(editor.Document.GetLineByNumber(line));
                return (int)((visual.VisualTop + visual.Height / 2 - view.VerticalOffset) * dpi.DpiScaleY);
            }
            int Guide(int from, int to, int y)
            {
                var positions = Enumerable.Range(from, to - from).Where(x => Ink(x, y)).ToArray();
                if (positions.Length / dpi.DpiScaleX is < 2 or > 4) throw new Exception($"Quote guide width {positions.Length} at y={y}");
                return positions[positions.Length / 2];
            }
            var outer = Guide(0, (int)(firstText * dpi.DpiScaleX), Middle(3));
            var last = nestedBlock ? 7 : 4;
            for (int y = Middle(3); y <= Middle(last); y++)
                if (!Ink(outer, y)) throw new Exception($"Broken outer quote guide at y={y}");
            if (Ink(outer, Middle(1)) || Ink(outer, Middle(last + 2))) throw new Exception("Guide leaked into prose");
            if (!nestedBlock) return;
            var inner = Guide((int)((firstText - 5) * dpi.DpiScaleX), width, Middle(6));
            if (inner <= outer || !Ink(inner, Middle(7))) throw new Exception("Missing nested quote guide");
        }
        editor.Text = "正文\n\n> First\n> Second\n\n后文";
        editor.CaretOffset = 0;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        var firstTextX = view.GetVisualPosition(new ICSharpCode.AvalonEdit.TextViewPosition(3, 3), VisualYPosition.LineMiddle).X;
        CheckQuoteGuides(firstTextX, firstTextX, false);
        Capture(window, Path.Combine(output, "quote-single.png"));
        foreach (var nl in new[] { "\n", "\r\n" })
        {
            var sample = string.Join(nl, "正文", "", "> Alpha 引用的第一行", "没有大于号的第二行", ">",
                "> > Bravo 嵌套", "> > Charlie 末尾", "", "后文");
            editor.Text = sample;
            editor.CaretOffset = 0;
            editor.ScrollToHome();
            await SettleMarkdownAsync(window, editor);
            Capture(window, Path.Combine(output, "quote-nested.png"));
            double X(int row, int column) => view.GetVisualPosition(new ICSharpCode.AvalonEdit.TextViewPosition(row, column),
                VisualYPosition.LineMiddle).X;
            var left = X(3, 3);
            var continuation = X(4, 1);
            var nested = X(6, 5);
            Console.WriteLine($"Quotes: first={left}, continuation={continuation}, nested={nested}");
            if (Math.Abs(left - continuation) > 1 || left < 45 || nested - left is < 14 or > 24 || Math.Abs(X(7, 5) - nested) > 1)
                throw new Exception("Quoted text margins diverged");
            CheckQuoteGuides(left, nested, true);
            async Task EnterQuote(string expected)
            {
                var enter = CreateKey(window, Key.Enter, Keyboard.PreviewKeyDownEvent);
                editor.TextArea.RaiseEvent(enter);
                await SettleMarkdownAsync(window, editor);
                if (!enter.Handled || editor.Text != expected) throw new Exception($"Quote paragraph failed: {editor.Text}");
            }
            editor.CaretOffset = editor.Document.GetLineByNumber(7).EndOffset;
            var position = editor.CaretOffset;
            await EnterQuote(sample.Insert(position, nl + "> >" + nl + "> > "));
            await EnterQuote(sample.Insert(position, nl + ">" + nl + "> "));
            await EnterQuote(sample.Insert(position, nl + nl));
            editor.Undo();
            editor.Undo();
            editor.Undo();
            if (editor.Text != sample) throw new Exception("Undo did not restore quote source");
            editor.CaretOffset = editor.Document.GetLineByNumber(4).EndOffset;
            await EnterQuote(sample.Insert(editor.CaretOffset, nl + ">" + nl + "> "));
            editor.Undo();
            async Task Press(int vk, int scan)
            {
                var old = new byte[256];
                if (!GetKeyboardState(old)) throw new Exception("Quote keyboard unavailable");
                try
                {
                    var handle = GetFocus();
                    var state = new byte[256];
                    var data = (scan << 16) | 1;
                    state[vk] = 128;
                    if (!SetKeyboardState(state) || !PostMessage(handle, 0x100, vk, data)) throw new Exception("Quote key down failed");
                    await SettleMarkdownAsync(window, editor);
                    state[vk] = 0;
                    if (!SetKeyboardState(state) || !PostMessage(handle, 0x101, vk, data | unchecked((int)0xc0000000)))
                        throw new Exception("Quote key up failed");
                    await SettleMarkdownAsync(window, editor);
                }
                finally { SetKeyboardState(old); }
            }
            var failures = new List<string>();
            async Task ListBack(string name, string source, string expected, string target)
            {
                editor.Text = source;
                var start = source.IndexOf(target, StringComparison.Ordinal);
                editor.CaretOffset = start + target.Length;
                await SettleMarkdownAsync(window, editor);
                var bytes = GC.GetTotalAllocatedBytes(true);
                var clock = System.Diagnostics.Stopwatch.StartNew();
                await Press(0x24, 0x147);
                var home = editor.CaretOffset;
                await Press(8, 14);
                clock.Stop();
                var allocated = GC.GetTotalAllocatedBytes(true) - bytes;
                Console.WriteLine($"ListBack,{name},{clock.Elapsed.TotalMilliseconds:F2},{allocated},{Descendants<FrameworkElement>(editor).Count(x => x.IsVisible)}");
                if (home != start || editor.Text != expected || editor.CaretOffset != expected.IndexOf(target, StringComparison.Ordinal))
                    failures.Add($"{name} Home {home}/{start} Backspace {editor.CaretOffset}: {editor.Text}");
                if (nl == "\n") Capture(window, Path.Combine(output, $"back-{name}.png"));
                if (name is "nested" or "ordered-child" or "four")
                {
                    var tree = Markdig.Markdown.Parse(editor.Text, MarkdownDocumentLayout.Pipeline);
                    var parent = (Markdig.Syntax.ListItemBlock)((Markdig.Syntax.ListBlock)tree[0])[0];
                    if (name == "four")
                        for (var depth = 1; depth < 3; depth++)
                            parent = (Markdig.Syntax.ListItemBlock)((Markdig.Syntax.ListBlock)parent[1])[0];
                    if (parent.Count < 2 || parent[1] is not Markdig.Syntax.ParagraphBlock ||
                        name != "four" && (parent.Count != 3 || parent[2] is not Markdig.Syntax.ListBlock))
                        failures.Add($"{name} lost parent paragraph or remaining children");
                }
                if (name is "peer" or "ordered" or "middle" or "nested" or "ordered-child" && editor.Text == expected)
                {
                    var previous = editor.Document.GetLineByNumber(1);
                    var next = editor.Document.GetLineByNumber(3);
                    var joinAt = previous.Length;
                    var firstText = joinAt - (name is "middle" or "nested" or "ordered-child" ? 4 : 5);
                    if (Math.Abs(X(1, firstText + 1) - X(3, editor.CaretOffset - next.Offset + 1)) > 1)
                        failures.Add($"{name} continuation not aligned");
                    editor.CaretOffset = next.EndOffset;
                    await Press(0x24, 0x147);
                    await Press(8, 14);
                    if (editor.Text != expected.Remove(joinAt, expected.IndexOf(target, StringComparison.Ordinal) - joinAt) || editor.CaretOffset != joinAt)
                        failures.Add($"{name} second Backspace: {editor.Text}");
                    editor.Undo();
                    await SettleMarkdownAsync(window, editor);
                }
                if (source != editor.Text) editor.Undo();
                await SettleMarkdownAsync(window, editor);
                if (editor.Text != source) failures.Add($"Undo at {name} changed source");
            }
            await ListBack("task", $"- [x] Done{nl}- [ ] Later", $"Done{nl}{nl}- [ ] Later", "Done");
            await ListBack("peer", $"- First{nl}- Second{nl}- Third", $"- First{nl}{nl}  Second{nl}- Third", "Second");
            await ListBack("nested", $"1. Root{nl}   - Child{nl}   - Other", $"1. Root{nl}{nl}   Child{nl}{nl}   - Other", "Child");
            await ListBack("ordered-child", $"1. Root{nl}   1. Child{nl}   2. Other", $"1. Root{nl}{nl}   Child{nl}{nl}   2. Other", "Child");
            await ListBack("four", $"- A{nl}  - B{nl}    - C{nl}      1. D", $"- A{nl}  - B{nl}    - C{nl}{nl}      D", "D");
            await ListBack("ordered", $"10. First{nl}11. Second", $"10. First{nl}{nl}    Second", "Second");
            await ListBack("middle", $"- [x] Done{nl}- [ ] Later", $"- [x] Done{nl}{nl}  Later", "Later");
            await ListBack("solo", "1. Single", "Single", "Single");
            async Task DeleteAtEnd(string name, string source, int row, string expected)
            {
                editor.Text = source;
                var join = editor.Document.GetLineByNumber(row).EndOffset;
                editor.CaretOffset = join;
                await SettleMarkdownAsync(window, editor);
                var bytes = GC.GetTotalAllocatedBytes(true);
                var clock = System.Diagnostics.Stopwatch.StartNew();
                await Press(46, 0x153);
                clock.Stop();
                var allocated = GC.GetTotalAllocatedBytes(true) - bytes;
                Console.WriteLine($"DeleteEdge,{name},{clock.Elapsed.TotalMilliseconds:F2},{allocated},{Descendants<FrameworkElement>(editor).Count(x => x.IsVisible)}");
                if (editor.Text != expected || editor.CaretOffset != join)
                    failures.Add($"Delete at {name} left {editor.CaretOffset}: {editor.Text}");
                if (nl == "\n") Capture(window, Path.Combine(output, $"delete-{name}.png"));
                editor.Undo();
                await SettleMarkdownAsync(window, editor);
                if (editor.Text != source) throw new Exception($"Undo at {name} changed source");
            }
            await DeleteAtEnd("nested", sample, 6, sample.Replace(nl + "> > Charlie", "Charlie"));
            await DeleteAtEnd("quote", $"> Alpha{nl}>{nl}> Beta{nl}> Charlie", 1, $"> AlphaBeta{nl}> Charlie");
            await DeleteAtEnd("bullet", $"- First{nl}- Second", 1, "- FirstSecond");
            await DeleteAtEnd("ordered", $"1. A{nl}   1. B{nl}   2. C", 2, $"1. A{nl}   1. BC");
            await DeleteAtEnd("checked", $"- [x] First{nl}- [ ] Second", 1, "- [x] FirstSecond");
            await DeleteAtEnd("unchecked", $"- [ ] Third{nl}- [x] Fourth", 1, "- [ ] ThirdFourth");
            if (failures.Count != 0) throw new Exception(string.Join(Environment.NewLine, failures));
            editor.Text = sample;
            await SettleMarkdownAsync(window, editor);
            editor.CaretOffset = editor.Document.GetLineByNumber(7).EndOffset;
            await Press(0x24, 0x147);
            await Press(8, 14);
            if (editor.Text != sample.Replace(nl + "> > Charlie", "Charlie") ||
                editor.CaretOffset != editor.Text.IndexOf("Charlie", StringComparison.Ordinal))
                throw new Exception($"Backspace did not join quote lines: {editor.CaretOffset} {editor.Text}");
            editor.Undo();
            editor.CaretOffset = editor.Document.GetLineByNumber(6).EndOffset;
            await Press(0x24, 0x147);
            await Press(8, 14);
            if (editor.Text != sample.Replace("> > ", "> ") || editor.CaretOffset != editor.Text.IndexOf("Bravo", StringComparison.Ordinal))
                throw new Exception($"Backspace did not outdent paragraph: {editor.CaretOffset} {editor.Text}");
            editor.Undo();
            editor.CaretOffset = editor.Document.GetLineByNumber(4).Offset;
            await Press(8, 14);
            if (editor.Text != sample.Replace(nl + "没有", "没有")) throw new Exception("Lazy quote join failed");
            editor.Undo();
            editor.CaretOffset = editor.Document.GetLineByNumber(7).EndOffset;
            await Press(13, 28);
            SendUnicodeInput(GetFocus(), 0x0102, '续', 1);
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != sample.Insert(position, nl + "> >" + nl + "> > 续"))
                throw new Exception($"Nested quote input at wrong location: {editor.Text}");
            Capture(window, Path.Combine(output, "quote-continue.png"));
            editor.Undo();
            editor.Undo();
            if (editor.Text != sample) throw new Exception("Undo changed quote delimiters");
            editor.CaretOffset = editor.Document.GetLineByNumber(7).EndOffset;
            await Press(13, 28);
            await Press(8, 14);
            if (editor.Text != sample.Insert(position, nl + ">" + nl + "> "))
                throw new Exception($"Empty quote did not outdent: {editor.Text}");
            editor.Text = "> 起始" + nl + "**加粗** 续行";
            editor.CaretOffset = 0;
            await SettleMarkdownAsync(window, editor);
            Capture(window, Path.Combine(output, "quote-emphasis.png"));
            if (Math.Abs(X(2, 3) - left) > 1) throw new Exception($"Quoted emphasis starts at {X(2, 3)}");
        }
        editor.Text = text;
        await SettleMarkdownAsync(window, editor);
        Console.WriteLine("PASS: inline code wraps, numbered code scrolls with the document, edits and undoes.");
    }

    private static async Task CheckStagedTableAsync(MainWindow window, LatexEditor editor, string output, string approach)
    {
        var presentation = Field(editor, "_markdown")!;
        foreach (var wide in new[] { false, true })
        {
            var count = wide ? 10 : 3;
            var header = "|" + string.Concat(Enumerable.Range(1, count).Select(n => $" 标题{n} |"));
            var rule = "|" + string.Concat(Enumerable.Repeat(" --- |", count));
            var row = "| 甲 | 乙 |" + string.Concat(Enumerable.Repeat(" 表格正文与数字 0123 |", count - 2));
            var document = approach + header + "\n" + rule + "\n" + row + "\n\n尾段";
            editor.Document.Text = document;
            editor.CaretOffset = 0;
            editor.ScrollToHome();
            await SettleMarkdownAsync(window, editor);
            editor.ScrollToLine(103);
            await SettleMarkdownAsync(window, editor);
            var pending = Field(presentation, "_pendingTable");
            if (pending == null || Field(pending, "Frame") is not Border frame || frame.IsLoaded)
                throw new Exception($"Expected a detached table near line 103, got {editor.VisibleSourceRange}");
            for (var i = 0; i < 8 && !frame.IsArrangeValid; i++)
            {
                // Adjacent logical lines may already be fully visible.
                editor.ScrollToVerticalOffset(editor.VerticalOffset + 3 * editor.TextArea.TextView.DefaultLineHeight);
                await SettleMarkdownAsync(window, editor);
            }
            if (frame.IsLoaded || !frame.IsMeasureValid || !frame.IsArrangeValid || frame.ActualHeight < 60 ||
                Field(presentation, "_pendingTable") != null || Descendants<MarkdownTableEditor>(editor).Any())
                throw new Exception($"Detached table preparation failed: {frame.RenderSize}, {editor.VisibleSourceRange}");
            var staged = Descendants<MarkdownTableEditor>(frame).Single();
            var height = staged.ActualHeight;
            editor.ScrollToLine(111);
            await SettleMarkdownAsync(window, editor);
            var shown = Descendants<MarkdownTableEditor>(editor).Single();
            if (shown != staged || Math.Abs(height - shown.ActualHeight) > 1 || editor.Text != document ||
                (frame.Child is ScrollViewer) != wide || !frame.IsLoaded)
                throw new Exception($"Staged table changed on attachment: {height} -> {shown.ActualHeight}, wide={wide}");
            Capture(window, Path.Combine(output, $"table-staged-{wide}.png"));
            shown.FocusCell(1, 1);
            await SettleMarkdownAsync(window, editor);
            if (Keyboard.FocusedElement is not TextBox { Text: "乙" } input)
                throw new Exception("Staged table did not accept cell focus");
            input.RaiseEvent(CreateKey(window, Key.Escape, Keyboard.PreviewKeyDownEvent));
            await SettleMarkdownAsync(window, editor);
        }
        Console.WriteLine("PASS: normal and wide tables reuse detached layout and accept editing.");
    }

    private static void CheckMarkdownFormulaInk(ChatSvg svg, ChatSvg encoded, bool display, int slice)
    {
        foreach (var scale in new[] { 1, 2 })
        {
            (Size Size, double Baseline, byte[] Pixels) Render(bool useEncoded)
            {
                var formula = new ChatFormula("test", display, asset: useEncoded ? encoded : svg);
                if (slice >= 0) formula.SetInlineSlice(slice);
                System.Windows.Documents.TextElement.SetFontSize(formula, 18);
                System.Windows.Documents.TextElement.SetForeground(formula,
                    scale == 1 ? System.Windows.Media.Brushes.Black : System.Windows.Media.Brushes.White);
                formula.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
                var size = formula.DesiredSize;
                formula.Arrange(new Rect(size));
                var width = (int)Math.Ceiling(size.Width * scale);
                var height = (int)Math.Ceiling(size.Height * scale);
                var bitmap = new System.Windows.Media.Imaging.RenderTargetBitmap(width, height, 96 * scale, 96 * scale,
                    System.Windows.Media.PixelFormats.Pbgra32);
                bitmap.Render(formula);
                var pixels = new byte[width * height * 4];
                bitmap.CopyPixels(pixels, width * 4, 0);
                return (size, TextBlock.GetBaselineOffset(formula), pixels);
            }
            var reference = Render(false);
            var current = Render(true);
            if (current.Size != reference.Size || current.Baseline != reference.Baseline)
                throw new Exception("SVG encoding changed the formula box");
            var ink = 0L;
            var error = 0L;
            for (var i = 0; i < current.Pixels.Length; i++)
            {
                ink += reference.Pixels[i];
                error += Math.Abs(current.Pixels[i] - reference.Pixels[i]);
            }
            Console.WriteLine($"SVG ink display={display} slice={slice} scale={scale} ink={ink} difference={error}");
            if (ink == 0 || error > ink / 1000) throw new Exception("SVG encoding differs from direct vector rendering");
        }
    }

    private static async Task CheckLongMarkdownFormulasAsync(MainWindow window, string output)
    {
        var nested = ChatSvg.Read(System.Xml.Linq.XElement.Parse("""
            <svg viewBox="0 0 40 18">
              <defs>
                <path id="a" d="M0 0 L4 0 L4 3 Q2 5 0 3 Z" />
                <use id="b" href="#a" transform="scale(0.5)" />
              </defs>
              <g transform="translate(2 3) scale(1.5)">
                <use href="#a" x="1" y="2" />
                <use href="#a" x="6" y="2" />
                <use href="#b" x="12" y="2" />
                <rect x="0" y="7" width="18" height="0.25" />
              </g>
            </svg>
            """), "nested.svg");
        var task = Task.FromResult(nested);
        var encoded = await ChatSvg.ForDocument(task);
        if (encoded.Geometry is not System.Windows.Media.StreamGeometry { IsFrozen: true } ||
            !ReferenceEquals(encoded, await ChatSvg.ForDocument(task)))
            throw new Exception("Document formula did not reuse its frozen path");
        CheckMarkdownFormulaInk(nested, encoded, false, -1);
        var path = Path.Combine(output, "long.md");
        var sum = string.Join("+", Enumerable.Range(1, 32).Select(i => $"a_{{{i}}}^2"));
        var text = "开头\r\n\r\n前文 $" + sum + "$ 后文\r\n\r\n$$\r\n" + sum + "\r\n$$\r\n\r\n结束";
        File.WriteAllText(path, text);
        await CallAsync(window, "OpenAsync", path);
        var editor = (LatexEditor)window.FindName("Editor");
        Keyboard.Focus(editor.TextArea);
        editor.CaretOffset = 1;
        await SettleMarkdownAsync(window, editor);
        await WaitForMarkdownAssetsAsync(window, editor);
        Capture(window, Path.Combine(output, "long.png"));
        var line = editor.TextArea.TextView.GetOrConstructVisualLine(editor.Document.GetLineByNumber(3));
        CheckMarkdownBaselines(editor, 3);
        var parts = line.Elements.OfType<InlineObjectElement>().ToArray();
        var errors = string.Join(" ", Descendants<ChatFormula>(editor).Select(f => f.Error));
        if (parts.Length < 2 || line.TextLines.Count < 2 || parts.Sum(p => p.DocumentLength) != sum.Length + 2)
            throw new Exception($"Inline wrap failed: {parts.Length} pieces, {line.TextLines.Count} lines. {errors}");
        var display = Descendants<ChatFormulaHost>(editor).Single();
        if (display.Formula.Asset is not { Geometry: System.Windows.Media.StreamGeometry } svg)
            throw new Exception("Missing display SVG");
        CheckMarkdownFormulaInk(await ChatTexRenderer.RenderAsync(sum, true), svg, true, -1);
        var inline = Descendants<ChatFormula>(editor).First(f => f.Asset?.InlineSlices.Count > 1);
        var reference = await ChatTexRenderer.RenderAsync(sum, false);
        var slices = inline.Asset!;
        CheckMarkdownFormulaInk(reference, slices, false, -1);
        foreach (var i in new[] { 0, slices.InlineSlices.Count / 2, slices.InlineSlices.Count - 1 })
            CheckMarkdownFormulaInk(reference, slices, false, i);
        if (display.Child is not ScrollViewer { ScrollableWidth: > 0 } viewer) throw new Exception("Display overflow: " + errors);
        foreach (var right in new[] { false, true })
        {
            var x = viewer.HorizontalOffset;
            await MarkdownDragAsync(window, viewer, new Point(200, 12), new Vector(-48, 0), right);
            await SettleMarkdownAsync(window, editor);
            if (!viewer.IsVisible || Math.Abs(viewer.HorizontalOffset - x - 48) > 1)
                throw new Exception($"Display chord switched to source or missed movement: {viewer.HorizontalOffset} vs {x}");
        }
        await CheckMarkdownMiddleAsync(window, editor, output, viewer, new Point(200, 12), viewer);
        viewer.ScrollToRightEnd();
        await SettleMarkdownAsync(window, editor);
        if (viewer.HorizontalOffset <= 0) throw new Exception("Unable to scroll display math");
        var last = (FrameworkElement)parts[^1].Element;
        await MarkdownDragAsync(window, last, new Point(last.ActualWidth / 2, last.ActualHeight / 2), new Vector(), null);
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != text || editor.CaretOffset <= text.IndexOf('$') ||
            editor.TextArea.TextView.GetOrConstructVisualLine(editor.Document.GetLineByNumber(3)).Elements.OfType<InlineObjectElement>().Any())
            throw new Exception($"Wrapped equation failed to reveal as one source span, caret={editor.CaretOffset}, focus={Keyboard.FocusedElement}, loaded={last.IsLoaded}");
        if (editor.SelectedText != sum) throw new Exception("A click on the last slice must select the whole inline formula body");
        var floating = await CheckFormulaTipAsync(editor, sum);
        var sourceEnd = editor.TextArea.TextView.GetVisualPosition(new(3, editor.Document.GetLineByNumber(3).Length),
            VisualYPosition.TextBottom) - editor.TextArea.TextView.ScrollOffset;
        if (floating.PreviewBounds.Top < sourceEnd.Y - 1 || floating.PreviewBounds.Height < 40)
            throw new Exception($"Long preview overlapped the source or did not wrap: {floating.PreviewBounds}, {sourceEnd}");
        Capture(window, Path.Combine(output, "wrapped-math-selected.png"));
        await SendMarkdownArrow(window, editor, Key.Right);
        if (editor.SelectionLength != 0 || editor.CaretOffset != text.IndexOf('$') + 1 + sum.Length)
            throw new Exception("Right arrow did not collapse the long formula selection before its closing delimiter");
        Console.WriteLine($"PASS: {parts.Length} inline pieces, editable as one formula, independent display scroll.");
        var atom = @"\frac{" + new string('W', 48) + "}{x}";
        var tableText = "前文\n\n| 类别 | 内容 | 注释 |\n| --- | --- | --- |\n" +
            "| 折行 | $" + sum + "$ | 行内 |\n" +
            "| 代码 | \x60value[0]\x60 | 看`x_y`和`b` |\n" +
            @"| 定界符 | $a$、$$b$$、\(c\)、\[d\] | 混排 |" + "\n\n后文";
        editor.Document.Text = tableText;
        editor.CaretOffset = 0;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        await WaitForMarkdownAssetsAsync(window, editor);
        Capture(window, Path.Combine(output, "math-table.png"));
        var table = Descendants<MarkdownTableEditor>(editor).Single();
        var pieces = Descendants<ChatFormula>(table).Where(f => f.Source == sum).ToArray();
        var code = Descendants<TextBlock>(table).SelectMany(v => v.Inlines.OfType<System.Windows.Documents.Run>())
            .Single(run => run.Text == "value[0]");
        var mixedCell = Descendants<TextBlock>(table).Single(block =>
            string.Concat(block.Inlines.OfType<System.Windows.Documents.Run>().Select(r => r.Text)).Replace("\u200b", "") == "看x_y和b");
        if (mixedCell.Inlines.OfType<System.Windows.Documents.Run>().Count(r => r.FontFamily.Equals(code.FontFamily)) != 2)
            throw new Exception("Mixed cell lost code styling");
        Console.WriteLine($"Cell sum pieces={pieces.Length}, code={code.FontFamily} {code.FontSize} {code.FontWeight}");
        var forms = Descendants<ChatFormula>(table).Where(f => f.Source != sum).ToArray();
        if (forms.Any(f => f.Error != null) || !forms.Select(f => f.Source).SequenceEqual(new[] { "a", "b", "c", "d" }))
            throw new Exception("Wrong inline math delimiters in table: " + string.Join("/", forms.Select(f => f.Source)));
        var content = (Border)table.Children[4];
        if (content.Child is not TextBlock || ((Border)table.Children[10]).Child is not TextBlock)
            throw new Exception("Simple table math created a separate document");
        var ys = new HashSet<int>();
        foreach (var piece in pieces)
        {
            var origin = piece.TranslatePoint(new Point(), content);
            ys.Add((int)origin.Y);
            if (piece.Error != null || origin.X < 0 || origin.X + piece.NaturalWidth > content.ActualWidth + 1 ||
                origin.Y < 0 || origin.Y + piece.ActualHeight > content.ActualHeight + 1)
                throw new Exception($"Clipped formula at {origin}, width {piece.NaturalWidth}, cell {content.RenderSize}");
        }
        if (ys.Count < 2) throw new Exception("Cell formula did not wrap");
        table.FocusCell(2, 1);
        await SettleMarkdownAsync(window, editor);
        if (Keyboard.FocusedElement is not TextBox input || input.FontFamily != editor.FontFamily ||
            input.Text != "\x60value[0]\x60") throw new Exception("Cell code did not reveal in editor font");
        table.FocusCell(1, 1);
        await SettleMarkdownAsync(window, editor);
        if (Keyboard.FocusedElement is not TextBox math || math.Text != "$" + sum + "$")
            throw new Exception("Wrapped cell formula not editable as one source");
        math.RaiseEvent(CreateKey(window, Key.Escape, Keyboard.PreviewKeyDownEvent));
        await SettleMarkdownAsync(window, editor);
        await WaitForMarkdownAssetsAsync(window, editor);
        // The renderer may schedule the individual slices after its asset task completes.
        if (editor.Text != tableText) throw new Exception("Cell source changed on exit");
        await WaitUntilAsync(() => Descendants<ChatFormula>(table).Count(f => f.Source == sum) == parts.Length,
            "Cell preview did not restore all formula slices on exit");
        if (editor.Text != tableText || !table.IsVisible) throw new Exception("Cell source or visibility changed after restoring slices");
        editor.Document.Text = tableText.Replace(sum, atom);
        await SettleMarkdownAsync(window, editor);
        await WaitForMarkdownAssetsAsync(window, editor);
        table = Descendants<MarkdownTableEditor>(editor).Single();
        Capture(window, Path.Combine(output, "math-atom.png"));
        var fraction = Descendants<ChatFormula>(table).Single(f => f.Source == atom);
        var scroll = table.Parent as ScrollViewer;
        Console.WriteLine($"Atom width={fraction.NaturalWidth}, column={table.ColumnDefinitions[1].ActualWidth}, table={table.ActualWidth}");
        if (pieces.Length != parts.Length || code.FontFamily != editor.FontFamily || code.FontWeight != editor.FontWeight ||
            code.FontSize != editor.FontSize || table.ColumnDefinitions[1].ActualWidth < fraction.NaturalWidth + 18 ||
            scroll == null || scroll.ScrollableWidth <= 0) throw new Exception("Table code or formula sizing failed");
        foreach (var right in new[] { true, false })
        {
            var old = scroll.HorizontalOffset;
            await MarkdownDragAsync(window, scroll, new Point(260, 52), new Vector(-46, 0), right);
            await SettleMarkdownAsync(window, editor);
            if (Math.Abs(scroll.HorizontalOffset - old - 46) > 1) throw new Exception("Formula table chord failed");
        }
        scroll.ScrollToRightEnd();
        await SettleMarkdownAsync(window, editor);
        if (!fraction.IsVisible || Descendants<TextBox>(table).Any())
            throw new Exception("Panning exposed source in the fraction cell");
        var edge = fraction.TranslatePoint(new Point(fraction.NaturalWidth, 0), scroll);
        if (edge.X > scroll.ViewportWidth || edge.X < 1 || fraction.Error != null) throw new Exception($"Fraction end unreachable: {edge}, viewport={scroll.ViewportWidth}, error={fraction.Error}");
        Capture(window, Path.Combine(output, "math-right.png"));
        await MarkdownDragAsync(window, scroll, new Point(260, 52), new Vector(), null);
        await SettleMarkdownAsync(window, editor);
        if (Keyboard.FocusedElement is not TextBox active || active.Text != "$" + atom + "$")
            throw new Exception("Single click did not enter the scrolled formula");
        active.Text = "$" + sum + "$";
        active.RaiseEvent(CreateKey(window, Key.Escape, Keyboard.PreviewKeyDownEvent));
        await SettleMarkdownAsync(window, editor);
        await WaitForMarkdownAssetsAsync(window, editor);
        table = Descendants<MarkdownTableEditor>(editor).Single();
        if (editor.Text != tableText || table.Parent is ScrollViewer { ScrollableWidth: > 0 } ||
            table.ColumnDefinitions[1].ActualWidth >= fraction.NaturalWidth)
            throw new Exception($"Stale formula minimum after shrinking, column={table.ColumnDefinitions[1].ActualWidth}, width={table.Width}");
        editor.Document.Text = text;
        await SettleMarkdownAsync(window, editor);
        editor.Document.Text = "前文\n\n| 表头 | 样本 | 样本 |\n| --- | --- | --- |\n" +
            "| CTR_DRBG | 384 bit（$256 + 128$） | _强调_ 与 $a$ |\n\n后文";
        editor.CaretOffset = 0;
        await SettleMarkdownAsync(window, editor);
        await WaitForMarkdownAssetsAsync(window, editor);
        var mixedTable = Descendants<MarkdownTableEditor>(editor).Single();
        if (((Border)mixedTable.Children[3]).Child is not TextBlock { Text: "CTR_DRBG" } ||
            ((Border)mixedTable.Children[4]).Child is not TextBlock simple ||
            string.Concat(simple.Inlines.OfType<System.Windows.Documents.Run>().Select(r => r.Text)) != "384 bit（）" ||
            !Descendants<ChatFormula>(simple).Any(f => f.Source == "256 + 128" && f.Error == null) ||
            ((Border)mixedTable.Children[5]).Child is not MarkdownView styled ||
            Descendants<ChatFormula>(styled).Single().Source != "a")
            throw new Exception("Literal identifier, math or emphasized content lost its cell formatting");
        Capture(window, Path.Combine(output, "table-mixed.png"));
        Console.WriteLine("PASS: table formula wrapping, four inline delimiters, code, source restoration and scroll.");
        var plain = new string('a', 96);
        var spaced = "src/a-b/ " + new string('b', 87);
        var mixed = "é👩‍💻" + spaced;
        var columns = "| 描述 | 代码 | 备注 |\n| --- | --- | --- |\n";
        var shortCode = "src/a-b/very_long_name()";
        var codeTable = columns + $"| 连续 | `{plain}` | A |\n| 路径 | `{spaced}` | B |\n| 组合 | `{mixed}` | C |\n| 短码 | `{shortCode}` | D |\n\n后文";
        editor.Document.Text = codeTable;
        editor.CaretOffset = 0;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        var grid = Descendants<MarkdownTableEditor>(editor).Single();
        int FirstLine(string expected)
        {
            var run = Descendants<TextBlock>(grid).SelectMany(v => v.Inlines.OfType<System.Windows.Documents.Run>())
                .Single(r => r.Text.Replace("\u200b", "") == expected);
            if (expected == mixed && (!run.Text.Contains("é") || !run.Text.Contains("👩‍💻")))
                throw new Exception("Split grapheme inside code");
            var next = run.ContentStart.GetLineStartPosition(1);
            if (next == null || next.CompareTo(run.ContentEnd) >= 0) throw new Exception("Missing cell code wrap");
            var x = run.ContentStart.GetCharacterRect(System.Windows.Documents.LogicalDirection.Forward).X;
            var continuation = next.GetCharacterRect(System.Windows.Documents.LogicalDirection.Forward).X;
            if (Math.Abs(x - continuation) > 1) throw new Exception($"Uneven table code inset: {x} vs {continuation}");
            return new System.Windows.Documents.TextRange(run.ContentStart, next).Text.Replace("\u200b", "").Length;
        }
        Capture(window, Path.Combine(output, "table-inline-code.png"));
        int full = FirstLine(plain), pathLine = FirstLine(spaced);
        FirstLine(mixed);
        Console.WriteLine($"Table code first line: continuous {full}, path {pathLine}");
        if (full < 10 || Math.Abs(full - pathLine) > 1) throw new Exception("Cell inline code broke at a word boundary");
        grid.FocusCell(2, 1);
        await SettleMarkdownAsync(window, editor);
        if (Keyboard.FocusedElement is not TextBox box || box.Text != "`" + spaced + "`")
            throw new Exception("Cell code wrap leaked into editable text");
        box.RaiseEvent(CreateKey(window, Key.Escape, Keyboard.PreviewKeyDownEvent));
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != codeTable || FirstLine(spaced) != pathLine) throw new Exception("Cell code changed after exit");
        grid.ColumnDefinitions[1].Width = new GridLength(340);
        await SettleMarkdownAsync(window, editor);
        var shortRun = Descendants<TextBlock>(grid).SelectMany(block => block.Inlines.OfType<System.Windows.Documents.Run>())
            .Single(run => run.Text.Replace("\u200b", "") == shortCode);
        if (shortRun.Text != shortCode)
            throw new Exception($"Single-line cell code contains unnecessary break opportunities ({shortRun.Text.Length})");
        grid.ColumnDefinitions[1].Width = new GridLength(144);
        await SettleMarkdownAsync(window, editor);
        if (Math.Abs(FirstLine(shortCode) - FirstLine(plain)) > 1)
            throw new Exception("Resized cell wrapped code at a separator");
        grid.ColumnDefinitions[1].Width = new GridLength(340);
        await SettleMarkdownAsync(window, editor);
        if (shortRun.Text != shortCode) throw new Exception("Widening a cell retained obsolete break opportunities");
        grid.ColumnDefinitions[1].Width = new GridLength(144);
        await SettleMarkdownAsync(window, editor);
        grid.FocusCell(4, 1);
        await SettleMarkdownAsync(window, editor);
        if (Keyboard.FocusedElement is not TextBox changed || changed.Text != "`" + shortCode + "`")
            throw new Exception("Resizing changed editable code");
        changed.Text = "普通文字普通文字普通文字普通文字";
        changed.RaiseEvent(CreateKey(window, Key.Escape, Keyboard.PreviewKeyDownEvent));
        await SettleMarkdownAsync(window, editor);
        if (!Descendants<TextBlock>(grid).Any(block => block.Text == "普通文字普通文字普通文字普通文字"))
            throw new Exception("Plain cell inherited code line breaks");

        var approach = string.Concat(Enumerable.Repeat("前文\n\n", 49)) +
            string.Concat(Enumerable.Repeat(new string('文', 220) + "\n", 12));
        await CheckStagedTableAsync(window, editor, output, approach);
        var mixedSource = "前 \u0060a/b-c\u0060 中 \u0060é/f.g\u0060 后";
        var sample = approach + columns + "| $x$ | " + mixedSource + " | 旧 |\n\n后文";
        editor.Document.Text = sample;
        editor.CaretOffset = 0;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        editor.ScrollToLine(99);
        await SettleMarkdownAsync(window, editor);
        if (Descendants<MarkdownTableEditor>(editor).Any()) throw new Exception("Offscreen table created controls");
        editor.Document.Replace(sample.IndexOf('旧'), 1, "新");
        editor.ScrollToLine(111);
        await SettleMarkdownAsync(window, editor);
        await WaitForMarkdownAssetsAsync(window, editor);
        var currentGrid = Descendants<MarkdownTableEditor>(editor).Single();
        if (Descendants<ChatFormula>(currentGrid).Single() is not { Source: "x", Error: null })
            throw new Exception("Expected a rendered formula after approaching the table");
        if (!Descendants<TextBlock>(currentGrid).Any(t => t.Text == "新"))
            throw new Exception("Table prepared before the edit replaced current text");
        foreach (var width in new[] { 360, 130, 360 })
        {
            currentGrid.ColumnDefinitions[1].Width = new GridLength(width);
            await SettleMarkdownAsync(window, editor);
            foreach (var fragment in new[] { "a/b-c", "é/f.g" })
            {
                var run = Descendants<TextBlock>(currentGrid).SelectMany(t => t.Inlines.OfType<System.Windows.Documents.Run>())
                    .Single(r => r.Text.Replace("\u200b", "") == fragment);
                if (run.Text.Contains('\u200b') != (width == 130) || run.Text.Contains("e\u200b́"))
                    throw new Exception($"Unexpected mixed code wrap at {width}: {run.Text}");
            }
            Capture(window, Path.Combine(output, $"table-mixed-{width}.png"));
        }
        currentGrid.FocusCell(1, 1);
        await SettleMarkdownAsync(window, editor);
        if (Keyboard.FocusedElement is not TextBox mixedInput || mixedInput.Text != mixedSource ||
            editor.Text != sample.Replace('旧', '新')) throw new Exception("Mixed cell source changed on resize");
        mixedInput.RaiseEvent(CreateKey(window, Key.Escape, Keyboard.PreviewKeyDownEvent));
        await SettleMarkdownAsync(window, editor);

        // Combining marks overestimate the width. The measured line must win.
        var accent = string.Concat(Enumerable.Repeat("é", 22));
        var codeCell = $"前 `{accent}` 后";
        var codeSample = approach + columns + "| A | " + codeCell + " | 旧 |\n\n后文";
        editor.Document.Text = codeSample;
        editor.CaretOffset = 0;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        editor.ScrollToLine(103);
        await SettleMarkdownAsync(window, editor);
        if (Descendants<MarkdownTableEditor>(editor).Any()) throw new Exception("Offscreen code table visible");
        editor.Document.Replace(codeSample.IndexOf('旧'), 1, "新");
        editor.ScrollToLine(111);
        await SettleMarkdownAsync(window, editor);
        var codeGrid = Descendants<MarkdownTableEditor>(editor).Single();
        if (!Descendants<TextBlock>(codeGrid).Any(t => t.Text == "新"))
            throw new Exception("Code table retained the previous document version");
        foreach (var width in new[] { 360, 130, 360 })
        {
            codeGrid.ColumnDefinitions[1].Width = new GridLength(width);
            await SettleMarkdownAsync(window, editor);
            var run = Descendants<TextBlock>(codeGrid).SelectMany(t => t.Inlines.OfType<System.Windows.Documents.Run>())
                .Single(r => r.Text.Replace("\u200b", "") == accent);
            if (run.Text.Contains('\u200b') != (width == 130) || run.Text.Contains("e\u200b́"))
                throw new Exception($"Code table wrap split combining marks or ignored width {width}");
        }
        Capture(window, Path.Combine(output, "table-prepared-code.png"));
        codeGrid.FocusCell(1, 1);
        await SettleMarkdownAsync(window, editor);
        if (Keyboard.FocusedElement is not TextBox codeInput || codeInput.Text != codeCell ||
            editor.Text != codeSample.Replace('旧', '新')) throw new Exception("Prepared code table changed source");
        codeInput.RaiseEvent(CreateKey(window, Key.Escape, Keyboard.PreviewKeyDownEvent));
        await SettleMarkdownAsync(window, editor);
        editor.Document.Text = text;
        await SettleMarkdownAsync(window, editor);
    }

    private static async Task CheckLateMarkdownMathAsync(MainWindow window, string output)
    {
        var workers = (SemaphoreSlim)typeof(ChatTexRenderer).GetField("Workers",
            System.Reflection.BindingFlags.Static | System.Reflection.BindingFlags.NonPublic)!.GetValue(null)!;
        foreach (var key in new[] { "display", "inline", "boundary" })
        {
            var display = key == "display";
            var path = Path.Combine(output, $"delayed-{key}.md");
            var formula = display ? "$$\n" + @"\begin{aligned}a&=1\\b&=2\\c&=3\\d&=4\\e&=5\end{aligned}" + "\n$$"
                : key == "inline" ? @"段内 $\dfrac{\dfrac{a}{b}}{\dfrac{c}{d}}$ 公式"
                : @"边界 $\dfrac{\dfrac{p}{q}}{\dfrac{r}{s}}$ 公式";
            var prose = string.Concat(Enumerable.Range(1, 36).Select(i => $"第 {i} 段内容\n\n"));
            var source = prose + formula + "\n\n" + prose;
            File.WriteAllText(path, source);
            var editor = await OpenMarkdownFixtureAsync(window, path, source);
            var view = editor.TextArea.TextView;
            var row = editor.Document.GetLineByOffset(editor.Text.IndexOf('$')).LineNumber;
            int held = 0;
            try
            {
                for (; held < 2; held++)
                    if (!await workers.WaitAsync(TimeSpan.FromSeconds(20))) throw new TimeoutException("TeX worker busy");
                editor.ScrollToLine(row);
                await SettleMarkdownAsync(window, editor);
                var placeholder = view.GetVisualLine(row)!;
                var target = key == "boundary"
                    ? placeholder.VisualTop + placeholder.Height - view.ActualHeight * .4 + 3
                    : placeholder.VisualTop - view.ActualHeight * .12;
                editor.ScrollToVerticalOffset(target);
                await SettleMarkdownAsync(window, editor);
                var pending = Descendants<ChatFormula>(editor).Single();
                if (pending.RenderTask.IsCompleted) throw new Exception("Expected a pending formula");
                var anchor = view.VisualLines.MinBy(l => Math.Abs(l.VisualTop - view.VerticalOffset - view.ActualHeight * .45))!;
                int line = anchor.FirstDocumentLine.LineNumber;
                double origin = anchor.VisualTop - view.VerticalOffset, height = pending.ActualHeight;
                double error = 0;
                int frames = 0;
                void Check(object? sender, EventArgs e)
                {
                    if (!view.VisualLinesValid) return;
                    frames++;
                    error = Math.Max(error, Math.Abs((view.GetVisualLine(line)?.VisualTop ?? double.PositiveInfinity)
                        - view.VerticalOffset - origin));
                }
                System.Windows.Media.CompositionTarget.Rendering += Check;
                try
                {
                    var startBytes = GC.GetTotalAllocatedBytes(true);
                    var timer = System.Diagnostics.Stopwatch.StartNew();
                    workers.Release(held);
                    held = 0;
                    await pending.RenderTask.WaitAsync(TimeSpan.FromSeconds(25));
                    await SettleMarkdownAsync(window, editor);
                    await Task.Delay(100);
                    Check(null, EventArgs.Empty);
                    await SettleMarkdownAsync(window, editor);
                    timer.Stop();
                    var bytes = GC.GetTotalAllocatedBytes(true) - startBytes;
                    var visible = Descendants<FrameworkElement>(editor).Count(e => e.IsVisible);
                    Console.WriteLine($"LateCost,{key},{timer.Elapsed.TotalMilliseconds:F2},{bytes},{visible}");
                }
                finally { System.Windows.Media.CompositionTarget.Rendering -= Check; }
                Console.WriteLine($"LateMath,{key},{height:F2},{pending.ActualHeight:F2},{error:F2},{frames}");
                Capture(window, Path.Combine(output, $"late-{key}.png"));
                if (pending.Asset == null || pending.ActualHeight < height + 5 || error > 1 || frames < 2)
                    throw new Exception($"Delayed {key} moved line {line} by {error} DIP, {pending.Error}");
            }
            finally { if (held > 0) workers.Release(held); }
        }
    }

    private static async Task CheckFormulaEditingAsync(MainWindow window, string output)
    {
        var path = Path.Combine(output, "formula-edit.md");
        var text = "普通段落\r\n\r\n" + @"甲 $a$ 乙 $$b$$ 丙 \(c\) 丁 \[d\]" +
            "\r\n\r\n$$\r\nx^2$$\r\n\r\n\\[\r\ny^2\r\n\\]\r\n\r\n结束";
        File.WriteAllText(path, text);
        await CallAsync(window, "OpenAsync", path);
        var editor = (LatexEditor)window.FindName("Editor");
        Keyboard.Focus(editor.TextArea);
        editor.CaretOffset = 1;
        await SettleMarkdownAsync(window, editor);
        var doc = editor.Document;
        Border[] Objects(int offset) => editor.TextArea.TextView.GetOrConstructVisualLine(doc.GetLineByOffset(offset))
            .Elements.OfType<InlineObjectElement>().Select(el => el.Element).OfType<Border>().ToArray();
        await WaitForMarkdownAssetsAsync(window, editor);
        Capture(window, Path.Combine(output, "formula-reading.png"));
        CheckMarkdownBaselines(editor, 3);
        foreach (var (i, value) in new[] { "a", "b", "c", "d", "x^2", "y^2" }.Index())
        {
            var offset = doc.Text.IndexOf(value, StringComparison.Ordinal);
            var first = i < 4 ? offset : doc.GetLineByOffset(offset).PreviousLine!.Offset;
            var items = Objects(first);
            var count = i < 4 ? 4 : 1;
            if (items.Length != count) throw new Exception($"Formula {value} missing from reading view ({items.Length})");
            var click = new MouseButtonEventArgs(Mouse.PrimaryDevice, Environment.TickCount, MouseButton.Left)
                { RoutedEvent = UIElement.PreviewMouseLeftButtonDownEvent };
            items[i < 4 ? i : 0].RaiseEvent(click);
            items[i < 4 ? i : 0].RaiseEvent(new MouseButtonEventArgs(Mouse.PrimaryDevice, Environment.TickCount, MouseButton.Left)
                { RoutedEvent = UIElement.PreviewMouseLeftButtonUpEvent });
            await SettleMarkdownAsync(window, editor);
            if (!click.Handled || editor.CaretOffset != offset || Objects(first).Length != count - 1)
                throw new Exception($"Formula {value} entry: expected {offset}, got {editor.CaretOffset}, objects {Objects(first).Length}");
            if (i < 4)
            {
                var visual = editor.TextArea.TextView.GetOrConstructVisualLine(doc.GetLineByOffset(offset));
                void CheckToken(int index, string key)
                {
                    var column = index - visual.FirstDocumentLine.Offset;
                    var props = visual.Elements.First(e => e.RelativeTextOffset <= column &&
                        column < e.RelativeTextOffset + e.DocumentLength).TextRunProperties;
                    if (props.ForegroundBrush.ToString() != TeXeed.App.Services.ThemeManager.Brush(key).ToString() ||
                        props.Typeface.FontFamily.Source != editor.FontFamily.Source)
                        throw new Exception($"Inline formula {value} at {index}: {props.ForegroundBrush}, {props.Typeface.FontFamily}");
                }
                CheckToken(offset - 1, "Muted");
                CheckToken(offset, "SyntaxMath");
                CheckToken(offset + value.Length, "Muted");
                if (editor.SelectedText != value) throw new Exception($"Click selected [{editor.SelectedText}] for {value}");
                await CheckFormulaTipAsync(editor, value);
                Capture(window, Path.Combine(output, $"formula-selected-{i}.png"));
                var right = i % 2 == 0;
                await SendMarkdownArrow(window, editor, right ? Key.Right : Key.Left);
                if (editor.SelectionLength != 0 || editor.CaretOffset != offset + (right ? value.Length : 0))
                    throw new Exception($"Arrow crossed a delimiter in {value}");
                editor.Select(1, 0);
                await SettleMarkdownAsync(window, editor);
                var box = Objects(first)[i];
                await MarkdownDragAsync(window, box, new Point(box.ActualWidth / 2, box.ActualHeight / 2), new Vector(), null);
                await SettleMarkdownAsync(window, editor);
                if (!editor.TextArea.IsKeyboardFocused || editor.SelectedText != value)
                    throw new Exception($"Native click lost formula selection {value}");
                SendUnicodeInput(GetFocus(), 0x0102, 'z', 1);
                await SettleMarkdownAsync(window, editor);
                if (editor.Text != text.Remove(offset, value.Length).Insert(offset, "z"))
                    throw new Exception($"Typing did not replace just the body of {value}");
                if (!editor.Undo() || editor.Text != text) throw new Exception($"Undo failed for {value}");
                editor.Select(offset - 1, 0);
                await SettleMarkdownAsync(window, editor);
                await SendMarkdownArrow(window, editor, Key.Right);
                if (editor.SelectionLength != 0 || editor.CaretOffset != offset)
                    throw new Exception($"Keyboard entry selected {value}");
                await WaitForMarkdownAssetsAsync(window, editor);
            }
            else
            {
                var last = doc.GetLineByOffset(doc.Text.IndexOf(i == 4 ? "$$" : @"\]", offset, StringComparison.Ordinal));
                if (Objects(last.Offset).SingleOrDefault()?.Child is not ChatFormulaHost ||
                    editor.TextArea.TextView.GetOrConstructVisualLine(last).TextLines.Count < 2)
                    throw new Exception("Display edit lost its live preview");
                editor.TextArea.PerformTextInput("2");
                await SettleMarkdownAsync(window, editor);
                if (!Descendants<ChatFormula>(editor).Any(f => f.Source == "2" + value))
                    throw new Exception($"Display edit left a stale preview for {value}");
                editor.Undo();
                editor.CaretOffset = offset;
                await SettleMarkdownAsync(window, editor);
                await WaitForMarkdownAssetsAsync(window, editor);
            }
            Capture(window, Path.Combine(output, $"formula-edit-{i}.png"));
            editor.CaretOffset = 1;
            await SettleMarkdownAsync(window, editor);
            if (Objects(first).Length != count || doc.Text != text) throw new Exception("Formula exit lost preview or changed document");
        }
        doc.Insert(doc.TextLength, "\r\n\r\n区间 $[0,1)$ 内的随机小数与 64 位整数。");
        await SettleMarkdownAsync(window, editor);
        await WaitForMarkdownAssetsAsync(window, editor);
        CheckMarkdownBaselines(editor, doc.LineCount);
        Capture(window, Path.Combine(output, "interval.png"));
        editor.Undo();
        if (doc.Text != text) throw new Exception("Interval undo failed");
        foreach (var sourceMode in new[] { false, true })
        {
            if (editor.IsMarkdownSourceMode != sourceMode)
            {
                RevisionShortcut(window, editor.TextArea, Key.Oem2);
                await SettleMarkdownAsync(window, editor);
            }
            foreach (var (open, close) in new[] { ("$$", "$$"), (@"\[", @"\]") })
            foreach (var newline in new[] { "\n", "\r\n" })
            foreach (var paired in new[] { false, true })
            {
                var before = "正文" + newline + newline + open;
                var after = newline + newline + "下文";
                var unexpanded = before + (paired ? close : "") + after;
                doc.Text = unexpanded;
                editor.CaretOffset = before.Length;
                var enter = CreateKey(window, Key.Enter, Keyboard.PreviewKeyDownEvent);
                editor.TextArea.RaiseEvent(enter);
                await SettleMarkdownAsync(window, editor);
                if (!enter.Handled || doc.Text != before + newline + newline + close + after ||
                    editor.CaretOffset != before.Length + newline.Length)
                    throw new Exception($"Display completion failed for {open}, source={sourceMode}, paired={paired}, text={doc.Text}");
                editor.Undo();
                if (doc.Text != unexpanded) throw new Exception("Undo did not restore original delimiters");
            }
            foreach (var (sample, position) in new[] {
                ("$$\nx\n$$", 7), ("$$\nx\n$$", 2), ("~~~\n$$\n~~~", 6), ("文中 $$", 5), ("$x$", 3) })
            {
                doc.Text = sample;
                editor.CaretOffset = position;
                var enter = CreateKey(window, Key.Enter, Keyboard.PreviewKeyDownEvent);
                editor.TextArea.RaiseEvent(enter);
                if (doc.Text.Contains("\n\n$$") || doc.Text.Count(c => c == '$') != sample.Count(c => c == '$'))
                    throw new Exception($"Duplicate display closure in {sample}");
            }
        }
        RevisionShortcut(window, editor.TextArea, Key.Oem2);
        await SettleMarkdownAsync(window, editor);
        doc.Text = "";
        editor.CaretOffset = 0;
        Keyboard.Focus(editor.TextArea);
        var previousKeys = new byte[256];
        if (!GetKeyboardState(previousKeys)) throw new Exception("Cannot read key state");
        try
        {
            var keys = new byte[256];
            SetKeyboardState(keys);
            var handle = GetFocus();
            if (handle == 0 || !editor.TextArea.IsKeyboardFocused) throw new Exception("Missing display input focus");
            SendUnicodeInput(handle, 0x0102, '$', 1);
            SendUnicodeInput(handle, 0x0102, '$', 1);
            keys[0x0d] = 128;
            if (!SetKeyboardState(keys) || !PostMessage(handle, 0x100, 0x0d, 0x1c0001)) throw new Exception("Enter down failed");
            await SettleMarkdownAsync(window, editor);
            keys[0x0d] = 0;
            if (!SetKeyboardState(keys) || !PostMessage(handle, 0x101, 0x0d, unchecked((int)0xc01c0001))) throw new Exception("Enter up failed");
            await SettleMarkdownAsync(window, editor);
            if (doc.Text.ReplaceLineEndings("\n") != "$$\n\n$$" || editor.CaretOffset != doc.GetLineByNumber(2).Offset ||
                Descendants<ChatFormula>(editor).Any(f => string.IsNullOrWhiteSpace(f.Source)))
                throw new Exception($"Native display completion failed: {doc.Text}, caret={editor.CaretOffset}");
            SendUnicodeInput(handle, 0x0102, 'x', 1);
            await SettleMarkdownAsync(window, editor);
            await WaitForMarkdownAssetsAsync(window, editor);
            if (doc.Text.ReplaceLineEndings("\n") != "$$\nx\n$$" || !Descendants<ChatFormula>(editor).Any(f => f.Source == "x" && f.Error == null))
                throw new Exception($"Display completion text={doc.Text}, focus={Keyboard.FocusedElement}, render=" +
                    string.Join(", ", Descendants<ChatFormula>(editor).Select(f => f.Source + ": " + f.Error)));
            Capture(window, Path.Combine(output, "display-completion.png"));
        }
        finally { SetKeyboardState(previousKeys); }
        const string formula = @"U=\frac{k}{2^{53}},\qquad 0\leq k<2^{53}.";
        doc.Text = "前文\n\n$$\n" + formula + "\n" + @"\label{eq:float-random}$$" + "\n\n下文";
        var original = doc.Text;
        editor.CaretOffset = 0;
        await SettleMarkdownAsync(window, editor);
        await WaitForMarkdownAssetsAsync(window, editor);
        if (!Descendants<ChatFormula>(editor).Any(f => f.Source == formula && f.Error == null) ||
            !Descendants<TextBlock>(editor).Any(v => v.Text == "(eq:float-random)") || doc.Text != original)
            throw new Exception("Same-line display closing delimiter lost the label, formula or original source");
        Capture(window, Path.Combine(output, "same-line-close.png"));
        doc.Text = text;
        Console.WriteLine("PASS: display completion, CRLF/LF, both editor modes, existing closure and same-line label.");
        Console.WriteLine("PASS: six formula forms enter inside delimiters and restore without changing Markdown.");
        await CheckFormulaTipEditingAsync(window, editor, output);
    }

    private static MarkdownFormulaTip? ActiveFormulaTip(LatexEditor editor)
    {
        var view = editor.TextArea.TextView;
        return System.Windows.Documents.AdornerLayer.GetAdornerLayer(view)?.GetAdorners(view)?
            .OfType<MarkdownFormulaTip>().SingleOrDefault();
    }

    private static async Task<MarkdownFormulaTip> CheckFormulaTipAsync(LatexEditor editor, string source)
    {
        var view = editor.TextArea.TextView;
        await WaitUntilAsync(() => ActiveFormulaTip(editor) is { HasFormula: true, PreviewBounds.IsEmpty: false } tip &&
            tip.Source == source, "Missing inline preview for " + source);
        var preview = ActiveFormulaTip(editor)!;
        var frame = preview.PreviewBounds;
        if (preview.IsHitTestVisible || frame.Width < 18 || frame.Height < 10 ||
            !new Rect(view.RenderSize).Contains(frame) || !editor.TextArea.IsKeyboardFocused)
            throw new Exception($"Unexpected formula tip size, focus or hit test: {frame}, view {view.RenderSize}");
        return preview;
    }

    private static async Task CheckFormulaTipEditingAsync(MainWindow window, LatexEditor editor, string output)
    {
        var original = editor.Text;
        var view = editor.TextArea.TextView;
        var prose = string.Concat(Enumerable.Repeat("正文段落\r\n\r\n", 28));
        var src = prose + @"正文 Before \(p+q\) after $a^2$。" + "\r\n\r\n" + prose;
        var start = src.IndexOf("p+q", StringComparison.Ordinal);
        editor.Text = src;
        var line = editor.Document.GetLineByOffset(start).LineNumber;
        editor.Select(start + 2, 0);
        editor.TextArea.Caret.BringCaretToView();
        await SettleMarkdownAsync(window, editor);
        double RowTop() => view.GetVisualPosition(new(line, 2), VisualYPosition.TextTop).Y;
        editor.ScrollToVerticalOffset(RowTop() - view.ActualHeight / 2);
        await SettleMarkdownAsync(window, editor);
        var tip = await CheckFormulaTipAsync(editor, "p+q");
        var before = tip.PreviewBounds;
        var old = view.VerticalOffset;
        editor.ScrollToVerticalOffset(old + 64);
        await SettleMarkdownAsync(window, editor);
        await WaitUntilAsync(() => Math.Abs(before.Top - tip.PreviewBounds.Top - 64) < 1, "Formula tip failed to follow scroll");
        // Revealing previously unmeasured paragraphs changes the document
        // coordinate. Position this case from the actual row on screen.
        editor.ScrollToVerticalOffset(RowTop() - view.ActualHeight + 30);
        await SettleMarkdownAsync(window, editor);
        var gap = view.ActualHeight - (RowTop() - view.VerticalOffset);
        if (Math.Abs(gap - 30) > 1) throw new Exception($"Bottom row is {gap} DIP from the viewport edge");
        await WaitUntilAsync(() => !tip.PreviewBounds.IsEmpty && tip.PreviewBounds.Bottom < RowTop() - view.VerticalOffset,
            "Formula preview not above the bottom row");
        Capture(window, Path.Combine(output, "formula-tip-bottom.png"));
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        await WaitUntilAsync(() => tip.PreviewBounds.IsEmpty, "Offscreen formula preview remained visible");
        editor.ScrollToVerticalOffset(old);
        await SettleMarkdownAsync(window, editor);
        await CheckFormulaTipAsync(editor, "p+q");
        editor.CaretOffset = start + 3;
        editor.TextArea.PerformTextInput("^2");
        await SettleMarkdownAsync(window, editor);
        var extent = editor.ExtentHeight;
        var rowY = RowTop() - view.VerticalOffset;
        await CheckFormulaTipAsync(editor, "p+q^2");
        if (Math.Abs(extent - editor.ExtentHeight) > 1 || Math.Abs(RowTop() - view.VerticalOffset - rowY) > 1)
            throw new Exception("Preview changed the document extent or formula position");
        if (editor.Text != src.Insert(start + 3, "^2") || editor.CaretOffset != start + 5)
            throw new Exception("Edited preview changed source or caret");
        Capture(window, Path.Combine(output, "formula-tip-edit.png"));
        if (!editor.Undo() || editor.Text != src) throw new Exception("Undo after editing in preview");
        editor.CaretOffset = start + 1;
        await SettleMarkdownAsync(window, editor);
        await CheckFormulaTipAsync(editor, "p+q");
        editor.TextArea.PerformTextInput("x");
        await SettleMarkdownAsync(window, editor);
        editor.CaretOffset = editor.Text.IndexOf("a^2", StringComparison.Ordinal) + 1;
        await SettleMarkdownAsync(window, editor);
        await CheckFormulaTipAsync(editor, "a^2");
        await Task.Delay(360);
        if (ActiveFormulaTip(editor)?.Source != "a^2") throw new Exception("Stale preview replaced a different formula");
        editor.ToggleMarkdownSourceMode();
        await SettleMarkdownAsync(window, editor);
        if (ActiveFormulaTip(editor) != null) throw new Exception("Formula preview survived source mode");
        editor.ToggleMarkdownSourceMode();
        editor.Select(1, 0);
        var width = editor.Width;
        try
        {
            await CheckFormulaTipClearanceAsync(window, editor, output, "wide");
            editor.Width = 495;
            await CheckFormulaTipClearanceAsync(window, editor, output, "narrow");
        }
        finally { editor.Width = width; }
        editor.Text = original;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        if (ActiveFormulaTip(editor) != null) throw new Exception("Preview remained over ordinary prose");
        Console.WriteLine("PASS: four inline preview forms, scroll, edge placement, updates, undo, switching and source mode.");
    }

    private static async Task CheckFormulaTipClearanceAsync(MainWindow window, LatexEditor editor, string output, string layout)
    {
        var view = editor.TextArea.TextView;
        var sum = string.Join("+", Enumerable.Range(1, 42).Select(i => $"x_{{{i}}}"));
        const string conclusion = "后得到结论。";
        const string explanation = "后得到结论。将各项代入上式，检查每一项的下标和对应系数。";
        foreach (var (formula, after) in new[]
        {
            (@"\sqrt{1+\frac{x_i^2}{2}}", conclusion),
            (@"\frac{p+q}{2}", string.Concat(Enumerable.Repeat("公式后面的文字继续折行。", 8))),
            (sum, conclusion),
            (sum, explanation),
            (sum, explanation + "还要核对第一项与最后一项之间的加号。")
        })
        {
            var source = "开头\r\n\r\n样本 5 代入 $" + formula + "$ " + after +
                "\r\n\r\n下一段解释符号的含义，编辑公式时仍需看清这行字。\r\n\r\n尾段\r\n\r\n" +
                string.Concat(Enumerable.Repeat("继续阅读下面的内容。\r\n\r\n", 8));
            editor.Text = source;
            editor.Select(1, 0);
            editor.ScrollToHome();
            await SettleMarkdownAsync(window, editor);
            await WaitForMarkdownAssetsAsync(window, editor);
            editor.Select(source.IndexOf('$') + 1, formula.Length);
            await SettleMarkdownAsync(window, editor);
            var tip = await CheckFormulaTipAsync(editor, formula);
            await SettleMarkdownAsync(window, editor);
            await WaitUntilAsync(() => view.VisualLinesValid && !tip.PreviewBounds.IsEmpty &&
                ActiveFormulaTip(editor) == tip, "Missing layout for the visible formula preview");
            var frame = tip.PreviewBounds;
            foreach (var line in view.VisualLines)
            {
                var y = line.VisualTop - view.VerticalOffset;
                foreach (var row in line.TextLines)
                {
                    var occupied = new Rect(row.Start - view.HorizontalOffset, y, row.Width, row.Height);
                    if (row.Width > 0 && frame.IntersectsWith(occupied))
                        throw new Exception($"Preview {frame} in {view.RenderSize} obscured row {occupied} for {formula}");
                    y += row.Height;
                }
            }
            if (editor.Text != source || editor.SelectedText != formula || frame.Height < 32)
                throw new Exception($"Unexpected preview scale or selection for {formula}: {frame}");
            if (formula == sum)
            {
                if (layout == "narrow" && view.ActualWidth > 495)
                    throw new Exception($"Expected a narrow editor, got {view.ActualWidth}");
                var suffix = after == conclusion ? "" : after == explanation ? "-continuation" : "-two-rows";
                Capture(window, Path.Combine(output, $"formula-tip-clearance-{layout}{suffix}.png"));
            }
            editor.Select(1, 0);
        }
        Console.WriteLine("PASS: inline previews clear the source, wrapped continuation and following paragraph.");
        var unbroken = new string('x', 130);
        editor.Text = "开头\r\n\r\n$" + unbroken + "$\r\n\r\n下文";
        editor.ScrollToHome();
        editor.Select(editor.Text.IndexOf('$') + 1, unbroken.Length);
        await SettleMarkdownAsync(window, editor);
        var scaled = await CheckFormulaTipAsync(editor, unbroken);
        if (Math.Abs(scaled.PreviewBounds.Width - (view.RenderSize.Width - 8)) > .1 || editor.SelectedText != unbroken)
            throw new Exception($"Unbroken preview did not scale to fit {view.RenderSize}: {scaled.PreviewBounds}");
        editor.Select(1, 0);
    }

    private static void CheckMarkdownBaselines(LatexEditor editor, int number)
    {
        var view = editor.TextArea.TextView;
        var line = view.GetOrConstructVisualLine(editor.Document.GetLineByNumber(number));
        var count = 0;
        var maxError = 0d;
        foreach (var item in line.Elements.OfType<InlineObjectElement>())
        {
            if (item.Element is not Border { Child: ChatFormula formula }) continue;
            var row = line.GetTextLine(item.VisualColumn, false);
            var expected = line.GetTextLineVisualYPosition(row, VisualYPosition.LineTop) - view.ScrollOffset.Y + row.Baseline;
            var actual = formula.TranslatePoint(new Point(0, TextBlock.GetBaselineOffset(formula)), view).Y;
            maxError = Math.Max(maxError, Math.Abs(actual - expected));
            count++;
        }
        Console.WriteLine($"Markdown formula pieces {count}, max baseline error {maxError:F3} DIP");
        if (count == 0 || !(maxError <= 1)) throw new Exception("Inline math baseline mismatch");
    }

    private static void CheckDocumentFormulas()
    {
        foreach (var nl in new[] { "\n", "\r\n" })
        {
            var two = $"甲$x+{nl}y$乙和$z+{nl}w$丙";
            var terms = MarkdownDocumentLayout.Parse(two).Inlines.ToArray()
                .Where(i => i.Kind == MarkdownInlineKind.Math).Select(i => two.Substring(i.Start, i.Length));
            if (!terms.SequenceEqual(new[] { $"$x+{nl}y$", $"$z+{nl}w$" }))
                throw new Exception("Spanning formula matched the intervening prose");
            foreach (var source in new[] { $"$x+{nl}{nl}y$", $"$x+{nl}y$3", $"$5{nl}价格 $6",
                $"\\(x+{nl}y\\)", $"\\[x+{nl}y\\]", $"`$x+{nl}y$`", $"$x+{nl}# y$" })
                if (MarkdownDocumentLayout.Parse(source).Inlines.ToArray().Any(i => i.Kind == MarkdownInlineKind.Math))
                    throw new Exception($"False spanning formula in {source}");
        }
        foreach (var start in new[] { "$$", @"\[" })
        {
            var incomplete = MarkdownDocumentLayout.Parse(start + "\r\nx\r\n\r\n# 标题\r\n\r\n正文 $z$");
            if (!incomplete.Blocks.Any(b => b.Kind == MarkdownBlockKind.Heading) ||
                !incomplete.Inlines.ToArray().Any(i => i.Kind == MarkdownInlineKind.Math && i.Value == "z"))
                throw new Exception("Incomplete display swallowed the rest of the document");
        }
        var notation = MarkdownDocumentLayout.Parse(@"$\eqref{foo}$ and $\Z$" + "\n\n$$\n" +
            @"\begin{align} a&=1\\" + "\n\n" + @"b&=2\end{align}\label{foo}\tag{A}" + "\n$$");
        var tagged = notation.Blocks.Single(b => b.Kind == MarkdownBlockKind.Math);
        if (tagged.EquationTag != "A" || !tagged.Value!.Contains(@"\begin{aligned}") || tagged.Value.Contains("\n\n") ||
            !notation.Inlines.ToArray().Any(i => i.Value == @"\text{(A)}") ||
            !notation.Inlines.ToArray().Any(i => i.Value == @"\mathbb{Z}"))
            throw new Exception("Markdown equation notation lost reference, tag or integer symbol");
        string[] inline = [@"$x^2$", @"$$x^2$$", @"\(x^2\)", @"\[x^2\]"];
        foreach (var token in inline)
        foreach (var source in new[] { token, $"前文 {token} 后文", $"第一段\r\n\r\n{token} 结束" })
        {
            var layout = MarkdownDocumentLayout.Parse(source);
            var math = layout.Inlines.ToArray().Where(x => x.Kind == MarkdownInlineKind.Math).ToArray();
            if (math.Length != 1 || math[0].Value != "x^2" || source[math[0].Start..math[0].End] != token ||
                layout.Blocks.Any(b => b.Kind == MarkdownBlockKind.Math))
                throw new Exception($"Inline formula mismatch {source}: {string.Join(", ", math.Select(m => m.ToString()))}");
        }
        foreach (var newline in new[] { "\n", "\r\n" })
        foreach (var closingBreak in new[] { "", newline })
        foreach (var (open, close) in new[] { ("$$","$$"), (@"\[", @"\]") })
        {
            var token = open + newline + @"x^2" + closingBreak + close;
            var source = "前文" + newline + newline + token + newline + newline + "后文 $z$";
            var layout = MarkdownDocumentLayout.Parse(source);
            var math = layout.Blocks.SingleOrDefault(b => b.Kind == MarkdownBlockKind.Math);
            if (math.Value != "x^2" || source[math.Start..math.End] != token ||
                !layout.Inlines.ToArray().Any(i => i.Kind == MarkdownInlineKind.Math && i.Value == "z"))
                throw new Exception($"Display formula mismatch {source}: {math}");
        }
        foreach (var source in new[] { @"`\(x\)`", @"\\(x\\)", @"\$5 and \$10", "```tex\n$$\nx\n$$\n```" })
        {
            var layout = MarkdownDocumentLayout.Parse(source);
            if (layout.Blocks.Any(b => b.Kind == MarkdownBlockKind.Math) ||
                layout.Inlines.ToArray().Any(i => i.Kind == MarkdownInlineKind.Math))
                throw new Exception("Misread code or escape as formula: " + source);
        }
        Console.WriteLine("PASS: Markdown inline and display formula delimiters, offsets, escapes, code and following text.");
    }
}
