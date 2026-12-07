import AppKit
import SwiftUI
import notify

enum Link { case cable, wifi, searching }

final class BridgeModel: ObservableObject {
    @Published var link: Link
    @Published var done = false
    @Published var problem: Problem?
    var opening = false // shown while the phone window opens, not over one
    @Published var found = false // opening: the phone answers, and only the picture is on its way
    var onRetry = {}
    var onClose = {}
    init(_ link: Link) { self.link = link }
}

struct BridgeView: View {
    @ObservedObject var model: BridgeModel

    private var tint: Color { model.done ? .green : model.link == .cable ? .orange : .blue }
    private var title: String {
        switch (model.link, model.done) {
        case (.cable, false): return "Switching to cable"
        case (.wifi, false): return "Switching to Wi-Fi"
        case (.searching, _): return !model.opening ? "Reconnecting" : model.found ? "Opening your phone" : "Looking for your phone"
        case (.cable, true): return "Connected by cable"
        case (.wifi, true): return "Connected by Wi-Fi"
        }
    }
    private var symbol: String {
        model.done ? "checkmark" : model.link == .cable ? "cable.connector" : "wifi"
    }

    var body: some View {
        GeometryReader { g in
            ZStack {
                // Opening: nothing behind worth showing, so solid like the phone window's own messages (window.m).
                // Over a window that's changing connection: a dimmed blur of its last picture.
                model.opening ? Color(white: 0.09) : Color.black.opacity(0.3)
                if let p = model.problem { WarningView(problem: p, retry: model.onRetry) } else { VStack(spacing: 22) {
                    HStack(spacing: 14) {
                        // Both ends the same width, so the middle one is centred.
                        Image(systemName: "iphone").font(.system(size: 38, weight: .light)).frame(width: 56)
                        dots
                        ZStack {
                            Circle().fill(tint)
                            Image(systemName: symbol).font(.system(size: 18, weight: .bold))
                        }
                        .frame(width: 44, height: 44)
                        .shadow(color: tint.opacity(0.6), radius: 14)
                        dots
                        Image(systemName: "laptopcomputer").font(.system(size: 38, weight: .light)).frame(width: 56)
                    }
                    Text(title).font(.system(size: 17, weight: .semibold))
                }
                .foregroundColor(.white) }
            }
            .frame(width: g.size.width, height: g.size.height)
            .overlay(alignment: .topLeading) {
                if model.opening {
                    Button(action: model.onClose) {
                        Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundColor(.white)
                            .frame(width: 26, height: 26).background(Circle().fill(Color.white.opacity(0.18)))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .padding(12)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .animation(.spring(response: 0.4, dampingFraction: 0.7), value: model.done)
        .animation(.easeOut(duration: 0.3), value: model.link)
    }

    // A pulse that runs from the phone to the Mac, then stays lit once connected.
    private var dots: some View {
        TimelineView(.animation) { t in
            HStack(spacing: 6) {
                ForEach(0..<3, id: \.self) { i in
                    let wave = cos((t.date.timeIntervalSinceReferenceDate * 1.4 - Double(i) * 0.2) * 2 * .pi)
                    Circle().fill(Color.white).frame(width: 5, height: 5)
                        .opacity(model.done ? 1 : 0.25 + 0.75 * max(0, wave))
                }
            }
        }
    }
}

struct WarningView: View {
    let problem: Problem
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 40)).foregroundColor(.orange).padding(.bottom, 6)
            Text(problem.title).font(.system(size: 18, weight: .semibold))
            Text(problem.detail).font(.system(size: 13)).opacity(0.85).frame(maxWidth: 260)
            Button(action: retry) {
                Text("Try again").font(.system(size: 14, weight: .medium))
                    .padding(.horizontal, 22).frame(height: 36)
                    .background(Capsule().fill(Color.white.opacity(0.22)))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 12)
        }
        .multilineTextAlignment(.center)
        .foregroundColor(.white)
        .padding(20)
    }
}

