import AppKit

@MainActor
private final class Target: NSObject {
    var lastCommand: NSMenuItem?
    var receivedAt: UInt64 = 0

    @objc func recordMenuAction(_ sender: NSMenuItem) {
        lastCommand = sender
        receivedAt = DispatchTime.now().uptimeNanoseconds
    }
}

@main @MainActor
private enum MenuDispatchProbe {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task {
            do {
                let observations = try measure(app)
                let data = try JSONSerialization.data(withJSONObject: observations, options: [.prettyPrinted, .sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch {
                fputs("\(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    private static func measure(_ app: NSApplication) throws -> [String: Any] {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let menuBar = NSMenu()
        let file = NSMenuItem(title: "文件", action: nil, keyEquivalent: "")
        let menu = NSMenu(title: "文件")
        file.submenu = menu
        menuBar.addItem(file)
        app.mainMenu = menuBar
        let target = Target()
        func add(_ title: String, _ key: String, _ flags: NSEvent.ModifierFlags) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: #selector(Target.recordMenuAction(_:)), keyEquivalent: key)
            item.target = target
            item.keyEquivalentModifierMask = flags
            menu.addItem(item)
            return item
        }
        _ = add("导出 PDF…", "", [])
        let preferred = add("打印与预览…", "p", .command)
        let alias = add("打印与预览…", "p", [.command, .shift])
        _ = add("关闭当前标签", "w", .command)
        func event(shifted: Bool) throws -> NSEvent {
            guard let quartz = CGEvent(keyboardEventSource: nil, virtualKey: 35, keyDown: true) else {
                throw CocoaError(.featureUnsupported)
            }
            quartz.flags = shifted ? [.maskCommand, .maskShift] : .maskCommand
            guard let key = NSEvent(cgEvent: quartz), key.charactersIgnoringModifiers == (shifted ? "P" : "p") else {
                throw CocoaError(.featureUnsupported)
            }
            return key
        }
        let ordinary = try event(shifted: false)
        let shifted = try event(shifted: true)
        let routes = [("commandP", ordinary, preferred), ("commandShiftP", shifted, alias)]

        func sample(hidden: Bool, reverseKeys: Bool) throws -> [String: Any] {
            alias.isAlternate = !hidden
            alias.isHidden = hidden
            alias.allowsKeyEquivalentWhenHidden = hidden
            menu.update()
            _ = menu.size
            var routesMeasured: [String: Any] = [:]
            for (name, key, expected) in (reverseKeys ? Array(routes.reversed()) : routes) {
                target.lastCommand = nil
                let began = DispatchTime.now().uptimeNanoseconds
                let handled = menuBar.performKeyEquivalent(with: key)
                let returned = DispatchTime.now().uptimeNanoseconds
                guard handled, target.lastCommand === expected else { throw CocoaError(.featureUnsupported) }
                routesMeasured[name] = [
                    "toActionMilliseconds": Double(target.receivedAt - began) / 1_000_000,
                    "dispatchMilliseconds": Double(returned - began) / 1_000_000
                ]
            }
            return routesMeasured
        }

        _ = try sample(hidden: false, reverseKeys: false)
        _ = try sample(hidden: true, reverseKeys: true)
        var pairs: [[String: Any]] = []
        for index in 0..<14 {
            let reverseKeys = index % 2 != 0
            let order = index % 4 < 2 ? [false, true] : [true, false]
            var pair: [String: Any] = ["firstKey": reverseKeys ? "commandShiftP" : "commandP",
                                       "firstVersion": order[0] ? "candidate" : "before"]
            for hidden in order {
                pair[hidden ? "candidate" : "before"] = try sample(hidden: hidden, reverseKeys: reverseKeys)
            }
            pairs.append(pair)
        }
        guard front == NSWorkspace.shared.frontmostApplication?.processIdentifier else { throw CocoaError(.featureUnsupported) }
        return ["scenario": "AppKit key equivalent to a trivial command without opening a window.",
                "warmupPairs": 1, "pairs": pairs, "ordinaryCharacters": [ordinary.characters, ordinary.charactersIgnoringModifiers].compactMap { $0 },
                "shiftedCharacters": [shifted.characters, shifted.charactersIgnoringModifiers].compactMap { $0 }]
    }
}
