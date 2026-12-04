import AppKit
import UserNotifications

// The phone's app icons, saved after the first use.
enum AppIcons {
    private static var missing = Set<String>() // couldn't be read; try again next launch
    private static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("local.myphone/app-icons")

    // Shows the app's icon on a notification. Call from one queue only; the first call for an app takes about a second.
    static func add(to c: UNMutableNotificationContent, _ package: String, serial: String) -> String {
        guard let file = file(package, serial) else { return "none" }
        // macOS moves the attached file away, so give it a copy.
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        guard (try? FileManager.default.copyItem(at: file, to: copy)) != nil,
              let a = try? UNNotificationAttachment(identifier: package, url: copy) else { return "none" }
        c.attachments = [a]
        return "added"
    }

    private static func file(_ package: String, _ serial: String) -> URL? {
        let file = folder.appendingPathComponent(package + ".png")
        if FileManager.default.fileExists(atPath: file.path) { return file }
        guard !missing.contains(package) else { return nil }
        guard let png = read(package, serial),
              (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
              (try? png.write(to: file, options: .atomic)) != nil else {
            missing.insert(package)
            return nil
        }
        return file
    }

    private static func read(_ package: String, _ serial: String) -> Data? {
        guard let data = ask("AppIcon", package, serial) else { return nil }
        return NSImage(data: data) == nil ? nil : data
    }

    // Runs one of the small programs in phone.jar on the phone.
    static func ask(_ program: String, _ package: String, _ serial: String) -> Data? {
        guard let helper = Bundle.main.path(forResource: "phone", ofType: "jar") else { return nil }
        let remote = "/data/local/tmp/myphone-icon.jar"
        quiet(["-s", serial, "push", helper, remote])
        let p = makeProcess("adb", ["-s", serial, "exec-out",
            "CLASSPATH=\(remote) app_process / \(program) \(package) 2>/dev/null; rm -f \(remote)"])
        let pipe = Pipe()
        p.standardOutput = pipe
        guard (try? p.run()) != nil else { return nil }
        limit(p, 15)
        return pipe.fileHandleForReading.readDataToEndOfFile()
    }
}
