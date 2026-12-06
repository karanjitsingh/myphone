import Foundation
import Network
import Security
import UserNotifications

// Reaches the phone without wireless debugging, so Android never asks whether to trust a network.
// A small program on the phone (phone/Agent.java), started over adb, listens on Wi-Fi for this Mac only.
// Here, adb connects to 127.0.0.1:47101, and each connection is passed to the phone inside TLS, with
// each side checking the other's certificate. adb then sees an ordinary phone, so nothing else changes.
enum PhoneLink {
    static let serial = "127.0.0.1:47101"
    static let version = "5" // change when Agent.java changes, so phones get the new one
    static let remote = "/data/local/tmp/myphone" // only the shell user can read it
    private static let port: UInt16 = 47101
    private static let queue = DispatchQueue(label: "link")
    private static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("local.myphone/link")
    private static var listener: NWListener?
    private static var cachedIdentity: SecIdentity?

    static func isLink(_ serial: String) -> Bool { serial == PhoneLink.serial }
    static var phone: String? { UserDefaults.standard.string(forKey: "linkPhone") } // the phone the program runs on
    static var keep: Bool { UserDefaults.standard.bool(forKey: "keepConnected") }
    private static var name: String { UserDefaults.standard.string(forKey: "linkName") ?? "" }

    // MARK: Starting the program on the phone

    // Starts the program on a phone reached some other way (usually the cable), unless it's already running.
    static func start(_ serial: String) {
        guard keys(), let jar = Bundle.main.path(forResource: "phone", ofType: "jar") else { return }
        let id = phoneID(serial)
        guard !id.isEmpty else { return }
        let running = lines(["-s", serial, "shell", "ps -Ao ARGS | grep -c '^app_process / Agent \(remote) \(name) \(version)$'"]).first?.first == "1"
        if !running {
            // Its own file per version: replacing the file a running copy uses could crash it before the new one starts.
            let file = "\(remote)/agent-\(version).jar"
            quiet(["-s", serial, "shell", "mkdir -p \(remote); chmod 700 \(remote)"])
            quiet(["-s", serial, "push", jar, file], timeout: 30)
            quiet(["-s", serial, "push", folder.appendingPathComponent("phone.p12").path, folder.appendingPathComponent("mac.pem").path, remote + "/"], timeout: 30)
            // In its own session, so it survives the old copy (and, over the link, this very connection) going away.
            let launch = "chmod 600 \(remote)/*; pkill -f '^app_process / Agent'; cd \(remote) && ls agent-*.jar | grep -v 'agent-\(version).jar' | xargs rm -f; "
                + "CLASSPATH=\(file) exec app_process / Agent \(remote) \(name) \(version) > agent.log 2>&1"
            quiet(["-s", serial, "shell", "setsid nohup sh -c \"sleep 1; \(launch)\" > /dev/null 2>&1 < /dev/null &"])
            logger.notice("link: started on the phone")
            if isLink(serial) { return } // the link drops now; it reconnects to the new copy
        }
        UserDefaults.standard.set(id, forKey: "linkPhone")
        prepareApp(serial)
        // Started over wireless debugging after the phone restarted: move to the link, which also turns that off.
        if keep || isWifi(serial) { connect() }
    }

    // The Send to Mac app starts wireless debugging after the phone restarts, so the program can be started again.
    // Keeps it up to date and lets it change that one setting.
    static let appVersion = 8

    static func prepareApp(_ serial: String) {
        guard let apk = Bundle.main.path(forResource: "share", ofType: "apk") else { return }
        let v = lines(["-s", serial, "shell", "dumpsys package local.myphone.share | grep -m1 -o 'versionCode=[0-9]*'"]).first?.first ?? ""
        guard let installed = Int(v.replacingOccurrences(of: "versionCode=", with: "")) else { return } // not installed: the user chose not to
        if installed < appVersion { quiet(["-s", serial, "install", "-r", apk], timeout: 90) }
        quiet(["-s", serial, "shell", "pm grant local.myphone.share android.permission.WRITE_SECURE_SETTINGS"])
    }

    // MARK: Connecting

