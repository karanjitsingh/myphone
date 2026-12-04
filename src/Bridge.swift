import AppKit
import SwiftUI

enum Link { case cable, wifi, searching }

final class BridgeModel: ObservableObject {
    @Published var link: Link
    @Published var done = false
    init(_ link: Link) { self.link = link }
}

struct BridgeView: View {
    @ObservedObject var model: BridgeModel

    private var tint: Color { model.done ? .green : model.link == .cable ? .orange : .blue }
    private var title: String {
        switch (model.link, model.done) {
        case (.cable, false): return "Switching to cable"
        case (.wifi, false): return "Switching to Wi-Fi"
        case (.searching, _): return "Reconnecting"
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
                Color.black.opacity(0.3)
                VStack(spacing: 22) {
                    HStack(spacing: 14) {
                        Image(systemName: "iphone").font(.system(size: 38, weight: .light))
                        dots
                        ZStack {
                            Circle().fill(tint)
                            Image(systemName: symbol).font(.system(size: 18, weight: .bold))
                        }
                        .frame(width: 44, height: 44)
                        .shadow(color: tint.opacity(0.6), radius: 14)
                        dots
                        Image(systemName: "laptopcomputer").font(.system(size: 38, weight: .light))
                    }
                    Text(title).font(.system(size: 17, weight: .semibold))
                }
                .foregroundColor(.white)
            }
            .frame(width: g.size.width, height: g.size.height)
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
        let host = NSHostingView(rootView: BridgeView(model: model))
        host.frame = blur.bounds
        host.autoresizingMask = [.width, .height]
        blur.addSubview(host)
        panel.contentView = blur
        panel.alphaValue = 0
        if let w = window, !inFront { panel.order(.above, relativeTo: w) } else { panel.orderFrontRegardless() }
        fade(to: 1, 0.2)
    }

    func keep(above window: Int) {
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

    func close() { panel.orderOut(nil) }

    private func fade(to alpha: CGFloat, _ seconds: Double) {
        NSAnimationContext.runAnimationGroup { c in
            c.duration = seconds
            panel.animator().alphaValue = alpha
        }
    }
}
