import AppKit

@MainActor final class AIComposerFooter: NSView {
    private let left: NSStackView
    private let right: NSStackView
    private var footerHeight: NSLayoutConstraint!
    private var rightTop: NSLayoutConstraint!
    private var statusWide: NSLayoutConstraint!
    private var statusCompact: NSLayoutConstraint!
    private var compact = false

    init(left actions: [NSView], status: NSTextField, right preferences: [NSView]) {
        left = NSStackView(views: actions)
        right = NSStackView(views: preferences)
        super.init(frame: .zero)
        for row in [left, right] {
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 7
        }
        for view in [left, status, right] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        footerHeight = heightAnchor.constraint(equalToConstant: 32)
        rightTop = right.topAnchor.constraint(equalTo: topAnchor, constant: 4)
        statusWide = status.trailingAnchor.constraint(equalTo: right.leadingAnchor, constant: -8)
        statusCompact = status.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9)
        NSLayoutConstraint.activate([
            footerHeight, rightTop, statusWide,
            left.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            left.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            left.heightAnchor.constraint(equalToConstant: 24),
            right.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            right.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 12),
            right.heightAnchor.constraint(equalToConstant: 24),
            status.leadingAnchor.constraint(equalTo: left.trailingAnchor, constant: 8),
            status.centerYAnchor.constraint(equalTo: left.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        refreshSize()
    }

    func refreshSize() {
        guard bounds.width > 0 else { return }
        let needed = max(420, idealWidth(left) + idealWidth(right) + 61)
        let next = bounds.width < needed
        guard next != compact else { return }
        compact = next
        if compact {
            statusWide.isActive = false
            statusCompact.isActive = true
        } else {
            statusCompact.isActive = false
            statusWide.isActive = true
        }
        rightTop.constant = compact ? 31 : 4
        footerHeight.constant = compact ? 59 : 32
    }

    private func idealWidth(_ row: NSStackView) -> CGFloat {
        let visible = row.arrangedSubviews.filter { !$0.isHidden }
        return visible.reduce(CGFloat(max(0, visible.count - 1)) * row.spacing) { width, child in
            width + max(0, min(190, child.intrinsicContentSize.width))
        }
    }
}
