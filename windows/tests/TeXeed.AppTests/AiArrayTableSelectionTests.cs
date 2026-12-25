using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using TeXeed.App.AI;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static void SeedArrayTableFormulas()
    {
        var cache = Directory.CreateDirectory(Path.Combine(AiStorage.Home, "math-svg"));
        foreach (var tex in new[] { "(c_0,c_1,c_2,c_3)", "(-1,0,0,0)", "(-1,0,0,-1)", "(1,0,0,-1)" })
        {
            var key = ChatTexRenderer.CacheFileName(tex, false);
            using var svg = typeof(Program).Assembly.GetManifestResourceStream("TeXeed.AppTests.Fixtures.array-table." + key)
                ?? throw new FileNotFoundException("Missing compiled table SVG for " + tex, key);
            using var file = File.Create(Path.Combine(cache.FullName, key));
            svg.CopyTo(file);
        }
    }

    private static async Task CheckArrayTableSelectionAsync(AiPanel panel, Window host,
        Func<FrameworkElement, uint, int, Point, Task> mouse, Func<Task> settle, nint handle)
    {
        const string markdown = """
            | 时刻 | 操作 | 系数数组 $(c_0,c_1,c_2,c_3)$ |
            |---|---|---|
            | 第一轮结束 | 记录本轮的检查结果，其他位置暂时保留 | $(-1,0,0,0)$ |
            | 第二轮开始 | 对照上一行的结果，记录最后一项 | $(-1,0,0,-1)$ |
            | 第二轮结束 | 比较第一项的变化 | $(1,0,0,-1)$ |
            """;
        SeedArrayTableFormulas();
        var book = (AiNotebook)Field(panel, "_book")!;
        var turn = new AiTurn("对照每一步的数组", markdown);
        book.Turns.Add(turn);
        Invoke(panel, "RefreshTranscript");
        var reader = (ScrollViewer)panel.FindName("MessagesScroll");
        reader.ScrollToEnd();
        await settle();
        var answer = ((Dictionary<string, AiTurnView>)Field(panel, "_turnViews")!)[turn.Id].Answers.Single();
        await answer.RenderTask;
        var viewport = Descendants<ScrollViewer>(answer).Single(s => s.Content is MarkdownView);
        var view = (MarkdownView)viewport.Content;
        var formulas = Descendants<ChatFormula>(view).ToArray();
        await Task.WhenAll(formulas.Select(f => f.RenderTask));
        reader.ScrollToEnd();
        viewport.ScrollToRightEnd();
        await settle();
        var rows = ((Table)view.Document.Blocks.FirstBlock!).RowGroups[0].Rows;
        var header = ((Paragraph)rows[0].Cells[2].Blocks.FirstBlock).Inlines.OfType<Run>().First();
        Point AtText(int offset)
        {
            var bounds = header.ContentStart.GetPositionAtOffset(offset)!.GetCharacterRect(LogicalDirection.Forward);
            return view.TranslatePoint(new Point(bounds.X + 1, bounds.Y + bounds.Height / 2), host);
        }
        Point AtFormula(string tex)
        {
            var formula = formulas.First(f => f.Source == tex);
            return formula.TranslatePoint(new Point(formula.ActualWidth / 2, formula.ActualHeight / 2), host);
        }

        async Task Drag(string label, Point start, Point end)
        {
            Console.WriteLine("Array selection: " + label);
            await Task.Delay((int)GetDoubleClickTime() + 20);
            SetCapture(handle);
            await mouse(host, 0x0200, 0, start);
            await mouse(host, 0x0201, 1, start);
            for (var i = 1; i <= 6; i++)
                await mouse(host, 0x0200, 1, start + (end - start) * (i / 6d));
            await mouse(host, 0x0202, 0, end);
            if (view.Selection.IsEmpty)
                throw new Exception("Dragging did not select table content: " + label);
        }
        var drags = 0;
        void OnCopying(object sender, DataObjectCopyingEventArgs e)
        {
            if (!e.IsDragDrop) return;
            drags++;
            // Prevent a regression from entering OLE's modal drag loop on the private desktop.
            e.CancelCommand();
        }
        DataObject.AddCopyingHandler(view, OnCopying);
        try
        {
            await Drag("header text to last coefficient", AtText(0), AtFormula("(1,0,0,-1)"));
            var quote = answer.GetAnnotationSelection().Quote;
            if (!quote.Contains("系数数组") || !quote.Contains("(1,0,0,-1)"))
                throw new Exception("The column selection lost its text or final formula.");
            await Drag("selected formula back to header", AtFormula("(-1,0,0,0)"), AtText(0));
            await Drag("reselect part of the header", AtText(1), AtText(3));
            if (drags != 0 || view.Selection.Text.Trim() != "数数")
                throw new Exception($"Reselection attempted {drags} OLE drags; selected '{view.Selection.Text}'.");
        }
        finally { DataObject.RemoveCopyingHandler(view, OnCopying); }
    }
}
