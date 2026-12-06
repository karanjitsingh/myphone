import Foundation

// The phone's sound on the Mac. It runs apart from the phone window, as a scrcpy with no window of its own, so it can
// come and go: while it runs, the phone is silent and the Mac plays its sound; once it stops, the phone plays again.
// By itself it plays while the phone is used on the Mac (the window open and not paused) and no call is on the Mac.
// Moving it by hand (the menus, or the My Phone app on the phone) holds until the window pauses, continues or closes.
// It starts only once the phone window shows its picture, and never close to another scrcpy starting (see Launches).
final class MacSound {
    static let shared = MacSound()
    static let enabled = true
    enum Choice { case auto, phone, mac }
    private var choice = Choice.auto
    private var process: Process?
    private var serial: String?
    private var failures: [Date] = []
    private var starting = false // waiting for its turn to launch
    var onChange = {}

    var playing: Bool { process?.isRunning == true }
    var available: Bool { MacSound.enabled && mirror?.isRunning == true && companion != nil && !viewOnly }

    // Call on the main thread whenever something it depends on changes.
    func update() {
        guard MacSound.enabled else { return }
        if wanted, let s = companion?.serial {
            if playing && serial != s { stop() } // the connection changed
            if !playing && !starting { start(s) }
        } else if playing {
            stop()
        }
        onChange()
    }

    private var wanted: Bool {
        switch choice {
        case .phone: return false
        case .mac: return available && !Calls.shared.onMac
        case .auto: return available && companion?.paused != true && !Calls.shared.onMac
        }
    }

    func move(toMac: Bool) {
        choice = toMac ? .mac : .phone
        logger.notice("sound: moved to the \(toMac ? "Mac" : "phone", privacy: .public)")
        update()
    }

    // Picking up the phone, or continuing on the Mac, decides again.
    func pausedChanged() {
        DispatchQueue.main.async { [self] in
            choice = .auto
            update()
        }
    }

    func windowClosed() {
        choice = .auto
        update()
    }

    private func start(_ serial: String) {
        // After the window is showing, so its scrcpy has finished starting.
        guard companion?.windowNumber != nil else {
            starting = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.starting = false; self.update() }
            return
        }
        let wait = Launches.reserve()
        if wait > 0 {
            starting = true
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { self.starting = false; self.launch(serial) }
            return
        }
        launch(serial)
    }

    // Launches unless, meanwhile, it's no longer wanted.
    private func launch(_ serial: String) {
        guard !playing, companion?.serial == serial, wanted else { onChange(); return }
        var args = ["--serial", serial, "--no-video", "--no-control", "--no-window", "--audio-source=output", "--port=27192:27199"]
        if PhoneLink.isLink(serial) { args.append("--force-adb-forward") } // the link has no "adb reverse"
        let p = makeProcess("scrcpy", args)
        p.standardOutput = scrcpyLog()
        p.standardError = p.standardOutput
        p.terminationHandler = { [weak self] p in
            DispatchQueue.main.async {
                guard let self = self, self.process === p else { return } // stopped on purpose
                self.process = nil
                self.onChange()
                // Ended by itself (the connection changed, or the phone took its sound back). Decide again shortly,
                // once any word from the phone has arrived; give up if it keeps failing.
                self.failures = self.failures.filter { $0.timeIntervalSinceNow > -30 } + [Date()]
                if self.failures.count <= 3 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.update() }
                }
            }
        }
        guard (try? p.run()) != nil else { return }
        process = p
        self.serial = serial
        logger.notice("sound: on the Mac")
    }

    private func stop() {
        guard let p = process else { return }
        process = nil
        close(p)
        logger.notice("sound: on the phone")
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
