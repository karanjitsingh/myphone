import AppKit
import notify

// The phone window: a scrcpy, opened, brought forward, and moved to another connection when this one drops.

var mirror: Process?
var companion: Companion?
var watcher: ConnectionWatcher?
var bridge: Bridge?
var busy = false // opening, open or switching
var switching = false // moving to another connection
var cancelled = false // the old window was closed while reconnecting
var replaced = Set<pid_t>() // scrcpy processes a newer one has taken over from
var wasFront = false
var previousApp: NSRunningApplication?

// What to carry over when the connection changes.
struct Resume {
    var phone: String
    var paused: Bool
    var frontmost: Bool
    var previousApp: NSRunningApplication?
    var tries = 0
    var old: Process? // still on screen, frozen on its last picture
    var avoid: String? // the connection that just dropped
}

// The phone window runs from a copy of scrcpy inside a small "My Phone" app, so the Dock, Mission Control and
// the app switcher show My Phone's name and icon rather than scrcpy's, or a blank file.
func namedCopy() -> URL? {
    let fm = FileManager.default, from = URL(fileURLWithPath: bin + "scrcpy").resolvingSymlinksInPath()
    let folder = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("local.myphone")
    let app = folder.appendingPathComponent("My Phone.app"), exe = app.appendingPathComponent("Contents/MacOS/My Phone")
    // Signing changes the copy, so remember which scrcpy it was made from instead of comparing files.
    let size = (try? fm.attributesOfItem(atPath: from.path)[.size] as? Int) ?? 0
    let source = "\(from.path) \(size) \(Bundle.main.bundleURL.path)"
    let stamp = folder.appendingPathComponent("My Phone.source") // outside the app, which is sealed
    if (try? String(contentsOf: stamp, encoding: .utf8)) == source, fm.isExecutableFile(atPath: exe.path) { return exe }
    try? fm.removeItem(at: folder.appendingPathComponent("My Phone")) // the old copy, from before it was an app
    try? fm.removeItem(at: app)
    do {
        try fm.createDirectory(at: exe.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: app.appendingPathComponent("Contents/Resources"), withIntermediateDirectories: true)
        try fm.copyItem(at: from, to: exe)
        if let icon = Bundle.main.url(forResource: "icon", withExtension: "icns") {
            try fm.copyItem(at: icon, to: app.appendingPathComponent("Contents/Resources/icon.icns"))
        }
        let info: [String: Any] = ["CFBundleExecutable": "My Phone", "CFBundleIdentifier": "local.myphone.window", "CFBundleName": "My Phone",
                                   "CFBundleIconFile": "icon", "CFBundlePackageType": "APPL", "NSHighResolutionCapable": true]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))
        let sign = Process()
        sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["--force", "--sign", "-", app.path] // seals the bundle so macOS accepts it as an app
        sign.standardError = FileHandle.nullDevice
        try sign.run()
        sign.waitUntilExit()
        try source.write(to: stamp, atomically: true, encoding: .utf8)
        return exe
    } catch {
        logger.notice("couldn't make the phone window's app: \(error.localizedDescription, privacy: .public)")
        return nil
    }
}

// Called when the connection drops or a better one appears. The old window stays up, blurred, until the new one is ready.
func switchConnection(_ link: Link, from serial: String, phone: String) {
    guard !switching, let p = mirror, p.isRunning, let c = companion else { return }
    switching = true
    cancelled = false
    showBridge(link)
    replaced.insert(p.processIdentifier)
    watcher?.stop()
    watcher = nil
    let r = Resume(phone: phone, paused: c.paused, frontmost: wasFront, previousApp: previousApp, old: p, avoid: link == .cable ? nil : serial)
    c.end(switching: true)
    companion = nil
    MacSound.shared.update()
    start(r)
}

func showBridge(_ link: Link) {
    guard bridge == nil, let c = companion, c.lastFrame.width > 0 else { return }
    previousApp = NSWorkspace.shared.frontmostApplication
    wasFront = previousApp?.processIdentifier == mirror?.processIdentifier
    bridge = Bridge(frame: c.lastFrame, link: link, inFront: wasFront, above: c.windowNumber)
}

