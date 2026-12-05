import AppKit
import notify

// Follows the scrcpy window: covers it with a message when the phone sends a
// blank picture, and turns three-finger swipes into Back / Home.
final class Companion: NSObject {
    enum Blank { case none, asleep, passcode, hidden, paused }
    private(set) var paused = false
    private var current = Blank.none // what the phone itself reports
    private var touches: Process?
    private var touchBuffer = ""
    private var hiddenPackage = ""
    private var appNames: [String: String]?

    private let serial: String
    private let pid: pid_t
    private let panel: NSPanel
    private let bar: NSPanel
    private let model = MenuModel()
    private lazy var menu = MenuPanel(MenuView(model: model))
    private var volumeMax = 15
    private var wantedVolume: Int?
    private var settingVolume = false
    private var awake: Process?
    private var navToken: Int32 = 0
    private var menuToken: Int32 = 0
    private var hoverToken: Int32 = 0
    private var hover = false
    private var moveToken: Int32 = 0
    private var keyboardToken: Int32 = 0
    private var closeToken: Int32 = 0, closingToken: Int32 = 0
    private(set) var closing = false // the window is closed; the phone is locking first
    private var locked = false
    var locksOnClose: Bool { !viewOnly && !paused && !locked && prefs.bool(forKey: "screenOff") }
    private var drops: Drops?
    private var clipboard: Clipboard?
    private var drag: (phone: NSPoint, bar: NSPoint, panel: NSPoint)? // where things were when a drag began
    private var overAt = Date.distantPast
    private let prefs = UserDefaults.standard
    private(set) var lastFrame = NSRect.zero
    var windowNumber: Int? { phoneWindow()?.number }
    private var movedAt = Date.distantPast
    private var tick = 0
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    private let lockButton = NavButton(frame: .zero)
    private var status: Process?
    private var timer: Timer?
    private var buffer = ""
    private var blank = Blank.none

