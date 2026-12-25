using System.Text.RegularExpressions;
using System.Windows.Media;
using ICSharpCode.AvalonEdit.Highlighting;

namespace TeXeed.App.Controls;

internal sealed partial class MarkdownCodeEditor
{
    private sealed class CodeGrammar : IHighlightingDefinition
    {
        internal static readonly Lazy<CodeGrammar> Rust = new(() => new("Rust",
            "as async await break const continue crate dyn else enum extern fn for if impl in let loop match mod move mut pub ref return self static struct super trait type unsafe use where while yield",
            "Self bool char f32 f64 i8 i16 i32 i64 i128 isize str String u8 u16 u32 u64 u128 usize Vec Option Result"));
        internal static readonly Lazy<CodeGrammar> Go = new(() => new("Go",
            "break case chan const continue default defer else fallthrough for func go goto if import interface map package range return select struct switch type var",
            "any bool byte complex64 complex128 error float32 float64 int int8 int16 int32 int64 rune string uint uint8 uint16 uint32 uint64 uintptr"));
        internal static readonly Lazy<CodeGrammar> TypeScript = new(() => new("TypeScript",
            "abstract as async await break case catch class const continue declare default delete do else enum export extends finally for from function get if implements import in instanceof interface keyof let namespace new of private protected public readonly return satisfies set static super switch this throw try type typeof var while yield",
            "any bigint boolean never number object string symbol unknown void"));
        internal static readonly Lazy<CodeGrammar> Shell = new(() => new("Shell",
            "alias break case cd continue declare do done echo elif else esac eval exec exit export fi for function if in local printf read return set shift source then trap unset until while"));
        internal static readonly Lazy<CodeGrammar> Assembly = new(() => new("Assembly",
            "adc add and call cmp dec div idiv imul inc ja jae jb jbe je jg jge jl jle jmp jne jnz jz lea mov movsx movzx mul neg nop not or pop push ret rol ror sar sbb shl shr sub test xor"));

        public string Name { get; }
        public HighlightingRuleSet MainRuleSet { get; } = new();
        public HighlightingRuleSet? GetNamedRuleSet(string name) => string.IsNullOrEmpty(name) ? MainRuleSet : null;
        public IDictionary<string, string> Properties { get; } = new Dictionary<string, string>();
        private readonly Dictionary<string, HighlightingColor> _colors = new();
        public IEnumerable<HighlightingColor> NamedHighlightingColors => _colors.Values;
        public HighlightingColor? GetNamedColor(string name) => _colors.GetValueOrDefault(name);

        private HighlightingColor ColorFor(string name)
        {
            if (_colors.TryGetValue(name, out var color)) return color;
            // A nonempty foreground marks the token for the theme colorizer.
            color = new HighlightingColor { Name = name, Foreground = new SimpleHighlightingBrush(Colors.Black) };
            _colors.Add(name, color);
            return color;
        }

        private void Rule(string pattern, string name) => MainRuleSet.Rules.Add(new HighlightingRule
        {
            Regex = new Regex(pattern, RegexOptions.CultureInvariant), Color = ColorFor(name)
        });

        private void Span(string start, string end, string? name) => MainRuleSet.Spans.Add(new HighlightingSpan
        {
            StartExpression = new Regex(start, RegexOptions.CultureInvariant),
            EndExpression = new Regex(end, RegexOptions.CultureInvariant),
            SpanColor = name == null ? null : ColorFor(name)
        });

        private CodeGrammar(string name, string keywords, string? types = null)
        {
            Name = name;
            // DocumentHighlighter scans the header for multiline state even
            // when the renderer skips that line. Consume the whole marker.
            Span(@"^[ \t]*(?:\x60{3,}|~{3,})", "$", null);
            if (name == "Assembly")
            {
                Span(";", "$", "Comment");
                Rule(@"(?i)\b(?:[er]?[abcd]x|[abcd][lh]|[er]?(?:[ds]i|[sb]p)|r(?:[89]|1[0-5])[bwd]?|[xyz]mm\d+)\b", "Variable");
            }
            else if (name == "Shell")
            {
                Span(@"(?<!\S)#", "$", "Comment");
                Rule(@"\$(?:\{[^}\r\n]*\}|\w+|[?@*#$!])", "Variable");
            }
            else
            {
                Span("//", "$", "Comment");
                Span(@"/\*", @"\*/", "Comment");
                Rule(@"\b(?:true|false|null|nil|undefined)\b", "Bool");
                if (name == "Rust") Rule(@"\b[A-Za-z_]\w*(?=!\s*\()", "MethodCall");
            }
            if (name == "Rust")
            {
                Span("r#\"", "\"#", "String");
                Rule(@"'(?:\\.|[^'\\])'", "Character");
            }
            else Span("'", name == "Shell" ? "'" : @"(?<!\\)(?:\\\\)*'|$", "String");
            if (name is "Go" or "TypeScript") Span(@"\x60", name == "Go" ? @"\x60" : @"(?<!\\)(?:\\\\)*\x60", "String");
            Span("\"", @"(?<!\\)(?:\\\\)*""|$", "String");
            Rule((name == "Assembly" ? "(?i)" : "") + @"\b(?:" + keywords.Replace(' ', '|') + @")\b", "Keywords");
            if (types != null) Rule(@"\b(?:" + types.Replace(' ', '|') + @")\b", "TypeKeywords");
            Rule(@"\b(?:0[xX][a-fA-F0-9_]+|0[bB][01_]+|\d[\d_]*(?:\.\d[\d_]*)?)\b", "Number");
        }
    }
}
