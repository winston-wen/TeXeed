import AppKit
import ImageIO

@main @MainActor enum GIFProbe {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do {
                let metrics = try await run()
                print(String(decoding: try JSONSerialization.data(withJSONObject: metrics), as: UTF8.self))
                exit(0)
            } catch { fputs("FAIL \(error)\n", stderr); exit(1) }
        }
        app.run()
    }

    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }
    static func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }

    static func run() async throws -> [String: Any] {
        let dir = URL(fileURLWithPath: CommandLine.arguments[1])
        let url = dir.appendingPathComponent("frames.GIF")
        let output = CGImageDestinationCreateWithURL(url as CFURL, "com.compuserve.gif" as CFString, 3, nil)!
        CGImageDestinationSetProperties(output, [kCGImagePropertyGIFDictionary:[kCGImagePropertyGIFLoopCount:0]] as CFDictionary)
        let canvas = CGContext(data: nil, width: 256, height: 128, bitsPerComponent: 8, bytesPerRow: 1024,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for color in [NSColor.red, .blue, .green] {
            canvas.setFillColor(color.cgColor)
            canvas.fill(CGRect(x: 0, y: 0, width: 256, height: 128))
            CGImageDestinationAddImage(output, canvas.makeImage()!,
                [kCGImagePropertyGIFDictionary:[kCGImagePropertyGIFDelayTime:0.12]] as CFDictionary)
        }
        precondition(CGImageDestinationFinalize(output))
        let window = TeXeedWindow(contentRect: NSRect(x: -2200, y: -1200, width: 620, height: 480),
                                  styleMask: [.titled], backing: .buffered, defer: false)
        window.alphaValue = 0
        let editor = SourceEditor(frame: window.contentLayoutRect)
        window.contentView = editor
        window.orderBack(nil)
        var metrics = [String: Any]()
        let original = "正文\n\n![动画](frames.GIF)\n\n图后正文。"
        for dark in [true,false] {
            let theme = dark ? "dark" : "light"
            editor.darkTheme = dark
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let before = heap()
            let start = DispatchTime.now().uptimeNanoseconds
            editor.openDocument(path: dir.appendingPathComponent(theme+".md").path, text: original)
            editor.focus()
            let body = window.firstResponder as! NSTextView
            body.setSelectedRange(NSRange(location: 0, length: 0))
            func capture() -> NSBitmapImageRep {
                window.layoutIfNeeded()
                let bitmap = editor.bitmapImageRepForCachingDisplay(in: editor.bounds)!
                editor.cacheDisplay(in: editor.bounds, to: bitmap)
                return bitmap
            }
            func channel(_ image: NSBitmapImageRep, _ y: Int) -> Int {
                let scale = CGFloat(image.pixelsWide)/editor.bounds.width
                let color = image.colorAt(x:Int(scale*90), y:Int(scale*CGFloat(y)))!.usingColorSpace(.sRGB)!
                if color.redComponent > 0.8 && color.blueComponent < 0.2 { return 0 }
                if color.blueComponent > 0.8 && color.greenComponent < 0.2 { return 1 }
                if color.greenComponent > 0.8 && color.redComponent < 0.2 { return 2 }
                return -1
            }
            for _ in 0..<150 {
                if channel(capture(), 130) >= 0 { break }
                try await Task.sleep(for: .milliseconds(15))
            }
            let first = capture()
            try first.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent(theme+".png"))
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds-start)/1e6
            let bytes = heap()-before
            let visible = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            precondition(channel(first,130) >= 0)
            func click(_ y: CGFloat, _ flags: NSEvent.ModifierFlags) {
                let point = editor.convert(NSPoint(x: 90, y: editor.isFlipped ? y : editor.bounds.height-y), to: nil)
                let event = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                body.mouseDown(with: event)
            }
            click(130, [])
            precondition(body.selectedRange() == (original as NSString).range(of: "动画"))
            var signatures = [Int]()
            for _ in 0..<20 {
                try await Task.sleep(for: .milliseconds(35))
                let current = channel(capture(),155)
                if current != signatures.last { signatures.append(current) }
            }
            metrics[theme] = ["firstMs":elapsed,"netHeap":bytes,"visible":visible,"frames":signatures]
            precondition(body.string == original)
            if CommandLine.arguments[2] == "baseline" { continue }
            precondition(signatures.count >= 4 && Set(signatures) == [0,1,2] && signatures[0] == signatures[3], "\(signatures)")
            try capture().representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent(theme+"-edit.png"))
            var observed = Set<Int>()
            var ticks = 0
            var initialWidth: CGFloat = 0, zoomed: CGFloat = 0
            let timer = Timer(timeInterval: 0.05, repeats: true) { tick in
                MainActor.assumeIsolated {
                    ticks += 1
                    if ticks > 20 { tick.invalidate(); NSApp.stopModal(); return }
                    guard let modal = NSApp.modalWindow, let root = modal.contentView,
                          let photo = views(root).compactMap({ $0 as? NSImageView }).first(where: { $0.image?.size.width == 256 }),
                          let rep = photo.image?.representations.first as? NSBitmapImageRep,
                          let color = rep.colorAt(x: 1, y: 1)?.usingColorSpace(.sRGB) else { return }
                    observed.insert(color.redComponent > 0.8 ? 0 : color.blueComponent > 0.8 ? 1 : 2)
                    if initialWidth == 0 {
                        initialWidth = photo.frame.width
                        modal.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                            windowNumber: modal.windowNumber, context: nil, characters: "+", charactersIgnoringModifiers: "+",
                            isARepeat: false, keyCode: 24)!)
                    } else { zoomed = photo.frame.width }
                }
            }
            RunLoop.main.add(timer, forMode: .modalPanel)
            click(155, .command)
            timer.invalidate()
            precondition(observed.count == 3 && zoomed > initialWidth, "\(observed) \(initialWidth) \(zoomed)")
            precondition(body.string == original)
        }
        #if GIF_PLAYER
        // Windows' partial-patch test has disposal=previous on the second frame.
        let hex = "47494638396102000100800000FF00000000FF21FF0B4E45545343415045322E300301010000" +
            "21F90404140000002C0000000002000100000202040A00" +
            "21F9040C140000002C01000000010001000002024C0100" +
            "21F90404140000002C00000000010001000002024C01003B"
        let partial = dir.appendingPathComponent("partial.gif")
        let raw = hex as NSString
        let data = Data(stride(from: 0, to: raw.length, by: 2).map { UInt8(raw.substring(with: NSRange(location: $0,length: 2)), radix:16)! })
        try data.write(to: partial)
        let playback = MarkdownGIF(url: partial)!
        var frames = [Int]()
        let start = ProcessInfo.processInfo.systemUptime
        var times = [Double]()
        for _ in 0..<90 {
            playback.display(in: editor, rect: editor.bounds)
            let rep = playback.image.representations.first as! NSBitmapImageRep
            let value = (rep.colorAt(x: 0,y: 0)!.blueComponent > 0.5 ? 2 : 0) + (rep.colorAt(x: 1,y: 0)!.blueComponent > 0.5 ? 1 : 0)
            if frames.last != value { frames.append(value); times.append(ProcessInfo.processInfo.systemUptime-start) }
            try await Task.sleep(for: .milliseconds(18))
        }
        precondition(frames == [0,1,2,0,1,2] && !playback.scheduled, "\(frames)")
        precondition(zip(times.dropFirst(),times).allSatisfy { $0-$1 > 0.15 && $0-$1 < 0.4 })
        let hidden = MarkdownGIF(url: url)!
        hidden.display(in: editor, rect: editor.bounds)
        editor.isHidden = true
        try await Task.sleep(for: .milliseconds(300))
        precondition(!hidden.scheduled && hidden.index == 0)
        editor.isHidden = false
        hidden.display(in: editor, rect: editor.bounds)
        editor.removeFromSuperview()
        try await Task.sleep(for: .milliseconds(300))
        precondition(!hidden.scheduled && hidden.index == 0)
        metrics["partialSeconds"] = times
        #endif
        return metrics
    }
}
