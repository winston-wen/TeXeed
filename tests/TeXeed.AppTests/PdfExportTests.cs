using System.IO;
using System.Reflection;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Threading;
using TeXeed.App;
using TeXeed.App.Controls;
using TeXeed.Core;

internal static partial class Program
{
    private static async Task CheckPdfExportAsync(MainWindow window, string root, string output)
    {
        var folder = Directory.CreateDirectory(Path.Combine(output, "export-project")).FullName;
        var a = Path.Combine(folder, "main.tex");
        var b = Path.Combine(folder, "paper.tex");
        var c = Path.Combine(Directory.CreateDirectory(Path.Combine(folder, "appendix")).FullName, "main.tex");
        const string broken = @"\documentclass{article}\begin{document}\undefinedHere\end{document}";
        File.WriteAllText(Path.Combine(folder, "chapter.tex"), "Chapter A");
        File.WriteAllText(a, @"\documentclass{article}\begin{document}\input{chapter}\end{document}");
        File.WriteAllText(b, @"\documentclass{article}\begin{document}B\newpage B2\end{document}");
        File.WriteAllText(c, broken);
        async Task<byte[]> CompiledPdf(string entry)
        {
            // A first pass can discover new compiler inputs. Never use an unpublished file for export.
            var name = Path.GetFileNameWithoutExtension(entry) + ".pdf";
            var disk = Directory.GetFiles(Path.Combine(folder, ".texeed", "preview"), name, SearchOption.AllDirectories).Single();
            if (!File.ReadAllBytes(disk).AsSpan().StartsWith("%PDF-"u8) || window.HasCompileErrors)
                throw new Exception($"Invalid initial output for {entry}");
            var status = (TextBlock)window.FindName("StatusText");
            if (Field(window, "_pdfPath") == null && status.Text.Contains("结果已过期"))
            {
                Console.WriteLine($"First build produced {disk}, preview rejected stale inputs. Recompiling {entry}.");
                await CallAsync(window, "BuildAsync");
            }
            if (Field(window, "_pdfPath") is string pdf && pdf == disk && File.Exists(pdf) &&
                !window.HasCompileErrors && (bool)Field(window, "_lastCompilePreviewPublished")!)
                return File.ReadAllBytes(pdf);
            throw new Exception($"Missing PDF for {entry}: {((TextBlock)window.FindName("StatusText")).Text}\n{((TextBox)window.FindName("LogText")).Text}");
        }
        typeof(MainWindow).GetField("_settings", BindingFlags.NonPublic | BindingFlags.Instance)!.SetValue(window,
            new AppSettings { Engine = TexEngine.PdfLaTeX, EnginePath = Path.Combine(root, ".tools", "test-tex", "TinyTeX", "bin", "windows", "pdflatex.exe"), LivePreview = false, FollowMode = PreviewFollowMode.None });
        await CallAsync(window, "OpenAsync", a);
        await CallAsync(window, "BuildAsync");
        var first = await CompiledPdf(a);
        var firstView = (PdfPreview)window.FindName("Preview");
        await CallAsync(window, "OpenProjectEntryAsync", b, true, false, true);
        var second = await CompiledPdf(b);
        var secondView = (PdfPreview)window.FindName("Preview");
        if (first.SequenceEqual(second) || secondView.PageCount != 2) throw new Exception("Missing independent export fixtures");
        async Task Settle() => await window.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
        if (Environment.GetCommandLineArgs().Contains("--measure-export-menu"))
        {
            var menu = (MenuItem)window.FindName("FirstMenuItem");
            var samples = new List<object>();
            for (var i = 0; i < 9; i++)
            {
                var before = GC.GetAllocatedBytesForCurrentThread();
                var start = System.Diagnostics.Stopwatch.GetTimestamp();
                menu.IsSubmenuOpen = true;
                await Settle();
                var elapsed = System.Diagnostics.Stopwatch.GetElapsedTime(start).TotalMilliseconds;
                var bytes = GC.GetAllocatedBytesForCurrentThread() - before;
                var popup = (Popup)menu.Template.FindName("PART_Popup", menu);
                if (!popup.IsOpen) throw new Exception("Expected visible File menu");
                var controls = Descendants<Control>(popup.Child).Count(c => c.IsVisible);
                if (i >= 2) samples.Add(new { elapsed, bytes, controls });
                menu.IsSubmenuOpen = false;
                await Settle();
            }
            File.WriteAllText(Path.Combine(output, "samples.json"), System.Text.Json.JsonSerializer.Serialize(samples));
            await CloseAndObserveAsync(window, "Export menu measurement");
            return;
        }
        async Task<MenuItem[]> Entries(string name)
        {
            var file = (MenuItem)window.FindName("FirstMenuItem");
            var export = (MenuItem)window.FindName("ExportPdfMenu");
            await Settle();
            file.IsSubmenuOpen = true;
            await Settle();
            if (!export.IsEnabled || !export.HasItems) throw new Exception("File menu did not expose PDF exports");
            if (file.IsSubmenuOpen)
            {
                export.IsSubmenuOpen = true;
                await Settle();
                if (!export.IsSubmenuOpen || export.Items.OfType<MenuItem>().Any(i => i.Visibility != Visibility.Visible))
                    throw new Exception("Wide PDF menu did not open with source items");
                var popup = (Popup)export.Template.FindName("PART_Popup", export);
                CaptureOutline((FrameworkElement)popup.Child, Path.Combine(output, name + "-wide.png"));
                export.IsSubmenuOpen = false;
                file.IsSubmenuOpen = false;
            }
            var width = window.Width;
            window.Width = 560;
            await Settle();
            Invoke(window, "ShowMainMenu", file);
            Invoke(window, "OpenTitleSubmenu", file);
            var panel = (CompactMenuPanel)Field(window, "_compactPanel")!;
            await Settle();
            var open = Descendants<Button>(panel).Single(button => button.Tag == export);
            open.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            await Settle();
            if (panel.CurrentMenu != export) throw new Exception("Export submenu did not open");
            CaptureOutline(panel, Path.Combine(output, name + ".png"));
            Invoke(window, "HideMainMenu", false);
            window.Width = width;
            await Settle();
            return export.Items.Cast<MenuItem>().ToArray();
        }
        void Save(MenuItem item, string source, byte[] expected, string name, bool previous = false)
        {
            var target = Path.Combine(output, name + ".pdf");
            var shown = false;
            window.ShowPdfSaveDialog = (dialog, _) =>
            {
                if (!dialog.Title.Contains(source) || dialog.FileName != Path.ChangeExtension(source, ".pdf") ||
                    dialog.Title.Contains("上次成功版本") != previous) throw new Exception("Wrong source or version in save dialog: " + dialog.Title);
                dialog.FileName = target; shown = true; return true;
            };
            item.RaiseEvent(new RoutedEventArgs(MenuItem.ClickEvent));
            if (!shown || !File.ReadAllBytes(target).SequenceEqual(expected)) throw new Exception("Wrong exported PDF: " + name);
        }
        async Task<MenuItem> Context(PdfPreview view, string name)
        {
            var menu = view.ContextMenu;
            menu.PlacementTarget = view; menu.IsOpen = true; menu.UpdateLayout();
            CaptureOutline(menu, Path.Combine(output, name + ".png"));
            var item = menu.Items.OfType<MenuItem>().Single(m => m.Header.ToString()!.StartsWith("导出 PDF"));
            menu.IsOpen = false; await Settle(); return item;
        }
        var both = await Entries("both");
        if (both.Length != 2 || both.Any(m => !m.IsEnabled)) throw new Exception("A chapter was listed or an entry was lost");
        Save(both.Single(m => Equals(m.Header, "main.tex…")), "main.tex", first, "file");
        Save(await Context(secondView, "body"), "paper.tex", second, "body");
        var strip = (EditorTabStrip)window.FindName("RightFileTabs");
        var title = Descendants<Border>(strip).Single(x => Equals(x.Tag, TabWorkspace.PreviewKey));
        Invoke(strip, "ShowTabMenu", title, TabWorkspace.PreviewKey); title.ContextMenu.UpdateLayout();
        CaptureOutline(title.ContextMenu, Path.Combine(output, "tab.png"));
        var tabItem = title.ContextMenu.Items.OfType<MenuItem>().Single(m => Equals(m.Header, "导出 PDF…"));
        title.ContextMenu.IsOpen = false; await Settle();
        Save(tabItem, "main.tex", first, "tab");
        if (!ReferenceEquals(window.FindName("Preview"), secondView)) throw new Exception("Export switched active PDF");
        Invoke(window, "ActivateFile", b);
        ((LatexEditor)window.FindName("LeftEditor")).Text = broken;
        await CallAsync(window, "BuildAsync");
        if (!window.HasCompileErrors) throw new Exception("Expected failed recompilation");
        Save(await Context(secondView, "previous-body"), "paper.tex", second, "previous-body", true);
        await CallAsync(window, "OpenProjectEntryAsync", c, true, false, true);
        if (!window.HasCompileErrors) throw new Exception("Expected failed first build");
        var mixed = await Entries("mixed");
        if (mixed.Length != 3 || mixed.Single(m => m.Header.ToString()!.StartsWith(@"appendix\main.tex")).IsEnabled)
            throw new Exception("Failed entry without output should be disabled");
        Save(mixed.Single(m => Equals(m.Header, "paper.tex（上次成功版本）…")), "paper.tex", second, "previous", true);
        Save(await Context(firstView, "inactive"), "main.tex", first, "inactive");
        await CloseAndObserveAsync(window, "PDF export");
        Console.WriteLine("PASS: PDF export submenu, inactive tab and view, previous successful output, absent PDF and chapter exclusion");
    }
}
