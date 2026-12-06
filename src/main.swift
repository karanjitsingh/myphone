import AppKit
import notify

let bin = "/opt/homebrew/bin/"
// Launch options: --background opens only the menu bar icon; --view-only mirrors without sound or control.
let viewOnly = CommandLine.arguments.contains("--view-only")
var mirror: Process?
var companion: Companion?
var watcher: ConnectionWatcher?
var bridge: Bridge?
var busy = false // opening, open or switching
var reopenAfterSleep = false
var switching = false // moving to another connection
var cancelled = false // the old window was closed while reconnecting
var replaced = Set<pid_t>() // scrcpy processes a newer one has taken over from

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

// scrcpy's own messages, for finding out why a session ended: ~/Library/Logs/My Phone/scrcpy.log
func scrcpyLog() -> FileHandle {
    let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/My Phone")
    let url = dir.appendingPathComponent("scrcpy.log")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    if let a = try? FileManager.default.attributesOfItem(atPath: url.path), (a[.size] as? Int ?? 0) > 2_000_000 { try? FileManager.default.removeItem(at: url) }
    if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
    guard let h = try? FileHandle(forWritingTo: url) else { return FileHandle.nullDevice }
    h.seekToEndOfFile()
    return h
}

func makeProcess(_ tool: String, _ args: [String]) -> Process {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: bin + tool)
    p.arguments = args
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = bin + ":/usr/bin:/bin:/usr/sbin:/sbin"
    // Lets adb keep sending without waiting for each piece to be confirmed, so Wi-Fi round trips don't slow the video.
    // It only applies to an adb server started with it; see restartAdbIfSlow.
    env["ADB_BURST_MODE"] = "1"
    p.environment = env
    p.standardInput = FileHandle.nullDevice
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    return p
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

// An adb server started some other way (another app, or before this setting existed) doesn't use burst mode,
// which makes the phone several times slower over Wi-Fi. Restart it once so it does.
func restartAdbIfSlow() {
    let status = lines(["server-status"]).joined().joined()
    guard status.contains("burst_mode: false") else { return }
    quiet(["kill-server"])
    quiet(["start-server"])
    logger.notice("restarted adb in burst mode")
}

func pkill(_ args: [String]) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
    p.arguments = args
    if (try? p.run()) != nil { p.waitUntilExit() }
}

// After the Mac sleeps, adb can wait forever on a connection that no longer works.
func limit(_ p: Process, _ seconds: Double) {
    DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { if p.isRunning { p.terminate() } }
}

func quiet(_ args: [String], timeout: Double = 15) {
    let p = makeProcess("adb", args)
    if (try? p.run()) != nil { limit(p, timeout); p.waitUntilExit() }
}

// False if adb lists the phone but it doesn't answer; that also resets the connection.
func answers(_ serial: String) -> Bool {
    if lines(["-s", serial, "shell", "echo ok"], timeout: 4).first?.first == "ok" { return true }
    quiet(["-s", serial, "reconnect"], timeout: 4)
    return false
}

func lines(_ args: [String], timeout: Double = 10) -> [[String]] {
    let p = makeProcess("adb", args)
    let pipe = Pipe()
    p.standardOutput = pipe
    guard (try? p.run()) != nil else { return [] }
    limit(p, timeout)
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: data, as: UTF8.self).split(separator: "\n")
        .map { $0.split(separator: "\t").map { $0.trimmingCharacters(in: .whitespaces) } }
}

// Returns a ready device's serial, or whether one is waiting for approval.
func findPhone(_ phone: String?, avoid: String? = nil) -> (serial: String?, unauthorized: Bool) {
    quiet(["start-server"])
    var unauthorized = false, dead = 0
    for attempt in 0..<24 {
        let devices = lines(["devices"]).filter { $0.count >= 2 }
        // A dropped connection can stay listed for a moment.
        let ready = devices.filter { $0[1] == "device" && (attempt > 5 || $0[0] != avoid) && (phone == nil || belongs($0[0], to: phone!)) }
        if let d = ready.min(by: { rank($0[0]) < rank($1[0]) }) {
            if answers(d[0]) { return (d[0], false) }
            dead += 1
            if dead == 3 { break }
            Thread.sleep(forTimeInterval: 1.5)
            continue
        }
        unauthorized = devices.contains { $0[1] == "unauthorized" }
        if attempt == 2 { PhoneLink.connect() } // the phone was asked for, so connect even if Keep connected is off
        // Nothing that could be the phone: no cable, the link not answering, no wireless debugging. Say so soon.
        if attempt >= 10, !unauthorized, !devices.contains(where: { !PhoneLink.isLink($0[0]) || $0[1] != "offline" }),
           !lines(["mdns", "services"]).contains(where: { $0.count >= 3 && $0[1].contains("_adb-tls-connect") }) { break }
        // adb normally reconnects to paired phones by itself; nudge it if not.
        if attempt >= 6 && attempt % 2 == 0 {
            for s in lines(["mdns", "services"]) where s.count >= 3 && s[1].contains("_adb-tls-connect") {
                quiet(["connect", s[2]])
            }
        }
        Thread.sleep(forTimeInterval: 0.5)
    }
    return (nil, unauthorized)
}

