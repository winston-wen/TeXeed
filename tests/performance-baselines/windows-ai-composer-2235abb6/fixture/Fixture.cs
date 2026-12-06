using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using TeXeed.App.AI;
using TeXeed.App.Controls;
using TeXeed.App.Services;

internal static class Fixture
{
    private static string output = "";
    private static Window window = null!;
    private static AiPanel panel = null!;
    private static TextBox composer = null!;
    private static readonly JsonSerializerOptions Json = new() { WriteIndented = true };
    private static readonly string[] Names = [
        "ChatRoot","ReadingArea","History","MessagesScroll","LiveContainer","LiveReplyStatus","ComposerBorder",
        "ComposerEditor","ComposerLines","Composer","SteerButton","QueueButton","ComposerResize","ComposerToolbar",
        "AddButton","PermissionPicker","EntriesButton","AttachmentsButton","ModelControls","ContextUsageText",
        "WorkspaceText","ModelPicker","EffortPicker","SendControls","SubmitButton","StopButton","AttachmentsPopup"];
    [DllImport("user32.dll")] private static extern nint GetForegroundWindow();
    [DllImport("user32.dll")] private static extern uint GetDpiForWindow(nint hwnd);
    [DllImport("user32.dll")] private static extern bool PrintWindow(nint hwnd, nint dc, uint flags);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(nint hwnd, out Edges edges);
    [StructLayout(LayoutKind.Sequential)] private struct Edges { internal int Left, Top, Right, Bottom; }

