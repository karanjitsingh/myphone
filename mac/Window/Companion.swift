import AppKit
import notify

// Follows the scrcpy window: covers it with a message when the phone sends a
// blank picture, and turns three-finger swipes into Back / Home.
final class Companion: NSObject {
    enum Blank { case none, asleep, passcode, hidden, paused, continuing }
    private(set) var paused = false
    // While paused, the video stream is ended to save the phone's battery; the window keeps its last picture
    // (see scroll.m) until a click starts a new stream (resumeStream in Mirror.swift).
    private(set) var streamCut = false
    private var current = Blank.none // what the phone itself reports
    private var touches: Process?
    private var touchBuffer = ""
    private var hiddenPackage = ""
    private var appNames: [String: String]?

    let serial: String
    private let pid: pid_t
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
    private var overAt = Date.distantPast
    private let prefs = UserDefaults.standard
    private(set) var lastFrame = NSRect.zero
    var windowNumber: Int? { phoneWindow()?.number }
    private var movedAt = Date.distantPast
    private var tick = 0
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
        super.init()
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
        // The message over the phone is drawn inside its window by window.m; clicks on it come here.
        notify_register_dispatch("local.myphone.overlay.click.\(pid)", &overlayClickToken, .main) { [weak self] _ in self?.clicked() }
        notify_register_dispatch("local.myphone.overlay.lock.\(pid)", &overlayLockToken, .main) { [weak self] _ in self?.lockFromPause() }
        // The navigation bar is drawn in the phone window by window.m; its presses come here.
        notify_register_dispatch("local.myphone.navkey.\(pid)", &navKeyToken, .main) { [weak self] t in
            var n: UInt64 = 0
            notify_get_state(t, &n)
            guard let self = self, !self.paused, (1...3).contains(n) else { return }
            self.send("input keyevent " + ["KEYCODE_BACK", "KEYCODE_HOME", "KEYCODE_APP_SWITCH"][Int(n) - 1])
        }
        notify_register_check("local.myphone.navbar.\(pid)", &navBarToken)
        showNavBar()
        buildMenu()
        applyAwake()
        // Keep the phone's on-screen keyboard out of the way while the Mac's keyboard is in use.
        phoneKeyboard(paused)
        if !viewOnly {
            drops = Drops(serial: serial, pid: pid)
            clipboard = Clipboard(serial: serial, pid: pid, drops: drops)
        }
        if paused { setNavKeys(2); show(.paused); cutStream(after: 1) } else { watchTouches() }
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
    // keepOverlay: leave the window's message up, for a window that stays on screen until the next one shows.
    func end(switching: Bool = false, keepOverlay: Bool = false) {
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
        if !keepOverlay { overlay(.none) }
        notify_cancel(overlayClickToken)
        notify_cancel(overlayLockToken)
        notify_cancel(navKeyToken)
        notify_cancel(navBarToken)
    }

    private var navKeyToken: Int32 = 0, navBarToken: Int32 = 0, overlayClickToken: Int32 = 0, overlayLockToken: Int32 = 0
    private var shown: [String: String] = [:]

    // Asks window.m to show a message over the phone, or none.
    private func overlay(_ b: Blank, title: String = "", detail: String = "") {
        let kind = ["none", "asleep", "passcode", "hidden", "paused", "continuing"][[Blank.none, .asleep, .passcode, .hidden, .paused, .continuing].firstIndex(of: b)!]
        let info = ["kind": kind, "title": title, "detail": detail]
        shown = info
        DistributedNotificationCenter.default().postNotificationName(Notification.Name("local.myphone.overlay.\(pid)"), object: nil,
                                                                     userInfo: info, deliverImmediately: true)
    }