// Ends the phone window's scrcpy server on the phone, leaving the sound's (MacSound), which runs with video=false.
let stopWindowServer = "for p in $(pgrep -f '[c]om.genymobile.scrcpy.Server'); do grep -q video=false /proc/$p/cmdline || kill $p; done"

// Whether the phone window keeps its last picture when its stream ends (scroll.m). It relies on this version's internals.
let keepsLastPicture = URL(fileURLWithPath: bin + "scrcpy").resolvingSymlinksInPath().path.contains("/5.0.1/")

// Starts a new stream for a window whose stream was ended while paused (Companion.cutStream), and continues on the Mac.
// The old window stays on its last picture until the new one has appeared, as when the connection changes.
// False if it can't now (already switching, or the window has gone).
@discardableResult func resumeStream() -> Bool {
    guard !switching, let p = mirror, p.isRunning, let c = companion, c.streamCut else {
        logger.notice("window: can't continue now (switching: \(switching))")
        return false
    }
    switching = true
    cancelled = false
    replaced.insert(p.processIdentifier)
    watcher?.stop()
    watcher = nil
    let phone = UserDefaults.standard.string(forKey: "phone") ?? phoneID(c.serial)
    let r = Resume(phone: phone, paused: false, frontmost: true, previousApp: nil, old: p)
    c.end(switching: true, keepOverlay: true)
    companion = nil
    MacSound.shared.update()
    logger.notice("window: stream continuing")
    start(r)
    return true
}

// Keeps the stand-in up until the new phone window has appeared.
func finishSwitch(_ r: Resume, link: Link, waited: Double = 0) {
    guard let window = companion?.windowNumber else {
        if waited > 10 || companion == nil { // didn't start; the exit handler retries or asks
            if waited > 10 { bridge?.close(); bridge = nil; switching = false; if let o = r.old { close(o) } }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { finishSwitch(r, link: link, waited: waited + 0.02) }
        return
    }
    bridge?.keep(above: window)
    switching = false
    if let o = r.old { close(o) }
    if !r.frontmost { r.previousApp?.activate(options: []) }
    let b = bridge
    b?.finish(link: link) { if bridge === b { bridge = nil } }
    // The old session turns the phone's screen back on as it closes.
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        if companion?.paused == false, UserDefaults.standard.bool(forKey: "screenOff") { notify_post("local.myphone.screenoff") }
    }
}

var focusAsked = Date.distantPast // when the phone window was last asked for

// macOS lets an app come forward only when the active app hands over. A click in the menu doesn't make
// My Phone active, so take the focus outright, then pass it to the phone window.
func bringForward(_ p: Process) {
    NSApp.activate(ignoringOtherApps: true)
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
        if let app = NSRunningApplication(processIdentifier: p.processIdentifier) {
            NSApp.yieldActivation(to: app)
            app.activate(from: .current, options: [])
        }
        notify_post("local.myphone.focus")
    }
}

