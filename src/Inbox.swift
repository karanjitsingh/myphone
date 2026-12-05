import AppKit
import UserNotifications

// Collects what "Send to Mac" on the phone left in its outbox (see phone/share).
enum Inbox {
    private static let outbox = "/sdcard/Android/data/local.myphone.share/files/outbox"
    private static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("My Phone")
    private static let work = DispatchQueue(label: "inbox")

    // What Send to Mac has delivered, in Finder.
    static func showFolder() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }

    static func collect(_ serial: String) {
        work.async {
            for id in lines(["-s", serial, "shell", "ls \(outbox) 2>/dev/null"]).compactMap({ $0.first }) {
                // The name goes into a shell command, so accept only what the phone app makes.
                guard id.range(of: "^[0-9]+$", options: .regularExpression) != nil else { continue }
                let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: temp) }
                let p = makeProcess("adb", ["-s", serial, "pull", "\(outbox)/\(id)", temp.path])
                guard (try? p.run()) != nil else { return }
                p.waitUntilExit()
                guard p.terminationStatus == 0, receive(id, temp) else {
                    logger.notice("couldn't collect shared files")
                    continue
                }
                quiet(["-s", serial, "shell", "rm -r \(outbox)/\(id)"])
            }
        }
    }

    private static func receive(_ id: String, _ temp: URL) -> Bool {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: temp, includingPropertiesForKeys: nil), !files.isEmpty else { return false }
        let c = UNMutableNotificationContent()
        c.title = "From your phone"
        if files.count == 1, files[0].pathExtension == "myphonetext" {
            guard let text = try? String(contentsOf: files[0], encoding: .utf8) else { return false }
            c.subtitle = link(text) == nil ? "Click to copy" : "Click to open"
            c.body = String(text.prefix(400))
            c.userInfo = ["text": text]
        } else {
            var saved: [URL] = []
            guard (try? fm.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return false }
            for f in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let to = free(f.lastPathComponent)
                guard (try? fm.moveItem(at: f, to: to)) != nil else { return false }
                // So macOS checks it before opening, like a download.
                var v = URLResourceValues(), marked = to
                v.quarantineProperties = [kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String, kLSQuarantineAgentNameKey as String: "My Phone"]
                try? marked.setResourceValues(v)
                saved.append(to)
            }
            c.body = saved.count == 1 ? saved[0].lastPathComponent : "\(saved.count) files"
            c.userInfo = ["files": saved.map { $0.path }]
            // macOS moves the attached file away, so give it a copy.
            let copy = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + saved[0].pathExtension)
            if ["png", "jpg", "jpeg", "gif"].contains(saved[0].pathExtension.lowercased()), (try? fm.copyItem(at: saved[0], to: copy)) != nil,
               let a = try? UNNotificationAttachment(identifier: "preview", url: copy) { c.attachments = [a] }
        }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "share-" + id, content: c, trigger: nil))
        logger.notice("received \(files.count) shared from the phone")
        return true
    }

    // Doesn't replace a file that's already there.
    private static func free(_ name: String) -> URL {
        let base = (name as NSString).deletingPathExtension, end = (name as NSString).pathExtension
        var to = folder.appendingPathComponent(name), n = 2
        while FileManager.default.fileExists(atPath: to.path) {
            to = folder.appendingPathComponent("\(base) \(n)" + (end.isEmpty ? "" : "." + end))
            n += 1
        }
        return to
    }

    private static func link(_ text: String) -> URL? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.contains(where: { $0.isWhitespace }), let u = URL(string: t), ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { return nil }
        return u
    }

    // Clicking the notification. False if it isn't one of these.
    static func open(_ info: [AnyHashable: Any]) -> Bool {
        if let files = info["files"] as? [String] {
            NSWorkspace.shared.activateFileViewerSelecting(files.map { URL(fileURLWithPath: $0) })
        } else if let text = info["text"] as? String {
            if let u = link(text) { NSWorkspace.shared.open(u) } else {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        } else { return false }
        return true
    }
}
