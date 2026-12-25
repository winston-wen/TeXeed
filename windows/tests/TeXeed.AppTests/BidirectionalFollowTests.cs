using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Threading;
using TeXeed.App;
using TeXeed.App.Controls;
using TeXeed.Core;

internal static partial class Program
{
    private static async Task CheckBidirectionalFollowAsync(MainWindow window, string root, string output)
    {
        var fixture = Directory.CreateDirectory(Path.Combine(output, "bidirectional-project")).FullName;
        var main = Path.Combine(fixture, "main.tex");
        var other = Path.Combine(fixture, "other.tex");
        WriteEntry(main, "Main");
        WriteEntry(other, "Other");
        var settings = new AppSettings
        {
            LivePreview = false, FollowMode = PreviewFollowMode.Bidirectional, AutoCropPdf = false,
            Engine = TexEngine.Tectonic, EnginePath = Path.Combine(root, ".tools", "tectonic", "tectonic.exe"),
            SynctexPath = Path.Combine(fixture, "no-external-synctex.exe")
        };
        Environment.SetEnvironmentVariable("TECTONIC_CACHE_DIR", Path.Combine(root, ".tools", "tectonic", "cache"));
        window.GetType().GetField("_settings", System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic)!.SetValue(window, settings);
        await CallAsync(window, "OpenAsync", main);
        await CallAsync(window, "BuildAsync");
        Invoke(window, "ChangeFollowMode", PreviewFollowMode.Bidirectional);
        var editor = (LatexEditor)window.FindName("Editor");
        var preview = (PdfPreview)window.FindName("Preview");
        var pdf = (string?)Field(window, "_pdfPath") ?? throw new Exception("No compiled test PDF");
        var project = (TexProject)Field(window, "_previewProject")!;
        var sync = new SyncTexService();
        var tabs = (TabWorkspace)Field(window, "_workspaceTabs")!;
        var scroll = (ScrollViewer)Field(preview, "_scroll")!;
        var canvas = (Canvas)Field(preview, "_pages")!;
        var source = (HwndSource)PresentationSource.FromVisual(window)!;
        var baselineWrite = File.GetLastWriteTimeUtc(pdf);

        async Task Settle()
        {
            await window.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            window.UpdateLayout();
        }
        async Task<PdfLocation> Map(int line) =>
            await sync.ForwardViewportAsync(project, pdf, new SourceLocation(main, line), settings) ??
            throw new Exception("Missing fixture source line " + line);
        async Task<SourceLocation> Reverse(PdfLocation p) => await sync.InverseAsync(project, pdf, p, settings) ??
            throw new Exception("Missing inverse mapping for page " + p.Page);

        async Task Click(PdfLocation at, bool right)
        {
            await WaitForPreviewRenderedAsync(window);
            var layouts = ((System.Collections.IEnumerable)Field(preview, "_layouts")!).Cast<object>().ToArray();
            var layout = layouts[at.Page - 1];
            var page = (Point)Invoke(preview, "PageToDisplay", at.Page - 1, new Point(at.X, at.Y))!;
            var point = new Point(page.X + (double)PropertyOf(layout, "Left") + 1, page.Y + (double)PropertyOf(layout, "Top") + 1);
            var client = source.CompositionTarget.TransformToDevice.Transform(canvas.TranslatePoint(point, (UIElement)source.RootVisual));
            var keys = new byte[256];
            if (!GetKeyboardState(keys)) throw new Exception("Cannot read isolated keyboard state");
            try
            {
                SetCapture(source.Handle);
                if (!PostMessage(source.Handle, 0x0200, 0, CaptionPoint(client))) throw new Exception("Cannot move PDF test pointer");
                await Settle();
                var down = (byte[])keys.Clone();
                down[right ? 2 : 1] = 128;
                SetKeyboardState(down);
                if (!PostMessage(source.Handle, right ? 0x0204u : 0x0201u, right ? 2 : 1, CaptionPoint(client))) throw new Exception("Cannot press PDF test pointer");
                await Settle();
                SetKeyboardState(keys);
                if (!PostMessage(source.Handle, right ? 0x0205u : 0x0202u, 0, CaptionPoint(client))) throw new Exception("Cannot release PDF test pointer");
                await Settle();
            }
            finally
            {
                SetKeyboardState(keys);
                if (GetCapture() == source.Handle) ReleaseCapture();
            }
        }

        async Task InverseClick(int line, bool right)
        {
            var box = await Map(line);
            var point = box with { X = box.X + 10, Y = box.Y + box.Height / 2 };
            var expected = await Reverse(point);
            preview.ShowLocation(point, highlight: false, viewportFraction: .5);
            await Settle();
            var focus = Keyboard.FocusedElement;
            await Click(point, right);
            await WaitUntilAsync(() => editor.CurrentLocation == expected, $"PDF {(right ? "right" : "left")} click did not set {expected}");
            if (right)
            {
                if (preview.ContextMenu?.IsOpen != true) throw new Exception("Right click must still open the PDF menu");
                preview.ContextMenu.IsOpen = false;
            }
            else if (!ReferenceEquals(focus, Keyboard.FocusedElement))
                throw new Exception($"Automatic PDF click navigation changed keyboard focus from {focus?.GetType().Name} to {Keyboard.FocusedElement?.GetType().Name}");
            if (preview.VisiblePage != point.Page) throw new Exception("Source navigation pulled the PDF away from the clicked page");
        }

        editor.TextArea.Focus();
        await InverseClick(84, right: false);
        await InverseClick(119, right: true);
        var originalCaret = editor.CurrentLocation;
        var programOffset = editor.VerticalOffset;
        var page = await Map(162);
        preview.ShowLocation(page, highlight: false, viewportFraction: .5);
        await Task.Delay(250);
        if (editor.CurrentLocation != originalCaret || Math.Abs(editor.VerticalOffset - programOffset) > 1)
            throw new Exception("Programmatic PDF navigation fed back into the editor");
        var pointer = new Point(scroll.ViewportWidth / 2, scroll.ViewportHeight / 2);
        var screen = scroll.PointToScreen(pointer);
        var client = source.CompositionTarget.TransformToDevice.Transform(scroll.TranslatePoint(pointer, (UIElement)source.RootVisual));
        var offset = scroll.VerticalOffset;
        SetCapture(source.Handle);
        try
        {
            if (!PostMessage(source.Handle, 0x0200, 0, CaptionPoint(client))) throw new Exception("Cannot position PDF wheel");
            await Settle();
            if (!PostMessage(source.Handle, 0x020a, unchecked(-120 << 16), CaptionPoint(screen))) throw new Exception("Cannot post PDF wheel");
            await WaitUntilAsync(() => scroll.VerticalOffset > offset, "Native PDF wheel did not move the preview");
        }
        finally { if (GetCapture() == source.Handle) ReleaseCapture(); }
        await Settle();
        var sampled = preview.ViewportLocation ?? throw new Exception("Missing PDF viewport location");
        var expectedScroll = await Reverse(sampled);
        await WaitUntilAsync(() => editor.VisibleSourceRange is { } range && range.FirstLine <= expectedScroll.Line &&
            range.LastLine >= expectedScroll.Line, $"PDF scroll did not show {expectedScroll}");
        if (editor.CurrentLocation != originalCaret || preview.VisiblePage != sampled.Page)
            throw new Exception("PDF scroll moved the source caret or bounced back");
        Console.WriteLine($"PDF scroll on page {sampled.Page} revealed source line {expectedScroll.Line}; caret stayed on line {originalCaret?.Line}.");

        void SourceInput() => editor.RaiseEvent(new MouseWheelEventArgs(Mouse.PrimaryDevice, Environment.TickCount, -120)
            { RoutedEvent = UIElement.PreviewMouseWheelEvent });
        SourceInput();
        editor.CaretOffset = editor.Document.GetLineByNumber(20).Offset;
        await WaitUntilAsync(() => preview.VisiblePage == 1, "Source caret did not bring the PDF to page 1");
        SourceInput();
        editor.ScrollToVerticalOffset(100 * editor.TextArea.TextView.DefaultLineHeight);
        await Settle();
        var viewport = editor.ViewportFollowLocation ?? throw new Exception("Missing editor viewport location");
        var expectedPage = (await Map(viewport.Line)).Page;
        await WaitUntilAsync(() => preview.VisiblePage == expectedPage, "Source scroll did not follow the visible source page");
        if (editor.CurrentLocation?.Line != 20) throw new Exception("Source scrolling moved the caret");

        window.Width = 760;
        tabs.Move(TabWorkspace.PreviewKey, TabSide.Left);
        tabs.Select(TabSide.Left, main);
        Invoke(window, "RefreshWorkspaceViews");
        await Settle();
        SourceInput();
        editor.CaretOffset = editor.Document.GetLineByNumber(47).Offset;
        await WaitUntilAsync(() => ((System.Collections.IDictionary)Field(window, "_pendingFollowPreviews")!).Count == 1,
            "A hidden PDF did not receive its follow target");
        Invoke(window, "SelectWorkspaceTab", TabSide.Left, TabWorkspace.PreviewKey);
        await WaitUntilAsync(() => preview.IsVisible && preview.VisiblePage == 2, "Same-group PDF did not open at the pending page");
        Capture(window, Path.Combine(output, "bidirectional-same-group.png"));
        var sameGroupBox = await Map(53);
        var sameGroupPoint = sameGroupBox with { X = sameGroupBox.X + 10, Y = sameGroupBox.Y + sameGroupBox.Height / 2 };
        var sameGroupSource = await Reverse(sameGroupPoint);
        preview.ShowLocation(sameGroupPoint, highlight: false, viewportFraction: .5);
        await Settle();
        await Click(sameGroupPoint, right: false);
        await WaitUntilAsync(() => ((System.Collections.IDictionary)Field(window, "_pendingFollowSources")!).Count == 1,
            "Hidden source did not receive the PDF click");
        if (tabs.Active(TabSide.Left) != TabWorkspace.PreviewKey || editor.IsVisible) throw new Exception("Inverse follow switched the active tab");
        Invoke(window, "SelectWorkspaceTab", TabSide.Left, main);
        await WaitUntilAsync(() => editor.IsVisible && editor.CurrentLocation == sameGroupSource &&
            editor.VisibleSourceRange is { } range && range.FirstLine <= sameGroupSource.Line && range.LastLine >= sameGroupSource.Line,
            "Same-group source tab did not restore the clicked source location");
        SourceInput();
        editor.CaretOffset = editor.Document.GetLineByNumber(128).Offset;
        Invoke(window, "SelectWorkspaceTab", TabSide.Left, TabWorkspace.PreviewKey);
        await WaitUntilAsync(() => preview.IsVisible && preview.VisiblePage == 4, "Opening the preview immediately lost the pending source move");
        Invoke(window, "SelectWorkspaceTab", TabSide.Left, main);

        await CallAsync(window, "OpenProjectEntryAsync", other, false, false, true);
        var candidate = Invoke(window, "FollowTargetForSource", other);
        if (candidate is not null) throw new Exception("An uncompiled entry borrowed another entry's PDF");
        await CallAsync(window, "BuildAsync");
        candidate = Invoke(window, "FollowTargetForSource", other);
        if (candidate is null || !Equals(PropertyOf(candidate, "Entry"), other) || ReferenceEquals(PropertyOf(candidate, "View"), preview))
            throw new Exception("The second source did not acquire its own preview instance and mapping");
        var otherPreview = (PdfPreview)PropertyOf(candidate, "View");
        var otherPath = (string)PropertyOf(candidate, "Path");
        var otherProject = (TexProject)PropertyOf(candidate, "Project");
        var otherCaret = new SourceLocation(other, 167);
        var otherPage = await sync.ForwardViewportAsync(otherProject, otherPath, otherCaret, settings) ??
            throw new Exception("The second entry did not generate its own mapping");
        var mainPage = preview.VisiblePage;
        SourceInput();
        editor.CaretOffset = editor.Document.GetLineByNumber(otherCaret.Line).Offset;
        await WaitUntilAsync(() => otherPreview.VisiblePage == otherPage.Page, "Second-entry follow did not navigate its own PDF");
        if (preview.VisiblePage != mainPage) throw new Exception("Second-entry follow moved the first PDF");
        if (File.GetLastWriteTimeUtc(pdf) != baselineWrite) throw new Exception("Following or switching tabs recompiled the first PDF");
        Capture(window, Path.Combine(output, "bidirectional-two-entries.png"));
        Console.WriteLine("PASS: PDF left/right click, SyncTeX target line and page, viewport-only scroll, focus, both forward inputs, same-group restoration and independent compile entries.");
    }

    private static object PropertyOf(object value, string name) => value.GetType().GetProperty(name)!.GetValue(value)!;

    private static void WriteEntry(string path, string label)
    {
        var lines = new List<string> { @"\documentclass{article}", @"\pagestyle{empty}", @"\begin{document}" };
        for (var page = 1; page <= 6; page++)
        {
            if (page > 1) lines.Add(@"\newpage");
            for (var row = 1; row <= 40; row++) lines.Add($@"\noindent {label} page {page}, row {row:00}.\par");
        }
        lines.Add(@"\end{document}");
        File.WriteAllLines(path, lines);
    }
}
