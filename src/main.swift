import AppKit
import notify

// Launch options: --background opens only the menu bar icon; --view-only mirrors without sound or control.
let viewOnly = CommandLine.arguments.contains("--view-only")
var reopenAfterSleep = false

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
