using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using ICSharpCode.AvalonEdit.Editing;

namespace TeXeed.App.Controls;

internal static class EditorCompositionFont
{
    private const int StartComposition = 0x10D, Composition = 0x10F;
    private static readonly HwndSourceHook Hook = OnMessage;
    private static readonly DependencyProperty Installed = DependencyProperty.RegisterAttached(
        "Installed", typeof(bool), typeof(EditorCompositionFont), new PropertyMetadata(false));

    internal static void Register()
    {
        foreach (var type in new[] { typeof(TextArea), typeof(TextBoxBase), typeof(PasswordBox) })
            EventManager.RegisterClassHandler(type, Keyboard.PreviewGotKeyboardFocusEvent,
                new KeyboardFocusChangedEventHandler(Prepare), true);
    }

    // Install before AvalonEdit attaches its own focus hook. HwndSource invokes
    // hooks in reverse order, so the editor still places the composition window.
    private static void Prepare(object sender, KeyboardFocusChangedEventArgs args)
    {
        if (PresentationSource.FromVisual((Visual)sender) is not HwndSource source ||
            source.RootVisual is not { } root || (bool)root.GetValue(Installed)) return;
        source.AddHook(Hook);
        root.SetValue(Installed, true);
    }

    private static nint OnMessage(nint hwnd, int msg, nint wParam, nint lParam, ref bool handled)
    {
        if (msg is StartComposition or Composition &&
            Keyboard.FocusedElement is Control control and (TextArea or TextBoxBase or PasswordBox) &&
            PresentationSource.FromVisual(control) is HwndSource source && source.Handle == hwnd)
            Apply(hwnd, control);
        return 0;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    internal struct LogFont
    {
        public int Height, Width, Escapement, Orientation, Weight;
        public byte Italic, Underline, StrikeOut, CharsetId, OutPrecision, ClipPrecision, Quality, PitchAndFamily;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string Face;
    }

    internal static LogFont Resolve(Control control)
    {
        // LOGFONT accepts one GDI family, never a WPF fallback list. Negative
        // height specifies the em in physical pixels, excluding internal leading.
        var face = new Typeface(control.FontFamily, control.FontStyle, control.FontWeight, control.FontStretch);
        string? name = null;
        if (face.TryGetGlyphTypeface(out var glyph))
        {
            var names = glyph.Win32FamilyNames;
            if (!names.TryGetValue(System.Globalization.CultureInfo.GetCultureInfo("en-US"), out name))
                name = names.Values.FirstOrDefault();
        }
        name ??= control.FontFamily.Source.Split(',')[0].Trim();
        return new LogFont
        {
            Face = name, Weight = control.FontWeight.ToOpenTypeWeight(), CharsetId = 1,
            Italic = (byte)(control.FontStyle == FontStyles.Normal ? 0 : 1),
            Height = -(int)Math.Round(control.FontSize * VisualTreeHelper.GetDpi(control).DpiScaleY)
        };
    }

    private static bool Apply(nint hwnd, Control control)
    {
        var context = ImmGetContext(hwnd);
        if (context == 0) return false;
        try
        {
            var font = Resolve(control);
            return ImmSetCompositionFontW(context, ref font);
        }
        finally { ImmReleaseContext(hwnd, context); }
    }

    [DllImport("imm32.dll")] private static extern nint ImmGetContext(nint hwnd);
    [DllImport("imm32.dll")] private static extern bool ImmReleaseContext(nint hwnd, nint context);
    [DllImport("imm32.dll")] private static extern bool ImmSetCompositionFontW(nint context, ref LogFont font);
}
