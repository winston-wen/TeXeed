using System.Globalization;
using System.Text;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using ICSharpCode.AvalonEdit.Editing;

namespace TeXeed.App.Controls;

// Only opted-in editors see this handler. Paste, loading a draft and replaying undo
// do not go through the text composition pipeline.
internal static class CurrencyInput
{
    internal static bool Enabled { get; set; }

    internal static string ConvertTyped(string text)
    {
        if (!Enabled) return text;
        StringBuilder? result = null;
        var start = 0;
        for (var i = 0; i < text.Length; i++)
        {
            if (text[i] < 128 || CharUnicodeInfo.GetUnicodeCategory(text, i) != UnicodeCategory.CurrencySymbol) continue;
            if (text.Length == 1) return "$";
            result ??= new StringBuilder(text.Length);
            result.Append(text, start, i - start).Append('$');
            if (char.IsSurrogatePair(text, i)) i++;
            start = i + 1;
        }
        return result?.Append(text, start, text.Length - start).ToString() ?? text;
    }

    internal static void OnEntering(object sender, TextCompositionEventArgs e)
    {
        if (!Enabled || e.Handled || sender is not TextArea area) return;
        var text = ConvertTyped(e.Text);
        if (ReferenceEquals(text, e.Text)) return;
        // Use the normal AvalonEdit path for selections, multiple carets and Markdown blocks.
        e.Handled = true;
        area.PerformTextInput(text);
    }

    internal static void OnPreviewTextInput(object sender, TextCompositionEventArgs e)
    {
        if (!Enabled || e.Handled || sender is not TextBox { IsReadOnly: false } box) return;
        var text = ConvertTyped(e.Text);
        if (ReferenceEquals(text, e.Text)) return;
        ReplaceTyped(box, e, text);
    }

    internal static void ReplaceTyped(TextBox box, TextCompositionEventArgs e, string text)
    {
        e.Handled = true;
        using (box.DeclareChangeBlock())
        {
            // The IME result can replace a composition range different from the caret selection.
            if (e.TextComposition is FrameworkTextComposition { ResultOffset: >= 0, ResultLength: >= 0 } result)
                box.Select(result.ResultOffset, result.ResultLength);
            var start = box.SelectionStart;
            box.SelectedText = text;
            box.Select(start + text.Length, 0);
        }
    }
}