    // Asks adb to connect through the link. Does nothing until the program has been started once.
    static func connect() {
        guard phone != nil, keys() else { return }
        queue.sync { listen() }
        guard lines(["connect", serial], timeout: 12).joined().joined().contains("connected to") else { return }
        // This Wi-Fi is one the phone may turn wireless debugging on for after a restart.
        quiet(["-s", serial, "shell", "am broadcast -f 0x20 -n local.myphone.share/.Restart -a local.myphone.share.TRUST"])
        stopWirelessDebugging()
    }

    // Once the link works, wireless debugging isn't needed, and leaving it on makes Android ask about every new network.
    // With USB debugging off, Android's debugging service runs only for wireless debugging, and the
    // helper ends with it. Then wireless debugging stays on, and the user is asked to turn USB debugging on.
    static func stopWirelessDebugging() {
        let s = lines(["-s", serial, "shell", "settings get global adb_wifi_enabled; settings get global adb_enabled"]).compactMap(\.first)
        guard s.count == 2, s[0] == "1" else { return }
        guard s[1] == "1" else {
            logger.notice("link: USB debugging is off, leaving wireless debugging on")
            warnUsbDebuggingOff()
            return
        }
        quiet(["-s", serial, "shell", "settings put global adb_wifi_enabled 0"])
        logger.notice("link: turned off wireless debugging")
    }