// Shows the problem on the menu bar icon, and over the phone window if one is still open.
func warn(_ title: String, _ detail: String, connection: Bool = true, _ resume: Resume? = nil) {
    DispatchQueue.main.async { Trouble.shared.show(Problem(title: title, detail: detail, connection: connection), resume) }
}

var wasFront = false
var previousApp: NSRunningApplication?

func close(_ p: Process) {
    if p.isRunning { p.terminate() }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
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

// Opens the phone window, or brings it forward.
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
        // Freezing the last picture relies on this version's internals.
        if URL(fileURLWithPath: bin + "scrcpy").resolvingSymlinksInPath().path.contains("/5.0.1/") { p.environment?["MYPHONE_FREEZE"] = "1" }
        // Stop the old session on the phone first, so the two don't compete for sound.
        if resume?.old != nil { quiet(["-s", serial, "shell", "pkill -f '[c]om.genymobile.scrcpy.Server'; sleep 0.3"]) }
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

class Delegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ n: Notification) {
        // adb helpers outlive a killed app and would keep polling the phone, so clear any left from last time.
        pkill(["-P", "1", "-f", "adb -s .* shell (while|logcat -b events|-tt getevent)"])
        signal(SIGTERM, SIG_IGN)
        signal(SIGPIPE, SIG_IGN) // writing to a helper that just ended
        term.setEventHandler {
            pkill(["-P", "\(getpid())", "-x", "adb"])
            exit(0)
        }
        term.resume()
        status = StatusItem()
        // While the window is open, the phone sends its sound to the Mac instead of playing it. If the Mac sleeps with the
        // window open, the phone can stay silent, so close it first (like clicking close) and open it again on waking.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            guard let p = mirror, p.isRunning, companion != nil else { return }
            reopenAfterSleep = true
            notify_post("local.myphone.quit.\(p.processIdentifier)")
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            guard reopenAfterSleep else { return }
            reopenAfterSleep = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if mirror?.isRunning != true { openPhone() } }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { _ in
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
                guard let phone = UserDefaults.standard.string(forKey: "phone") else { return }
                for d in lines(["devices"]) where d.count >= 2 && d[1] == "device" && isWifi(d[0]) && belongs(d[0], to: phone) {
                    logger.notice("woke up, phone answers: \(answers(d[0]))")
                }
            }
        }
        if UserDefaults.standard.bool(forKey: "calls") { Calls.askForMicrophone() } // macOS can forget after an update
        DispatchQueue.global().async {
            restartAdbIfSlow()
            DispatchQueue.main.async {
                if !CommandLine.arguments.contains("--background") { openPhone() }
                if !Setup.needed { PhoneNotifications.shared.start() } // also listens for Send to Mac
            }
        }
    }
    private var status: StatusItem?
    private let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows f: Bool) -> Bool {
        openPhone()
        return false
    }
    func applicationShouldTerminate(_ a: NSApplication) -> NSApplication.TerminateReply {
        guard let c = companion, c.locksOnClose, mirror?.isRunning == true else { return .terminateNow }
        c.lockFirst { NSApp.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
    func applicationWillTerminate(_ n: Notification) {
        PhoneNotifications.shared.stop()
        watcher?.stop()
        companion?.end()
        if let p = mirror, p.isRunning { p.terminate() }
        if let p = Trouble.shared.frozen?.old, p.isRunning { p.terminate() }
    }
}

if CommandLine.arguments.contains("--test-sound") { CallAudio.test(); exit(0) }
UserDefaults.standard.register(defaults: ["screenOff": true, "notify": true, "keepConnected": true])
let delegate = Delegate()
NSApplication.shared.delegate = delegate
NSApp.setActivationPolicy(.accessory)
NSApp.run()