// The phone window isn't active when its overlay is clicked, so take the first click too.
private final class FirstClickView<V: View>: NSHostingView<V> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// Clips blur drawn behind a window, which a layer corner radius doesn't.
func roundedMask(_ radius: CGFloat) -> NSImage {
    let mask = NSImage(size: NSSize(width: radius * 2 + 1, height: radius * 2 + 1), flipped: false) { rect in
        NSColor.black.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        return true
    }
    mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
    mask.resizingMode = .stretch
    return mask
}

// Covers the phone window while the connection changes.
final class Bridge {
    private let panel: NSPanel
    private let model: BridgeModel
    private let opened = Date()
    private var follow: Timer?

    init(frame: NSRect, link: Link, inFront: Bool, above window: Int?) {
        model = BridgeModel(link)
        panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.level = inFront ? .floating : .normal
        // Blurs whatever is behind it: first the frozen picture, then the new connection's live one.
        let blur = NSVisualEffectView(frame: NSRect(origin: .zero, size: frame.size))
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.appearance = NSAppearance(named: .darkAqua)
        blur.maskImage = roundedMask(16)
        let host = FirstClickView(rootView: BridgeView(model: model))
        host.frame = blur.bounds
        host.autoresizingMask = [.width, .height]
        blur.addSubview(host)
        panel.contentView = blur
        panel.alphaValue = 0
        if let w = window, !inFront { panel.order(.above, relativeTo: w) } else { panel.orderFrontRegardless() }
        fade(to: 1, 0.2)
    }

    // Stays over the frozen window, with its traffic lights showing so it can be moved and closed.
    func warn(_ p: Problem, over pid: pid_t, retry: @escaping () -> Void) {
        model.onRetry = retry
        model.problem = p
        panel.level = .normal
        follow?.invalidate()
        var lights: Int32 = 0
        notify_register_check("local.myphone.hover.\(pid)", &lights)
        notify_set_state(lights, 1)
        notify_post("local.myphone.hover.\(pid)")
        notify_cancel(lights)
        follow = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            guard let w = windowOf(pid) else { self.panel.orderOut(nil); return }
            if self.panel.frame != w.frame { self.panel.setFrame(w.frame, display: true) }
            self.panel.order(.above, relativeTo: w.number)
        }
        follow?.fire()
    }

    // Shown on its own while the phone window opens, where it will appear. It can be moved and closed.
    static func opening(at frame: NSRect, close: @escaping () -> Void) -> Bridge {
        let b = Bridge(frame: frame, link: .searching, inFront: false, above: nil)
        b.model.opening = true
        b.model.onClose = close
        b.panel.isMovableByWindowBackground = true
        b.panel.becomesKeyOnlyIfNeeded = true
        return b
    }

    var frame: NSRect { panel.frame }

    // The phone answered; what's left is starting the picture.
    func found(_ yes: Bool = true) { model.found = yes }

    // The phone couldn't be opened: say why, with a way to try again.
    func fail(_ p: Problem, retry: @escaping () -> Void) {
        model.onRetry = retry
        model.problem = p
    }

    // Fades out once the phone window is on screen.
    func closeWhenShown(_ pid: pid_t, waited: Double = 0) {
        guard waited < 30 else { close(); return }
        if windowOf(pid) != nil || mirror?.processIdentifier != pid {
            fade(to: 0, 0.25)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.close() }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.closeWhenShown(pid, waited: waited + 0.1) }
    }

    // Trying again after a warning.
    func search() {
        model.link = .searching
        model.problem = nil
        model.found = !Reach.shared.gone
    }

    func keep(above window: Int) {
        follow?.invalidate()
        if panel.level == .normal { panel.order(.above, relativeTo: window) }
    }

    // Shows the checkmark, then fades to the live phone.
    func finish(link: Link, then: @escaping () -> Void) {
        let wait = max(0, 1.4 - Date().timeIntervalSince(opened)) // long enough to see
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [self] in
            model.link = link
            model.done = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [self] in
                fade(to: 0, 0.35)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [self] in close(); then() }
            }
        }
    }

    func close() {
        follow?.invalidate()
        panel.orderOut(nil)
    }

    private func fade(to alpha: CGFloat, _ seconds: Double) {
        NSAnimationContext.runAnimationGroup { c in
            c.duration = seconds
            panel.animator().alphaValue = alpha
        }
    }
}
