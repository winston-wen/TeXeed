using System.Windows;
using System.Windows.Media;
using ICSharpCode.AvalonEdit;
using ICSharpCode.AvalonEdit.Editing;

namespace TeXeed.App.Controls;

internal class EditorLineNumbers(TextEditor editor) : LineNumberMargin
{
    internal static void Install(TextEditor editor)
    {
        var margins = editor.TextArea.LeftMargins;
        if (margins.OfType<LineNumberMargin>().FirstOrDefault() is not { } old || old is EditorLineNumbers) return;
        var numbers = new EditorLineNumbers(editor) { Margin = old.Margin };
        numbers.SetResourceReference(System.Windows.Controls.TextBlock.ForegroundProperty, "Subtle");
        margins[margins.IndexOf(old)] = numbers;
    }

    // The margin can be recreated when switching between Markdown modes.
    internal static void Refresh(object sender, DependencyPropertyChangedEventArgs e)
    {
        foreach (var margin in ((TextArea)sender).LeftMargins)
            if (margin is EditorLineNumbers numbers) numbers.InvalidateVisual();
    }

    protected void DrawGutter(DrawingContext dc)
    {
        if (!editor.TextArea.IsKeyboardFocused || editor.IsReadOnly) return;
        dc.DrawRectangle((Brush)FindResource("ChatQuestionBackground"), null,
            new Rect(0, 0, ActualWidth + 2, ActualHeight));
    }

    protected override void OnRender(DrawingContext dc)
    {
        DrawGutter(dc);
        base.OnRender(dc);
    }
}
