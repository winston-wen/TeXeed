using System.IO;
using System.Windows;
using System.Windows.Input;
using ICSharpCode.AvalonEdit.CodeCompletion;
using ICSharpCode.AvalonEdit.Editing;
using TeXeed.App;
using TeXeed.App.Controls;

internal static partial class Program
{
    private static async Task CheckSourceTypingInputAsync(string output)
    {
        const string original = "\\documentclass{article}\n\\begin{document}\nFirst source line.\nSecond source line.\n\\end{document}";
        var directory = Directory.CreateDirectory(Path.Combine(output, "source-typing-" + Guid.NewGuid().ToString("N")[..8]));
        var path = Path.Combine(directory.FullName, "main.tex");
        File.WriteAllText(path, original);
        var bytes = File.ReadAllBytes(path);
        var window = new MainWindow { Width = 1000, Height = 780, WindowStartupLocation = WindowStartupLocation.Manual, Left = 30, Top = 30 };
        window.Show();
        try
        {
            await CallAsync(window, "OpenAsync", path);
            var input = new WorkspaceTabInput(window);
            var editor = (LatexEditor)window.FindName("LeftEditor");
            var area = editor.TextArea;
            window.Activate();
            area.Focus();
            await input.SettleAsync();

            void Reset(string text, int start, int length = 0)
            {
                Invoke(editor, "CloseCompletion");
                editor.Document.Text = text;
                editor.Document.UndoStack.ClearAll();
                area.Caret.Offset = start + length;
                area.Selection = Selection.Create(area, start, start + length);
            }

            async Task CheckTyping(string name, string before, int start, int length, string after,
                int expectedSelection, int expectedLength, Func<Task> operation)
            {
                Reset(before, start, length);
                await operation();
                CheckWorkspaceInput(editor.Text == after && editor.SelectionStart == expectedSelection
                    && editor.SelectionLength == expectedLength && area.Caret.Offset == expectedSelection + expectedLength,
                    $"{name} produced {System.Text.Json.JsonSerializer.Serialize(editor.Text)} at {area.Caret.Offset}/{editor.SelectionLength}");
                if (before == after)
                    CheckWorkspaceInput(!editor.Document.UndoStack.CanUndo, "Stepping over a closing delimiter created undo history");
                else
                {
                    editor.Undo();
                    CheckWorkspaceInput(editor.Text == before, $"Undo did not restore {name} as one edit");
                }
                Console.WriteLine($"Native TeX typing {name}: text={System.Text.Json.JsonSerializer.Serialize(after)}, selection=[{expectedSelection},{expectedLength}]");
            }

            Task Type(string value) => input.TypeAsync(area, () => { }, value);
            await CheckTyping("openingCurly", "alpha beta", 6, 0, "alpha {}beta", 7, 0, () => Type("{"));
            await CheckTyping("wrapUnicode", "a 😀中 z", 2, 3, "a [😀中] z", 3, 3, () => Type("["));
            await CheckTyping("closingCurly", "{}", 1, 0, "{}", 2, 0, () => Type("}"));
            await CheckTyping("emptyBackspace", "a[]b", 2, 0, "ab", 1, 0, input.PressSourceBackspaceAsync);
            await CheckTyping("comment", "% a ", 4, 0, "% a {", 5, 0, () => Type("{"));
            await CheckTyping("escaped", "x \\", 3, 0, "x \\[", 4, 0, () => Type("["));
            await CheckTyping("paste", "alpha", 2, 0, "al{pha", 3, 0, async () =>
            {
                Clipboard.SetText("{");
                ApplicationCommands.Paste.Execute(null, area);
                await input.SettleAsync();
            });

            Reset("", 0);
            await Type("\\");
            var completion = Field(editor, "_completion") as CompletionWindow;
            CheckWorkspaceInput(editor.Text == "\\" && completion?.IsVisible == true
                && completion.CompletionList.CompletionData.Any(item => item.Text == "section"),
                "Typing a backslash did not show native TeX commands without changing the draft");
            Console.WriteLine("Native TeX typing auto completion: one initial backslash, source unchanged until command choice");

            Reset(original, 0);
            CheckWorkspaceInput(File.ReadAllBytes(path).SequenceEqual(bytes), "Typing the fixture saved its source");
            await CloseAndObserveAsync(window, "source delimiter input");
            Console.WriteLine("PASS: native source delimiter input, selections, undo and ordinary text exclusions");
        }
        finally
        {
            if (window.IsVisible)
            {
                typeof(MainWindow).GetField("_allowClose", System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic)!.SetValue(window, true);
                window.Close();
            }
        }
    }
}