    // Turning the screen off only locks after the phone's own delay, so set that to zero for a moment.
    private static let lockScript = #"""
    awake() { dumpsys power 2>/dev/null | grep -qE 'mWakefulness=(Awake|Dreaming)'; }
    locked() { dumpsys trust 2>/dev/null | grep '(current)' | grep -q 'deviceLocked=1'; }
    old=$(settings get secure lock_screen_lock_after_timeout)
    settings put secure lock_screen_lock_after_timeout 0
    awake || locked || { input keyevent KEYCODE_WAKEUP; sleep 0.5; }
    awake && input keyevent KEYCODE_POWER
    sleep 0.3
    echo off
    sleep 0.7
    case "$old" in ''|null) settings delete secure lock_screen_lock_after_timeout >/dev/null;; *) settings put secure lock_screen_lock_after_timeout "$old";; esac
    """#

    // Prints: <wakefulness> <1 if the phone's keyboard is open> <1 if locked> <flags of focused window> <its name>
    private static let script = #"""
    while :; do
      W=$(dumpsys power 2>/dev/null | grep -o 'mWakefulness=[A-Za-z]*' | head -1)
      F=$(dumpsys window 2>/dev/null | awk '/^ *Window #/ {id=$3} /^ *fl=/ {if (!(id in f)) f[id]=$1} /InsetsSource id=.*type=ime.* visible=true/ {k=1} /mImeShowing=true/ {k=1} /isKeyguardShowing=true/ {l=1} /mKeyguardOccluded=true/ {o=1} /mCurrentFocus=Window/ {sub(/.*mCurrentFocus=/,""); c=$1; n=$3} END {print k+0, (l && !o) ? 1 : 0, f[c], n}')
      echo "$W $F" || exit
      sleep 0.7
    done
    """#

    init(serial: String, pid: pid_t) {
        self.serial = serial
        self.pid = pid
        func makePanel() -> NSPanel {
            let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            return p
        }
        panel = makePanel()
        bar = makePanel()
        bar.alphaValue = 0
        super.init()

        let view = ClickView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor(white: 0.09, alpha: 1).cgColor
        view.layer?.cornerRadius = NavBar.corner
        view.onClick = { [weak self] in self?.clicked() }
        titleLabel.font = .systemFont(ofSize: 20, weight: .semibold)
        titleLabel.textColor = .white
        detailLabel.font = .systemFont(ofSize: 14)
        detailLabel.textColor = NSColor(white: 0.72, alpha: 1)
        detailLabel.alignment = .center
        detailLabel.isSelectable = false
        lockButton.attributedTitle = NSAttributedString(string: " Lock phone", attributes: [
            .foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 14, weight: .medium)])
        lockButton.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil)
        lockButton.imagePosition = .imageLeading
        lockButton.imageHugsTitle = true
        lockButton.contentTintColor = .white
        lockButton.isBordered = false
        lockButton.wantsLayer = true
        lockButton.layer?.backgroundColor = NSColor(white: 1, alpha: 0.22).cgColor
        lockButton.layer?.cornerRadius = 18
        lockButton.target = self
        lockButton.action = #selector(lockFromPause)
        view.button = lockButton
        let stack = NSStackView(views: [titleLabel, detailLabel, lockButton])
        stack.setCustomSpacing(18, after: detailLabel)
        stack.orientation = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            detailLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 240),
            lockButton.widthAnchor.constraint(equalToConstant: 140),
            lockButton.heightAnchor.constraint(equalToConstant: 36),
        ])
        panel.contentView = view
        bar.contentView = NavBar { [weak self] key in
            guard let self = self, !self.paused else { return }
            self.send("input keyevent " + key)
        }
    }

    func begin(paused startPaused: Bool) {
        paused = startPaused
        notify_register_check("local.myphone.nav", &navToken)
        notify_register_check("local.myphone.hover.\(pid)", &hoverToken)
        notify_register_check("local.myphone.move.\(pid)", &moveToken)
        notify_register_check("local.myphone.keyboard.\(pid)", &keyboardToken)
        notify_register_check("local.myphone.close.\(pid)", &closeToken)
        notify_set_state(closeToken, viewOnly ? 0 : 1)
        notify_register_dispatch("local.myphone.closing.\(pid)", &closingToken, .main) { [weak self] _ in self?.windowClosed() }
        notify_register_dispatch("local.myphone.menu", &menuToken, .main) { [weak self] _ in self?.openMenu() }
        buildMenu()
        applyAwake()
        // Keep the phone's on-screen keyboard out of the way while the Mac's keyboard is in use.
        phoneKeyboard(paused)
        if !viewOnly {
            drops = Drops(serial: serial, pid: pid)
            clipboard = Clipboard(serial: serial, pid: pid, drops: drops)
        }
        if paused { setNavKeys(2); show(.paused) } else { watchTouches() }
        let p = makeProcess("adb", ["-s", serial, "shell", Companion.script])
        let pipe = Pipe()
        p.standardOutput = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            let text = String(decoding: data, as: UTF8.self)
            DispatchQueue.main.async { self?.receive(text) }
        }
        try? p.run()
        status = p
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            // Follow closely while the window is moving, otherwise check less often.
            self.tick += 1
            if self.tick % 6 == 0 || Date().timeIntervalSince(self.movedAt) < 0.5 { self.place() }
        }
        startSwipes { [weak self] s in self?.swiped(s) }
    }

    // When only the connection is changing, the phone is left as it is.
    func end(switching: Bool = false) {
        timer?.invalidate()
        stopSwipes()
        menu.close()
        saveWindow()
        // If scrcpy ended by itself, lock the phone after it has finished restoring the screen. Not if it's in use.
        if !switching && locksOnClose { send("sleep 1.5\n" + Companion.lockScript) }
        notify_set_state(closeToken, 0)
        notify_cancel(closeToken)
        notify_cancel(closingToken)
        setNavKeys(0)
        if let t = touches, t.isRunning { t.terminate() }
        if !switching { phoneKeyboard(true) }
        setHover(false)
        notify_cancel(hoverToken)
        notify_cancel(moveToken)
        notify_cancel(keyboardToken)
        clipboard?.stop()
        drops?.stop()
        notify_cancel(navToken)
        notify_cancel(menuToken)
        if let a = awake, a.isRunning { a.terminate() }
        if let s = status, s.isRunning { s.terminate() }
        panel.orderOut(nil)
        bar.orderOut(nil)
    }

    private func receive(_ text: String) {
        buffer += text
        while let nl = buffer.firstIndex(of: "\n") {
            let parts = buffer[..<nl].split(separator: " ").map(String.init)
            buffer = String(buffer[buffer.index(after: nl)...])
            guard let wake = parts.first, wake.hasPrefix("mWakefulness=") else { continue }
            var next = Blank.none
            if wake != "mWakefulness=Awake" && wake != "mWakefulness=Dreaming" {
                next = .asleep
            } else if parts.count >= 4, parts[3].hasPrefix("fl="),
                      let flags = UInt64(parts[3].dropFirst(3), radix: 16), flags & 0x2000 != 0 { // FLAG_SECURE
                let name = parts.count >= 5 ? parts[4] : ""
                next = parts[2] == "1" || name.hasPrefix("NotificationShade") ? .passcode : .hidden
                hiddenPackage = name.contains("/") ? String(name.prefix { $0 != "/" }) : ""
            }
            // Navigation keys work only when nothing on the phone is taking text.
            let free = next != .passcode && parts.count >= 2 && parts[1] == "0"
            setNavKeys(paused || next == .hidden ? 2 : free ? 1 : 0)
            // Waking the phone lights its screen again, so turn it back off.
            if current == .asleep && next != .asleep && !paused && prefs.bool(forKey: "screenOff") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    if let self = self, !self.paused { notify_post("local.myphone.screenoff") }
                }
            }
            current = next
            show(paused ? .paused : next)
        }
    }

    // 0 = typing, 1 = navigation keys on, 2 = keyboard blocked
    private func setNavKeys(_ state: UInt64) {
        notify_set_state(navToken, state)
    }

    // Looked up once, the first time an app blocks mirroring.
    private func loadAppNames() {
        appNames = [:]
        let p = makeProcess("scrcpy", ["--serial", serial, "--list-apps"])
        let pipe = Pipe()
        p.standardOutput = pipe
        DispatchQueue.global().async { [weak self] in
            guard (try? p.run()) != nil else { return }
            let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            var names: [String: String] = [:]
            for line in text.split(separator: "\n") {
                let words = line.split(separator: " ")
                guard words.count >= 3, words[0] == "-" || words[0] == "*" else { continue }
                names[String(words.last!)] = words[1..<(words.count - 1)].joined(separator: " ")
            }
            DispatchQueue.main.async { self?.appNames = names }
        }
    }

    private func buildMenu() {
        model.onNavBar = { [weak self] in self?.toggleBar() }
        model.onAwake = { [weak self] in self?.toggleAwake() }
        model.onScreenOff = { [weak self] in self?.toggleScreen() }
        model.onVolume = { [weak self] v in self?.setVolume(v) }
        model.onLock = { [weak self] in
            self?.menu.close()
            self?.send(Companion.lockScript)
        }
        (panel.contentView as? ClickView)?.onRightClick = { [weak self] in self?.openMenu() }
        (bar.contentView as? NavBar)?.onRightClick = { [weak self] in self?.openMenu() }
        (bar.contentView as? NavBar)?.onDrag = { [weak self] in self?.dragged($0) }
        updateMenu()
    }

    private func updateMenu() {
        model.navBar = !prefs.bool(forKey: "hideNavBar")
        model.awake = prefs.bool(forKey: "keepAwake")
        model.screenOff = prefs.bool(forKey: "screenOff")
    }

    private func readVolume() {
        let p = makeProcess("adb", ["-s", serial, "shell", "cmd media_session volume --stream 3 --get"])
        let pipe = Pipe()
        p.standardOutput = pipe
        DispatchQueue.global().async { [weak self] in
            guard (try? p.run()) != nil else { return }
            let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            // "volume is 5 in range [0..15]"
            guard let at = text.range(of: "volume is ") else { return }
            let n = text[at.upperBound...].split { !$0.isNumber }.compactMap { Int($0) }
            guard n.count >= 3, n[2] > 0 else { return }
            DispatchQueue.main.async {
                guard let self = self, !self.settingVolume else { return }
                self.volumeMax = n[2]
                self.model.volume = Double(n[0]) / Double(n[2])
            }
        }
    }

    // Sends one change at a time, always finishing on the latest value.
    private func setVolume(_ v: Double) {
        wantedVolume = Int((v * Double(volumeMax)).rounded())
        sendVolume()
    }

    private func sendVolume() {
        guard !viewOnly, !settingVolume, let v = wantedVolume else { return }
        wantedVolume = nil
        settingVolume = true
        let p = makeProcess("adb", ["-s", serial, "shell", "cmd media_session volume --stream 3 --set \(v)"])
        DispatchQueue.global().async { [weak self] in
            if (try? p.run()) != nil { p.waitUntilExit() }
            DispatchQueue.main.async { self?.settingVolume = false; self?.sendVolume() }
        }
    }

    private func toggleBar() {
        prefs.set(!prefs.bool(forKey: "hideNavBar"), forKey: "hideNavBar")
        updateMenu()
        place()
    }

    private func toggleAwake() {
        prefs.set(!prefs.bool(forKey: "keepAwake"), forKey: "keepAwake")
        updateMenu()
        applyAwake()
    }

    private func toggleScreen() {
        let off = !prefs.bool(forKey: "screenOff")
        prefs.set(off, forKey: "screenOff")
        updateMenu()
        notify_post(off ? "local.myphone.screenoff" : "local.myphone.screenon")
    }

    // Sends a key that does nothing, so the phone's sleep timer keeps restarting.
    private func applyAwake() {
        if let a = awake, a.isRunning { a.terminate() }
        awake = nil
        guard !viewOnly, prefs.bool(forKey: "keepAwake") else { return }
        let p = makeProcess("adb", ["-s", serial, "shell", "while echo; do input keyevent 0; sleep 8; done"])
        p.standardOutput = Pipe() // so the loop dies if this app does
        try? p.run()
        awake = p
    }

    private func openMenu() {
        updateMenu()
        readVolume()
        menu.open()
    }

    func show(_ next: Blank) {
        blank = next
        // See-through while paused, solid when the picture underneath is blank.
        lockButton.isHidden = next != .paused
        panel.contentView?.layer?.backgroundColor = (next == .paused ? NSColor(white: 0, alpha: 0.6) : NSColor(white: 0.09, alpha: 1)).cgColor
        detailLabel.textColor = NSColor(white: next == .paused ? 0.92 : 0.72, alpha: 1)
        switch next {
        case .none: break
        case .asleep:
            titleLabel.stringValue = "Phone is asleep"
            detailLabel.stringValue = "Click to wake it"
        case .paused:
            titleLabel.stringValue = "Paused"
            detailLabel.stringValue = "You're using your phone. Click to continue here."
        case .passcode:
            titleLabel.stringValue = "Enter your passcode"
            detailLabel.stringValue = "Type it on your keyboard, then press Return"
        case .hidden:
            let app = appNames?[hiddenPackage]
            titleLabel.stringValue = app.map { "\($0) is hidden" } ?? "This app is hidden"
            detailLabel.stringValue = "\(app ?? "It") doesn't allow mirroring. Open it on your phone instead."
            if appNames == nil { loadAppNames() }
        }
        panel.ignoresMouseEvents = false // never let clicks through to a screen you can't see
        place()
    }

    private func phoneWindow() -> (number: Int, frame: NSRect)? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]],
              let screen = NSScreen.screens.first else { return nil }
        for w in list where (w[kCGWindowOwnerPID as String] as? pid_t) == pid && (w[kCGWindowLayer as String] as? Int) == 0 {
            guard let n = w[kCGWindowNumber as String] as? Int,
                  let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: b), r.width > 100, r.height > 100 else { continue }
            return (n, NSRect(x: r.minX, y: screen.frame.height - r.maxY, width: r.width, height: r.height))
        }
        return nil
    }

    // Remembers the upright window as "x y width height", measured from the screen's top left.
    private func saveWindow() {
        let f = lastFrame
        guard f.height > f.width, f.width > 100, let main = NSScreen.screens.first,
              !NSScreen.screens.contains(where: { $0.frame.height <= f.height }) else { return }
        let new = [f.minX, main.frame.height - f.maxY, f.width, f.height].map { Int($0) }
        let old = (prefs.string(forKey: "window") ?? "").split(separator: " ").compactMap { Int($0) }
        // Ignore tiny rounding differences so the size doesn't creep.
        if old.count == 4 && zip(old, new).allSatisfy({ abs($0 - $1) <= 3 }) { return }
        prefs.set(new.map(String.init).joined(separator: " "), forKey: "window")
    }

    // Moves the phone window along with the navigation bar. window.m does the moving, since it's scrcpy's window.
    private func dragged(_ by: NSPoint?) {
        guard let d = by else { drag = nil; return }
        if drag == nil {
            guard let f = phoneWindow()?.frame else { return }
            drag = (f.origin, bar.frame.origin, panel.frame.origin)
        }
        guard let s = drag else { return }
        let x = Int32((s.phone.x + d.x).rounded()), y = Int32((s.phone.y + d.y).rounded())
        notify_set_state(moveToken, UInt64(UInt32(bitPattern: x)) << 32 | UInt64(UInt32(bitPattern: y)))
        notify_post("local.myphone.move.\(pid)")
        bar.setFrameOrigin(NSPoint(x: s.bar.x + d.x, y: s.bar.y + d.y))
        panel.setFrameOrigin(NSPoint(x: s.panel.x + d.x, y: s.panel.y + d.y))
    }

    private func place() {
        // A drag whose end was missed (the bar was hidden or moved mid-drag) would otherwise stop the bar following for good.
        if drag != nil, NSEvent.pressedMouseButtons & 1 == 0 { drag = nil }
        if drag != nil { return }
        guard let w = phoneWindow() else { setHover(false); panel.orderOut(nil); bar.orderOut(nil); return }
        if w.frame != lastFrame { lastFrame = w.frame; movedAt = Date() }
        else if Date().timeIntervalSince(movedAt) > 0.5 { saveWindow() }
        if blank == .none {
            panel.orderOut(nil)
        } else {
            if panel.frame != w.frame { panel.setFrame(w.frame, display: true) }
            panel.order(.above, relativeTo: w.number)
        }
        checkHover(w.frame)
        drops?.place(w.frame, above: blank == .none ? w.number : panel.windowNumber)
        if prefs.bool(forKey: "hideNavBar") || (!hover && bar.alphaValue == 0) { bar.orderOut(nil); return }
        // Below the window, or over its bottom edge if there's no room on screen.
        var b = NSRect(x: w.frame.minX, y: w.frame.minY - NavBar.gap - NavBar.height, width: w.frame.width, height: NavBar.height)
        let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: w.frame.midX, y: w.frame.midY)) }
        if let s = screen, b.minY < s.visibleFrame.minY { b.origin.y = w.frame.minY }
        if bar.frame != b { bar.setFrame(b, display: true) }
        bar.order(.above, relativeTo: blank == .none ? w.number : panel.windowNumber)
    }

    // The floating controls show while the phone is in focus, or the mouse is over it, the controls or the space between them.
    private func checkHover(_ phone: NSRect) {
        let m = NSEvent.mouseLocation
        var zone = phone
        zone.size.height += NavBar.lights
        if !prefs.bool(forKey: "hideNavBar") {
            zone.origin.y -= NavBar.gap + NavBar.height
            zone.size.height += NavBar.gap + NavBar.height
        }
        // Outside the picture, only keep them up; another app's window may be there.
        if zone.contains(m) && (hover && !phone.contains(m) || isOurs(m)) { overAt = Date() }
        let focused = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        setHover(focused || Date().timeIntervalSince(overAt) < 0.35)
    }

    // Whether the frontmost window under the mouse belongs to My Phone or the phone window.
    private func isOurs(_ p: NSPoint) -> Bool {
        let n = NSWindow.windowNumber(at: p, belowWindowWithWindowNumber: 0)
        guard n > 0, let w = (CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(n)) as? [[String: Any]])?.first,
              let owner = w[kCGWindowOwnerPID as String] as? pid_t else { return false }
        return owner == pid || owner == getpid()
    }

    private func setHover(_ on: Bool) {
        guard on != hover else { return }
        hover = on
        notify_set_state(hoverToken, on ? 1 : 0) // the traffic lights are drawn by window.m
        notify_post("local.myphone.hover.\(pid)")
        bar.ignoresMouseEvents = !on
        NSAnimationContext.runAnimationGroup { c in
            c.duration = on ? 0.15 : 0.3
            bar.animator().alphaValue = on ? 1 : 0
        }
    }

    // scrcpy lights the phone's screen again as it closes, unless the phone is already asleep.
    private func windowClosed() {
        closing = true
        lockFirst { [pid] in notify_post("local.myphone.closed.\(pid)") }
    }

    // Locks the phone if it should be, then continues once its screen is off.
    func lockFirst(_ done: @escaping () -> Void) {
        guard locksOnClose else { done(); return }
        locked = true
        let p = makeProcess("adb", ["-s", serial, "shell", Companion.lockScript])
        let pipe = Pipe()
        p.standardOutput = pipe
        DispatchQueue.global(qos: .userInitiated).async {
            if (try? p.run()) != nil {
                limit(p, 8)
                _ = pipe.fileHandleForReading.availableData // "off"
            }
            DispatchQueue.main.async(execute: done)
        }
    }

    private func send(_ command: String) {
        guard !viewOnly else { return }
        let p = makeProcess("adb", ["-s", serial, "shell", command])
        try? p.run()
    }

    // The phone's on-screen keyboard: hidden while typing from the Mac, there when using the phone itself.
    private func phoneKeyboard(_ on: Bool) {
        send("settings put secure show_ime_with_hard_keyboard \(on ? 1 : 0)")
        notify_set_state(keyboardToken, on ? 1 : 0) // see keyboard.m
        notify_post("local.myphone.keyboard.\(pid)")
    }

    // Reads the phone's real touchscreen and side button. Clicks from the Mac don't show up here.
    private func watchTouches() {
        guard !viewOnly else { return }
        if let t = touches, t.isRunning { t.terminate() }
        touchBuffer = ""
        let p = makeProcess("adb", ["-s", serial, "shell", "-tt", "getevent -lq"])
        let pipe = Pipe()
        p.standardOutput = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            let text = String(decoding: data, as: UTF8.self)
            DispatchQueue.main.async {
                guard let self = self, self.touches === p else { return }
                var lines = (self.touchBuffer + text.replacingOccurrences(of: "\r", with: "")).components(separatedBy: "\n")
                self.touchBuffer = lines.removeLast()
                for l in lines where l.contains("DOWN") {
                    if l.contains("BTN_TOUCH") { self.pause(power: false); break }
                    if l.contains("KEY_POWER"), self.prefs.bool(forKey: "screenOff") { self.pause(power: true); break }
                }
            }
        }
        touches = p
        try? p.run()
    }

    private func pause(power: Bool) {
        guard !paused else { return }
        paused = true
        if let t = touches, t.isRunning { t.terminate() }
        menu.close()
        setNavKeys(2)
        phoneKeyboard(true)
        show(.paused)
        guard prefs.bool(forKey: "screenOff") else { return }
        if power {
            // The phone thinks it was awake, so that press put it to sleep. Wake it to its lock screen.
            send("sleep 0.6; input keyevent KEYCODE_WAKEUP")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                if self?.paused == true { notify_post("local.myphone.screenon") }
            }
        } else {
            notify_post("local.myphone.screenon")
        }
    }

    @objc private func lockFromPause() {
        guard paused else { return }
        send(Companion.lockScript)
        paused = false
        phoneKeyboard(false)
        setNavKeys(current == .hidden ? 2 : 0)
        show(current)
        watchTouches()
    }

    private func clicked() {
        notify_post("local.myphone.focus") // so typing goes to the phone window
        guard paused else {
            if blank == .asleep { wake() }
            return
        }
        paused = false
        phoneKeyboard(false)
        setNavKeys(current == .hidden ? 2 : 0)
        NSRunningApplication(processIdentifier: pid)?.activate(options: [])
        if current == .asleep { wake() }
        else if prefs.bool(forKey: "screenOff") { notify_post("local.myphone.screenoff") }
        show(current)
        watchTouches()
    }

    private func wake() {
        NSRunningApplication(processIdentifier: pid)?.activate(options: [])
        send("input keyevent KEYCODE_WAKEUP; wm dismiss-keyguard")
    }

    private func swiped(_ s: Swipe) {
        guard !paused, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let f = phoneWindow()?.frame, f.contains(NSEvent.mouseLocation) else { return }
        send("input keyevent " + (s == .up ? "KEYCODE_HOME" : "KEYCODE_BACK"))
    }
}

final class ClickView: NSView {
    var onClick: (() -> Void)?
    var onRightClick: (() -> Void)?
    override func rightMouseDown(with event: NSEvent) { onRightClick?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    weak var button: NSButton?
    override func hitTest(_ point: NSPoint) -> NSView? {
        if let b = button, !b.isHidden, b.bounds.contains(b.convert(point, from: superview)) { return b }
        return frame.contains(point) ? self : nil
    }
    override func mouseDown(with event: NSEvent) { onClick?() }
}
