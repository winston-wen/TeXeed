using System.Windows;
using System.Windows.Media;
using ICSharpCode.AvalonEdit;
using ICSharpCode.AvalonEdit.Document;
using ICSharpCode.AvalonEdit.Highlighting;
using ICSharpCode.AvalonEdit.Rendering;
using TeXeed.App.Services;

namespace TeXeed.App.Controls;

internal sealed partial class MarkdownCodeEditor
{
    private sealed class CodeTextEditor : TextEditor
    {
        internal CodeTextEditor() => TextArea.TextView.ElementGenerators.Insert(0, new EmojiGenerator());

        protected override IVisualLineTransformer CreateColorizer(IHighlightingDefinition definition)
            => new CodeColorizer(definition);
    }

    private sealed class CodeColorizer(IHighlightingDefinition definition) : HighlightingColorizer(definition)
    {
        protected override void ColorizeLine(DocumentLine line)
        {
            if (line.PreviousLine != null && line.NextLine != null) base.ColorizeLine(line);
        }

        protected override void ApplyColorToElement(VisualLineElement element, HighlightingColor color)
        {
            base.ApplyColorToElement(element, color);
            if (color.Foreground != null)
                element.TextRunProperties.SetForegroundBrush(CodePalette.Current.For(color.Name));
        }
    }

    // Build the frozen brushes on the UI thread. Grammar preparation can run
    // without a dispatcher and does not retain any editor or theme resources.
    private sealed class CodePalette
    {
        private static CodePalette? _current;
        private readonly ThemeDefinition _theme = ThemeManager.Current;
        internal static CodePalette Current => ReferenceEquals(_current?._theme, ThemeManager.Current)
            ? _current : _current = new CodePalette();

        private static SolidColorBrush Resource(string key) =>
            Application.Current?.TryFindResource(key) as SolidColorBrush ?? ThemeManager.Brush(key);

        private readonly Color _background = Resource("PanelBackground").Color;
        private readonly SolidColorBrush _plain = Resource("EditorForeground");
        private readonly SolidColorBrush _comment, _command, _number, _text, _field, _brace;

        private CodePalette()
        {
            _comment = Readable("SyntaxComment");
            _command = Readable("SyntaxCommand");
            _number = Readable("SyntaxNumber");
            _text = Readable("SyntaxMath");
            _field = Readable("SyntaxField");
            _brace = Readable("SyntaxBrace");
        }

        private SolidColorBrush Readable(string key)
        {
            static double Luminance(Color c) => .2126 * c.ScR + .7152 * c.ScG + .0722 * c.ScB + .05;
            var bg = Luminance(_background);
            double Ratio(Color c)
            {
                var fg = bg + (Luminance(c) - bg) * c.ScA;
                return Math.Max(fg / bg, bg / fg);
            }
            var brush = Resource(key);
            if (Ratio(brush.Color) >= 4.5) return brush;
            var target = _plain.Color;
            if (Ratio(target) < 4.5) target = bg > .23 ? Colors.Black : Colors.White;
            for (int i = 1; i <= 64; i++)
            {
                var c = brush.Color + (target - brush.Color) * (i / 64f);
                // Check the actual eight-bit color used for drawing.
                c = Color.FromArgb(c.A, c.R, c.G, c.B);
                if (Ratio(c) < 4.5) continue;
                var result = new SolidColorBrush(c);
                result.Freeze();
                return result;
            }
            return _plain;
        }

        internal SolidColorBrush For(string? name) => name switch
        {
            "Comment" or "DocComment" => _comment,
            "Char" or "Character" or "String" or "Regex" or "AttributeValue" or "CData" => _text,
            "Digits" or "Number" or "NumberLiteral" or "BooleanConstants" or "Bool" or "Null"
                or "JavaScriptLiterals" => _number,
            "Punctuation" or "Operators" => _brace,
            "FieldName" or "MethodName" or "MethodCall" or "AttributeName" or "Variable" or "TypeKeywords"
                or "ValueTypeKeywords" or "ReferenceTypeKeywords" or "JavaScriptGlobalFunctions" => _field,
            null => _plain,
            _ => _command
        };
    }
}
