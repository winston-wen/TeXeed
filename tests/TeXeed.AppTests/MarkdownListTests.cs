using System.IO;
using System.Windows;
using System.Windows.Input;
using ICSharpCode.AvalonEdit.Rendering;
using Markdig.Syntax;
using TeXeed.App;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static async Task CheckMarkdownListsAsync(MainWindow window, string output)
    {
        var path = Path.Combine(output, "lists.md");
        File.WriteAllText(path, "前文");
        await CallAsync(window, "OpenAsync", path);
        var editor = (LatexEditor)window.FindName("Editor");
        Keyboard.Focus(editor.TextArea);
        var original = new byte[256];
        if (!GetKeyboardState(original)) throw new Exception("Cannot read keyboard state");
        void Press(Key key, bool shift = false)
        {
            var keys = new byte[256];
            if (shift) keys[0x10] = keys[0xa0] = 0x80;
            try
            {
                if (!SetKeyboardState(keys)) throw new Exception("Cannot send list keys");
                var e = CreateKey(window, key, Keyboard.PreviewKeyDownEvent);
                editor.TextArea.RaiseEvent(e);
                if (!e.Handled) throw new Exception($"Unhandled list key {key} in {editor.Text}");
            }
            finally { SetKeyboardState(original); }
        }
        void Require(string expected)
        {
            if (editor.Text != expected || editor.CaretOffset != expected.Length)
                throw new Exception($"List expected {expected} at {expected.Length}, got {editor.Text} at {editor.CaretOffset}");
        }
        string[] markers = ["10. ", "- ", "- [x] "];
        for (var sequence = 0; sequence < 81; sequence++)
        {
            var nl = sequence % 2 == 0 ? "\n" : "\r\n";
            var prefix = "列表" + nl + nl;
            var indent = "";
            var parentIndent = "";
            var digits = sequence;
            for (var depth = 0; depth < 4; depth++)
            {
                var kind = digits % 3;
                digits /= 3;
                var item = (depth > 0 && kind == 0 ? "1. " : markers[kind]) + "内容";
                editor.Text = prefix + parentIndent + markers[kind] + "内容";
                editor.CaretOffset = editor.Text.Length;
                if (depth > 0)
                {
                    Press(Key.Tab);
                    Require(prefix + indent + item);
                    Press(Key.Tab, true);
                    var previous = prefix.TrimEnd().Split('\n')[^1].TrimStart();
                    var sibling = kind != 0 ? item : previous.StartsWith("10. ") ? "11. 内容" :
                        previous.StartsWith("1. ") ? "2. 内容" : "1. 内容";
                    Require(prefix + parentIndent + sibling);
                    Press(Key.Tab);
                }
                var text = prefix + indent + item;
                Require(text);
                var parsed = MarkdownDocumentLayout.Parse(text);
                var ast = Markdig.Markdown.Parse(text, MarkdownDocumentLayout.Pipeline);
                var levels = 0;
                for (Block? node = ast.Descendants<ListItemBlock>().LastOrDefault(); node != null; node = node.Parent)
                    if (node is ListItemBlock) levels++;
                if (levels != depth + 1 || parsed.Blocks.Count(block => block.Kind == MarkdownBlockKind.ListItem) != depth + 1)
                    throw new Exception($"List depth {depth + 1} was not rendered: {text}");
                Press(Key.Enter);
                Require(text + nl + indent + (kind == 0 ? depth == 0 ? "11. " : "2. " : kind == 1 ? "- " : "- [ ] "));
                Press(Key.Enter);
                Require(text + nl);
                prefix = text + nl;
                parentIndent = indent;
                indent += kind == 0 ? depth == 0 ? "    " : "   " : "  ";
            }
        }
        const string subtree = "10. 父项\n11. 目标\n    - 子项\n      - [x] 孙项\n12. 下一项";
        editor.Text = subtree;
        editor.CaretOffset = editor.Document.GetLineByNumber(2).EndOffset;
        Press(Key.Tab);
        if (editor.Text != "10. 父项\n    1. 目标\n       - 子项\n         - [x] 孙项\n12. 下一项")
            throw new Exception("Child items did not follow the marker width: " + editor.Text);
        Press(Key.Tab, true);
        if (editor.Text != subtree) throw new Exception("Outdent changed the child items");
        editor.Text = "前文\n\n- [ ] 操作\n  1. 子项\n     - [x] 已完成\n       + 末级\n\n后文";
        editor.CaretOffset = 0;
        editor.ScrollToHome();
        await SettleMarkdownAsync(window, editor);
        var source = editor.Text;
        var view = editor.TextArea.TextView;
        for (var row = 3; row <= 6; row++)
        {
            var line = editor.Document.GetLineByNumber(row);
            var bodyColumn = editor.Document.GetText(line).LastIndexOf(' ') + 2;
            var pointX = view.GetVisualPosition(new(row, bodyColumn), VisualYPosition.LineMiddle).X;
            var expectedX = (row - 2) * 36;
            if (Math.Abs(pointX - expectedX) > 1) throw new Exception($"List body {row} at {pointX}, expected {expectedX}");
        }
        var point = view.GetVisualPosition(new(3, 1), VisualYPosition.LineMiddle) - view.ScrollOffset + new Vector(20, 0);
        await MarkdownDragAsync(window, view, point, new Vector(), null);
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != source.Replace("[ ]", "[x]")) throw new Exception("Task click missed: " + editor.Text);
        Capture(window, Path.Combine(output, "list-tasks.png"));
        editor.Undo();
        await SettleMarkdownAsync(window, editor);
        if (editor.Text != source) throw new Exception("Task undo failed");
        await CallAsync(window, "SaveCurrentDocumentAsync");
        if (File.ReadAllText(path) != source) throw new Exception("List save changed the source");
        Console.WriteLine("PASS: 81 four-level list combinations, Enter, Tab, Shift+Tab, empty items, checkbox click and undo.");
    }
}
