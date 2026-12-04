import AppKit
import UserNotifications

// The phone's app icons with a small My Phone badge, saved after the first use.
enum AppIcons {
    private static var missing = Set<String>() // couldn't be read; try again next launch
    private static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("local.myphone/icons")

    // Shows the app's icon on a notification. Call from one queue only; the first call for an app takes about a second.
    static func add(to c: UNMutableNotificationContent, _ package: String, serial: String) -> String {
        guard let file = file(package, serial) else { return "none" }
        if let png = try? Data(contentsOf: file), let icon = leftIcon(png) {
            c.setValue(icon, forKey: "icon")
            return "left"
        }
        // macOS moves the attached file away, so give it a copy.
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        guard (try? FileManager.default.copyItem(at: file, to: copy)) != nil,
              let a = try? UNNotificationAttachment(identifier: package, url: copy) else { return "none" }
        c.attachments = [a]
        return "right"
    }

    // Replaces My Phone's own icon on the left. macOS has no public way to do this, so check that the private one exists.
    private static func leftIcon(_ png: Data) -> NSObject? {
        let make = NSSelectorFromString("iconWithData:")
        guard UNMutableNotificationContent.instancesRespond(to: NSSelectorFromString("setIcon:")),
              let type = NSClassFromString("UNNotificationIcon") as? NSObject.Type, type.responds(to: make),
              let icon = type.perform(make, with: png)?.takeUnretainedValue() as? NSObject else { return nil }
        // The icon has its own shape; a mask would cut into the badge.
        if class_getInstanceVariable(type, "_shouldSuppressMask") != nil { icon.setValue(true, forKey: "shouldSuppressMask") }
        return icon
    }

    private static func file(_ package: String, _ serial: String) -> URL? {
        let file = folder.appendingPathComponent(package + ".png")
        if FileManager.default.fileExists(atPath: file.path) { return file }
        guard !missing.contains(package) else { return nil }
        guard let icon = read(package, serial), let png = badge(icon, with: NSImage(contentsOfFile: (Bundle.main.resourcePath ?? "") + "/icons/scrcpy.png")),
              (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
              (try? png.write(to: file, options: .atomic)) != nil else {
            missing.insert(package)
            return nil
        }
        return file
    }

    private static func read(_ package: String, _ serial: String) -> NSImage? {
        guard let helper = Bundle.main.path(forResource: "phone", ofType: "jar") else { return nil }
        let remote = "/data/local/tmp/myphone-icon.jar"
        quiet(["-s", serial, "push", helper, remote])
        let p = makeProcess("adb", ["-s", serial, "exec-out",
            "CLASSPATH=\(remote) app_process / AppIcon \(package) 2>/dev/null; rm -f \(remote)"])
        let pipe = Pipe()
        p.standardOutput = pipe
        guard (try? p.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return NSImage(data: data)
    }

    static func badge(_ icon: NSImage, with badge: NSImage?) -> Data? {
        let size: CGFloat = 256
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0), let g = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = g
        g.imageInterpolation = .high
        icon.draw(in: NSRect(x: 0, y: 20, width: 236, height: 236))
        if let b = badge {
            let r = NSRect(x: 136, y: 0, width: 120, height: 120)
            // Clear a thin gap around the badge so it stands out.
            g.compositingOperation = .clear
            NSBezierPath(roundedRect: r.insetBy(dx: 2, dy: 2), xRadius: 32, yRadius: 32).fill()
            g.compositingOperation = .sourceOver
            b.draw(in: r)
        }
        g.flushGraphics()
        return rep.representation(using: .png, properties: [:])
    }
}
