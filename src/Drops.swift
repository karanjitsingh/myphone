import AppKit
import SwiftUI

final class DropModel: ObservableObject {
    enum State { case busy, done, failed }
    @Published var text = ""
    @Published var state = State.busy
}

struct DropView: View {
    @ObservedObject var model: DropModel

    var body: some View {
        HStack(spacing: 10) {
            switch model.state {
            case .busy: ProgressView().controlSize(.small)
            case .done: Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
            case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
            }
            Text(model.text).lineLimit(1).truncationMode(.middle).frame(maxWidth: 240).fixedSize()
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundColor(.white)
        .padding(.horizontal, 16).frame(height: 40)
    }
}

// Sends files dropped on the phone window to their own folder on the phone, and installs APKs.
final class Drops {
    private static let folder = "/sdcard/From Mac/" // in My Files > Internal storage
    private let serial: String
    private let name: Notification.Name
    private let model = DropModel()
    private let panel: NSPanel
    private let host: NSView
    private let work = DispatchQueue(label: "drops")
    private var waiting = 0, sent = 0, failed = 0, apps = 0
    private var round = 0

    init(serial: String, pid: pid_t) {
        self.serial = serial
        name = Notification.Name("local.myphone.drop.\(pid)")
        host = NSHostingView(rootView: DropView(model: model))
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let blur = NSVisualEffectView()
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.appearance = NSAppearance(named: .darkAqua)
        blur.maskImage = roundedMask(20)
        host.autoresizingMask = [.width, .height]
        blur.addSubview(host)
        panel.contentView = blur
        // scroll.m passes on each file's path.
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(dropped(_:)), name: name, object: nil,
                                                            suspensionBehavior: .deliverImmediately)
    }

    func stop() {
        DistributedNotificationCenter.default().removeObserver(self)
        round += 1
        panel.orderOut(nil)
    }

    func place(_ phone: NSRect, above window: Int) {
        guard !model.text.isEmpty else { return }
        let s = host.fittingSize
        panel.setFrame(NSRect(x: phone.midX - s.width / 2, y: phone.minY + 28, width: s.width, height: s.height), display: true)
        panel.order(.above, relativeTo: window)
    }

    private func show(_ text: String, _ state: DropModel.State) {
        model.text = text
        model.state = state
    }

    @objc private func dropped(_ n: Notification) {
        if let path = n.userInfo?["path"] as? String { send(path) }
    }

    // A short message, unless files are being sent.
    func flash(_ text: String) {
        guard waiting == 0 else { return }
        show(text, .failed)
        hideSoon()
    }

    func send(_ path: String) {
        guard FileManager.default.fileExists(atPath: path) else { return }
        if waiting == 0 { sent = 0; failed = 0; apps = 0 }
        waiting += 1
        round += 1
        let file = URL(fileURLWithPath: path).lastPathComponent, app = path.lowercased().hasSuffix(".apk")
        work.async { [self] in
            DispatchQueue.main.sync { show((app ? "Installing " : "Sending ") + file, .busy) }
            let p = makeProcess("adb", ["-s", serial] + (app ? ["install", "-r", path] : ["push", path, Drops.folder]))
            var ok = false
            if !app { quiet(["-s", serial, "shell", "mkdir -p '\(Drops.folder)'"]) }
            if (try? p.run()) != nil { p.waitUntilExit(); ok = p.terminationStatus == 0 }
            DispatchQueue.main.async { [self] in finished(file, app: app, ok: ok) }
        }
    }

    private func finished(_ file: String, app: Bool, ok: Bool) {
        waiting -= 1
        if ok { sent += 1 } else { failed += 1 }
        if app { apps += 1 }
        guard waiting == 0 else { return }
        if failed > 0 { show(sent + failed == 1 ? "Couldn't send \(file)" : "\(failed) of \(sent + failed) files couldn't be sent", .failed) }
        else if apps == sent { show(sent == 1 ? "App installed" : "\(sent) apps installed", .done) }
        else { show(sent == 1 ? "Saved to From Mac folder" : "\(sent) files sent", .done) }
        hideSoon()
    }

    private func hideSoon() {
        round += 1
        let r = round
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self = self, r == self.round else { return }
            self.model.text = ""
            self.panel.orderOut(nil)
        }
    }
}
