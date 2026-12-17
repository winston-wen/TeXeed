import AppKit

/// Match the two editor palettes against the darker/lighter code panel.
struct MarkdownCodeInk {
    typealias Kind = SourceLanguage.Kind
    let colors: [Kind: NSColor]

    init(dark: Bool) {
        let editor = EditorPalette(dark: dark)
        func luminance(_ color: NSColor) -> CGFloat {
            let c = color.usingColorSpace(NSColorSpace(cgColorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!)!)!
            return 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent + 0.05
        }
        let bg = luminance(Palette(dark: dark).panel)
        let target = editor.foreground.usingColorSpace(NSColorSpace(cgColorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!)!)!
        func readable(_ color: NSColor) -> NSColor {
            let start = color.usingColorSpace(NSColorSpace(cgColorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!)!)!
            for step in 0...64 {
                let ratio = CGFloat(step) / 64
                let mixed = start.blended(withFraction: ratio, of: target)!.usingColorSpace(.sRGB)!
                func byte(_ component: CGFloat) -> CGFloat { (component * 255).rounded() / 255 }
                let ink = NSColor(srgbRed: byte(mixed.redComponent), green: byte(mixed.greenComponent),
                                  blue: byte(mixed.blueComponent), alpha: 1)
                let fg = luminance(ink)
                if max(fg / bg, bg / fg) >= 4.5 { return ink }
            }
            return editor.foreground
        }
        let kinds: [Kind] = [.command, .comment, .math, .brace, .number, .field]
        colors = Dictionary(uniqueKeysWithValues: kinds.map { ($0, readable(editor.color(for: $0))) })
    }

    static let light = Self(dark: false)
    static let dark = Self(dark: true)
}

/// Ranges are relative to the body. Moving an unchanged fence does not invalidate its tokens.
enum MarkdownCodeSyntax: String, Sendable {
    case c, cpp, cs, java, swift, kotlin, javascript, typescript, rust, go, python, shell, assembly, sql, json, css, html, yaml, tex, ruby, php

    init?(label: String?) {
        guard let label else { return nil }
        switch label.lowercased() {
        case "ts", "tsx": self = .typescript
        case "js", "jsx", "mjs": self = .javascript
        case "golang": self = .go
        case "rs": self = .rust
        case "sh", "bash", "zsh": self = .shell
        case "asm", "nasm": self = .assembly
        case "py", "python3": self = .python
        case "csharp", "c#": self = .cs
        case "c++", "h", "hpp", "cc", "cxx": self = .cpp
        case "kt": self = .kotlin
        case "xml", "htm", "xaml", "svg": self = .html
        case "yml": self = .yaml
        case "jsonc": self = .json
        case "less", "scss": self = .css
        case "latex": self = .tex
        case "rb": self = .ruby
        default: self.init(rawValue: label.lowercased())
        }
    }

    struct Run: Sendable {
        let range: NSRange
        let kind: SourceLanguage.Kind
    }

    private static let common = "break case catch class const continue default do else enum export extends false final finally for if import in interface let new private protected public return static struct switch this throw throws true try var void while async await as func function namespace using operator override virtual public sizeof typedef template typename include define yield defer guard mutating protocol extension init get set lambda abstract sealed internal readonly ref out foreach is when fun val object package implements throws instanceof synchronized from require"
    private static let primitives = "bool boolean byte char decimal double float int long short signed unsigned string String Int Double Float Bool Void auto dynamic real number any unknown object uint size_t"
    private var words: (String, String) {
        switch self {
        case .rust: return ("as async await break const continue crate dyn else enum extern fn for if impl in let loop match mod move mut pub ref return self static struct super trait type unsafe use where while yield", "Self bool char f32 f64 i8 i16 i32 i64 i128 isize str String u8 u16 u32 u64 u128 usize Vec Option Result")
        case .go: return ("break case chan const continue default defer else fallthrough for func go goto if import interface map package range return select struct switch type var", "any bool byte complex64 complex128 error float32 float64 int int8 int16 int32 int64 rune string uint uint8 uint16 uint32 uint64 uintptr")
        case .typescript: return ("abstract as async await break case catch class const continue declare default delete do else enum export extends finally for from function get if implements import in instanceof interface keyof let namespace new of private protected public readonly return satisfies set static super switch this throw try type typeof var while yield", "any bigint boolean never number object string symbol unknown void")
        case .shell: return ("alias break case cd continue declare do done echo elif else esac eval exec exit export fi for function if in local printf read return set shift source then trap unset until while", "")
        case .assembly: return ("adc add and call cmp dec div idiv imul inc ja jae jb jbe je jg jge jl jle jmp jne jnz jz lea mov movsx movzx mul neg nop not or pop push ret rol ror sar sbb shl shr sub test xor", "ax bx cx dx al bl cl dl ah bh ch dh eax ebx ecx edx esp ebp esi edi rax rbx rcx rdx rsp rbp rsi rdi r8 r9 r10 r11 r12 r13 r14 r15")
        case .python: return ("and as assert async await break class continue def del elif else except finally for from global if import in is lambda nonlocal not or pass raise return try while with yield print", "int str list dict tuple bool float set bytes range")
        case .sql: return ("select distinct from where insert into values update set delete drop create table index alter view order by group having limit top offset as and or not in like case when then else end on inner left right outer join union all is between primary key references grant with begin commit transaction rollback asc desc count sum avg max min", "int varchar char text date decimal integer boolean")
        case .ruby: return ("alias and begin break case class def do else elsif end ensure for if in module next not or raise rescue return then unless until when while yield puts require", "")
        case .json, .html, .tex, .yaml, .css: return ("", "")
        default: return (Self.common, Self.primitives)
        }
    }

