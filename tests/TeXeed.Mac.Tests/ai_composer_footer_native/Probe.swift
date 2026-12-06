import AppKit
import Darwin

@MainActor private final class FooterTestWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor private final class FooterFocusWindow: TeXeedWindow {
    var simulatedKey = false
    override var isKeyWindow: Bool { simulatedKey }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum FooterProbe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task {
            do {
                try await run()
                exit(0)
            } catch {
                fputs("\(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    static func run() async throws {
        let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let baseline = CommandLine.arguments.contains("--record-baseline")
        let capture = CommandLine.arguments.contains("--capture")
        let timing = CommandLine.arguments.contains("--timing-only")
        let openBytes = heap()
        let openStart = ProcessInfo.processInfo.systemUptime
        let window = FooterTestWindow(contentRect: CGRect(x: -3000, y: 50, width: 850, height: 510),
                                      styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let host = window.contentView!
        let view = AIWorkspaceView(frame: host.bounds)
        // A split pane has an independently decided width, unlike a window's intrinsic content size.
        host.addSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        let paneWidth = view.widthAnchor.constraint(equalToConstant: 850)
        NSLayoutConstraint.activate([paneWidth,
            view.heightAnchor.constraint(equalToConstant: 510),
            view.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            view.topAnchor.constraint(equalTo: host.topAnchor)])
        func resizePane(_ width: CGFloat) {
            paneWidth.constant = width
            host.layoutSubtreeIfNeeded()
        }
        window.alphaValue = 0
        window.orderBack(nil)
        let fixture = Data("""
          {"activeConversationId":"fixture","conversations":[{"id":"fixture","title":"标签 A","draft":"保留草稿 A-23","turns":[],"selectedModelId":"fixture-a","selectedReasoningEffort":"low","contextUsage":{"model":"fixture-a","display":"10.5%","description":"105 tokens, context 1000"},"permission":"askBeforeShell","references":[{"id":"ref1","title":"引文 A","text":"保留批注","selected":true,"protected":false,"selectionLocked":false,"sources":[],"pdfBlocks":[],"imageCount":0}],"attachments":[{"id":"att1","name":"记录.txt","kind":"reference","selected":true,"fileCount":1,"isFolder":false}],"children":[]}]}
          """.utf8)
        let notebook = try JSONDecoder().decode(AINotebook.self, from: fixture)
        let profile = AIProfile(id: "fixture", name: "本地双模型长连接名称用于核对底栏提示", baseUrl: "",
                                model: "fixture-a", reasoningEffort: "low", kind: "responses")
        let choices = try JSONDecoder().decode([AIModelChoice].self, from: Data("""
          [{"id":"fixture-a","name":"模型 A","reasoningEfforts":["low","high"],"effortChoices":[{"value":"low","name":"低"},{"value":"high","name":"高"}],"contextWindow":1000}]
          """.utf8))
        view.showComposerConnection(profile.name)
        view.showComposerCatalog(.init(profile: profile, models: choices))
        view.show(notebook)
        let footer = try require(descendants(view).compactMap { $0 as? AIComposerFooter }.first, "Missing native footer")
        let editor = try require(descendants(view).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "AI 对话输入" },
                                 "Missing composer")
        let items: [(id: String, label: String, value: String?)] = [
            ("add", "添加圈点与对话操作", nil), ("permission", "会话权限", "执行前询问"), ("usage", "上下文使用百分比", "10.5%"),
            ("connection", "当前工作区", profile.name), ("model", "AI 对话模型", "模型 A"), ("effort", "AI 推理强度", "低"),
            ("send", "发送", nil)
        ]
        func named(_ id: String) -> NSView? {
            descendants(view).first { $0.accessibilityIdentifier() == id && !$0.isHiddenOrHasHiddenAncestor }
        }
        func citeButton(_ prefix: String) throws -> NSButton {
            try require(descendants(view).compactMap { $0 as? NSButton }.first {
                !$0.isHiddenOrHasHiddenAncestor && $0.title.hasPrefix(prefix)
            }, "Missing \(prefix) button")
        }
        func arrange() {
            view.layoutSubtreeIfNeeded()
            footer.layoutSubtreeIfNeeded()
        }
        func locate(_ name: String) throws -> NSControl {
            try require(descendants(footer).compactMap { $0 as? NSControl }.first {
                $0.accessibilityLabel() == name && !$0.isHiddenOrHasHiddenAncestor
            }, "Missing or hidden \(name)")
        }

        view.focusComposer()
        let selected = NSRange(location: 2, length: 2)
        editor.setSelectedRange(selected)
        arrange()
        let openLayout = (ProcessInfo.processInfo.systemUptime - openStart) * 1000
        try await Task.sleep(for: .milliseconds(36))
        arrange()
        let openSettled = (ProcessInfo.processInfo.systemUptime - openStart) * 1000
        let openControls = descendants(footer).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
        func visibleCount(_ root: NSView) -> Double {
            Double(descendants(root).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count)
        }
        var measurements = ["open": ["layoutMs": openLayout, "settledMs": openSettled,
                                     "liveBytes": Double(heap() - openBytes), "controls": Double(openControls.count),
                                     "paneControls": visibleCount(view)]]
        var samples: [[String: Any]] = []
        for dark in timing ? [] : [true, false] {
            view.applyTheme(dark: dark)
            for width: CGFloat in [850, 380] {
                resizePane(width)
                arrange()
                arrange()
                let image = try snapshot(footer)
                let scale = CGFloat(image.pixelsWide) / footer.bounds.width
                var centers: [CGFloat: [CGFloat]] = [:]
                var controls: [[String: Any]] = []
                for (id, label, expectedValue) in items {
                    let control = try locate(label)
                    let frame = rasterFrame(control, in: footer)
                    let painted = try require(ink(in: frame, image: image, scale: scale), "No painted pixels for \(label) at \(width) \(frame) in \(footer.bounds), \(control.visibleRect): \(control.stringValue)")
                    let row = frame.midY
                    centers[row, default: []].append(painted.midY)
                    let value = (control as? NSTextField)?.stringValue ?? (control as? NSButton)?.title ?? ""
                    if let expectedValue {
                        try check(value == expectedValue, "\(label) displays \(value) instead of \(expectedValue)")
                    }
                    var sample: [String: Any] = ["name": id, "frame": dimensions(frame), "ink": dimensions(painted), "value": value]
                    if !baseline {
                        try check(footer.bounds.width >= frame.maxX && frame.minX >= 0 &&
                                  control.visibleRect.width >= control.bounds.width - 0.5, "\(label) escapes the footer")
                        if id == "connection" {
                            try check(control.font?.pointSize == 13 && control.toolTip == profile.name,
                                      "The connection label size or full tooltip differs")
                        } else if id == "add" || id == "send" {
                            try check(frame.size == CGSize(width: 24, height: 24), "\(label) hit target differs")
                            let glyph = id == "add" ? painted : try require(cutout(in: frame, image: image, scale: scale), "Missing send arrow")
                            let target = id == "add" ? 16.0 : 14.0
                            try check(abs(glyph.height - target) <= 0.5 && abs(glyph.midY - row) < 0.5,
                                      "\(label) glyph size or center differs: \(glyph)")
                            sample["glyph"] = dimensions(glyph)
                        }
                    }
                    controls.append(sample)
                }
                let spreads = centers.keys.sorted().compactMap { row in centers[row].flatMap { values in
                    (values.max() ?? 0) - (values.min() ?? 0)
                } }
                try check(spreads.count == (width == 850 ? 1 : 2), "Footer rows differ at \(width), actual panel \(view.bounds) footer \(footer.bounds), row centers \(centers.keys.sorted())")
                let add = rasterFrame(try locate("添加圈点与对话操作"), in: footer)
                let permission = rasterFrame(try locate("会话权限"), in: footer)
                let send = rasterFrame(try locate("发送"), in: footer)
                let model = rasterFrame(try locate("AI 对话模型"), in: footer)
                try check(add.midY == permission.midY && send.midY == model.midY &&
                          (width == 850 ? add.midY == send.midY : add.midY < send.midY),
                          "Permission and model controls did not move to the expected rows")
                if !baseline { try check(spreads.allSatisfy { $0 < 1 }, "The displayed ink axes diverged: \(spreads)") }
                try check(editor.string == notebook.conversations[0].draft && editor.selectedRange() == selected &&
                          window.firstResponder === editor, "Changing width or theme lost the draft, selection or focus")
                if capture, let png = image.representation(using: .png, properties: [:]) {
                    try png.write(to: directory.appendingPathComponent("\(dark ? "dark" : "light")-\(Int(width)).png"))
                }
                samples.append(["theme": dark ? "dark" : "light", "width": width, "spreads": spreads, "controls": controls])
            }
        }

        for (phase, width) in [("widen", 850.0), ("narrow", 380.0)] {
            let bytes = heap()
            let start = ProcessInfo.processInfo.systemUptime
            resizePane(width)
            arrange()
            let layout = (ProcessInfo.processInfo.systemUptime - start) * 1000
            try await Task.sleep(for: .milliseconds(36))
            arrange()
            let settled = (ProcessInfo.processInfo.systemUptime - start) * 1000
            let delta = heap() - bytes
            let visible = descendants(footer).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
            measurements[phase] = ["layoutMs": layout, "settledMs": settled, "liveBytes": Double(delta),
                                   "controls": Double(visible.count), "paneControls": visibleCount(view)]
        }
        var geometry: [[String: Any]] = []
        for width: CGFloat in timing ? [] : [850, 540, 380, 260] {
            resizePane(width)
            arrange(); arrange()
            let reference = try citeButton("引用")
            let attachment = try citeButton("附件")
            let guide = try require(named("TeXeed.AI.Steer"), "Missing guide")
            let queue = try require(named("TeXeed.AI.Enqueue"), "Missing queue")
            let lines = try require(named("TeXeed.AIComposerLineNumbers"), "Missing ruler")
            let editorBox = named("TeXeed.AI.ComposerEditor")
            let editorFrame = rasterFrame(editorBox ?? editor.enclosingScrollView!, in: view)
            let guideFrame = rasterFrame(guide, in: view)
            let queueFrame = rasterFrame(queue, in: view)
            let refFrame = rasterFrame(reference, in: view)
            let attachmentFrame = rasterFrame(attachment, in: view)
            let footerFrame = rasterFrame(footer, in: view)
            let rulerFrame = rasterFrame(lines, in: view)
            let modelFrame = rasterFrame(try locate("AI 对话模型"), in: view)
            let sendFrame = rasterFrame(try locate("发送"), in: view)
            let addFrame = rasterFrame(try locate("添加圈点与对话操作"), in: view)
            let panel = named("TeXeed.AI.ComposerPanel")
            if !baseline {
                try check(panel != nil && footer.isDescendant(of: panel!) && editor.isDescendant(of: panel!) &&
                          reference.isDescendant(of: footer) && attachment.isDescendant(of: footer) &&
                          refFrame.minY >= editorFrame.maxY && refFrame.minX < attachmentFrame.minX,
                          "References/attachments are not in the footer after the editor")
                try check(addFrame.minX == 32 && abs(guideFrame.maxX - (width - 26)) <= 0.25 &&
                          guideFrame.size == CGSize(width: 24, height: 24) &&
                          queueFrame.size == CGSize(width: 24, height: 24) &&
                          guideFrame.midX == queueFrame.midX && guideFrame.minY - editorFrame.minY == 8 &&
                          queueFrame.minY - guideFrame.maxY == 7 &&
                          abs(rulerFrame.minX - 21) <= 0.25 && rulerFrame.width == 33 &&
                          abs(footerFrame.maxY - view.bounds.height) <= 0.25,
                          "Composer shell axes do not match Windows source: add \(addFrame), editor \(editorFrame), guide \(guideFrame), queue \(queueFrame), rule \(rulerFrame), footer \(footerFrame)")
                if width < 420 {
                    try check(modelFrame.minY > refFrame.minY && modelFrame.midY == sendFrame.midY, "Narrow compact model/send did not move below references")
                } else {
                    try check(modelFrame.midY == refFrame.midY && modelFrame.midY == sendFrame.midY, "Normal compact threshold moved model unexpectedly at \(width)")
                }
                try check(abs(view.bounds.width - width) < 0.1 && abs(footerFrame.width - (width - 36)) < 0.1,
                          "Composer controls expanded the pane beyond requested width")
            }
            try check(reference.title == "引用 · 1" && attachment.title == "附件 · 1", "Lost reference or attachment count")
            geometry.append(["width": width, "editor": dimensions(editorFrame), "ruler": dimensions(rulerFrame),
                             "references": dimensions(refFrame), "attachments": dimensions(attachmentFrame),
                             "footer": dimensions(footerFrame), "guide": dimensions(guideFrame), "queue": dimensions(queueFrame),
                             "add": dimensions(addFrame), "send": dimensions(sendFrame), "model": dimensions(modelFrame),
                             "inFooter": reference.isDescendant(of: footer)])
        }
        if !timing {
            var referenceAnchor: NSView?
            var attachmentAnchor: NSView?
            view.onReferences = { referenceAnchor = $0 }
            view.onAttachments = { attachmentAnchor = $0 }
            let reference = try citeButton("引用")
            let attachment = try citeButton("附件")
            reference.performClick(nil)
            attachment.performClick(nil)
            try check(referenceAnchor === reference && attachmentAnchor === attachment, "Moved buttons lost their popover anchors")
            let footerBeforeNotice = rasterFrame(footer, in: view)
            view.showNotice("活动状态不应插入底部工具栏")
            arrange(); arrange()
            if !baseline {
                let notice = try require(named("TeXeed.AI.ComposerNotice"), "Nonempty notice row is missing")
                let panel = try require(named("TeXeed.AI.ComposerPanel"), "Composer panel is missing")
                try check(rasterFrame(notice, in: view).maxY <= rasterFrame(panel, in: view).minY &&
                          rasterFrame(footer, in: view) == footerBeforeNotice, "Notice changed footer geometry or overlaps the composer")
            }
            view.showNotice("")
            arrange()
            if !baseline { try check(named("TeXeed.AI.ComposerNotice") == nil, "Empty status row kept space") }
            try check(window.firstResponder === editor && editor.selectedRange() == selected, "Reference, attachment, or status UI lost editor focus/selection")
            var sent: String?
            view.onSend = { sent = $0 }
            try require(try locate("发送") as? NSButton, "Missing send button").performClick(nil)
            try check(sent == editor.string, "Send did not deliver the selected draft")
            var modelAnchor: NSView?
            view.onModel = { _, anchor in modelAnchor = anchor }
            let model = try require(try locate("AI 对话模型") as? NSButton, "Missing model button")
            model.performClick(nil)
            try check(modelAnchor === model, "Model menu lost its native anchor")
            var stopped = false
            view.onStop = { stopped = true }
            view.setActivity("正在生成", sending: true)
            arrange()
            let stop = try require(try locate("停止") as? NSButton, "Missing stop button")
            if !baseline {
                let image = try snapshot(footer)
                let scale = CGFloat(image.pixelsWide) / footer.bounds.width
                let frame = rasterFrame(stop, in: footer)
                let glyph = try require(cutout(in: frame, image: image, scale: scale), "Missing stop square")
                try check(frame.size == CGSize(width: 24, height: 24) && abs(glyph.height - 9) <= 0.5 &&
                          abs(glyph.midY - frame.midY) < 0.5, "Stop glyph or hit target differs")
            }
            stop.performClick(nil)
            try check(stopped && editor.string == notebook.conversations[0].draft, "Stopping changed the draft or missed the action")
            view.setActivity("", sending: false)
            var backed = try require(JSONSerialization.jsonObject(with: fixture) as? [String: Any], "Malformed fixture")
            var conversations = try require(backed["conversations"] as? [[String: Any]], "Missing fixture conversations")
            conversations[0]["followUps"] = ["paused": false, "canDispatch": true, "items": [
                ["id":"queued", "kind":"queue", "prompt":"下一条草稿", "state":"pending", "entryCount":0]
            ]]
            backed["conversations"] = conversations
            let queuedNotebook = try JSONDecoder().decode(AINotebook.self, from: JSONSerialization.data(withJSONObject: backed))
            view.show(queuedNotebook, replaceDraft: false)
            arrange(); arrange()
            let queuePanel = try require(named("TeXeed.AI.FollowUps"), "Missing pending queue panel")
            if !baseline {
                let editorBox = try require(named("TeXeed.AI.ComposerEditor"), "Missing editor box")
                let panel = try require(named("TeXeed.AI.ComposerPanel"), "Missing composer box")
                try check(queuePanel.isDescendant(of: panel) && rasterFrame(queuePanel, in: view).maxY <= rasterFrame(editorBox, in: view).minY,
                          "Queued message dock is not the first part of the shared composer")
            }
            try check(editor.string == notebook.conversations[0].draft && window.firstResponder === editor &&
                      editor.selectedRange() == selected, "Queued message panel lost the pending draft or selection")
            if !baseline { try checkFocusBoundary(notebook) }
        }
        let titleWidths = timing ? [] : try checkColdTitles(directory, baseline: baseline, capture: capture)
        try check(!NSApp.isActive, "The native probe activated itself")
        let output = try JSONSerialization.data(withJSONObject: ["samples": samples, "measurements": measurements, "geometry": geometry,
            "titleWidths": titleWidths,
            "foregroundUnchanged": NSWorkspace.shared.frontmostApplication?.processIdentifier == foreground], options: [.sortedKeys])
        FileHandle.standardOutput.write(output + Data([10]))
        window.close()
    }

    private static func checkColdTitles(_ directory: URL, baseline: Bool, capture: Bool) throws -> [[String: Any]] {
        let window = FooterTestWindow(contentRect: NSRect(x: -2800, y: 40, width: 850, height: 510),
                                      styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        defer { window.close() }
        let host = window.contentView!
        let view = AIWorkspaceView(frame: .zero)
        host.addSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        let paneWidth = view.widthAnchor.constraint(equalToConstant: 572)
        NSLayoutConstraint.activate([paneWidth, view.heightAnchor.constraint(equalToConstant: 510),
            view.topAnchor.constraint(equalTo: host.topAnchor), view.leadingAnchor.constraint(equalTo: host.leadingAnchor)])
        window.alphaValue = 0
        window.orderBack(nil)
        view.applyTheme(dark: true)
        host.layoutSubtreeIfNeeded()
        let fixture = Data("""
          {"activeConversationId":"cold","conversations":[{"id":"cold","title":"空会话","draft":"","turns":[],"selectedModelId":"gpt","selectedReasoningEffort":"high","contextUsage":{"model":"gpt","display":"21.1%","description":"fixture"},"permission":"fullAccess","references":[],"attachments":[],"children":[]}]}
          """.utf8)
        let models = try JSONDecoder().decode([AIModelChoice].self, from: Data("""
          [{"id":"gpt","name":"GPT-6.2-Astra","reasoningEfforts":["high"],"effortChoices":[{"value":"high","name":"高"}],"contextWindow":1000}]
          """.utf8))
        view.showComposerConnection("GPT")
        view.showComposerCatalog(.init(profile: AIProfile(id: "gpt", name: "GPT", baseUrl: "", model: "gpt",
            reasoningEffort: "high", kind: "responses"), models: models))
        view.show(try JSONDecoder().decode(AINotebook.self, from: fixture))
        let footer = try require(descendants(view).compactMap { $0 as? AIComposerFooter }.first, "Missing cold footer")
        var samples: [[String: Any]] = []
        func inspect(_ stage: String, count: Int, compact: Bool) throws {
            host.layoutSubtreeIfNeeded()
            let image = try snapshot(footer)
            let scale = CGFloat(image.pixelsWide) / footer.bounds.width
            let expected = ["完全访问", "引用 · \(count)", "附件 · \(count)", "GPT-6.2-Astra", "高"]
            let controls = try expected.map { title in
                try require(descendants(footer).compactMap { $0 as? NSButton }.first {
                    $0.title == title && !$0.isHiddenOrHasHiddenAncestor
                }, "Missing \(title) at \(stage)")
            }
            var info: [[String: Any]] = []
            for control in controls {
                let frame = rasterFrame(control, in: footer)
                let textWidth = (control.title as NSString).size(withAttributes: [.font: control.font!]).width
                let painted = ink(in: frame, image: image, scale: scale)
                // Render the same cell with ample room to compare the actual label ink, not just the AX value.
                let reference = NSButton(frame: NSRect(x: 0, y: 0, width: 220, height: control.bounds.height))
                reference.cell = control.cell?.copy() as? NSCell
                let referenceImage = try snapshot(reference)
                let full = ink(in: reference.bounds, image: referenceImage, scale: 4)
                if !baseline && (stage != "minimum-grid-260" || control === controls[0] || control === controls[1] || control === controls[2]) {
                    try check(frame.minX >= 0 && frame.maxX <= footer.bounds.width + 0.25 &&
                              frame.width >= textWidth && control.visibleRect.width >= frame.width - 0.25 &&
                              painted != nil && full != nil && abs(painted!.width - full!.width) <= 0.5,
                              "\(stage) clipped \(control.title): frame \(frame), text \(textWidth), ink \(String(describing: painted)), full \(String(describing: full))")
                }
                info.append(["title": control.title, "width": frame.width, "textWidth": textWidth,
                             "inkWidth": painted?.width ?? 0, "fullInkWidth": full?.width ?? 0])
            }
            let offset = rasterFrame(controls[3], in: footer).midY - rasterFrame(controls[2], in: footer).midY
            if !baseline { try check(offset == (compact ? 26 : 0), "Wrong row at \(stage): \(offset)") }
            if !baseline && stage == "minimum-grid-260" {
                try check(rasterFrame(controls[1], in: footer).midY - rasterFrame(controls[0], in: footer).midY == 26,
                          "Badges did not stay together on their overflow row")
            }
            samples.append(["stage": stage, "width": view.bounds.width, "rowOffset": offset, "controls": info])
            if capture && (stage == "cold-572" || stage == "same-width-128" || stage == "minimum-grid-260") {
                try image.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent(stage + ".png"))
            }
        }
        try inspect("cold-572", count: 0, compact: false)
        paneWidth.constant = 490
        try inspect("one-row-pressure-490", count: 0, compact: true)
        paneWidth.constant = 380
        try inspect("shrink-380", count: 0, compact: true)
        paneWidth.constant = 572
        try inspect("grow-572", count: 0, compact: false)
        var record = try require(JSONSerialization.jsonObject(with: fixture) as? [String: Any], "Missing cold fixture")
        var conversations = try require(record["conversations"] as? [[String: Any]], "Missing cold conversation")
        conversations[0]["references"] = (0..<128).map {
            ["id": "ref-\($0)", "title": "引文", "text": "", "selected": true, "protected": false,
             "selectionLocked": false, "sources": [], "pdfBlocks": [], "imageCount": 0] as [String: Any]
        }
        conversations[0]["attachments"] = (0..<128).map {
            ["id": "att-\($0)", "name": "记录.txt", "kind": "reference", "selected": true, "fileCount": 1, "isFolder": false] as [String: Any]
        }
        record["conversations"] = conversations
        view.show(try JSONDecoder().decode(AINotebook.self, from: JSONSerialization.data(withJSONObject: record)), replaceDraft: false)
        try inspect("same-width-128", count: 128, compact: false)
        paneWidth.constant = 520
        try inspect("one-row-pressure-520", count: 128, compact: true)
        paneWidth.constant = 380
        try inspect("shrink-128", count: 128, compact: true)
        paneWidth.constant = 260
        try inspect("minimum-grid-260", count: 128, compact: true)
        return samples
    }

    private static func checkFocusBoundary(_ notebook: AINotebook) throws {
        // Invoke the native window's key/responder callbacks without taking the user's foreground.
        let window = FooterFocusWindow(contentRect: CGRect(x: -2700, y: 40, width: 850, height: 510),
                                       styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let view = AIWorkspaceView(frame: window.contentView!.bounds)
        window.contentView = view
        window.alphaValue = 0
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        view.show(notebook)
        view.layoutSubtreeIfNeeded()
        let panel = try require(descendants(view).first { $0.accessibilityIdentifier() == "TeXeed.AI.ComposerPanel" },
                                "Missing composer panel in focus window")
        let divider = try require(panel.subviews.first { $0.frame.height == 1 }, "Missing focus divider")
        let editor = try require(descendants(panel).compactMap { $0 as? NSTextView }.first { $0 is AIComposer },
                                 "Missing native composer")
        let reader = try require(descendants(view).compactMap { $0 as? AIReadingTextView }.first,
                                 "Missing keyboard reader")
        let footerInput = NSTextField(frame: CGRect(x: 1, y: 1, width: 32, height: 20))
        panel.addSubview(footerInput)
        let start = divider.layer?.backgroundColor
        try check(window.makeFirstResponder(editor) && divider.layer?.backgroundColor == start,
                  "First responder in an inactive window colored the focus divider")
        window.simulatedKey = true
        window.becomeKey()
        let focused = divider.layer?.backgroundColor
        try check(focused != nil && focused != start, "Key activation did not highlight the composer")
        try check(window.makeFirstResponder(footerInput) && divider.layer?.backgroundColor == focused,
                  "Moving to another child turned off focus within its composer")
        try check(window.makeFirstResponder(reader) && divider.layer?.backgroundColor == start,
                  "Moving focus to reading did not clear the divider")
        try check(window.makeFirstResponder(editor) && divider.layer?.backgroundColor == focused,
                  "Re-entering the composer did not highlight the divider")
        window.simulatedKey = false
        window.resignKey()
        try check(divider.layer?.backgroundColor == start && editor.string == notebook.conversations[0].draft,
                  "Inactive window kept the focus border or changed its draft")
    }

    private static func snapshot(_ view: NSView) throws -> NSBitmapImageRep {
        let image = try require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * 4),
            pixelsHigh: Int(view.bounds.height * 4), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), "Could not render native pixels")
        image.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: image)
        return image
    }

    private static func rasterFrame(_ control: NSView, in footer: NSView) -> CGRect {
        let frame = footer.convert(control.bounds, from: control)
        return CGRect(x: frame.minX, y: footer.isFlipped ? frame.minY : footer.bounds.height - frame.maxY,
                      width: frame.width, height: frame.height)
    }

    private static func ink(in frame: CGRect, image: NSBitmapImageRep, scale: CGFloat) -> CGRect? {
        let background = image.colorAt(x: max(0, Int(ceil(frame.minX * scale))), y: max(0, Int(ceil(frame.minY * scale))))?
            .usingColorSpace(.deviceRGB)
        return pixels(in: frame, image: image, scale: scale) { _, color in
            guard let background else { return false }
            let alpha = abs(color.alphaComponent - background.alphaComponent)
            let red = abs(color.redComponent * color.alphaComponent - background.redComponent * background.alphaComponent)
            let green = abs(color.greenComponent * color.alphaComponent - background.greenComponent * background.alphaComponent)
            let blue = abs(color.blueComponent * color.alphaComponent - background.blueComponent * background.alphaComponent)
            return max(alpha, red, green, blue) > 0.10
        }
    }

    private static func cutout(in frame: CGRect, image: NSBitmapImageRep, scale: CGFloat) -> CGRect? {
        pixels(in: frame, image: image, scale: scale) { point, color in
            let distance = hypot(point.x - frame.midX, point.y - frame.midY)
            return distance < 10 && color.alphaComponent < 0.55
        }
    }

    private static func pixels(in frame: CGRect, image: NSBitmapImageRep, scale: CGFloat,
                               matching: (CGPoint, NSColor) -> Bool) -> CGRect? {
        let left = max(0, Int(ceil(frame.minX * scale)))
        let right = min(image.pixelsWide, Int(floor(frame.maxX * scale)))
        let top = max(0, Int(ceil(frame.minY * scale)))
        let bottom = min(image.pixelsHigh, Int(floor(frame.maxY * scale)))
        guard right > left, bottom > top else { return nil }
        var minX = right, minY = bottom, maxX = left, maxY = top
        for y in top..<bottom {
            for x in left..<right {
                let point = CGPoint(x: (CGFloat(x) + 0.5) / scale, y: (CGFloat(y) + 0.5) / scale)
                guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                      matching(point, color) else { continue }
                minX = min(minX, x)
                minY = min(minY, y)
                maxX = max(maxX, x + 1)
                maxY = max(maxY, y + 1)
            }
        }
        guard maxX > minX, maxY > minY else { return nil }
        return CGRect(x: CGFloat(minX) / scale, y: CGFloat(minY) / scale,
                      width: CGFloat(maxX - minX) / scale, height: CGFloat(maxY - minY) / scale)
    }

    private static func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

    private static func dimensions(_ frame: CGRect) -> [CGFloat] { [frame.minX, frame.minY, frame.width, frame.height] }

    private static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    private static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(errorDescription: message) }
    }

    private static func require<T>(_ item: T?, _ message: String) throws -> T {
        guard let item else { throw Failure(errorDescription: message) }
        return item
    }
}
