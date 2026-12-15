using System.Diagnostics;
using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using TeXeed.App;
using TeXeed.App.Controls;
using TeXeed.App.Services;
using TeXeed.Core;

internal static partial class Program
{
    private static async Task CheckTemporaryPdfColorsAsync(MainWindow window, string output, bool sample)
    {
        const string hint = "已反色，按 Ctrl+I 还原";
        static void Check(bool ok, string error)
        {
            if (!ok) throw new InvalidOperationException(error);
        }
        var host = (HwndSource)PresentationSource.FromVisual(window)!;
        Task Idle() => window.Dispatcher.InvokeAsync(() => window.UpdateLayout(), DispatcherPriority.ApplicationIdle).Task;
        // Deliver keyboard messages to the private desktop's own HWND, including a held key.
        var received = 0;
        window.AddHandler(Keyboard.PreviewKeyDownEvent, new KeyEventHandler((_, e) =>
        {
            if (e.Key == Key.I && Keyboard.Modifiers == ModifierKeys.Control) received++;
        }), true);
        async Task Press(bool repeat = false)
        {
            var previous = new byte[256];
            Check(GetKeyboardState(previous), "Cannot read the test thread's keyboard state");
            var before = received;
            try
            {
                var keys = new byte[256];
                keys[0x11] = keys[0xa2] = keys[0x49] = 128;
                Check(SetKeyboardState(keys) && PostMessage(host.Handle, 0x100, 0x49, 0x170001), "Ctrl+I down failed");
                await Idle();
                if (repeat)
                {
                    Check(PostMessage(host.Handle, 0x100, 0x49, 0x40170001), "Ctrl+I repeat failed");
                    await Idle();
                }
                keys[0x49] = 0;
                Check(SetKeyboardState(keys) && PostMessage(host.Handle, 0x101, 0x49, unchecked((int)0xc0170001)), "Ctrl+I up failed");
                await Idle();
            }
            finally { SetKeyboardState(previous); }
            Check(received - before == (repeat ? 2 : 1), "Ctrl+I did not reach the main window");
        }

        var folder = Directory.CreateDirectory(Path.Combine(output, "pdf-colors")).FullName;
        var main = Path.Combine(folder, "main.tex");
        var other = Path.Combine(folder, "paper.tex");
        var pdf = Path.ChangeExtension(main, ".pdf");
        var otherPdf = Path.ChangeExtension(other, ".pdf");
        File.WriteAllText(main, @"\documentclass{article}\begin{document}Main\end{document}");
        File.WriteAllText(other, @"\documentclass{article}\begin{document}Paper\end{document}");
        WritePrintPdf(pdf);
        WriteThemePdf(otherPdf);
        var key = TabWorkspace.PreviewKey;
        var otherKey = TabWorkspace.PreviewKeyFor(other);
        ProjectReadingStore.Save(main, new ProjectReadingState
        {
            MainEntries = [main, other], LeftTabs = [main, key], RightTabs = [otherKey],
            LeftActive = key, RightActive = otherKey, ActivePreviewEntry = other
        });
        await CallAsync(window, "OpenAsync", main);
        var a = (PdfPreview)window.FindName("InitialPreview");
        var b = (PdfPreview)window.FindName("Preview");
        Check(!ReferenceEquals(a, b) && a.IsVisible && b.IsVisible, "Expected side-by-side PDFs");
        var footer = (PdfPreviewFooter)window.FindName("PreviewStatusBar");
        var otherFooter = (PdfPreviewFooter)Field(Invoke(window, "EntryState", other)!, "Footer")!;
        var input = Descendants<TextBox>(footer).Single(t => t.Name == "PdfPageNumber");
        var settings = Path.Combine(output, "profile", "settings.json");
        var paths = new[] { pdf, otherPdf, settings };
        var before = paths.Select(File.ReadAllBytes).ToArray();
        var chrome = (footer.Background, ((Grid)a.Parent).Background, window.Background);
        var scroll = (ScrollViewer)Field(a, "_scroll")!;
        var otherScroll = (ScrollViewer)Field(b, "_scroll")!;
        static bool HasHint(PdfPreviewFooter status) =>
            Descendants<TextBlock>(status).Any(t => t.IsVisible && t.Text.Contains(hint, StringComparison.Ordinal));
        static string Pixel(BitmapSource bitmap, int x, int y)
        {
            var bytes = new byte[4];
            bitmap.CopyPixels(new Int32Rect(x, y, 1, 1), bytes, 4, 0);
            return Convert.ToHexString(bytes);
        }
        async Task CheckPages(PdfPreview view, bool dark)
        {
            await Idle();
            await WaitUntilAsync(() => !(bool)Field(view, "_rendering")! && !((DispatcherTimer)Field(view, "_renderTimer")!).IsEnabled,
                "PDF render did not settle");
            var images = Descendants<Image>(view).Where(i => i.IsVisible && i.ActualWidth > 0 && i.ActualHeight > 0).ToArray();
            Check(images.Length > 0 && images.All(i => i.Source is BitmapSource page &&
                Pixel(page, 2, 2) == (dark ? "25252CFF" : "FFFFFFFF")), "Incorrect paper color on one or more PDF pages");
        }
        a.SetCropOptions(false, false); b.SetCropOptions(false, false);
        a.SetZoom(.9);
        await Idle();
        Invoke(a, "GoToPage", 1);
        await CheckPages(a, true);
        await CheckPages(b, true);
        if (sample)
        {
            // On earlier builds the keystroke is a no-op. Measure the same raster changes separately.
            Check(otherScroll.Focus(), "Second PDF did not receive focus");
            await Idle();
            var rows = new List<object>();
            foreach (var keyboard in new[] { false, true })
            for (var pair = 0; pair <= 8; pair++)
            foreach (var dark in new[] { false, true })
            {
                var allocated = GC.GetTotalAllocatedBytes(true);
                var ui = GC.GetAllocatedBytesForCurrentThread();
                var start = Stopwatch.GetTimestamp();
                if (keyboard) await Press();
                else b.InvertColors = dark;
                await WaitForPreviewRenderedAsync(window);
                await Idle();
                var ms = Stopwatch.GetElapsedTime(start).TotalMilliseconds;
                var uiBytes = GC.GetAllocatedBytesForCurrentThread() - ui;
                var bytes = GC.GetTotalAllocatedBytes(true) - allocated;
                var paper = Pixel(Descendants<Image>(b).Select(i => i.Source).OfType<BitmapSource>().First(), 2, 2);
                var controls = Descendants<Control>(window).Count(c => c.IsVisible);
                if (pair > 0) rows.Add(new { keyboard, dark, pair, ms, uiBytes, bytes, controls, paper, hint = HasHint(otherFooter) });
            }
            File.WriteAllText(Path.Combine(output, "colors.json"), JsonSerializer.Serialize(rows));
            return;
        }
        var position = (a.VisiblePage, a.Zoom, scroll.HorizontalOffset, scroll.VerticalOffset, b.VisiblePage, b.Zoom, otherScroll.VerticalOffset);
        Check(scroll.Focus(), "Main PDF did not receive focus");
        await Press(repeat: true);
        await CheckPages(a, false);
        await CheckPages(b, true);
        Check(HasHint(footer) && !HasHint(otherFooter) && a.InvertColors && b.InvertColors, "Incorrect temporary color scope or hint");
        Check(position == (a.VisiblePage, a.Zoom, scroll.HorizontalOffset, scroll.VerticalOffset, b.VisiblePage, b.Zoom, otherScroll.VerticalOffset),
            "Ctrl+I moved a PDF or changed its zoom");
        Check(chrome == (footer.Background, ((Grid)a.Parent).Background, window.Background), "Ctrl+I changed the workspace colors");
        Check(Descendants<Image>(a).Any(i => i.Source is BitmapSource page &&
            Pixel(page, page.PixelWidth / 2, page.PixelHeight / 2) == "0000FFFF"), "The original red patch was not restored");
        Capture(window, Path.Combine(output, "temporary-original.png"));

        // Enter must be unmodified. The input thread can inherit a held Ctrl, in which
        // case the window would handle Ctrl+Enter as a compilation request.
        var previousKeys = new byte[256];
        Check(GetKeyboardState(previousKeys), "Cannot read keyboard state before page input");
        try
        {
            var keys = new byte[256];
            Check(SetKeyboardState(keys) && input.Focus(), "Page input did not receive focus");
            input.Text = "3";
            keys[0x0d] = 128;
            Check(SetKeyboardState(keys) && PostMessage(host.Handle, 0x100, 0x0d, 0x1c0001), "Enter down failed");
            await Idle();
            keys[0x0d] = 0;
            Check(SetKeyboardState(keys) && PostMessage(host.Handle, 0x101, 0x0d, unchecked((int)0xc01c0001)), "Enter up failed");
            await Idle();
        }
        finally { SetKeyboardState(previousKeys); }
        await CheckPages(a, false);
        Check(a.VisiblePage == 3 && input.Text == "3", $"Enter did not reach page 3 (visible={a.VisiblePage}, input={input.Text})");
        Check(HasHint(footer), "Changing pages lost the temporary palette hint");
        await Press();
        await CheckPages(a, true);
        Check(!HasHint(footer) && a.VisiblePage == 3, "The second Ctrl+I did not restore the same page");
        await CallAsync(window, "SelectWorkspaceTabAsync", TabSide.Left, main, false);
        await Idle();
        Check(((LatexEditor)window.FindName("LeftEditor")).IsKeyboardFocusWithin, "Expected source focus");
        await Press();
        await CheckPages(b, true);
        Check(!HasHint(otherFooter), "Source Ctrl+I affected a PDF");
        await CallAsync(window, "SelectWorkspaceTabAsync", TabSide.Left, key, true);
        await Idle();
        await Press();
        await CheckPages(a, false);
        Check(HasHint(footer), "The selected PDF tab title did not route Ctrl+I");
        Check(paths.Select((p, i) => File.ReadAllBytes(p).SequenceEqual(before[i])).All(same => same), "Ctrl+I changed the PDF or settings file");
        var separate = Path.Combine(output, "outside.md");
        File.WriteAllText(separate, "# Separate project");
        await CallAsync(window, "OpenAsync", separate);
        await CallAsync(window, "OpenAsync", main);
        await CheckPages(a, true);
        Check(!HasHint(footer) && a.InvertColors, "The temporary palette survived a project reopen");
        Capture(window, Path.Combine(output, "reopened-default.png"));
        // A light default must also be reversible, without writing a second preference.
        Invoke(window, "SelectTheme", "github-light-default", true);
        window.Width = 800;
        await Idle();
        await CheckPages(a, false);
        var lightSettings = File.ReadAllBytes(settings);
        Check(scroll.Focus(), "No focus on reopened PDF");
        await Press();
        await CheckPages(a, true);
        Check(HasHint(footer) && !a.InvertColors, "Temporary dark paper changed the light preference");
        Capture(window, Path.Combine(output, "light-narrow.png"));
        await Press();
        await CheckPages(a, false);
        Check(!HasHint(footer) && File.ReadAllBytes(settings).SequenceEqual(lightSettings), "Light preview did not restore cleanly");
        Console.WriteLine("PASS: Ctrl+I on two PDF previews, original colors, footer, focus, repeat, navigation and reopen");
    }
}
