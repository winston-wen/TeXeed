using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using TeXeed.App;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static async Task CheckListBlocksAsync(MainWindow window, string output)
    {
        WriteMarkdownSampleImage(Path.Combine(output, "list.png"), 536);
        foreach (var (name, lead, prefix, nl) in new[] {
            ("list-blocks", "- 列表", "  ", "\r\n"),
            ("ordered-blocks", "1. 列表", "   ", "\n"),
            ("deep-blocks", "- 父项\n  1. 子项", "     ", "\n"),
            ("four-blocks", "- 一级\n  1. 二级\n     - 三级\n       1. 四级", "          ", "\n") })
        {
            var text = string.Join(nl, "Intro", "", lead, "",
                prefix + "| A | B |", prefix + "|---|---|", prefix + "| Alpha | Bravo |", "",
                prefix + "$$", prefix + "x^2+y^2", prefix + "$$", "",
                prefix + "![示例](list.png)", "", "- Next", "", "End");
            var file = Path.Combine(output, name + ".md");
            File.WriteAllText(file, text);
            var editor = await OpenMarkdownFixtureAsync(window, file, text);
            editor.CaretOffset = 0;
            editor.ScrollToHome();
            await SettleMarkdownAsync(window, editor);
            await WaitForMarkdownAssetsAsync(window, editor);
            var view = editor.TextArea.TextView;
            for (int i = 0; i < 6; i++)
            {
                var before = GC.GetTotalAllocatedBytes(true);
                var watch = Stopwatch.StartNew();
                view.Redraw();
                await SettleMarkdownAsync(window, editor);
                watch.Stop();
                var bytes = GC.GetTotalAllocatedBytes(true) - before;
                var visible = Descendants<FrameworkElement>(editor).Count(e => e.IsVisible);
                Console.WriteLine($"ListBlocks,{name},{i},{watch.Elapsed.TotalMilliseconds:F3},{bytes},{visible}");
            }
            Capture(window, Path.Combine(output, name + ".png"));
            var table = Descendants<MarkdownTableEditor>(editor).SingleOrDefault();
            var math = Descendants<ChatFormulaHost>(editor).SingleOrDefault();
            var picture = Descendants<MarkdownPicture>(editor).Single();
            if (table == null || math?.Formula.Asset == null || math.Formula.Source != "x^2+y^2" ||
                Math.Abs(picture.ActualWidth - 536) > 1)
                throw new Exception($"List blocks {name} table={table != null} math={math?.Formula.Source} width={picture.ActualWidth}");
            var left = table.TranslatePoint(default, view).X;
            var box = (Border)picture.Parent;
            if (Math.Abs(left - (name == "deep-blocks" ? 72 : name == "four-blocks" ? 144 : 36)) > 1 ||
                Math.Abs(left - math.TranslatePoint(default, view).X) > 1 ||
                Math.Abs(left - box.TranslatePoint(default, view).X) > 1)
                throw new Exception("List alignment: " + left);
            await MarkdownDragAsync(window, box, picture.TranslatePoint(new Point(20, 20), box), default, null);
            await SettleMarkdownAsync(window, editor);
            if (editor.SelectedText != "示例") throw new Exception("List image alt");
            editor.TextArea.PerformTextInput("新图");
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != text.Replace("示例", "新图")) throw new Exception("List image edit");
            editor.Undo();
            editor.CaretOffset = 0;
            await SettleMarkdownAsync(window, editor);
            math = Descendants<ChatFormulaHost>(editor).Single();
            await MarkdownDragAsync(window, (Border)math.Parent, new Point(math.ActualWidth / 2,12), default, null);
            await SettleMarkdownAsync(window, editor);
            if (editor.CaretOffset != text.IndexOf("x^", StringComparison.Ordinal)) throw new Exception("List formula caret");
            Capture(window, Path.Combine(output, name + "-math.png"));
            editor.TextArea.RaiseEvent(CreateKey(window, Key.Enter, Keyboard.PreviewKeyDownEvent));
            await SettleMarkdownAsync(window, editor);
            if (editor.Text != text.Replace("x^", nl + prefix + "x^")) throw new Exception("List math split: " + editor.Text);
            editor.Undo();
            editor.CaretOffset = 0;
            await SettleMarkdownAsync(window, editor);
            table = Descendants<MarkdownTableEditor>(editor).Single();
            table.FocusCell(1, 1, 5);
            await SettleMarkdownAsync(window, editor);
            SendUnicodeInput(GetFocus(), 0x0102, 'X', 1);
            await SettleMarkdownAsync(window, editor);
            var revised = text.Replace("Bravo", "BravoX");
            if (editor.Text != revised) throw new Exception("List table edit " + editor.Text);
            await InsertTableRowAsync(window, editor);
            SendUnicodeInput(GetFocus(), 0x0102, '新', 1);
            await SettleMarkdownAsync(window, editor);
            var lines = editor.Text.Split(nl);
            if (lines.Count(l => l.StartsWith(prefix + "| 新")) != 1 ||
                string.Join(nl, lines.Where(l => !l.StartsWith(prefix + "| 新"))) != revised)
                throw new Exception("List table insert " + editor.Text);
            editor.TextArea.Focus();
            for (int i = 0; i < 3; i++)
            {
                editor.Undo();
                await SettleMarkdownAsync(window, editor);
            }
            if (editor.Text != text) throw new Exception("List block undo");

            var header = "Intro" + nl + nl + lead + nl + nl + prefix + "| A | B |";
            editor.Text = header;
            editor.CaretOffset = header.Length;
            await SettleMarkdownAsync(window, editor);
            editor.TextArea.RaiseEvent(CreateKey(window, Key.Enter, Keyboard.PreviewKeyDownEvent));
            await SettleMarkdownAsync(window, editor);
            if (Descendants<MarkdownTableEditor>(editor).SingleOrDefault() is not { IsKeyboardFocusWithin: true } ||
                !editor.Text.StartsWith(header + nl + prefix + "|")) throw new Exception("List table creation " + editor.Text);
            editor.TextArea.Focus();
            editor.Undo();
            if (editor.Text != header) throw new Exception("List creation undo");
            foreach (var open in new[] { "$$", @"\[" })
            {
                var start = "Intro" + nl + nl + lead + nl + nl + prefix + open;
                editor.Text = start;
                editor.CaretOffset = start.Length;
                await SettleMarkdownAsync(window, editor);
                editor.TextArea.RaiseEvent(CreateKey(window, Key.Enter, Keyboard.PreviewKeyDownEvent));
                await SettleMarkdownAsync(window, editor);
                if (editor.Text != start + nl + prefix + nl + prefix + (open == "$$" ? "$$" : @"\]") ||
                    editor.CaretOffset != start.Length + nl.Length + prefix.Length)
                    throw new Exception("List math completion " + editor.Text);
                editor.TextArea.PerformTextInput(@"x\label{item}");
                await SettleMarkdownAsync(window, editor);
                if (MarkdownMathNotation.FindEquation(editor.Text, "item") != start.Split(nl).Length)
                    throw new Exception("List math label " + editor.Text);
            }
            var original = "Intro" + nl + nl + lead;
            editor.Text = original;
            editor.CaretOffset = original.Length;
            await SettleMarkdownAsync(window, editor);
            var choose = window.Dispatcher.InvokeAsync(() =>
            {
                var dialog = Application.Current.Windows.OfType<TableSizeWindow>().Single();
                foreach (var field in Descendants<TextBox>(dialog)) field.Text = "2";
                Descendants<Button>(dialog).Single(b => b.IsDefault).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            }, System.Windows.Threading.DispatcherPriority.ApplicationIdle);
            editor.InsertMarkdownTable();
            await choose;
            await SettleMarkdownAsync(window, editor);
            if (Descendants<MarkdownTableEditor>(editor).SingleOrDefault() is not { IsKeyboardFocusWithin: true } ||
                editor.Text.Split(nl).Count(row => row.StartsWith(prefix + "|")) != 4)
                throw new Exception($"List table dialog tables={Descendants<MarkdownTableEditor>(editor).Count()} focus={Keyboard.FocusedElement} offset={editor.CaretOffset} {editor.Text}");
            editor.TextArea.Focus();
            editor.Undo();
            if (editor.Text != original) throw new Exception("List dialog undo");
            if (name == "list-blocks")
            {
                foreach (var opener in new[] { "| A | B |", "$$" })
                {
                    var direct = "Intro" + nl + nl + "- " + opener;
                    editor.Text = direct;
                    editor.CaretOffset = direct.Length;
                    await SettleMarkdownAsync(window, editor);
                    editor.TextArea.RaiseEvent(CreateKey(window, Key.Enter, Keyboard.PreviewKeyDownEvent));
                    await SettleMarkdownAsync(window, editor);
                    if (opener == "$$" ? editor.Text != direct + nl + prefix + nl + prefix + "$$" :
                        Descendants<MarkdownTableEditor>(editor).SingleOrDefault() is not { IsKeyboardFocusWithin: true })
                        throw new Exception("List opener " + editor.Text);
                    editor.TextArea.Focus();
                    editor.Undo();
                    if (editor.Text != direct) throw new Exception("Direct list undo");
                }
            }
            editor.Text = text;
            editor.CaretOffset = 0;
            await SettleMarkdownAsync(window, editor);
        }
    }
}
