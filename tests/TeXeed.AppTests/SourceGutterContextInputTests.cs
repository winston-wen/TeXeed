using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using ICSharpCode.AvalonEdit.Editing;
using TeXeed.App;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static async Task CheckSourceGutterContextInputAsync(string output)
    {
        const string source = "\\documentclass{article}\n\\begin{document}\nFirst source line.\nSecond source line.\n\\end{document}";
        var directory = Directory.CreateDirectory(Path.Combine(output, "source-gutter-" + Guid.NewGuid().ToString("N")[..8]));
        var path = Path.Combine(directory.FullName, "main.tex");
        File.WriteAllText(path, source);
        var bytes = File.ReadAllBytes(path);
        var window = new MainWindow
        {
            Width = 1440, Height = 900, WindowStartupLocation = WindowStartupLocation.Manual, Left = 30, Top = 30
        };
        window.Show();
        try
        {
            await CallAsync(window, "OpenAsync", path);
            var input = new WorkspaceTabInput(window);
            var editor = (LatexEditor)window.FindName("LeftEditor");
            window.Activate();
            editor.TextArea.Focus();
            await input.SettleAsync();
            var area = editor.TextArea;
            var gutter = area.LeftMargins.OfType<LineNumberMargin>().Single();
            var text = area.TextView;
            var context = editor.ContextMenu;
            var items = context.Items.OfType<MenuItem>().ToArray();
            CheckWorkspaceInput(items.Select(item => item.Header.ToString()).SequenceEqual([
                "批注到当前会话", "撤销", "重做", "剪切", "复制", "粘贴", "全选",
                "切换注释", "增加缩进", "减少缩进", "查找", "替换", "格式化文档"]),
                "The source gutter must share the TeXeed source context commands");
            var copy = items.Single(item => Equals(item.Header, "复制"));
            var gutterHit = false;
            editor.PreviewMouseRightButtonDown += (_, args) => gutterHit = ReferenceEquals(args.OriginalSource, gutter);
            var offsets = new[] { editor.Document.GetLineByNumber(3).Offset, editor.Document.GetLineByNumber(4).Offset };

            async Task CopyFromGutter(int clickLine, int caret, int selectedLength, string expected)
            {
                text.EnsureVisualLines();
                var row = text.GetVisualLine(clickLine) ?? throw new InvalidOperationException("Fixture gutter row is not visible");
                var y = text.TranslatePoint(new Point(0, row.VisualTop - text.ScrollOffset.Y + row.Height / 2), window).Y;
                var point = new Point(input.Center(gutter).X, y);
                gutterHit = false;
                CheckWorkspaceInput(area.Caret.Offset == caret && area.Selection.Length == selectedLength,
                    "The source-gutter fixture did not start with the intended selection and active end");
                await input.RightClickAsync(point, () =>
                    CheckWorkspaceInput(gutterHit && area.Caret.Offset == caret && area.Selection.IsEmpty,
                        "Right-button down in the line number did not preserve the active end and clear the selection"));
                CheckWorkspaceInput(context.IsOpen && copy.IsEnabled && items[0].IsEnabled,
                    "A native gutter right-click did not open the TeXeed context menu with Copy and Annotation available");
                copy.RaiseEvent(new RoutedEventArgs(MenuItem.ClickEvent, copy));
                var clipboard = Clipboard.GetText();
                CheckWorkspaceInput(clipboard.Replace("\r\n", "\n", StringComparison.Ordinal) == expected
                    && area.Caret.Offset == caret && area.Selection.IsEmpty,
                    "Gutter Copy did not use the full physical line at the unchanged caret");
                Console.WriteLine($"Source gutter context line {clickLine}: beforeSelection={selectedLength}, preservedCaret={caret}, copied={System.Text.Json.JsonSerializer.Serialize(clipboard)}");
                context.IsOpen = false;
                await input.SettleAsync();
            }

            area.Caret.Offset = offsets[0] + 4;
            area.Selection = Selection.Create(area, offsets[1] + 8, offsets[0] + 4);
            await CopyFromGutter(4, offsets[0] + 4, offsets[1] + 8 - (offsets[0] + 4), "First source line.\n");
            area.Caret.Offset = offsets[1] + 5;
            await CopyFromGutter(3, offsets[1] + 5, 0, "Second source line.\n");
            CheckWorkspaceInput(editor.Text == source && File.ReadAllBytes(path).SequenceEqual(bytes),
                "The source gutter context operations changed the unsaved or stored document");
            await CloseAndObserveAsync(window, "source gutter context");
            Console.WriteLine("PASS: source gutter native right click, physical-line Copy and unchanged source bytes");
        }
        finally
        {
            if (window.IsVisible) window.Close();
        }
    }
}
