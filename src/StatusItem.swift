import AppKit
import SwiftUI

final class StatusModel: ObservableObject {
    @Published var open = false
    @Published var notify = true
    var onOpen = {}, onNotify = {}, onQuit = {}
}

struct StatusView: View {
    @ObservedObject var model: StatusModel

    var body: some View {
        VStack(spacing: 6) {
            Row(icon: "iphone", title: model.open ? "Show phone" : "Open phone", on: nil, color: .blue, action: model.onOpen)
            Row(icon: "bell.fill", title: "Notifications", on: model.notify, color: .pink, action: model.onNotify)
            Row(icon: "power", title: "Quit", on: nil, color: .gray, action: model.onQuit)
        }
        .padding(12)
        .frame(width: 250)
        .environment(\.colorScheme, .dark)
    }
}

// The menu bar icon. The app lives here, whether or not the phone window is open.
final class StatusItem: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let model = StatusModel()
    private lazy var panel = MenuPanel(StatusView(model: model))

    override init() {
        super.init()
        item.button?.image = NSImage(systemSymbolName: "iphone", accessibilityDescription: "My Phone")
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        model.onOpen = { [weak self] in self?.panel.close(); openPhone() }
        model.onNotify = { [weak self] in
            let on = !UserDefaults.standard.bool(forKey: "notify")
            UserDefaults.standard.set(on, forKey: "notify")
            self?.model.notify = on
            if on { PhoneNotifications.shared.start() } else { PhoneNotifications.shared.stop() }
        }
        model.onQuit = { NSApp.terminate(nil) }
    }

    @objc private func clicked() {
        if panel.justClosed { return } // this click closed it
        model.open = mirror?.isRunning == true
        model.notify = UserDefaults.standard.bool(forKey: "notify")
        let f = item.button?.window?.frame ?? .zero
        panel.open(topLeft: NSPoint(x: f.midX - 125, y: f.minY - 4))
    }
}
