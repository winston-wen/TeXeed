import Foundation

@MainActor enum AICompileReport {
    static func format(result: Compilation, target: Project, main: Project, current: Bool,
                       published: Bool, preview: String?) -> String {
        func relative(_ path: String) -> String {
            let root = AIProjectToolMailbox.canonicalPath(main.root)
            let path = AIProjectToolMailbox.canonicalPath(path)
            let prefix = root.hasSuffix("/") ? root : root + "/"
            return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
        }
        let entry = relative(target.mainPath)
        let defaultEntry = relative(main.mainPath)
        let summary: String
        if result.success && current && published {
            summary = "编译成功，入口：\(entry)，PDF 预览已更新。"
        } else if !current || result.success {
            summary = "编译结果已过期或未发布，入口：\(entry)，需要重新编译。"
        } else {
            summary = "编译失败，入口：\(entry)，请根据诊断继续修复。"
        }
        let scope = entry == defaultEntry
            ? "验证的是当前默认入口 \(defaultEntry)。"
            : "本次仅验证指定入口。当前默认入口仍为 \(defaultEntry)；此结果不能证明默认入口能够独立编译。"
        let previewNote = preview.map { "当前 PDF 预览：\(relative($0))；对应入口：\(entry)。" } ?? "当前尚无 PDF 预览。"
        let diagnostics = result.diagnostics.map { item in
            let source = item.path.isEmpty ? "主文件" : relative(item.path)
            return "\(item.isWarning ? "警告" : "错误") \(source):\(item.line) \(item.message)"
        }.joined(separator: "\n")
        let log = result.log.utf16.count > 16_000
            ? String(result.log.prefix(4_000)) + "\n[中间日志省略]\n" + String(result.log.suffix(12_000))
            : result.log
        return [summary, scope, previewNote, "引擎：\(result.engine)",
                "诊断范围：以下仅为本次编译输出；本工具未作修改前后对比，不能据此认定警告原有或与本次修改无关。",
                diagnostics, log].joined(separator: "\n")
    }
}