// A window that's still opening can't take the focus yet, so wait until it's on screen.
func bringForwardWhenShown(_ p: Process, waited: Double = 0) {
    guard mirror === p, p.isRunning, waited < 20 else { return }
    if companion?.windowNumber != nil { bringForward(p); return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { bringForwardWhenShown(p, waited: waited + 0.1) }
}

var opening: Bridge? // "Looking for your phone", where the window will appear

// Opens the phone window, or brings it forward.
func openPhone() {
    if Setup.needed { Setup.shared.show(); return }
    if let p = mirror, p.isRunning, Trouble.shared.frozen == nil { bringForward(p); return }
    // Opening takes a few seconds. Take the focus now, while the click still counts, and pass it on once the window is up.
    NSApp.activate(ignoringOtherApps: true)
    focusAsked = Date()
    if Trouble.shared.frozen == nil, opening == nil {
        opening = Bridge.opening(at: phoneFrame()) { opening?.close(); opening = nil }
        opening?.found(!Reach.shared.gone) // already connected: only the picture is on its way
    }
    Trouble.shared.retry()
}

// Where the phone window opens, in AppKit coordinates.
func phoneFrame() -> NSRect {
    guard let s = NSScreen.screens.first else { return .zero }
    let saved = (UserDefaults.standard.string(forKey: "window") ?? "").split(separator: " ").compactMap { Int($0) }.map { CGFloat($0) }
    if saved.count == 4 {
        let r = NSRect(x: saved[0], y: s.frame.height - saved[1] - saved[3], width: saved[2], height: saved[3])
        if NSScreen.screens.contains(where: { $0.frame.contains(NSPoint(x: r.midX, y: r.maxY - 10)) }) { return r }
    }
    let v = s.visibleFrame, h = v.height - NavBar.lights - NavBar.height - NavBar.gap * 2
    return NSRect(x: v.midX - h * 0.23, y: v.maxY - NavBar.lights - h, width: h * 0.46, height: h)
}

func start(_ resume: Resume? = nil) {
    DispatchQueue.global().async {
        guard FileManager.default.isExecutableFile(atPath: bin + "scrcpy"),
              FileManager.default.isExecutableFile(atPath: bin + "adb") else {
            warn("scrcpy is missing", "Install scrcpy and android-platform-tools with Homebrew, then try again.", connection: false, resume)
            return
        }
        let found = findPhone(resume?.phone, avoid: resume?.avoid)
        if found.serial != nil { DispatchQueue.main.async { opening?.found() } }
        let stop: Bool = DispatchQueue.main.sync {
            guard resume != nil, cancelled else { return false }
            cancelled = false
            switching = false
            busy = false
            Trouble.shared.clear()
            return true
        }
        if stop { return }
        guard let serial = found.serial else {
            if found.unauthorized {
                warn("Approve this Mac on your phone", "Unlock your phone and tap Allow on the USB debugging prompt. If there's no prompt, unplug the cable and plug it back in.", resume)
            } else {
                warn("Can't reach your phone", "Make sure your phone is on and on the same Wi-Fi as this Mac. If it restarted, open My Phone on the phone and tap Reconnect, or plug it in.", resume)
            }
            return
        }
        let phone = resume?.phone ?? phoneID(serial)
        if !phone.isEmpty { UserDefaults.standard.set(phone, forKey: "phone") }
        var args = ["--serial", serial, "--window-title", "My Phone", "--port=27183:27191", // the sound uses 27192 on
                    "--shortcut-mod=lalt,lsuper,rsuper", "--max-size=1920", "--max-fps=60", "--video-bit-rate=6M"]
        args += viewOnly ? ["--no-control", "--no-audio", "--no-power-on"] : ["--keyboard=uhid", "--no-audio"] // the sound runs apart: MacSound
        if PhoneLink.isLink(serial) { args += ["--force-adb-forward"] } // the link has no "adb reverse"
        DispatchQueue.main.sync {
            // Leave room under the window for the navigation bar.
            guard let s = NSScreen.screens.first else { return }
            let top = s.frame.maxY - s.visibleFrame.maxY + NavBar.lights
            let room = s.visibleFrame.height - NavBar.lights - NavBar.height - NavBar.gap * 2
            let saved = (UserDefaults.standard.string(forKey: "window") ?? "").split(separator: " ").compactMap { Int($0) }
            if saved.count == 4, NSScreen.screens.contains(where: {
                $0.frame.contains(NSPoint(x: CGFloat(saved[0] + saved[2] / 2), y: s.frame.height - CGFloat(saved[1]) - 10))
            }) {
                args += ["--window-x=\(saved[0])", "--window-y=\(saved[1])", "--window-width=\(saved[2])", "--window-height=\(saved[3])"]
            } else {
                args += ["--window-y=\(Int(top))", "--window-height=\(Int(room))"]
            }
        }
        if !viewOnly, resume?.paused != true, UserDefaults.standard.bool(forKey: "screenOff") { args += ["--turn-screen-off"] }
        let p = makeProcess("scrcpy", args)
        p.standardOutput = scrcpyLog()
        p.standardError = p.standardOutput
        if let c = namedCopy() { p.executableURL = c }
        if let icons = Bundle.main.resourcePath { p.environment?["SCRCPY_ICON_DIR"] = icons + "/icons" }
        if let lib = Bundle.main.path(forResource: "scroll", ofType: "dylib") {
            p.environment?["DYLD_INSERT_LIBRARIES"] = lib
            // Change with: defaults write local.myphone scroll -float 0.7
            let speed = UserDefaults.standard.double(forKey: "scroll")
            p.environment?["MYPHONE_SCROLL"] = String(speed > 0 ? speed : 1.0)
        }
        if resume?.frontmost == false { p.environment?["SDL_WINDOW_ACTIVATE_WHEN_SHOWN"] = "0" }
        if keepsLastPicture { p.environment?["MYPHONE_FREEZE"] = "1" }
        // Stop the old session on the phone first, so the two don't compete for sound.
        // Only the window's: the sound's (video=false) runs on.
        if resume?.old != nil { quiet(["-s", serial, "shell", stopWindowServer + "; sleep 0.3"]) }
        let turn = Launches.reserve() // never right after another scrcpy started; see Launches
        if turn > 0 { Thread.sleep(forTimeInterval: turn) }
        let launched = Date()
        do { try p.run() } catch {
            warn("Couldn't start scrcpy", error.localizedDescription, connection: false, resume)
            return
        }
        DispatchQueue.main.sync {
            mirror = p
            cancelled = false
            companion = Companion(serial: serial, pid: p.processIdentifier)
            companion?.begin(paused: resume?.paused ?? false)
            MacSound.shared.update()
            watcher = ConnectionWatcher(serial: serial, phone: phone, pid: p.processIdentifier) { switchConnection($0, from: serial, phone: phone) }
            Trouble.shared.clear(whenOpen: p)
            if let o = opening { opening = nil; o.closeWhenShown(p.processIdentifier) }
            if Date().timeIntervalSince(focusAsked) < 30 { // asked for, not reopening by itself
                focusAsked = .distantPast
                bringForwardWhenShown(p)
            }
            if let r = resume { finishSwitch(r, link: isWifi(serial) ? .wifi : .cable) }
        }
        p.waitUntilExit()
        let status = p.terminationReason == .exit ? p.terminationStatus : 0
        let ranFor = Date().timeIntervalSince(launched)
        logger.notice("window: scrcpy ended, \(p.terminationReason == .exit ? "status" : "signal", privacy: .public) \(p.terminationStatus) after \(Int(ranFor)) s")
        var next: Resume?
        var taken = false
        DispatchQueue.main.sync {
            if replaced.remove(p.processIdentifier) != nil {
                taken = true
                Trouble.shared.closed(p)
                // Closed by the user while still looking for the phone.
                if switching, companion == nil, p.terminationReason == .exit, p.terminationStatus == 0 {
                    cancelled = true
                    bridge?.close()
                    bridge = nil
                }
                return
            }
            watcher?.stop()
            watcher = nil
            // 2 means the phone disconnected; 1 can too, if it had been working.
            let tries = ranFor > 5 ? 0 : (resume?.tries ?? 0) + 1
            if companion?.closing != true, status == 2 || (status == 1 && ranFor > 5) || (resume != nil && status == 1 && tries <= 3) {
                if bridge == nil { showBridge(.searching) }
                next = Resume(phone: phone, paused: companion?.paused ?? false, frontmost: wasFront, previousApp: previousApp,
                              tries: tries, old: ranFor > 5 ? nil : resume?.old)
            }
            companion?.end(switching: next != nil)
            companion = nil
            if next == nil { MacSound.shared.windowClosed() } else { MacSound.shared.update() }
        }
        if taken { return }
        if let n = next {
            if n.tries > 1 { Thread.sleep(forTimeInterval: 1) }
            start(n)
        } else if status == 1 {
            warn("Couldn't open your phone", "Unlock your phone, check it's still connected, and try again.", connection: false, resume)
        } else {
            DispatchQueue.main.async { busy = false } // stay in the menu bar
            if !PhoneLink.keep, PhoneLink.isLink(serial) { PhoneLink.disconnect() }
        }
    }
}

// scrcpy deletes its server file from the phone just after it starts. A second scrcpy starting at that moment finds
// the file gone and fails (tested: 4 of 10 at half a second apart; all passed together or 3 seconds apart). So every
// scrcpy launch, the window's and the sound's, takes a turn at least 3 seconds after the last.
enum Launches {
    private static var last = Date.distantPast
    private static let lock = NSLock()

    // Seconds to wait before launching. Reserves the turn, so call it only when about to launch.
    static func reserve() -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        let at = max(Date(), last.addingTimeInterval(3))
        last = at
        return at.timeIntervalSinceNow
    }
}
