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
            // Not when the stream was ended on purpose while paused.
            if let self = self, !self.stopped, companion?.streamCut != true { self.onChange(isWifi(serial) ? .searching : .wifi) }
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
