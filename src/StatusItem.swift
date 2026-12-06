import AppKit
import SwiftUI

final class StatusModel: ObservableObject {
    @Published var open = false
    @Published var notify = true
    @Published var calls = false
    @Published var keep = true
    @Published var microphone = ""
    @Published var speaker = ""
    @Published var soundAvailable = false
    @Published var soundOnMac = false
    @Published var callActive = false
    @Published var callOnMac = false
    var onMacSound = {}, onCallSound = {}
    @Published var status = "Checking…"
    @Published var reachable: Bool? // nil while checking
    var onRetry = {}, onOpen = {}, onSetup = {}, onKeep = {}, onFiles = {}, onNotify = {}, onCalls = {}, onSound: (Bool) -> Void = { _ in }, onQuit = {}
}

struct StatusView: View {
    @ObservedObject var model: StatusModel
    @ObservedObject var trouble = Trouble.shared

    var body: some View {
        VStack(spacing: 6) {
            if trouble.problem == nil {
                HStack(spacing: 8) {
                    Circle().fill(model.reachable == true ? Color.green : model.status.hasPrefix("Can't") ? Color.orange : Color.gray)
                        .frame(width: 8, height: 8)
                    Text(model.status).font(.system(size: 12, weight: .medium)).foregroundColor(.white.opacity(0.75))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10).padding(.top, 2).padding(.bottom, 2)
                .animation(.easeOut(duration: 0.2), value: model.status)
            }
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
            if model.callActive {
                Row(icon: "phone.and.waveform.fill", title: "Call on Mac", on: model.callOnMac, color: .green, action: model.onCallSound)
            }
            if model.soundAvailable {
                Row(icon: "speaker.wave.2.fill", title: "Sound on Mac", on: model.soundOnMac, color: .indigo, action: model.onMacSound)
            }
            Row(icon: "bell.fill", title: "Notifications", on: model.notify, color: .pink, action: model.onNotify)
            Row(icon: "link", title: "Keep connected", on: model.keep, color: .teal, action: model.onKeep)
            Row(icon: "phone.fill", title: "Calls on this Mac", on: model.calls, color: .green, action: model.onCalls)
            Group {
                Row(icon: "mic.fill", title: "Microphone", on: nil, color: .orange, value: model.microphone) { model.onSound(true) }
                Row(icon: "speaker.wave.2.fill", title: "Speaker", on: nil, color: .orange, value: model.speaker) { model.onSound(false) }
            }
            .disabled(!model.calls).opacity(model.calls ? 1 : 0.4)
            Row(icon: "tray.and.arrow.down.fill", title: "Received files", on: nil, color: .purple, action: model.onFiles)
            if !model.open { Row(icon: "qrcode", title: "Set up a phone", on: nil, color: .gray, action: model.onSetup) }
            Row(icon: "power", title: "Quit", on: nil, color: .gray, action: model.onQuit)
        }
        .padding(12)
        .frame(width: 280)
        .environment(\.colorScheme, .dark)
    }
}

// Whether the phone answers, as the background listener and the menu last found. Says it's gone only after a few
// seconds, so reconnecting (the helper updating, a switch to the cable) doesn't flash the badge.
final class Reach {
    static let shared = Reach()
    private(set) var gone = true // until the phone first answers
    private var connected = false, round = 0
    var onChange = {}

    // now: a direct answer (the menu asked the phone), so show it without waiting.
    func set(_ c: Bool, now: Bool = false) {
        DispatchQueue.main.async { [self] in
            guard c != connected || (now && gone == c) else { return }
            connected = c
            round += 1
            let r = round
            if c || now { gone = !c; onChange(); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [self] in
                guard r == round else { return }
                gone = true
                onChange()
            }
        }
    }
}

