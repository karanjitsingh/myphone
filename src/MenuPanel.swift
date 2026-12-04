import AppKit
import SwiftUI

final class MenuModel: ObservableObject {
    @Published var navBar = true
    @Published var awake = false
    @Published var screenOff = true
    @Published var volume: Double? // 0...1, nil until the phone answers
    var onNavBar = {}, onAwake = {}, onScreenOff = {}, onLock = {}
    var onVolume: (Double) -> Void = { _ in }
}

struct MenuView: View {
    @ObservedObject var model: MenuModel

    var body: some View {
        VStack(spacing: 6) {
            VolumeSlider(value: model.volume ?? 0, ready: model.volume != nil) { model.volume = $0; model.onVolume($0) }
                .padding(.bottom, 4)
            Row(icon: "dock.rectangle", title: "Navigation bar", on: model.navBar, color: .blue, action: model.onNavBar)
            Row(icon: "sun.max.fill", title: "Keep phone awake", on: model.awake, color: .orange, action: model.onAwake)
            Row(icon: "iphone.slash", title: "Phone screen off", on: model.screenOff, color: .indigo, action: model.onScreenOff)
            Row(icon: "lock.fill", title: "Lock phone", on: nil, color: .red, action: model.onLock)
        }
        .padding(12)
        .frame(width: 250)
        .environment(\.colorScheme, .dark)
    }
}

private final class Hover: ObservableObject { @Published var on = false }

private struct Row: View {
    let icon: String, title: String
    let on: Bool? // nil for a plain button
    let color: Color
    let action: () -> Void
    @StateObject private var hover = Hover()

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(on == false ? Color.white.opacity(0.16) : color))
                Text(title).font(.system(size: 13, weight: .medium)).foregroundColor(.white)
                Spacer(minLength: 0)
                if let on = on {
                    Text(on ? "On" : "Off").font(.system(size: 12)).foregroundColor(.white.opacity(0.55))
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 11).fill(Color.white.opacity(hover.on ? 0.12 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover.on = $0 }
    }
}

private struct VolumeSlider: View {
    let value: Double
    let ready: Bool
    let change: (Double) -> Void

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.white.opacity(0.16))
                Rectangle().fill(Color.white.opacity(0.92)).frame(width: g.size.width * value)
                Image(systemName: value == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(value > 0.14 ? .black.opacity(0.65) : .white)
                    .padding(.leading, 12)
            }
            .clipShape(Capsule())
            .contentShape(Capsule())
            .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                if ready { change(min(max(d.location.x / g.size.width, 0), 1)) }
            })
        }
        .frame(height: 34)
        .opacity(ready ? 1 : 0.5)
        .accessibilityElement()
        .accessibilityLabel("Phone volume")
        .accessibilityValue("\(Int(value * 100)) percent")
        .accessibilityAdjustableAction { d in if ready { change(min(max(value + (d == .increment ? 0.1 : -0.1), 0), 1)) } }
    }
}

private final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

// A floating panel that opens at the pointer and closes on an outside click or Escape.
final class MenuPanel {
    private let panel: NSPanel
    private var monitors: [Any] = []

    init(model: MenuModel) {
        let host = NSHostingView(rootView: MenuView(model: model))
        let size = host.fittingSize
        panel = KeyPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.appearance = NSAppearance(named: .darkAqua)
        let blur = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.wantsLayer = true
        blur.layer?.cornerRadius = 20
        blur.layer?.cornerCurve = .continuous
        blur.layer?.masksToBounds = true
        host.frame = blur.bounds
        host.autoresizingMask = [.width, .height]
        blur.addSubview(host)
        panel.contentView = blur
    }

    func open() {
        close()
        let m = NSEvent.mouseLocation, s = panel.frame.size
        var o = NSPoint(x: m.x + 2, y: m.y - s.height - 2)
        if let v = NSScreen.screens.first(where: { $0.frame.contains(m) })?.visibleFrame {
            o.x = min(max(o.x, v.minX + 8), v.maxX - s.width - 8)
            o.y = min(max(o.y, v.minY + 8), v.maxY - s.height - 8)
        }
        panel.setFrameOrigin(o)
        panel.makeKeyAndOrderFront(nil)
        panel.invalidateShadow()
        let opened = ProcessInfo.processInfo.systemUptime
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let g = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] e in
            if e.timestamp > opened { self?.close() }
        }) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: clicks.union(.keyDown), handler: { [weak self] e in
            guard let self = self else { return e }
            if e.type == .keyDown {
                if e.keyCode == 53 { self.close(); return nil }
            } else if e.window !== self.panel { self.close() }
            return e
        }) { monitors.append(l) }
    }

    func close() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        panel.orderOut(nil)
    }
}
