import Foundation

@main enum PolicyProbe {
    static func main() {
        let mm = 25.4
        let diagonalAtFourThree = { (inches: Double, builtInApple: Bool) in
            WorkspaceDisplayPolicy.prefersCurrentGrid(widthMillimeters: inches * mm * 0.8,
                heightMillimeters: inches * mm * 0.6, builtInApple: builtInApple)
        }
        precondition(WorkspaceDisplayPolicy.prefersCurrentGrid(widthMillimeters: 301.235083, heightMillimeters: 195.624558,
                                                               builtInApple: true))
        precondition(diagonalAtFourThree(16.2, true))
        precondition(diagonalAtFourThree(16.0, false))
        precondition(!diagonalAtFourThree(16.1, false))
        precondition(!diagonalAtFourThree(24, false))
        precondition(!diagonalAtFourThree(17, true))
        precondition(!WorkspaceDisplayPolicy.prefersCurrentGrid(widthMillimeters: 0, heightMillimeters: 300, builtInApple: false))
        precondition(!WorkspaceDisplayPolicy.prefersCurrentGrid(widthMillimeters: 390, heightMillimeters: .nan, builtInApple: true))

        var fresh = WorkspaceTabLayout()
        fresh.reconcile(sources: ["main"], previews: ["pdf"], preferredSource: "main", preferredPreview: "pdf",
                        placingNewTabsIn: .left)
        precondition(fresh.left.tabs == ["main", "pdf"] && fresh.left.active == "main" && fresh.right.tabs.isEmpty)
        fresh.reconcile(sources: ["main", "child"], previews: ["pdf", "settings"], preferredSource: "child",
                        preferredPreview: "settings", placingNewTabsIn: fresh.focused)
        precondition(fresh.left.tabs == ["main", "pdf", "child", "settings"] && fresh.right.tabs.isEmpty)
        precondition(fresh.activate("pdf") == .left && fresh.left.active == "pdf")
        fresh.move("pdf", to: .right, index: nil)
        fresh.reconcile(sources: ["main", "child", "other"], previews: ["pdf", "settings", "history"], preferredSource: "other",
                        preferredPreview: "history", placingNewTabsIn: fresh.focused)
        precondition(fresh.left.tabs == ["main", "child", "settings"] && fresh.right.tabs == ["pdf", "other", "history"])
        precondition(fresh.activate("settings") == .left && fresh.left.active == "settings")

        var large = WorkspaceTabLayout()
        large.reconcile(sources: ["main", "child"], previews: ["pdf", "settings"], preferredSource: "child", preferredPreview: "pdf")
        precondition(large.left.tabs == ["main", "child"] && large.left.active == "child")
        precondition(large.right.tabs == ["pdf", "settings"] && large.right.active == "pdf")
        print("PASS physical screen boundaries, new tabs in active grid, existing owners, default large-screen groups")
    }
}