    private func showNavBar() {
        notify_set_state(navBarToken, prefs.bool(forKey: "hideNavBar") ? 1 : 0)
        notify_post("local.myphone.navbar.\(pid)")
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
        model.onLandscape = { [weak self] in self?.toggleLandscape() }
        model.onMacSound = { [weak self] in
            MacSound.shared.move(toMac: !MacSound.shared.playing)
            self?.model.macSound = MacSound.shared.playing
        }
        model.onVolume = { [weak self] v in self?.setVolume(v) }
        model.onLock = { [weak self] in
            self?.menu.close()
            self?.send(Companion.lockScript)
        }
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
        showNavBar()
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
        model.landscape = lastFrame.width > lastFrame.height // sideways right now
        model.macSound = MacSound.shared.playing
        readVolume()
        menu.open()
    }

    func show(_ next: Blank) {
        blank = next
        switch next {
        case .none: overlay(.none)
        case .asleep: overlay(next, title: "Phone is asleep", detail: "Click to wake it")
        case .paused: overlay(next, title: "Paused", detail: "You're using your phone.")
        case .continuing: overlay(next, title: "Continuing…")
        case .passcode: overlay(next, title: "Enter your passcode", detail: "Type it on your keyboard, then press Return")
        case .hidden:
            let app = appNames?[hiddenPackage]
            overlay(next, title: app.map { "\($0) is hidden" } ?? "This app is hidden",
                    detail: "\(app ?? "It") doesn't allow mirroring. Open it on your phone instead.")
            if appNames == nil { loadAppNames() }
        }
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

    private func place() {
        guard let w = phoneWindow() else { setHover(false); return }
        if w.frame != lastFrame { lastFrame = w.frame; movedAt = Date() }
        else if Date().timeIntervalSince(movedAt) > 0.5 { saveWindow() }
        checkHover(w.frame)
        drops?.place(w.frame, above: w.number)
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
        notify_post("local.myphone.hover.\(pid)") // the traffic lights and navigation bar are drawn by window.m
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

    // Turns the phone sideways even with auto-rotate off, or back upright. Auto-rotate is saved on the phone meanwhile
    // and put back afterwards. Apps that fix their own orientation ignore this, as they do on the phone.
    private func toggleLandscape() {
        let on = !model.landscape
        model.landscape = on
        let saved = PhoneLink.remote + "/autorotate"
        send(on ? "[ -f \(saved) ] || settings get system accelerometer_rotation > \(saved); settings put system accelerometer_rotation 0; settings put system user_rotation 1"
                : "settings put system user_rotation 0; a=$(cat \(saved) 2>/dev/null); settings put system accelerometer_rotation ${a:-0}; rm -f \(saved)")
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
        MacSound.shared.pausedChanged()
        if let t = touches, t.isRunning { t.terminate() }
        menu.close()
        setNavKeys(2)
        phoneKeyboard(true)
        show(.paused)
        // After what still goes through scrcpy: the keyboard unplugging, and the phone's screen coming back on.
        cutStream(after: power ? 2.5 : 1)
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
        if streamCut { continueStream(); return }
        paused = false
        MacSound.shared.pausedChanged()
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
        if streamCut { continueStream(); return }
        paused = false
        MacSound.shared.pausedChanged()
        phoneKeyboard(false)
        setNavKeys(current == .hidden ? 2 : 0)
        NSRunningApplication(processIdentifier: pid)?.activate(options: [])
        if current == .asleep { wake() }
        else if prefs.bool(forKey: "screenOff") { notify_post("local.myphone.screenoff") }
        show(current)
        watchTouches()
    }

    // Ends the window's video stream on the phone. scrcpy keeps the window up on its last picture and reports the
    // connection lost, which the ConnectionWatcher ignores while streamCut is set. The sound runs apart (MacSound).
    private func cutStream(after delay: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self = self, self.paused, !self.streamCut, !self.closing, keepsLastPicture, mirror?.processIdentifier == self.pid else { return }
            // scrcpy keeps its last picture only once its window is up.
            guard self.windowNumber != nil else { self.cutStream(after: 1); return }
            self.streamCut = true
            if let s = self.status, s.isRunning { s.terminate() } // nothing to follow on the phone meanwhile
            self.send(stopWindowServer)
            logger.notice("window: stream paused")
        }
    }

    // A new stream replaces this window; it stays on its last picture until the new one shows.
    private func continueStream() {
        show(.continuing)
        if !resumeStream() { show(.paused) }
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