    private static var warned = false
    private static func warnUsbDebuggingOff() {
        guard !warned else { return }
        warned = true
        let c = UNMutableNotificationContent()
        c.title = "Turn on USB debugging"
        c.body = "My Phone needs USB debugging on, even without a cable. Until then, wireless debugging stays on and your phone may ask about new Wi-Fi networks. It's in Settings > Developer options."
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "usb-debugging", content: c, trigger: nil))
    }

    static func disconnect() {
        quiet(["disconnect", serial], timeout: 5)
    }

    private static func listen() {
        guard listener == nil else { return }
        let p = NWParameters.tcp
        p.requiredInterfaceType = .loopback
        p.allowLocalEndpointReuse = true
        guard let l = try? NWListener(using: p, on: NWEndpoint.Port(rawValue: port)!) else { return }
        l.newConnectionHandler = { bridge($0) }
        l.stateUpdateHandler = { s in
            if case .failed(let e) = s {
                logger.notice("link: can't listen: \(e.localizedDescription, privacy: .public)")
                l.cancel()
                queue.async { listener = nil }
            }
        }
        l.start(queue: queue)
        listener = l
    }

    // One connection from adb: open the encrypted link to the phone and pass everything both ways.
    private static func bridge(_ local: NWConnection) {
        guard let params = parameters() else { local.cancel(); return }
        var targets: [NWEndpoint] = [.service(name: name, type: "_myphone._tcp", domain: "local.", interface: nil)]
        if let h = UserDefaults.standard.string(forKey: "linkHost"), let pt = NWEndpoint.Port(rawValue: UInt16(UserDefaults.standard.integer(forKey: "linkPort"))) {
            targets.append(.hostPort(host: NWEndpoint.Host(h), port: pt)) // in case the phone's announcement isn't heard
        }
        func attempt(_ i: Int) {
            guard i < targets.count else { local.cancel(); logger.notice("link: can't reach the phone"); return }
            let remote = NWConnection(to: targets[i], using: params)
            var settled = false
            remote.stateUpdateHandler = { s in
                switch s {
                case .ready:
                    guard !settled else { return }
                    settled = true
                    if case .hostPort(let h, let pt)? = remote.currentPath?.remoteEndpoint {
                        UserDefaults.standard.set("\(h)".components(separatedBy: "%")[0], forKey: "linkHost")
                        UserDefaults.standard.set(Int(pt.rawValue), forKey: "linkPort")
                    }
                    local.stateUpdateHandler = { if case .failed = $0 { local.cancel(); remote.cancel() } }
                    local.start(queue: queue)
                    pipe(local, remote)
                    pipe(remote, local)
                case .failed, .waiting:
                    guard !settled else { remote.cancel(); local.cancel(); return }
                    settled = true
                    remote.cancel()
                    attempt(i + 1)
                case .cancelled: local.cancel()
                default: break
                }
            }
            remote.start(queue: queue)
            // Finding the phone by name can wait forever when it isn't there.
            queue.asyncAfter(deadline: .now() + 6) {
                guard !settled else { return }
                settled = true
                remote.stateUpdateHandler = nil
                remote.cancel()
                attempt(i + 1)
            }
        }
        attempt(0)
    }

    private static func pipe(_ from: NWConnection, _ to: NWConnection) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { data, _, done, error in
            let end = done || error != nil
            if let d = data, !d.isEmpty {
                to.send(content: d, completion: .contentProcessed { e in
                    if e != nil || end { from.cancel(); to.cancel() } else { pipe(from, to) }
                })
            } else if end {
                from.cancel()
                to.cancel()
            } else {
                pipe(from, to)
            }
        }
    }

    // TLS that only accepts the phone's own certificate, and shows the Mac's.
    // TCP checks every minute when nothing is sent and gives up after five, like the phone does.
    private static func parameters() -> NWParameters? {
        guard let id = identity(), let mine = sec_identity_create(id), let pinned = certificate("phone.pem") else { return nil }
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, mine)
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, done in
            let chain = SecTrustCopyCertificateChain(sec_trust_copy_ref(trust).takeRetainedValue()) as? [SecCertificate]
            done(chain?.first.map { SecCertificateCopyData($0) as Data == pinned } ?? false)
        }, queue)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 60
        tcp.keepaliveInterval = 60
        tcp.keepaliveCount = 4
        tcp.connectionTimeout = 6
        return NWParameters(tls: tls, tcp: tcp)
    }

    // MARK: Keys

    // Makes this Mac's and the phone's certificates the first time, kept in this app's own folder (only this user can read it).
    // The phone's also goes to the phone; the copy here lets the program be started again after the phone restarts.
    @discardableResult static func keys() -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: folder.appendingPathComponent("phone.p12").path), identity() != nil { return true }
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let work = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? fm.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: work) }
        func openssl(_ args: [String]) -> Bool {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
            p.arguments = args
            p.currentDirectoryURL = work
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return false }
            p.waitUntilExit()
            return p.terminationStatus == 0
        }
        for (who, subject) in [("phone", "My Phone (phone)"), ("mac", "My Phone (Mac)")] {
            guard openssl(["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "7300", "-subj", "/CN=\(subject)", "-keyout", who + ".key", "-out", who + ".pem"]),
                  openssl(["pkcs12", "-export", "-inkey", who + ".key", "-in", who + ".pem", "-name", "My Phone (\(who))", "-passout", "pass:myphone", "-out", who + ".p12"])
            else { logger.notice("link: couldn't make keys"); return false }
        }
        for f in ["phone.p12", "phone.pem", "mac.p12", "mac.pem"] {
            let to = folder.appendingPathComponent(f)
            try? fm.removeItem(at: to)
            try? fm.copyItem(at: work.appendingPathComponent(f), to: to)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: to.path)
        }
        // A new name, so the Mac never mixes up this phone with one set up before.
        UserDefaults.standard.set("myphone-" + UUID().uuidString.prefix(8).lowercased(), forKey: "linkName")
        UserDefaults.standard.removeObject(forKey: "linkPhone")
        cachedIdentity = nil
        return identity() != nil
    }

    // Loads this Mac's key from its file. It's kept out of the keychain, so macOS never asks about it.
    private static func identity() -> SecIdentity? {
        if let i = cachedIdentity { return i }
        guard let p12 = try? Data(contentsOf: folder.appendingPathComponent("mac.p12")) else { return nil }
        var options: [String: Any] = [kSecImportExportPassphrase as String: "myphone"]
        if #available(macOS 15, *) { options[kSecImportToMemoryOnly as String] = true } // macOS 14 adds it to the keychain
        var items: CFArray?
        let status = SecPKCS12Import(p12 as CFData, options as CFDictionary, &items)
        guard status == errSecSuccess, let first = (items as? [[String: Any]])?.first, let id = first[kSecImportItemIdentity as String] else {
            logger.notice("link: couldn't load this Mac's key: \(status)")
            return nil
        }
        cachedIdentity = (id as! SecIdentity)
        return cachedIdentity
    }

    private static func certificate(_ file: String) -> Data? {
        guard let pem = try? String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8) else { return nil }
        let body = pem.components(separatedBy: "\n").filter { !$0.hasPrefix("-----") }.joined()
        return Data(base64Encoded: body)
    }
}
