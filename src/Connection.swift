import AppKit
import notify

// The same phone can be reachable over USB and Wi-Fi at once; adb lists each as its own device.
func isWifi(_ serial: String) -> Bool { serial.contains("._adb-tls") || serial.contains(":") }

func belongs(_ serial: String, to phone: String) -> Bool {
    if serial == phone || serial.hasPrefix("adb-\(phone)-") { return true }
    if PhoneLink.isLink(serial) { return PhoneLink.phone == phone }
    return serial.contains(":") && phoneID(serial) == phone
}

func phoneID(_ serial: String) -> String {
    lines(["-s", serial, "shell", "getprop", "ro.serialno"]).first?.first ?? ""
}

// Cable first, then Wi-Fi, then emulators.
func rank(_ serial: String) -> Int { serial.hasPrefix("emulator-") ? 2 : isWifi(serial) ? 1 : 0 }

// Notices when the current connection drops, or when a cable becomes available while on Wi-Fi.
final class ConnectionWatcher {
    private let serial: String, phone: String
    private let onChange: (Link) -> Void // what we're moving to
    private var lostToken: Int32 = 0
    private var tracker: Process?
    private var stopped = false

    init(serial: String, phone: String, pid: pid_t, onChange: @escaping (Link) -> Void) {
        self.serial = serial
        self.phone = phone
        self.onChange = onChange
        // scrcpy reports a lost connection before adb does.
        notify_register_dispatch("local.myphone.lost.\(pid)", &lostToken, .main) { [weak self] _ in
            if let self = self, !self.stopped { self.onChange(isWifi(serial) ? .searching : .wifi) }
        }
        track()
    }

    func stop() {
        stopped = true
        notify_cancel(lostToken)
        if let t = tracker, t.isRunning { t.terminate() }
    }

    private func track() {
        let p = makeProcess("adb", ["track-devices"]) // prints whenever the device list changes
        let pipe = Pipe()
        p.standardOutput = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let ended = h.availableData.isEmpty
            if ended { h.readabilityHandler = nil }
            DispatchQueue.main.async {
                guard let self = self, !self.stopped else { return }
                self.check(after: 0.3, upgrade: false)
                self.check(after: 1.8, upgrade: true) // let a new cable connection settle first
                if ended { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { if !self.stopped { self.track() } } }
            }
        }
        tracker = p
        try? p.run()
    }

    private func check(after delay: Double, upgrade: Bool) {
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self = self, !self.stopped else { return }
            let ready = lines(["devices"]).filter { $0.count >= 2 && $0[1] == "device" }.map { $0[0] }
            var link: Link?
            let other = ready.filter { $0 != self.serial && belongs($0, to: self.phone) }.min { rank($0) < rank($1) }
            if !ready.contains(self.serial) { link = other.map { isWifi($0) ? .wifi : .cable } ?? .searching }
            else if upgrade, isWifi(self.serial), ready.contains(self.phone) { link = .cable }
            if let l = link { DispatchQueue.main.async { if !self.stopped { self.onChange(l) } } }
        }
    }
}
