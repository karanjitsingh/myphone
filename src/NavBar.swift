import AppKit

// Back / Home / Recent Apps buttons shown under the phone window.
final class NavBar: NSView {
    static let height: CGFloat = 44
    static let gap: CGFloat = 6
    static let lights: CGFloat = 34 // room above the phone for the floating traffic lights; see window.m
    static let corner: CGFloat = 16 // matches the phone window
    private let onKey: (String) -> Void
    var onRightClick: (() -> Void)?
    override func rightMouseDown(with event: NSEvent) { onRightClick?() }
    private let keys = ["KEYCODE_BACK", "KEYCODE_HOME", "KEYCODE_APP_SWITCH"]

    init(onKey: @escaping (String) -> Void) {
        self.onKey = onKey
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: NavBar.height))
        wantsLayer = true
        layer?.cornerRadius = NavBar.corner
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(white: 1, alpha: 0.14).cgColor
        let blur = NSVisualEffectView(frame: bounds)
        blur.autoresizingMask = [.width, .height]
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.appearance = NSAppearance(named: .darkAqua)
        blur.maskImage = roundedMask(NavBar.corner)
        addSubview(blur)
        let items = [("chevron.left", "Back"), ("circle", "Home"), ("square.on.square", "Recent apps")]
        let buttons = items.enumerated().map { i, item -> NSButton in
            let b = NavButton(frame: .zero)
            b.image = NSImage(systemSymbolName: item.0, accessibilityDescription: item.1)?
                .withSymbolConfiguration(.init(pointSize: 17, weight: .medium))
            b.imagePosition = .imageOnly
            b.isBordered = false
            b.contentTintColor = .white
            b.toolTip = item.1
            b.tag = i
            b.target = self
            b.action = #selector(press(_:))
            return b
        }
        let stack = NSStackView(views: buttons)
        stack.distribution = .fillEqually
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ] + buttons.map { $0.heightAnchor.constraint(equalTo: stack.heightAnchor) })
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func press(_ b: NSButton) { onKey(keys[b.tag]) }
}

final class NavButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
