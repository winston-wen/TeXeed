import Foundation
import JavaScriptCore

struct MarkdownFormula: Decodable {
    let id: String
    let source: String
    let display: Bool
    let number: String?
    let reference: String?
    let parenthesize: Bool
}

@MainActor enum MathRenderer {
    private static let assets = Bundle.main.resourceURL?.appendingPathComponent("katex", isDirectory: true)
    private static let markers = try! NSRegularExpression(pattern: #"<span data-texeed-formula="([A-Za-z0-9]+)"></span>"#)
    private static let context: JSContext? = {
        guard let entry = assets?.appendingPathComponent("katex.min.js"),
              let script = try? String(contentsOf: entry, encoding: .utf8), let context = JSContext() else { return nil }
        context.evaluateScript(script)
        return context.objectForKeyedSubscript("katex")?.isUndefined == false ? context : nil
    }()
    private static let cache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 512
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()

    static let css: String = {
        guard let assets,
              var stylesheet = try? String(contentsOf: assets.appendingPathComponent("katex.min.css"), encoding: .utf8)
        else { return "" }
        let fonts = assets.appendingPathComponent("fonts", isDirectory: true)
        for font in (try? FileManager.default.contentsOfDirectory(at: fonts, includingPropertiesForKeys: nil)) ?? [] {
            guard font.pathExtension == "woff2", let data = try? Data(contentsOf: font) else { continue }
            let name = font.lastPathComponent
            stylesheet = stylesheet.replacingOccurrences(of: "url(fonts/\(name))", with: "url(data:font/woff2;base64,\(data.base64EncodedString()))")
        }
        return stylesheet + """

        .texeed-math-display{display:grid;grid-template-columns:minmax(0,1fr) auto;align-items:center;column-gap:1em}
        .texeed-math-display>.katex-display{overflow-x:auto;overflow-y:hidden;margin:.65em 0;text-align:left}
        .texeed-math-display>.katex-display>.katex{text-align:left}
        .texeed-math-number,.texeed-math-reference{white-space:nowrap}
        """
    }()

    static func render(_ html: String, formulas: [MarkdownFormula]) -> String {
        guard !formulas.isEmpty else { return html }
        let byID = Dictionary(formulas.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let matches = markers.matches(in: html, range: NSRange(html.startIndex..., in: html))
        var result = ""
        var start = html.startIndex
        for match in matches {
            guard let range = Range(match.range, in: html), let id = Range(match.range(at: 1), in: html),
                  let formula = byID[String(html[id])] else { continue }
            result += html[start..<range.lowerBound]
            result += renderFormula(formula)
            start = range.upperBound
        }
        result += html[start...]
        return result
    }

    private static func renderFormula(_ formula: MarkdownFormula) -> String {
        if let label = formula.reference {
            let value = escaped(formula.number ?? label)
            let reference = formula.parenthesize ? "(\(value))" : value
            return "<span class=\"texeed-math-reference\">\(reference)</span>"
        }
        let key = "\(formula.display):\(formula.source)" as NSString
        let markup: String
        if let hit = cache.object(forKey: key) {
            markup = hit as String
        } else {
            let options: [String: Any] = [
                "displayMode": formula.display, "trust": false, "throwOnError": false,
                "strict": "ignore", "maxExpand": 1000, "maxSize": 25
            ]
            let value = context?.objectForKeyedSubscript("katex")?.invokeMethod("renderToString", withArguments: [formula.source, options])
            let fallback = "<code>\(escaped(formula.source))</code>"
            markup = value?.isString == true ? value?.toString() ?? fallback : fallback
            cache.setObject(markup as NSString, forKey: key, cost: markup.utf8.count)
        }
        guard formula.display else { return markup }
        let number = formula.number.map { "<span class=\"texeed-math-number\">(\(escaped($0)))</span>" } ?? ""
        return "<span class=\"texeed-math-display\">\(markup)\(number)</span>"
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
