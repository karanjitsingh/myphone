import Foundation

// The phone's sound on the Mac. It runs apart from the phone window, as a scrcpy with no window of its own, so it can
// come and go: while it runs, the phone is silent and the Mac plays its sound; once it stops, the phone plays again.
// By itself it plays while the phone is used on the Mac (the window open and not paused) and no call is on the Mac.
// Moving it by hand (the menus, or the My Phone app on the phone) holds until the window pauses, continues or closes.
// OFF for now: two scrcpy sessions at once over the encrypted link fail (each breaks the other while connecting),
// so the phone window carries the sound again, and this does nothing until the link handles that.
final class MacSound {
    static let shared = MacSound()
    static let enabled = false
    enum Choice { case auto, phone, mac }
    private var choice = Choice.auto
    private var process: Process?
    private var serial: String?
    private var failures: [Date] = []
    var onChange = {}

    var playing: Bool { process?.isRunning == true }
    var available: Bool { MacSound.enabled && mirror?.isRunning == true && companion != nil && !viewOnly }

    // Call on the main thread whenever something it depends on changes.
    func update() {
        guard MacSound.enabled else { return }
        let want: Bool
        switch choice {
        case .phone: want = false
        case .mac: want = available
        case .auto: want = available && companion?.paused != true
        }
        let s = companion?.serial
        if want && !Calls.shared.onMac, let s = s {
            if playing && serial != s { stop() } // the connection changed
            if !playing { start(s) }
        } else if playing {
            stop()
        }
        onChange()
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
        var args = ["--serial", serial, "--no-video", "--no-control", "--no-window", "--audio-source=output"]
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