// The menu bar icon. The app lives here, whether or not the phone window is open.
final class StatusItem: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let model = StatusModel()
    private let badge = NSImageView(), callBadge = NSImageView(), lookingBadge = NSImageView()
    private lazy var panel = MenuPanel(StatusView(model: model))
    private let icon = NSImage(systemSymbolName: "iphone", accessibilityDescription: "My Phone")
    // The same phone, faded. Menu bar icons are templates, so it's drawn at part opacity and stays one.
    private lazy var dimIcon: NSImage? = icon.map { i in
        let d = NSImage(size: i.size, flipped: false) { r in i.draw(in: r, from: .zero, operation: .sourceOver, fraction: 0.35); return true }
        d.isTemplate = true
        return d
    }

    override init() {
        super.init()
        item.button?.image = icon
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
            lookingBadge.image = NSImage(systemSymbolName: "ellipsis.circle.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 10, weight: .bold).applying(.init(paletteColors: [.white, .systemGray])))
            lookingBadge.frame = badge.frame.insetBy(dx: -1, dy: -1)
            lookingBadge.isHidden = true
            b.addSubview(lookingBadge)
            callBadge.image = NSImage(systemSymbolName: "phone.circle.fill", accessibilityDescription: "On a call")?
                .withSymbolConfiguration(.init(pointSize: 10, weight: .bold).applying(.init(paletteColors: [.white, .systemGreen])))
            callBadge.frame = badge.frame.insetBy(dx: -1, dy: -1)
            callBadge.isHidden = true
            b.addSubview(callBadge)
        }
        Calls.shared.onChange = { [weak self] on in self?.callBadge.isHidden = !on }
        Trouble.shared.onChange = { [weak self] in
            self?.showBadge()
            DispatchQueue.main.async { self?.panel.fit() }
        }
        Reach.shared.onChange = { [weak self] in self?.showBadge() }
        MacSound.shared.onChange = { [weak self] in self?.showSoundState() }
        model.onMacSound = { MacSound.shared.move(toMac: !MacSound.shared.playing) }
        model.onCallSound = { if Calls.shared.onMac { Calls.shared.moveBack() } else { Calls.shared.talkOnMac() } }
        showBadge()
        model.onRetry = { [weak self] in self?.panel.close(); Trouble.shared.retry() }
        model.onOpen = { [weak self] in self?.panel.close(); openPhone() }
        model.onSetup = { [weak self] in self?.panel.close(); Setup.shared.show() }
        model.onFiles = { [weak self] in
            self?.panel.close()
            Inbox.showFolder()
        }
        model.onKeep = { [weak self] in
            let on = !PhoneLink.keep
            UserDefaults.standard.set(on, forKey: "keepConnected")
            self?.model.keep = on
            self?.showBadge()
            // Off: the phone is reached only while its window is open.
            DispatchQueue.global().async { if on { PhoneLink.connect() } else if mirror?.isRunning != true { PhoneLink.disconnect() } }
        }
        model.onNotify = { [weak self] in
            let on = !UserDefaults.standard.bool(forKey: "notify")
            UserDefaults.standard.set(on, forKey: "notify")
            self?.model.notify = on
        }
        model.onCalls = { [weak self] in
            let on = !UserDefaults.standard.bool(forKey: "calls")
            UserDefaults.standard.set(on, forKey: "calls")
            self?.model.calls = on
            if on { Calls.askForMicrophone(); PhoneNotifications.shared.findCall() }
        }
        model.onSound = { [weak self] input in
            self?.panel.held = true // stays open behind the list
            SoundMenu.shared.open(input ? [true] : [false])
            self?.panel.held = false
            self?.showSound()
        }
        model.onQuit = { NSApp.terminate(nil) }
    }

    // A problem opening the phone, or, while it should stay connected, still looking for it.
    private func showBadge() {
        // The menu's line follows too, until its own check says more (Wi-Fi or cable).
        if Reach.shared.gone {
            model.status = PhoneLink.keep ? "Looking for your phone…" : "Not connected"
            model.reachable = false
        } else if model.reachable != true {
            model.status = "Connected"
            model.reachable = true
        }
        let problem = Trouble.shared.problem?.title
        let looking = problem == nil && Reach.shared.gone && PhoneLink.keep
        let title = problem ?? (looking ? "Looking for your phone" : Reach.shared.gone ? "Not connected" : nil)
        badge.isHidden = problem == nil
        lookingBadge.isHidden = !looking
        // Not connected: a dimmer phone, with the dots on it while still looking.
        item.button?.image = Reach.shared.gone ? dimIcon : icon
        item.button?.toolTip = title
        item.button?.setAccessibilityLabel(title.map { "My Phone: " + $0 } ?? "My Phone")
    }

    // Where the phone's sound and a call's sound play.
    func showSoundState() {
        model.soundAvailable = MacSound.shared.available
        model.soundOnMac = MacSound.shared.playing
        model.callActive = Calls.shared.active
        model.callOnMac = Calls.shared.onMac
        DispatchQueue.main.async { self.panel.fit() }
    }

    private func showSound() {
        let name = { (input: Bool) -> String in
            let c = SoundChoice.all(input: input).first { $0.on }
            guard let t = c?.title, c?.uid.isEmpty == false else { return "Default" }
            return t.replacingOccurrences(of: " (Microphone|Speakers?)$", with: "", options: .regularExpression) // the row says which
        }
        model.microphone = name(true)
        model.speaker = name(false)
    }

    // Asks the phone, rather than trusting a connection that may have died without a word (the phone left the Wi-Fi).
    private var checks = 0
    private func checkPhone() {
        checks += 1
        let mine = checks
        if model.reachable == nil || model.status.isEmpty { model.status = "Checking…" }
        DispatchQueue.global().async { [self] in
            let phone = UserDefaults.standard.string(forKey: "phone")
            let ready = lines(["devices"], timeout: 3).filter { $0.count >= 2 && $0[1] == "device" && (phone == nil || belongs($0[0], to: phone!)) }
            var status = PhoneLink.keep ? "Looking for your phone…" : "Not connected", ok = false
            if let s = ready.map({ $0[0] }).min(by: { rank($0) < rank($1) }) {
                ok = lines(["-s", s, "shell", "echo ok"], timeout: 3).first?.first == "ok"
                if ok { status = isWifi(s) ? "Connected by Wi-Fi" : "Connected by cable" }
                else {
                    status = "Can't reach your phone"
                    if PhoneLink.isLink(s) { PhoneLink.disconnect() } // so everything reconnects once it's back
                }
            }
            DispatchQueue.main.async { [self] in
                guard mine == checks else { return }
                model.status = status
                model.reachable = ok
                Reach.shared.set(ok, now: true)
            }
        }
    }

    @objc private func clicked() {
        if panel.justClosed { return } // this click closed it
        Calls.shared.unhide()
        model.open = mirror?.isRunning == true && Trouble.shared.frozen == nil
        model.notify = UserDefaults.standard.bool(forKey: "notify")
        model.keep = PhoneLink.keep
        model.calls = UserDefaults.standard.bool(forKey: "calls")
        showSound()
        showSoundState()
        checkPhone()
        let f = item.button?.window?.frame ?? .zero
        panel.open(topLeft: NSPoint(x: f.midX - 140, y: f.minY - 4))
    }
}
