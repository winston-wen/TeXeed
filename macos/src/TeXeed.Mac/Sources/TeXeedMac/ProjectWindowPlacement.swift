import AppKit

struct ProjectWindowPlacement: Equatable {
    let frame: NSRect?
    let maximized: Bool
    let fullscreen: Bool

    init(frame: NSRect?, maximized: Bool, fullscreen: Bool = false) {
        self.frame = frame
        self.maximized = maximized
        self.fullscreen = fullscreen
    }

    init?(record: [String: Any]) {
        guard record["version"] as? Int == 1 else { return nil }
        maximized = record["maximized"] as? Bool ?? false
        fullscreen = record["fullscreen"] as? Bool ?? false
        if let x = record["x"] as? Double, let y = record["y"] as? Double,
           let width = record["width"] as? Double, let height = record["height"] as? Double {
            frame = NSRect(x: x, y: y, width: width, height: height)
        } else {
            frame = nil
        }
    }

    var record: [String: Any] {
        var result: [String: Any] = ["version": 1, "maximized": maximized, "fullscreen": fullscreen]
        if let frame {
            result["x"] = Double(frame.origin.x)
            result["y"] = Double(frame.origin.y)
            result["width"] = Double(frame.size.width)
            result["height"] = Double(frame.size.height)
        }
        return result
    }

    func fittedFrame(screens: [NSRect], minimum: NSSize) -> NSRect? {
        guard let frame, let firstScreen = screens.first,
              frame.origin.x.isFinite, frame.origin.y.isFinite,
              (minimum.width...10000).contains(frame.size.width),
              (minimum.height...10000).contains(frame.size.height) else { return nil }
        let desktop = screens.dropFirst().reduce(firstScreen) { $0.union($1) }
        guard !desktop.intersection(frame).isNull else { return nil }
        let width = min(frame.width, max(minimum.width, desktop.width))
        let height = min(frame.height, max(minimum.height, desktop.height))
        let x = min(max(frame.minX, desktop.minX), max(desktop.minX, desktop.maxX - width))
        let y = min(max(frame.minY, desktop.minY), max(desktop.minY, desktop.maxY - height))
        return NSRect(x: x, y: y, width: width, height: height)
    }

    static func matches(_ first: NSRect, _ second: NSRect) -> Bool {
        abs(first.minX - second.minX) <= 0.1 && abs(first.minY - second.minY) <= 0.1
            && abs(first.width - second.width) <= 0.1 && abs(first.height - second.height) <= 0.1
    }
}
