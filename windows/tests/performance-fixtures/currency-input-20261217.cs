using System.Diagnostics;
using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Threading;
using TeXeed.App;
using TeXeed.App.AI;
using TeXeed.App.Controls;
using TeXeed.Core;

internal static partial class Program
{
    private static async Task MeasureCurrencyAsync(MainWindow owner, string output, bool enabled)
    {
        Task Idle() => owner.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle).Task;
        if (enabled)
            await WithLayoutSettingsAsync(owner, dialog =>
            {
                ((CheckBox)dialog.FindName("CurrencyBox")).IsChecked = true;
                ClickSettingsButton(dialog, "保存设置");
            });
        var host = new Window { Owner = owner, Width = 780, Height = 660, ShowInTaskbar = false };
        host.Show();
        async Task Measure(string name, FrameworkElement view, Action reset, Action<string> type, Func<string> read)
        {
            host.Content = view;
            host.UpdateLayout();
            await Task.Delay(140);
            foreach (var text in new[] { "中", "￥", "$" })
            {
                var expected = text == "￥" && enabled ? "$" : text;
                for (var i = -4; i < 12; i++)
                {
                    reset();
                    await Idle();
                    var bytes = GC.GetAllocatedBytesForCurrentThread();
                    var start = Stopwatch.GetTimestamp();
                    type(text);
                    await Idle();
                    var ms = Stopwatch.GetElapsedTime(start).TotalMilliseconds;
                    var total = GC.GetAllocatedBytesForCurrentThread() - bytes;
                    if (read() != "设" + expected) throw new Exception(name + " " + read());
                    if (i >= 0) Console.WriteLine(JsonSerializer.Serialize(new { label = name + text, i, ms, total,
                        visible = Descendants<Control>(view).Count(c => c.IsVisible) }));
                }
            }
        }
        foreach (var md in new[] { false, true })
        {
            var editor = new LatexEditor();
            var name = md ? "input.md" : "input.tex";
            editor.ShowFile(new ProjectFile(Path.Combine(output, name), name, md ? ProjectFileKind.Markdown : ProjectFileKind.Tex, "设"), "设");
            await Measure(name, editor, () => { editor.TextArea.Focus(); editor.Select(1, editor.Text.Length - 1); },
                text => editor.TextArea.PerformTextInput(text), () => editor.Text);
        }
        using var panel = new AiPanel(new AiConnection(new AiFakeHandler()));
        await panel.SetProjectAsync(Path.Combine(output, "composer.tex"));
        var input = (TextBox)panel.FindName("Composer");
        input.Text = "设";
        await Measure("composer", panel, () => { input.Focus(); input.Select(1, input.Text.Length - 1); },
            text => TextCompositionManager.StartComposition(new TextComposition(InputManager.Current, input, text)), () => input.Text);
        host.Close();
    }
}
