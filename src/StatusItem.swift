import AppKit
import SwiftUI

final class StatusModel: ObservableObject {
    @Published var open = false
    @Published var notify = true
    @Published var calls = false
    var onRetry = {}, onOpen = {}, onNotify = {}, onCalls = {}, onSound = {}, onQuit = {}
}

struct StatusView: View {
    @ObservedObject var model: StatusModel
    @ObservedObject var trouble = Trouble.shared

    var body: some View {
        VStack(spacing: 6) {
            if let p = trouble.problem {
                VStack(alignment: .leading, spacing: 4) {
                    Label(p.title, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 13, weight: .semibold)).foregroundColor(.orange)
                    Text(p.detail).font(.system(size: 12)).foregroundColor(.white.opacity(0.8))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8).padding(.top, 4)
                Row(icon: "arrow.clockwise", title: trouble.retrying ? "Trying again…" : "Try again", on: nil, color: .orange, action: model.onRetry)
                    .disabled(trouble.retrying)
            }
            if trouble.problem == nil || model.open {
                Row(icon: "iphone", title: model.open ? "Show phone" : "Open phone", on: nil, color: .blue, action: model.onOpen)
            }
            Row(icon: "bell.fill", title: "Notifications", on: model.notify, color: .pink, action: model.onNotify)
            Row(icon: "phone.fill", title: "Calls on this Mac", on: model.calls, color: .green, action: model.onCalls)
            if model.calls { Row(icon: "mic.fill", title: "Microphone and speaker", on: nil, color: .orange, action: model.onSound) }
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
    private let badge = NSImageView()
    private lazy var panel = MenuPanel(StatusView(model: model))

    override init() {
        super.init()
        item.button?.image = NSImage(systemSymbolName: "iphone", accessibilityDescription: "My Phone")
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        if let b = item.button {
            badge.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 8, weight: .bold))
            badge.contentTintColor = .systemOrange
            badge.frame = NSRect(x: b.bounds.midX + 1, y: b.isFlipped ? b.bounds.midY : b.bounds.midY - 11, width: 11, height: 11)
            badge.isHidden = true
            b.addSubview(badge)
        }
        Trouble.shared.onChange = { [weak self] in
            let p = Trouble.shared.problem
            self?.badge.isHidden = p == nil
            self?.item.button?.toolTip = p?.title
            self?.item.button?.setAccessibilityLabel(p.map { "My Phone: " + $0.title } ?? "My Phone")
            DispatchQueue.main.async { self?.panel.fit() }
        }
        model.onRetry = { [weak self] in self?.panel.close(); Trouble.shared.retry() }
        model.onOpen = { [weak self] in self?.panel.close(); openPhone() }
        model.onNotify = { [weak self] in
            let on = !UserDefaults.standard.bool(forKey: "notify")
            UserDefaults.standard.set(on, forKey: "notify")
            self?.model.notify = on
        }
        model.onCalls = { [weak self] in
            let on = !UserDefaults.standard.bool(forKey: "calls")
            UserDefaults.standard.set(on, forKey: "calls")
            self?.model.calls = on
            if on { Calls.askForMicrophone() }
            DispatchQueue.main.async { self?.panel.fit() }
        }
        model.onSound = { [weak self] in self?.panel.close(); SoundMenu.shared.open() }
        model.onQuit = { NSApp.terminate(nil) }
    }

    @objc private func clicked() {
        if panel.justClosed { return } // this click closed it
        model.open = mirror?.isRunning == true && Trouble.shared.frozen == nil
        model.notify = UserDefaults.standard.bool(forKey: "notify")
        model.calls = UserDefaults.standard.bool(forKey: "calls")
        let f = item.button?.window?.frame ?? .zero
        panel.open(topLeft: NSPoint(x: f.midX - 125, y: f.minY - 4))
    }
}
