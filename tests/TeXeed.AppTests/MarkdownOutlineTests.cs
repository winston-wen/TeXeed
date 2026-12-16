using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;
using TeXeed.App;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static async Task CheckLongMarkdownOutlineAsync(MainWindow window, LatexEditor editor, string output)
    {
        var outline = (DocumentOutline)window.FindName("OutlineTree");
        var tree = (TreeView)outline.FindName("Tree");
        if (!outline.IsVisible) throw new Exception("Markdown outline must be visible for the scrolling fixture");
        var scroll = Descendants<ScrollViewer>(tree).First();
        var lines = new List<string> { "# 大纲回归" };
        for (int i = 1; i <= 12; i++)
        {
            lines.Add($"## 第 {i} 组");
            for (int j = 1; j <= 9; j++) lines.Add($"### 条目 {i}-{j}");
        }
        editor.Text = string.Join("\r\n", lines);
        editor.CaretOffset = 0;
        await WaitUntilAsync(() => outline.FilteredItemCount == lines.Count, "Long Markdown outline did not refresh");
        await SettleMarkdownAsync(window, editor);
        var root = tree.Items.OfType<OutlineNode>().Single();
        var first = root.Children.First();
        var last = root.Children.Last().Children.Last();
        if (root.Children.Count != 12 || last.Entry.Line != lines.Count || last.Title != "条目 12-9")
            throw new Exception("Wrong Markdown outline structure");
        Button Heading(OutlineNode node)
        {
            var item = Descendants<TreeViewItem>(tree).Single(x => x.IsVisible && ReferenceEquals(x.Header, node));
            var button = (Button)item.Template.FindName("HeadingButton", item);
            var y = button.TranslatePoint(default, tree).Y;
            if (y < -1 || y + button.ActualHeight > tree.ActualHeight + 1 || button.DataContext != node)
                throw new Exception($"Heading {node.Title} outside viewport at {y}, height {tree.ActualHeight}");
            return button;
        }
        var count = Descendants<TreeViewItem>(tree).Count();
        Console.WriteLine($"Long Markdown outline realized {count}/{lines.Count}");
        if (count >= lines.Count) throw new Exception("Long outline created every offscreen heading");
        // Cross group boundaries before the end jump. Check actual row positions, not scrollbar values.
        for (int step = 0; step < 6; step++)
        {
            var rows = Descendants<TreeViewItem>(tree).Where(item => item.IsVisible)
                .Select(item => (Button)item.Template.FindName("HeadingButton", item))
                .Select(button => (Node: (OutlineNode)button.DataContext, Y: button.TranslatePoint(default, tree).Y))
                .Where(item => item.Y >= 70 && item.Y < tree.ActualHeight - 32).ToArray();
            if (rows.Length == 0) throw new Exception("Missing rows in long outline");
            scroll.ScrollToVerticalOffset(scroll.VerticalOffset + 60);
            await SettleMarkdownAsync(window, editor);
            foreach (var (node, y) in rows)
                if (Math.Abs(Heading(node).TranslatePoint(default, tree).Y - y + 60) > 1)
                    throw new Exception($"Outline heading {node.Title} did not follow the viewport");
        }
        scroll.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        Heading(first).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        await SettleMarkdownAsync(window, editor);
        if (first.IsExpanded) throw new Exception("First group did not collapse");
        scroll.ScrollToEnd();
        await SettleMarkdownAsync(window, editor);
        DoubleClickHeading(window, Heading(last));
        await SettleMarkdownAsync(window, editor);
        if (editor.CurrentLocation?.Line != lines.Count || !last.HasCaret)
            throw new Exception("Reused final heading did not navigate to its current line");
        var row = editor.Document.GetLineByNumber(lines.Count);
        editor.Document.Replace(row.Offset, row.Length, "### 新末项");
        await WaitUntilAsync(() => last.Title == "新末项", "Last heading did not refresh");
        await SettleMarkdownAsync(window, editor);
        Heading(last);
        CaptureOutline(outline, System.IO.Path.Combine(output, "markdown-outline-bottom.png"));
        outline.SetFilter("新末项");
        await SettleMarkdownAsync(window, editor);
        if (outline.FilteredItemCount != 3) throw new Exception("Outline search lost the ancestor chain");
        Heading(last);
        outline.SetFilter("");
        scroll.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        Heading(first);
        if (first.IsExpanded || outline.FilteredItemCount != lines.Count)
            throw new Exception("Recycling or filtering reset the first group's fold");
        outline.SetAllExpanded(true);
        await SettleMarkdownAsync(window, editor);
        CaptureOutline(outline, System.IO.Path.Combine(output, "markdown-outline-top.png"));
        Console.WriteLine("PASS: long Markdown outline, fold, bottom navigation, rename, filter and return.");
    }

    private static async Task CheckMarkdownOutlineAsync(MainWindow window, string file, LatexEditor editor)
    {
        if ((string)Field(window, "_sidebar")! != "outline" || !(bool)Field(window, "_workspaceExpanded")!)
            Descendants<Button>((FrameworkElement)window.FindName("WorkspaceRail"))
                .Single(button => Equals(button.Tag, "outline")).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        var outline = (DocumentOutline)window.FindName("OutlineTree");
        var tree = (TreeView)outline.FindName("Tree");
        await SettleMarkdownAsync(window, editor);

        var root = tree.Items.OfType<OutlineNode>().Single();
        var child = root.Children.Single();
        if (root.Title != "行内编辑与预览" || root.Entry.Line != 1 || root.LevelLabel != "h1" ||
            child.Title != "样例清单" || child.Entry.Path != file || child.Entry.Line != 5 || child.LevelLabel != "h2")
            throw new Exception("Markdown outline did not preserve the document's title hierarchy and source lines.");

        var target = Descendants<TreeViewItem>(tree).Single(item => ReferenceEquals(item.Header, child));
        var button = (Button)target.Template.FindName("HeadingButton", target);
        DoubleClickHeading(window, button);
        await SettleMarkdownAsync(window, editor);
        if (editor.CurrentFilePath != file || editor.CurrentLocation?.Line != 5)
            throw new Exception("Navigating a Markdown heading did not move the editor to its source line.");

        var line = editor.Document.GetLineByNumber(5);
        editor.Document.Replace(line.Offset, line.Length, "## **样例** &amp; `清单_~^%`");
        await WaitUntilAsync(() => child.Title == "样例 & 清单_~^%", "Editing a heading did not refresh the Markdown outline.");
        await window.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
        window.UpdateLayout();
        var literal = Descendants<LatexTitleBlock>(button).Single();
        if (!literal.IsPlainText || literal.Text != child.Title)
            throw new Exception("Markdown title text was interpreted as TeX in the outline.");
        editor.Undo();
        await WaitUntilAsync(() => child.Title == "样例清单", "Undo did not restore the Markdown outline heading.");
        var folder = System.IO.Path.GetDirectoryName(file)!;
        CheckOutlineRanges(folder);
        await SettleMarkdownAsync(window, editor);
        if (root.IsViewportHighlighted || !child.IsViewportHighlighted)
            throw new Exception($"Markdown viewport lost its subsection after undo: {editor.VisibleSourceRange}");
        CaptureOutline(outline, System.IO.Path.Combine(folder, "markdown-outline-open.png"));
        root.IsExpanded = false;
        await SettleMarkdownAsync(window, editor);
        if (!root.IsViewportHighlighted || child.IsViewportHighlighted)
            throw new Exception("Folding the Markdown outline did not transfer viewport highlighting");
        CaptureOutline(outline, System.IO.Path.Combine(folder, "markdown-outline-folded.png"));
        root.IsExpanded = true;
        await SettleMarkdownAsync(window, editor);
        if (root.IsViewportHighlighted || !child.IsViewportHighlighted)
            throw new Exception("Reopening the Markdown outline left its parent highlighted");
        Console.WriteLine("PASS: Markdown outline hierarchy, heading navigation, edit refresh and literal title text.");
    }
}
