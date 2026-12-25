using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;
using TeXeed.App.Controls;
using TeXeed.Core;

internal static partial class Program
{
    private static async Task CheckEditHistoryPerformance(Window owner, string output)
    {
        var editor = new LatexEditor();
        var host = new Window { Owner = owner, Width = 720, Height = 360, Content = editor, ShowInTaskbar = false };
        host.Show();
        try
        {
            var file = new ProjectFile(Path.Combine(output, "typing.tex"), "typing.tex", ProjectFileKind.Tex, "");
            editor.ShowFile(file, "");
            editor.TextArea.Focus();
            async Task Settle()
            {
                host.UpdateLayout();
                await host.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
                host.UpdateLayout();
            }
            await Settle();
            for (int i = 0; i < 8; i++)
            {
                async Task Measure(string operation, Action edit)
                {
                    var bytes = GC.GetAllocatedBytesForCurrentThread();
                    var start = Stopwatch.GetTimestamp();
                    edit();
                    await Settle();
                    var ms = Stopwatch.GetElapsedTime(start).TotalMilliseconds;
                    var allocated = GC.GetAllocatedBytesForCurrentThread() - bytes;
                    var count = Descendants<Control>(editor).Count(c => c.IsVisible);
                    Console.WriteLine($"Edit,{i},{operation},{ms:F3},{allocated},{count},{editor.Text.Length}");
                }
                await Measure("type", () =>
                {
                    foreach (var part in new[] { "连", "续", "输", "入", "中", "文", "a", "b", "c" })
                        editor.TextArea.PerformTextInput(part);
                });
                await Measure("undo", () => editor.Undo());
                await Measure("redo", () => editor.Redo());
                editor.Text = "";
                await Settle();
                await Measure("pair", () =>
                {
                    editor.TextArea.PerformTextInput(@"\");
                    editor.TextArea.PerformTextInput("(");
                });
                editor.Text = "";
                await Settle();
            }
        }
        finally { host.Close(); }
    }
}