    private static let literals: Set<String> = ["true", "false", "null", "nil", "undefined", "True", "False", "None", "nullptr"]

    func scan(_ text: String) -> [Run] {
        let source = text as NSString
        let n = source.length
        let (commands, fields) = words
        let keywords = Set(commands.split(separator: " "))
        let types = Set(fields.split(separator: " "))
        let slash = ![.python, .sql, .assembly, .shell, .ruby, .html, .yaml, .tex].contains(self)
        let hash = [.python, .ruby, .yaml, .shell, .php].contains(self)
        let backtick = [.javascript, .typescript, .go, .shell, .sql].contains(self)
        var result: [Run] = []
        func unit(_ i: Int) -> UInt16 { i < n ? source.character(at: i) : 0 }
        func digit(_ c: UInt16) -> Bool { c >= 48 && c <= 57 }
        func letter(_ c: UInt16) -> Bool { c == 95 || (65...90).contains(c) || (97...122).contains(c) }
        // Match the JavaScript literal contexts used when inserting a newline.
        func regexEnd(_ slash: Int) -> Int? {
            var before = slash
            while before > 0 && (unit(before - 1) == 32 || unit(before - 1) == 9) { before -= 1 }
            guard before == 0 || [10, 13, 61, 40, 44, 58, 91].contains(unit(before - 1)) else { return nil }
            var index = slash + 1, inClass = false
            while index < n {
                let ch = unit(index)
                if ch == 10 || ch == 13 { break }
                if ch == 92 { index += 1 }
                else if ch == 91 { inClass = true }
                else if ch == 93 { inClass = false }
                else if ch == 47 && !inClass { return index + 1 }
                index += 1
            }
            return nil
        }
        var i = 0
        while i < n {
            if Task.isCancelled { return [] }
            let start = i
            let c = unit(i), next = unit(i + 1)
            i += 1
            func emit(_ kind: SourceLanguage.Kind) {
                result.append(Run(range: NSRange(location: start, length: i - start), kind: kind))
            }
            if c <= 32 { continue }
            if (slash && c == 47 && next == 47) || (hash && c == 35 && (self != .shell || start == 0 || unit(start - 1) <= 32))
                || (self == .assembly && c == 59) || (self == .sql && c == 45 && next == 45)
                || (self == .tex && c == 37 && (start == 0 || unit(start - 1) != 92)) {
                while i < n && unit(i) != 10 && unit(i) != 13 { i += 1 }
                emit(.comment)
            } else if (slash || self == .sql) && c == 47 && next == 42 {
                i += 1
                while i < n && !(unit(i) == 42 && unit(i + 1) == 47) { i += 1 }
                i = min(n, i + 2)
                emit(.comment)
            } else if c == 47 && (self == .javascript || self == .typescript), let end = regexEnd(start) {
                i = end
                emit(.math)
            } else if self == .html && c == 60 && next == 33 && unit(i+1) == 45 && unit(i+2) == 45 {
                i += 3
                while i < n && !(unit(i) == 45 && unit(i+1) == 45 && unit(i+2) == 62) { i += 1 }
                i = min(n, i + 3)
                emit(.comment)
            } else if self == .rust && c == 114 && next == 35 && unit(i+1) == 34 {
                i += 2
                while i < n && !(unit(i) == 34 && unit(i+1) == 35) { i += 1 }
                i = min(n, i + 2)
                emit(.math)
            } else if c == 34 || (c == 39 && self != .rust) || (backtick && c == 96) {
                let triple = (self == .python || self == .swift) && next == c && unit(i+1) == c
                if triple { i += 2 }
                while i < n {
                    let ch = unit(i)
                    if !triple && c != 96 && (ch == 10 || ch == 13) { break }
                    i += 1
                    if ch == c && (!triple || (unit(i) == c && unit(i+1) == c)) {
                        if triple { i += 2 }
                        break
                    }
                    if ch == 92 && !(self == .go && c == 96) && !(self == .shell && c == 39) { i = min(n, i + 1) }
                }
                emit(.math)
            } else if digit(c) {
                while digit(unit(i)) || letter(unit(i)) || (unit(i) == 46 && digit(unit(i+1))) { i += 1 }
                emit(.number)
            } else if letter(c) || (c == 36 && (self == .shell || self == .php)) || (self == .tex && c == 92) {
                while letter(unit(i)) || digit(unit(i)) { i += 1 }
                let original = source.substring(with: NSRange(location: start, length: i - start))
                let word = self == .sql || self == .assembly ? original.lowercased() : original
                if Self.literals.contains(word) { emit(.number) }
                else if keywords.contains(word[...]) || c == 92 || (self == .html && start > 0 && unit(start-1) == 60) { emit(.command) }
                else if types.contains(word[...]) || c == 36 || unit(i) == 40 || (self == .rust && unit(i) == 33)
                    || ([.css, .yaml].contains(self) && unit(i) == 58) || (self == .html && unit(i) == 61) { emit(.field) }
            } else if [40, 41, 91, 93, 123, 125, 59, 58, 61, 43, 45, 42, 47, 60, 62].contains(c) { emit(.brace) }
        }
        return result
    }
}
