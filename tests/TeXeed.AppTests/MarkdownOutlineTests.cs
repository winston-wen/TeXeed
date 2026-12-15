using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;
using TeXeed.App;
using TeXeed.App.Controls;

internal static partial class Program
{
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
