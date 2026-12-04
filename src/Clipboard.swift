import AppKit
import UniformTypeIdentifiers
import notify

// Lets Cmd+V paste images. scrcpy only handles text, and replaces an image copied on the phone with the Mac's text.
final class Clipboard {
    private enum Source { case text, mac, phone } // text is left to scrcpy
    private let serial: String
    private let drops: Drops?
    private var source = Source.text { didSet { notify_set_state(token, source == .text ? 0 : 1) } }
    private var token: Int32 = 0, pasteToken: Int32 = 0
    private var seen = 0
    private var timer: Timer?
    private var helper: Process?
    private let input = Pipe()
    private var buffer = ""
    private let work = DispatchQueue(label: "clipboard")

    init(serial: String, pid: pid_t, drops: Drops?) {
        self.serial = serial
        self.drops = drops
        notify_register_check("local.myphone.clip.\(pid)", &token)
        notify_register_dispatch("local.myphone.paste.\(pid)", &pasteToken, .main) { [weak self] _ in self?.paste() }
        startHelper()
        check()
        timer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in self?.check() }
    }

    func stop() {
        timer?.invalidate()
        source = .text
        notify_cancel(token)
        notify_cancel(pasteToken)
        if let h = helper, h.isRunning { h.terminate() }
    }

    // Looks only at what type of thing was copied. The content is read when pasting.
    private func check() {
        let b = NSPasteboard.general
        guard b.changeCount != seen else { return }
        seen = b.changeCount
        let types = b.types ?? []
        let image = types.contains(.png) || types.contains(.tiff)
        // Spreadsheets and the like copy a picture along with their text; browsers copy a link along with the picture.
        source = types.contains(.fileURL) || image && (!types.contains(.string) || types.contains(.URL)) ? .mac : .text
    }

    private func startHelper() {
        guard let jar = Bundle.main.path(forResource: "phone", ofType: "jar") else { return }
        let remote = "/data/local/tmp/myphone-clip.jar"
        let p = makeProcess("adb", ["-s", serial, "shell",
            "mkdir -p \(Clipboard.folder); CLASSPATH=\(remote) app_process / Clip 2>/dev/null"])
        let output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        output.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.receive(String(decoding: d, as: UTF8.self)) }
        }
        helper = p
        work.async { [serial] in
            quiet(["-s", serial, "push", jar, remote])
            try? p.run()
        }
    }

    private static let folder = "/data/user_de/0/com.android.shell/files/bugreports"

    private func receive(_ text: String) {
        buffer += text
        while let nl = buffer.firstIndex(of: "\n") {
            let line = String(buffer[..<nl]).trimmingCharacters(in: .whitespacesAndNewlines)
            buffer = String(buffer[buffer.index(after: nl)...])
            switch line {
            case "image": source = .phone
            case "other": if source == .phone { source = .text }
            default:
                logger.notice("clipboard: \(line, privacy: .public)")
                if line.hasPrefix("error") { drops?.flash("Couldn't paste the image") }
            }
        }
    }

    private func tell(_ command: String) {
        guard let h = helper, h.isRunning else { drops?.flash("Couldn't paste the image"); return }
        try? input.fileHandleForWriting.write(contentsOf: Data((command + "\n").utf8))
    }

    private func paste() {
        if source == .phone { tell("paste"); return }
        guard source == .mac else { return }
        let b = NSPasteboard.general
        var data: Data?, kind = "png"
        let files = (b.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        if let f = files.first {
            guard files.count == 1, let t = UTType(filenameExtension: f.pathExtension), t.conforms(to: .image) else {
                files.forEach { drops?.send($0.path) } // not a picture, so it goes to the From Mac folder
                return
            }
            let end = f.pathExtension.lowercased()
            if ["png", "jpg", "jpeg", "gif", "webp"].contains(end) { data = try? Data(contentsOf: f); kind = end }
            else { data = NSImage(contentsOf: f).flatMap(png) }
        } else {
            data = b.data(forType: .png) ?? b.data(forType: .tiff).flatMap { NSImage(data: $0) }.flatMap(png)
        }
        guard let d = data else { drops?.flash("Couldn't read the image"); return }
        let name = "myphone-\(Int(Date().timeIntervalSince1970 * 1000)).\(kind)"
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        work.async { [self] in
            guard (try? d.write(to: file)) != nil else { return }
            let p = makeProcess("adb", ["-s", serial, "push", file.path, Clipboard.folder + "/"])
            var ok = false
            if (try? p.run()) != nil { p.waitUntilExit(); ok = p.terminationStatus == 0 }
            try? FileManager.default.removeItem(at: file)
            DispatchQueue.main.async { [self] in
                if ok { tell("image " + name) } else { drops?.flash("Couldn't send the image") }
            }
        }
    }

    private func png(_ i: NSImage) -> Data? {
        i.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }?.representation(using: .png, properties: [:])
    }
}
