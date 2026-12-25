import AppKit
import Darwin
import PDFKit

@main @MainActor
private struct CropPerformanceProbe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ description: String) { errorDescription = description }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do {
                let fixture = URL(fileURLWithPath: CommandLine.arguments[1])
                try await run(fixture, compressed: CommandLine.arguments[2] == "compressed")
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
                exit(1)
            }
        }
        app.run()
    }

    static func run(_ file: URL, compressed: Bool) async throws {
        let size = NSSize(width: 520, height: 670)
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -2500, y: 50), size: size),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let preview = PDFPreview(frame: CGRect(origin: .zero, size: size))
        guard let host = window.contentView, let viewer = preview.subviews.compactMap({ $0 as? PDFView }).first
        else { throw Failure("Missing preview and host") }
        preview.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(preview)
        NSLayoutConstraint.activate([
            preview.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            preview.topAnchor.constraint(equalTo: host.topAnchor),
            preview.widthAnchor.constraint(equalToConstant: size.width),
            preview.heightAnchor.constraint(equalToConstant: size.height)
        ])
        window.orderFrontRegardless()
        window.setContentSize(size)
        host.layoutSubtreeIfNeeded()
        defer { window.close() }

        func crop(_ on: Bool) {
            #if CROP_COMPRESSION
            preview.applyAppearance(dark: false, invert: false, autoCrop: on, compress: compressed)
            #else
            preview.applyAppearance(dark: false, invert: false, autoCrop: on)
            #endif
        }
        func heap() -> Int {
            var result = malloc_statistics_t()
            malloc_zone_statistics(nil, &result)
            return Int(result.size_in_use)
        }
        func countControls(_ node: NSView) -> Int {
            guard !node.isHiddenOrHasHiddenAncestor, !node.visibleRect.isEmpty else { return 0 }
            return (node is NSControl ? 1 : 0) + node.subviews.map(countControls).reduce(0, +)
        }
        func milliseconds(_ duration: Duration) -> Double {
            let parts = duration.components
            return Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15
        }

        let targetHeight: CGFloat = compressed ? 74 : 274
        #if CROP_COMPRESSION
        let heightTolerance: CGFloat = 0.1
        #else
        // The historical edge detector sampled a lower-resolution raster.
        let heightTolerance: CGFloat = 2
        #endif
        var samples: [[String: Any]] = []
        func measure(_ name: String, height: CGFloat, action: () -> Void) async throws {
            let bytes = heap()
            let start = ContinuousClock.now
            action()
            let synchronous = milliseconds(start.duration(to: .now))
            let deadline = start.advanced(by: .seconds(5))
            while abs((viewer.document?.page(at: 19)?.bounds(for: viewer.displayBox).height ?? 0) - height) > heightTolerance,
                  ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(55))
            host.layoutSubtreeIfNeeded()
            func hasVisiblePaper() -> Bool {
                if name == "load" { return !viewer.visiblePages.isEmpty }
                return viewer.visiblePages.contains { viewer.document?.index(for: $0) == 19 }
            }
            while !hasVisiblePaper(), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            guard hasVisiblePaper() else { throw Failure("\(name): PDFKit did not mount the reading page") }
            guard let page = viewer.document?.page(at: 19),
                  let clip = viewer.documentView?.enclosingScrollView?.contentView else {
                throw Failure("\(name) failed to display page 20")
            }
            let box = page.bounds(for: viewer.displayBox)
            let viewport = viewer.convert(clip.bounds, from: clip)
            let reading = preview.readingState()
            guard abs(box.height - height) <= heightTolerance, abs(viewport.width - 520) < 0.1, abs(viewport.height - 640) < 0.1 else {
                throw Failure("\(name): unexpected box \(box) or viewport \(viewport)")
            }
            if name != "load" {
                guard let reading, reading.page == 20, abs((reading.y ?? 0) - 14) < 0.15 else {
                    throw Failure("\(name): reading position moved to \(String(describing: reading))")
                }
            }
            samples.append(["action": name, "syncMs": synchronous, "settledMs": milliseconds(start.duration(to: .now)),
                            "heapBytes": heap() - bytes, "visibleControls": countControls(preview),
                            "visiblePages": viewer.visiblePages.count, "paperHeight": box.height])
        }

        crop(true)
        try await measure("load", height: targetHeight) { preview.display(file) }
        preview.restoreReadingState(.init(page: 20, zoom: Double(viewer.scaleFactor), fitWidth: true, x: 100, y: 14))
        try await Task.sleep(for: .milliseconds(55))
        try await measure("off", height: 300) { crop(false) }
        try await measure("on-cached", height: targetHeight) { crop(true) }
        FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: samples, options: [.sortedKeys]) + Data([10]))
    }
}
