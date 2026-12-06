import AppKit
import UserNotifications
import os

let logger = Logger(subsystem: "local.myphone", category: "app") // never logs notification text

// Names of the phone's apps, remembered between launches.
enum AppNames {
    private static let lock = NSLock()
    private static var refreshed = false

    static func name(_ package: String, serial: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        var names = UserDefaults.standard.dictionary(forKey: "appNames") as? [String: String] ?? [:]
        if names[package] == nil && !refreshed {
            refreshed = true
            let p = makeProcess("scrcpy", ["--serial", serial, "--list-apps"])
            let pipe = Pipe()
            p.standardOutput = pipe
            if (try? p.run()) != nil {
                for line in String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n") {
                    let w = line.split(separator: " ")
                    if w.count >= 3, w[0] == "-" || w[0] == "*" { names[String(w.last!)] = w[1..<(w.count - 1)].joined(separator: " ") }
                }
                UserDefaults.standard.set(names, forKey: "appNames")
            }
        }
        return names[package] ?? package
    }
}

// Shows the phone's notifications on the Mac, with or without the phone window open.
final class PhoneNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = PhoneNotifications()
    private let center = UNUserNotificationCenter.current()
    private let work = DispatchQueue(label: "notifications")
    private var generation = 0
    private var stream: Process?
    private var serial: String? // while listening
    private var pending = Set<String>()
    private var shown: [String: String] = [:] // key -> last text, to skip repeats
    private let ignored: Set<String> = ["android", "com.android.systemui"]

    func start() {
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { ok, error in
            logger.notice("notifications allowed: \(ok) \(error?.localizedDescription ?? "", privacy: .public)")
        }
        generation += 1
        let g = generation
        Thread.detachNewThread { [self] in
            var misses = 0
            while g == generation {
                let phone = UserDefaults.standard.string(forKey: "phone")
                let ready = lines(["devices"]).filter { $0.count >= 2 && $0[1] == "device" && (phone == nil || belongs($0[0], to: phone!)) }
                if let s = ready.map({ $0[0] }).min(by: { rank($0) < rank($1) }) {
                    misses = 0
                    listen(s)
                    Reach.shared.set(false)
                    Thread.sleep(forTimeInterval: 1)
                } else {
                    Reach.shared.set(false)
                    misses += 1
                    if misses % 4 == 1, PhoneLink.keep { PhoneLink.connect() }
                    if misses % 4 == 0, let id = phone {
                        for m in lines(["mdns", "services"]) where m.count >= 3 && m[0].hasPrefix("adb-\(id)-") && m[1].contains("_adb-tls-connect") {
                            quiet(["connect", m[2]])
                        }
                    }
                    Thread.sleep(forTimeInterval: misses < 10 ? 3 : 10)
                }
            }
        }
    }

    func stop() {
        generation += 1
        if let s = stream, s.isRunning { s.terminate() }
    }

    // Blocks until the connection drops.
    private func listen(_ serial: String) {
        let p = makeProcess("adb", ["-s", serial, "shell",
            "logcat -b events -b main -v brief -T \"$(date +'%m-%d %H:%M:%S.000')\" -s notification_enqueue:I notification_canceled:I wm_finish_activity:I MyPhoneSound:I"])
        let pipe = Pipe()
        p.standardOutput = pipe
        guard (try? p.run()) != nil else { return }
        stream = p
        logger.notice("listening for notifications")
        Reach.shared.set(true)
        Inbox.collect(serial) // anything shared while the Mac was away
        if !PhoneLink.isLink(serial) { DispatchQueue.global().async { PhoneLink.start(serial) } } // so the phone can be reached without it
        else {
            work.async { PhoneLink.stopWirelessDebugging() } // the Send to Mac app may have turned it on after a restart
            DispatchQueue.global().async { PhoneLink.start(serial) } // updates the program over the link if needed
        }
        self.serial = serial
        findCall()
        var buffer = Data()
        while true {
            let d = pipe.fileHandleForReading.availableData
            if d.isEmpty { break }
            buffer.append(d)
            while let nl = buffer.firstIndex(of: 10) {
                let line = String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self)
                buffer = Data(buffer[buffer.index(after: nl)...])
                event(line, serial)
            }
        }
        p.waitUntilExit()
        self.serial = nil
        logger.notice("notification stream ended")
    }

    // Picks up a call that was already going.
    func findCall() {
        guard UserDefaults.standard.bool(forKey: "calls"), let serial = serial else { return }
        work.async { [self] in
            let p = makeProcess("adb", ["-s", serial, "shell",
                // A phone call, or an app's call (WhatsApp and the like only show as calling-mode sound).
                "{ dumpsys telephony.registry | grep -qE '^ *mCallState=[12]' || dumpsys audio | grep -q 'Actual mode = MODE_IN_COMMUNICATION'; } && dumpsys notification --noredact"])
            let pipe = Pipe()
            p.standardOutput = pipe
            guard (try? p.run()) != nil else { return }
            limit(p, 10)
            let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            guard !text.isEmpty else { return } // no call
            let call = text.components(separatedBy: "NotificationRecord(").dropFirst().first { $0.contains("category=call") }
            Calls.shared.begin(serial, name: call.flatMap { extra("title", $0) } ?? "", rings: false)
        }
    }

    private func event(_ line: String, _ serial: String) {
        if line.contains("MyPhoneSound") { // the My Phone app on the phone moved the sound
            let what = line.split(separator: ":").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            DispatchQueue.main.async {
                switch what {
                case "mac": MacSound.shared.move(toMac: true)
                case "phone": MacSound.shared.move(toMac: false)
                case "callmac": Calls.shared.talkOnMac()
                case "callphone": Calls.shared.moveBack()
                default: break
                }
            }
            return
        }
        if line.contains("wm_finish_activity") { // a screen closed; Send to Mac's closes once it's ready
            if line.contains("local.myphone.share/") { Inbox.collect(serial) }
            return
        }
        guard UserDefaults.standard.bool(forKey: "notify") else { return }
        guard let open = line.firstIndex(of: "[") else { return }
        let fields = line[line.index(after: open)...].split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        if line.contains("notification_canceled") {
            if let key = fields.first { center.removeDeliveredNotifications(withIdentifiers: [key]) }
            return
        }
        guard fields.count > 3 else { return }
        let package = fields[2]
        // The name goes into a shell command, so accept only real package names.
        guard !ignored.contains(package), package.range(of: "^[A-Za-z0-9_.]+$", options: .regularExpression) != nil else { return }
        work.async { [self] in
            guard pending.insert(package).inserted else { return }
            work.asyncAfter(deadline: .now() + 0.4) { [self] in
                pending.remove(package)
                fetch(package, serial)
            }
        }
    }

    private func fetch(_ package: String, _ serial: String) {
        let p = makeProcess("adb", ["-s", serial, "shell",
            "date +%s%3N; settings get global mode_ringer; dumpsys notification --noredact | awk '/NotificationRecord\\(/ {k = index($0, \"pkg=\(package) \") > 0} k' | head -c 300000"])
        let pipe = Pipe()
        p.standardOutput = pipe
        guard (try? p.run()) != nil else { return }
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let records = text.components(separatedBy: "NotificationRecord(")
        let head = records[0].split(separator: "\n").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard let now = head.first else { return }
        let rings = head.count < 2 || head[1] == 2 // stay quiet when the phone is on silent or vibrate
        for r in records.dropFirst() { show(r, package, serial, now, rings) }
    }

    private func match(_ pattern: String, _ s: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }

    private func extra(_ name: String, _ s: String) -> String? {
        // Values can span lines; they end where the next entry starts.
        match("android\\.\(name)=\\w+ \\((.*?)\\)\\n\\s+(?:[\\w.]+=|\\})", s)
    }

    private func show(_ r: String, _ package: String, _ serial: String, _ now: Int, _ rings: Bool) {
        guard let key = match("\\n\\s+key=([^\\n]+)", r), key.hasPrefix("0|"), // skips Secure Folder and work profiles
              let updated = match("mUpdateTimeMs=(\\d+)", r).flatMap({ Int($0) }), now - updated < 15000,
              !r.contains("mIntercept=true") else { return } // Do Not Disturb
        if r.contains("category=call"), UserDefaults.standard.bool(forKey: "calls") {
            Calls.shared.begin(serial, name: extra("title", r) ?? "", rings: rings)
        }
        guard let importance = match("importance=(\\d)", r).flatMap({ Int($0) }), importance >= 3 else { return } // silent ones stay silent
        let flags = match("\\n\\s+flags=([^\\n]*)", r) ?? ""
        let bits = flags.hasPrefix("0x") ? Int(flags.dropFirst(2), radix: 16) ?? 0 : Int(flags) ?? 0
        func has(_ name: String, _ bit: Int) -> Bool { flags.contains(name) || bits & bit != 0 }
        if has("ONGOING", 0x2) || has("FOREGROUND_SERVICE", 0x40) || has("GROUP_SUMMARY", 0x200) { return }
        let title = extra("title", r) ?? "", body = extra("bigText", r) ?? extra("text", r) ?? ""
        guard !title.isEmpty || !body.isEmpty else { return }
        if shown[key] == title + "\n" + body || (shown[key] != nil && has("ONLY_ALERT_ONCE", 0x8)) { return }
        shown[key] = title + "\n" + body
        let c = UNMutableNotificationContent()
        c.title = AppNames.name(package, serial: serial)
        c.subtitle = title
        c.body = String(body.prefix(400))
        c.sound = rings && !viewOnly ? .default : nil
        c.threadIdentifier = package
        c.userInfo = ["package": package]
        let icon = AppIcons.add(to: c, package, serial: serial)
        center.add(UNNotificationRequest(identifier: key, content: c, trigger: nil)) { error in
            logger.notice("notification from \(package, privacy: .public): \(error?.localizedDescription ?? "shown", privacy: .public), icon \(icon, privacy: .public)")
        }
    }

    // No need for a banner while looking at the phone itself.
    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        DispatchQueue.main.async {
            let shared = n.request.content.userInfo["package"] == nil // from Send to Mac
            let onPhone = !shared && mirror?.isRunning == true && NSWorkspace.shared.frontmostApplication?.processIdentifier == mirror?.processIdentifier
            done(onPhone ? [.list] : [.banner, .list, .sound])
        }
    }

    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        let info = r.notification.request.content.userInfo
        if Inbox.open(info) { done(); return }
        let package = info["package"] as? String
        DispatchQueue.main.async {
            openPhone()
            if let p = package { self.openApp(p) }
            done()
        }
    }

    private func openApp(_ package: String) {
        guard !viewOnly else { return }
        work.async {
            guard let s = findPhone(UserDefaults.standard.string(forKey: "phone")).serial else { return }
            quiet(["-s", s, "shell", "a=$(cmd package resolve-activity --brief -c android.intent.category.LAUNCHER \(package) | tail -1); am start -n \"$a\""])
        }
    }
}
