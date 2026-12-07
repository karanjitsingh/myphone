import AppKit
import SwiftUI

final class MenuModel: ObservableObject {
    @Published var navBar = true
    @Published var awake = false
    @Published var screenOff = true
    @Published var landscape = false
    @Published var macSound = true
    @Published var volume: Double? // 0...1, nil until the phone answers
    var onNavBar = {}, onAwake = {}, onScreenOff = {}, onLandscape = {}, onLock = {}, onMacSound = {}
    var onVolume: (Double) -> Void = { _ in }
}

struct MenuView: View {
    static let radius: CGFloat = 20
    @ObservedObject var model: MenuModel

    var body: some View {
        VStack(spacing: 6) {
            VolumeSlider(value: model.volume ?? 0, ready: model.volume != nil) { model.volume = $0; model.onVolume($0) }
                .padding(.bottom, 4)
            if MacSound.enabled {
                Row(icon: "speaker.wave.2.fill", title: "Sound on Mac", on: model.macSound, color: .indigo, action: model.onMacSound)
            }
            Row(icon: "dock.rectangle", title: "Navigation bar", on: model.navBar, color: .blue, action: model.onNavBar)
            Row(icon: "sun.max.fill", title: "Keep awake", on: model.awake, color: .orange, action: model.onAwake)
            Row(icon: "iphone.slash", title: "Phone screen off", on: model.screenOff, color: .indigo, action: model.onScreenOff)
            Row(icon: "rectangle.landscape.rotate", title: "Landscape", on: model.landscape, color: .teal, action: model.onLandscape)
            Row(icon: "lock.fill", title: "Lock phone", on: nil, color: .red, action: model.onLock)
        }
        .padding(12)
        .frame(width: 250)
        .environment(\.colorScheme, .dark)
    }
}

private final class Hover: ObservableObject { @Published var on = false }

struct Row: View {
    let icon: String, title: String
    let on: Bool? // nil for a plain button
    let color: Color
    var value: String? // the current choice, for rows that open a list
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
                Text(title).font(.system(size: 13, weight: .medium)).foregroundColor(.white).fixedSize()
                Spacer(minLength: 0)
                if let on = on {
                    Switch(on: on, color: color)
                }
                if let v = value {
                    Text(v).font(.system(size: 12)).foregroundColor(.white.opacity(0.6)).lineLimit(1).truncationMode(.tail)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundColor(.white.opacity(0.6))
                        .padding(.leading, -5)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 11).fill(Color.white.opacity(hover.on ? 0.12 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(on.map { $0 ? "On" : "Off" } ?? "")
        .onHover { hover.on = $0 }
    }
}

private struct Switch: View {
    let on: Bool
    let color: Color

    var body: some View {
        Capsule()
            .fill(on ? color : Color.white.opacity(0.2))
            .frame(width: 36, height: 21)
            .overlay(
                Circle()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.25), radius: 1.5, y: 1)
                    .frame(width: 17, height: 17)
                    .offset(x: on ? 7.5 : -7.5)
            )
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: on)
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
    private let host: NSView
    private var monitors: [Any] = []
    private var closedAt = Date.distantPast
    var held = false // a list opened from the panel is up
    var justClosed: Bool { Date().timeIntervalSince(closedAt) < 0.3 }

    init<V: View>(_ view: V) {
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        self.host = host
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
        blur.maskImage = roundedMask(MenuView.radius)
        host.frame = blur.bounds
        host.autoresizingMask = [.width, .height]
        blur.addSubview(host)
        panel.contentView = blur
    }

    // Fits the panel to its contents, keeping the top where it is.
    func fit() {
        host.needsLayout = true
        host.layoutSubtreeIfNeeded() // otherwise the size can be from before the last change
        let s = host.fittingSize, f = panel.frame
        guard s != f.size else { return }
        panel.setFrame(NSRect(x: f.minX, y: f.maxY - s.height, width: s.width, height: s.height), display: true)
        panel.invalidateShadow()
    }

    // Opens at the pointer unless given a position.
    func open(topLeft: NSPoint? = nil) {
        close()
        fit()
        let m = NSEvent.mouseLocation, s = panel.frame.size
        var o = topLeft.map { NSPoint(x: $0.x, y: $0.y - s.height) } ?? NSPoint(x: m.x + 2, y: m.y - s.height - 2)
        if let v = NSScreen.screens.first(where: { $0.frame.contains(m) })?.visibleFrame {
            o.x = min(max(o.x, v.minX + 8), v.maxX - s.width - 8)
            o.y = min(max(o.y, v.minY + 8), v.maxY - s.height - 8)
        }
        panel.setFrameOrigin(o)
        panel.makeKeyAndOrderFront(nil)
        panel.invalidateShadow()
        DispatchQueue.main.async { [weak self] in self?.fit() } // in case rows were still changing
        let opened = ProcessInfo.processInfo.systemUptime
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let g = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] e in
            if e.timestamp > opened, self?.held != true { self?.close() }
        }) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: clicks.union(.keyDown), handler: { [weak self] e in
            guard let self = self, !self.held else { return e }
            if e.type == .keyDown {
                if e.keyCode == 53 { self.close(); return nil }
            } else if e.window !== self.panel { self.close() }
            return e
        }) { monitors.append(l) }
    }

    func close() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        if panel.isVisible { closedAt = Date() }
        panel.orderOut(nil)
    }
}