    [STAThread]
    public static void Main(string[] args)
    {
        output = Path.GetFullPath(args[0]);
        Directory.CreateDirectory(output);
        Environment.SetEnvironmentVariable("TEXEED_HOME", Path.Combine(output, "profile"));
        Directory.SetCurrentDirectory(AppContext.BaseDirectory);
        if (!Path.GetFullPath(AiStorage.Home).StartsWith(output + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException("Fixture profile isolation failed.");
        new AiCredentials { ApiKey = "fixture-not-real", UseApiKey = true }.Save();
        var app = new Application { ShutdownMode = ShutdownMode.OnMainWindowClose };
        app.Resources.MergedDictionaries.Add(new ResourceDictionary { Source = new Uri("/TeXeed;component/Theme.xaml", UriKind.Relative) });
        ThemeManager.Apply("ristretto");
        using var handler = new FixtureHandler();
        using var provider = new AiConnection(handler);
        using var content = new AiPanel(provider);
        panel = content;
        window = new Window { Title = "TeXeed Windows AI Fixture 0.6.20", Content = panel, Width = 860,
            Height = 820, Left = 35, Top = 40, WindowStartupLocation = WindowStartupLocation.Manual };
        composer = (TextBox)panel.FindName("Composer");
        var projectDir = Directory.CreateDirectory(Path.Combine(output, "project")).FullName;
        var project = Path.Combine(projectDir, "fixture.tex");
        File.WriteAllText(project, "\\documentclass{article}\n\\begin{document}\nFixture.\n\\end{document}\n");

        window.Loaded += async (_, _) =>
        {
            try
            {
                await Run(project, handler);
                ObserveInteractiveStates();
                File.WriteAllText(Path.Combine(output, "ready.txt"), Environment.ProcessId.ToString(CultureInfo.InvariantCulture));
            }
            catch (Exception ex)
            {
                File.WriteAllText(Path.Combine(output, "error.txt"), ex.ToString());
                app.Shutdown(1);
            }
        };
        app.Run(window);
    }

    private static async Task Run(string project, FixtureHandler handler)
    {
        await panel.SetProjectAsync(project);
        var settingsModels = (ComboBox)panel.Settings.FindName("Models");
        settingsModels.ItemsSource = new[] { new AiModel("gpt-5.5", "GPT-5.5"), new AiModel("gpt-5.4", "GPT-5.4") };
        settingsModels.SelectedIndex = 0;
        var answer = "# 混排标题 Heading 0\n\n普通正文 Plain 012，代码 " + ((char)96) + "let x = 0" + ((char)96) +
            "、文件 " + ((char)96) + "fixture.tex:2" + ((char)96) + "，和公式 $x_i^2 + y$ 后接文字。\n\n" +
            "- 列表第一项 List A\n- 列表第二项 List B\n\n" +
            string.Join("\n\n", Enumerable.Range(1,28).Select(i => $"正文 {i:00} 可用于核对外层滚动位置。 Window scroll row {i:00}."));
        ((AiNotebook)Field(panel, "_book")!).Turns.Add(new AiTurn("比较普通字、代码、文件链接和行内公式。", answer));
        typeof(AiPanel).GetMethod("RefreshTranscript", BindingFlags.Instance | BindingFlags.NonPublic)!.Invoke(panel, null);
        var reader = Get<ScrollViewer>("MessagesScroll");
        await Settle();
        reader.ScrollToTop();
        await Capture("01-empty-dark");
        composer.Focus();
        composer.Text = "Ag0 第一行\nAg0 第二行\nAg0 第三行";
        composer.CaretIndex = 0;
        await Capture("02-three-lines-dark");
        composer.Text = string.Join("\n", Enumerable.Range(1, 12).Select(i => $"{i:00} Ag0 用来检查滚动"));
        composer.CaretIndex = 0;
        composer.ScrollToHome();
        await Capture("03-overflow-top-dark");
        composer.ScrollToEnd();
        await Capture("04-overflow-bottom-dark");
        reader.ScrollToVerticalOffset(230);
        await Capture("05-reading-offset");
        reader.ScrollToTop();
        composer.Text = "Ag0 第一行\nAg0 第二行\nAg0 第三行";
        ThemeManager.Apply("github-light-default");
        await Capture("06-three-lines-light");
        ThemeManager.Apply("ristretto");
        composer.Text = "请开始运行夹具，输出等待状态。";
        var sending = panel.SubmitAsync();
        await handler.Entered.Task.WaitAsync(TimeSpan.FromSeconds(10));
        var buffer = (AiStreamBuffer)Field(panel, "_followUpBuffer")!;
        buffer.Add(new("fixture-text", "text", "实时输出 Ag0 与中文。"));
        buffer.Add(new("fixture-status", "status", "正在生成回复"));
        await Capture("07-processing-empty");
        composer.Text = "排队后续 Ag0";
        await Capture("08-processing-draft");
        handler.Release.TrySetResult();
        await sending.WaitAsync(TimeSpan.FromSeconds(10));
        reader.ScrollToTop();
        composer.Text = "供弹窗交互使用 Ag0";
        composer.Focus();
        await Capture("09-ready-for-popups");
    }

    private static void ObserveInteractiveStates()
    {
        var timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(180) };
        string? previous = null;
        int index = 0;
        timer.Tick += (_, _) =>
        {
            try
            {
                var mode = Focus();
                string next = JsonSerializer.Serialize(mode);
                if (next == previous) return;
                previous = next;
                Dump("popup-" + (++index).ToString("00", CultureInfo.InvariantCulture), false);
            }
            catch (Exception ex) { File.AppendAllText(Path.Combine(output, "popup-errors.txt"), ex + "\n"); }
        };
        timer.Start();
        window.Closed += (_, _) => timer.Stop();
    }

    private static T Get<T>(string name) where T : class => (T)panel.FindName(name);
    private static object? Field(object owner, string name) =>
        owner.GetType().GetField(name, BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic)?.GetValue(owner);

    private static async Task Settle()
    {
        window.UpdateLayout();
        await Task.Delay(275);
        foreach (var view in Descendants(panel).OfType<MarkdownView>().Where(view => view.IsVisible).ToArray())
            await view.RenderTask.WaitAsync(TimeSpan.FromSeconds(12));
        await window.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
        window.UpdateLayout();
    }

    private static async Task Capture(string name)
    {
        await Settle();
        Dump(name, true);
    }

    private static object Focus()
    {
        var handle = new WindowInteropHelper(window).Handle;
        var selectors = new[] { "PermissionPicker", "ModelPicker", "EffortPicker" }
            .Select(n => new { name = n, open = Get<ComboBox>(n).IsDropDownOpen }).ToArray();
        var focus = Keyboard.FocusedElement as DependencyObject;
        var focusElement = focus as FrameworkElement;
        var source = focusElement is Visual vis ? PresentationSource.FromVisual(vis) as HwndSource : null;
        var add = Get<Button>("AddButton");
        var at = Get<Popup>("AttachmentsPopup");
        return new { window.IsActive, foregroundIsWindow = handle == GetForegroundWindow(), inputFocusedType = focus?.GetType().Name,
            inputFocusedName = focusElement?.Name, inputFocusedText = Text(focus), inputFocusedInMainHwnd = source?.Handle == handle,
            logicalFocus = (FocusManager.GetFocusedElement(window) as FrameworkElement)?.Name,
            isMenuOpen = add.ContextMenu.IsOpen, isAttachmentOpen = at.IsOpen, selectors };
    }

    private static void Dump(string name, bool extensive)
    {
        var hwnd = new WindowInteropHelper(window).Handle;
        var dpi = VisualTreeHelper.GetDpi(panel);
        var known = Names.Select(n => Get<DependencyObject>(n)).OfType<FrameworkElement>().Select(f => Describe(f, panel)).ToArray();
        var activePopups = new List<object>();
        var menu = Get<Button>("AddButton").ContextMenu;
        if (menu.IsOpen) activePopups.Add(DescribePopup("add-menu", menu, name));
        var att = Get<Popup>("AttachmentsPopup");
        if (att.IsOpen && att.Child is FrameworkElement attachChild) activePopups.Add(DescribePopup("attachment-list", attachChild, name));
        foreach (var selector in new[] { "PermissionPicker", "ModelPicker", "EffortPicker" })
        {
            var combo = Get<ComboBox>(selector);
            if (combo.IsDropDownOpen && combo.Template.FindName("PART_Popup", combo) is Popup { Child: FrameworkElement child })
                activePopups.Add(DescribePopup(selector, child, name));
        }
        GetWindowRect(hwnd, out var edges);
        var data = new {
            build = Environment.OSVersion.Version.ToString(), isDark = ThemeManager.Current.IsDark, dpi = GetDpiForWindow(hwnd),
            scale = dpi.PixelsPerDip, screenPx = new[] { edges.Left, edges.Top, edges.Right, edges.Bottom },
            windowDip = Bounds(new Rect(window.RenderSize)), panelDip = Bounds(new Rect(panel.RenderSize)),
            panelInWindowDip = Bounds(panel.TransformToAncestor(window).TransformBounds(new Rect(panel.RenderSize))),
            focus = Focus(), named = known, popups = activePopups,
            readScroll = Scroll(Get<ScrollViewer>("MessagesScroll")), editorScroll = Descendants(composer).OfType<ScrollViewer>().Select(Scroll).ToArray(),
            editorLineRect = Enumerable.Range(0, composer.LineCount < 0 ? 0 : composer.LineCount)
                .Select(i => composer.GetRectFromCharacterIndex(composer.GetCharacterIndexFromLineIndex(i)))
                .Select(r => r.IsEmpty ? null : Bounds(r)).ToArray(),
            tree = extensive ? Tree(panel, panel) : null,
            editor = VisualInk(Get<FrameworkElement>("ComposerEditor"), panel),
            toolbar = VisualInk(Get<FrameworkElement>("ComposerToolbar"), panel),
            reading = extensive ? Descendants(panel).OfType<MarkdownView>().Where(v => v.IsVisible)
                .Select(v => new { v.Markdown, view = Describe(v,panel), glyphs = VisualInk(v,panel), blocks = v.Document.Blocks.Select(Doc).ToArray() }).ToArray() : null
        };
        File.WriteAllText(Path.Combine(output, name + ".json"), JsonSerializer.Serialize(data, Json));
        if (extensive) SaveVisual(panel, Path.Combine(output, name + "-client.png"));
        CaptureHwnd(hwnd, Path.Combine(output, name + "-window.png"));
    }

    private static object DescribePopup(string key, FrameworkElement child, string name)
    {
        var hwnd = (PresentationSource.FromVisual(child) as HwndSource)?.Handle ?? 0;
        if (hwnd != 0) CaptureHwnd(hwnd, Path.Combine(output, name + "-" + key + ".png"));
        else SaveVisual(child, Path.Combine(output, name + "-" + key + ".png"));
        return new { key, sameHwndAsMain = hwnd == new WindowInteropHelper(window).Handle, isForeground = hwnd != 0 && hwnd == GetForegroundWindow(),
            boundsDip = Bounds(new Rect(child.RenderSize)), screenOriginPx = Pt(child.PointToScreen(new Point(0,0))), tree = Tree(child, child), glyphs = VisualInk(child,child) };
    }

    private static object Doc(Block b) => new { type = b.GetType().Name, parent = b.Parent?.GetType().Name,
        margin = Thick(b.Margin), b.LineHeight, runs = b is Paragraph p ? p.Inlines.Select(Inline).ToArray() : null,
        listItems = b is System.Windows.Documents.List list ? list.ListItems.Select(i => i.Blocks.Select(Doc).ToArray()).ToArray() : null };
    private static object Inline(Inline i) => new {
        type = i.GetType().Name, i.FontSize, family = i.FontFamily.Source, text = i is Run r ? r.Text : null,
        child = i is InlineUIContainer u && u.Child is FrameworkElement f ? f.GetType().Name : null,
        childSize = i is InlineUIContainer c && c.Child is FrameworkElement e ? Bounds(new Rect(e.RenderSize)) : null,
        children = i is Span s ? s.Inlines.Select(Inline).ToArray() : null
    };

    private static object Scroll(ScrollViewer sv) => new {
        sv.Name, sv.VerticalOffset, sv.HorizontalOffset, sv.ScrollableHeight, sv.ExtentHeight, sv.ViewportHeight,
        scrollbarVisibility = sv.ComputedVerticalScrollBarVisibility.ToString(),
        bars = Descendants(sv).OfType<ScrollBar>().Take(4).Select(sb => new { sb.Name, sb.IsVisible, orientation = sb.Orientation.ToString(), sb.Value, sb.Maximum,
            layout = Describe(sb,panel), track = sb.Track is {} t ? Describe(t,panel) : null,
            thumb = sb.Track?.Thumb is {} th ? Describe(th,panel) : null }).ToArray()
    };

    private static object Tree(DependencyObject d, Visual root) => new { node = Describe(d,root),
        children = Children(d).Select(child => Tree(child, root)).ToArray() };
    private static object Describe(DependencyObject d, Visual root)
    {
        var f = d as FrameworkElement;
        var v = d as Visual;
        Rect r = Rect.Empty;
        if (f != null && v != null && (v == root || root.IsAncestorOf(v)))
            r = v == root ? new Rect(f.RenderSize) : v.TransformToAncestor(root).TransformBounds(new Rect(f.RenderSize));
        return new { type = d.GetType().Name, name = f?.Name, automationName = AutomationProperties.GetName(d), text = Text(d),
            parent = (v == null ? null : VisualTreeHelper.GetParent(v))?.GetType().Name,
            zIndex = d is UIElement u ? Panel.GetZIndex(u) : (int?)null,
            dip = r.IsEmpty ? null : Bounds(r), margin = f == null ? null : Thick(f.Margin),
            padding = f switch { Control c => Thick(c.Padding), Border b => Thick(b.Padding), TextBlock t => Thick(t.Padding), _ => null },
            visible = f?.IsVisible, visibility = f?.Visibility.ToString(), enabled = f?.IsEnabled, focusable = f?.Focusable,
            brush = f is Border border ? border.BorderBrush?.ToString() : null,
            border = f is Border bdr ? Thick(bdr.BorderThickness) : null, row = d is UIElement row ? Grid.GetRow(row) : (int?)null, col = d is UIElement col ? Grid.GetColumn(col) : (int?)null };
    }

    private static string? Text(DependencyObject? d) => d switch {
        TextBlock t => t.Text, TextBox b => b.Text, MenuItem m => m.Header?.ToString(),
        ComboBox c => c.SelectedItem?.ToString(), ComboBoxItem i => i.Content?.ToString(),
        Button b => b.Content as string, _ => null
    };

    private static object[] VisualInk(Visual owner, Visual root)
    {
        var list = new List<object>();
        foreach (var v in Descendants(owner).Prepend(owner).OfType<Visual>())
        {
            var group = VisualTreeHelper.GetDrawing(v);
            if (group == null) continue;
            var external = v == root ? Transform.Identity : v.TransformToAncestor(root);
            Walk(group, external, Array.Empty<Transform>(), v, list);
        }
        return list.ToArray();
    }
    private static void Walk(Drawing drawing, GeneralTransform external, Transform[] inner, Visual node, List<object> data)
    {
        if (drawing is DrawingGroup group)
        {
            var chain = group.Transform == null || group.Transform.Value.IsIdentity ? inner : inner.Prepend(group.Transform).ToArray();
            foreach (var child in group.Children) Walk(child, external, chain, node, data);
            return;
        }
        Point Map(Point p) { foreach (var t in inner) p = t.Transform(p); return external.Transform(p); }
        if (drawing is GlyphRunDrawing glyphDrawing)
        {
            var g = glyphDrawing.GlyphRun;
            var rect = g.BuildGeometry().Bounds;
            if (rect.IsEmpty) return;
            var family = string.Join("/", g.GlyphTypeface.FamilyNames.Values.Distinct());
            var face = string.Join("/", g.GlyphTypeface.FaceNames.Values.Distinct());
            data.Add(new { kind = "glyph", owner = node.GetType().Name, text = new string(g.Characters?.ToArray() ?? []),
                boundsDip = Bounds(new Rect(Map(rect.TopLeft), Map(rect.BottomRight))),
                baselineDip = Pt(Map(g.BaselineOrigin)), family, face, font = g.GlyphTypeface.FontUri?.ToString(),
                fontSize = g.FontRenderingEmSize, weight = g.GlyphTypeface.Weight.ToOpenTypeWeight(), brush = glyphDrawing.ForegroundBrush?.ToString() });
        }
        else if (drawing is GeometryDrawing or ImageDrawing && node is not ScrollViewer)
        {
            var rect = drawing.Bounds;
            if (rect.IsEmpty) return;
            data.Add(new { kind = drawing.GetType().Name, owner = node.GetType().Name,
                name = (node as FrameworkElement)?.Name, boundsDip = Bounds(new Rect(Map(rect.TopLeft), Map(rect.BottomRight))),
                brush = (drawing as GeometryDrawing)?.Brush?.ToString() });
        }
    }

    private static IEnumerable<DependencyObject> Children(DependencyObject d)
    {
        for (int i = 0; i < VisualTreeHelper.GetChildrenCount(d); i++) yield return VisualTreeHelper.GetChild(d,i);
    }
    private static IEnumerable<DependencyObject> Descendants(DependencyObject d)
    {
        foreach (var child in Children(d)) { yield return child; foreach (var x in Descendants(child)) yield return x; }
    }
    private static double[] Bounds(Rect r) => [r.X,r.Y,r.Width,r.Height];
    private static double[] Pt(Point p) => [p.X,p.Y];
    private static double[] Thick(Thickness t) => [t.Left,t.Top,t.Right,t.Bottom];

    private static void SaveVisual(FrameworkElement v, string file)
    {
        var dpi = VisualTreeHelper.GetDpi(v);
        var bitmap = new RenderTargetBitmap((int)Math.Ceiling(v.ActualWidth * dpi.DpiScaleX), (int)Math.Ceiling(v.ActualHeight * dpi.DpiScaleY),
            dpi.PixelsPerInchX, dpi.PixelsPerInchY, PixelFormats.Pbgra32);
        bitmap.Render(v);
        using var stream = File.Create(file);
        var encoder = new PngBitmapEncoder();
        encoder.Frames.Add(BitmapFrame.Create(bitmap));
        encoder.Save(stream);
    }
    private static void CaptureHwnd(nint hwnd, string file)
    {
        if (!GetWindowRect(hwnd, out var r) || r.Right <= r.Left || r.Bottom <= r.Top) return;
        using var image = new System.Drawing.Bitmap(r.Right - r.Left, r.Bottom - r.Top, System.Drawing.Imaging.PixelFormat.Format32bppRgb);
        using var gfx = System.Drawing.Graphics.FromImage(image);
        var dc = gfx.GetHdc();
        bool ok;
        try { ok = PrintWindow(hwnd,dc,2); }
        finally { gfx.ReleaseHdc(dc); }
        if (ok) image.Save(file, System.Drawing.Imaging.ImageFormat.Png);
    }

    private sealed class FixtureHandler : HttpMessageHandler
    {
        internal TaskCompletionSource Entered { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
        internal TaskCompletionSource Release { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken token)
        {
            if (!request.RequestUri!.AbsolutePath.EndsWith("/responses")) return new(HttpStatusCode.OK) { Content = new StringContent("{\"data\":[]}") };
            Entered.TrySetResult();
            await Release.Task.WaitAsync(token);
            return new(HttpStatusCode.OK) { Content = new StringContent("data: {\"type\":\"response.output_text.delta\",\"delta\":\"夹具答复完成 Ag0。\"}\n\ndata: {\"type\":\"response.completed\",\"response\":{\"output\":[]}}\n\n") };
        }
    }
}
