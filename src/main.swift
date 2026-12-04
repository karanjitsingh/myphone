import AppKit

let bin = "/opt/homebrew/bin/"
var mirror: Process?
var companion: Companion?

func makeProcess(_ tool: String, _ args: [String]) -> Process {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: bin + tool)
    p.arguments = args
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = bin + ":/usr/bin:/bin:/usr/sbin:/sbin"
    p.environment = env
    p.standardInput = FileHandle.nullDevice
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    return p
}

func quiet(_ args: [String]) {
    let p = makeProcess("adb", args)
    if (try? p.run()) != nil { p.waitUntilExit() }
}

func lines(_ args: [String]) -> [[String]] {
    let p = makeProcess("adb", args)
    let pipe = Pipe()
    p.standardOutput = pipe
    guard (try? p.run()) != nil else { return [] }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: data, as: UTF8.self).split(separator: "\n")
        .map { $0.split(separator: "\t").map { $0.trimmingCharacters(in: .whitespaces) } }
}

// Returns a ready device's serial, or whether one is waiting for approval.
func findPhone() -> (serial: String?, unauthorized: Bool) {
    quiet(["start-server"])
    var unauthorized = false
    for attempt in 0..<12 {
        let devices = lines(["devices"]).filter { $0.count >= 2 }
        if let d = devices.first(where: { $0[1] == "device" }) { return (d[0], false) }
        unauthorized = devices.contains { $0[1] == "unauthorized" }
        // adb normally reconnects to paired phones by itself; nudge it if not.
        if attempt >= 3 {
            for s in lines(["mdns", "services"]) where s.count >= 3 && s[1].contains("_adb-tls-connect") {
                quiet(["connect", s[2]])
            }
        }
        Thread.sleep(forTimeInterval: 1)
    }
    return (nil, unauthorized)
}

func ask(_ title: String, _ text: String) {
    DispatchQueue.main.async {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: "Try Again")
        a.addButton(withTitle: "Quit")
        if a.runModal() == .alertFirstButtonReturn { start() } else { NSApp.terminate(nil) }
    }
}

func start() {
    DispatchQueue.global().async {
        guard FileManager.default.isExecutableFile(atPath: bin + "scrcpy"),
              FileManager.default.isExecutableFile(atPath: bin + "adb") else {
            ask("scrcpy is missing", "Install scrcpy and android-platform-tools with Homebrew, then try again.")
            return
        }
        let found = findPhone()
        guard let serial = found.serial else {
            if found.unauthorized {
                ask("Approve this Mac on your phone", "Unlock your phone and tap Allow on the USB debugging prompt. If there's no prompt, unplug the cable and plug it back in.")
            } else {
                ask("Can't find your phone", "Turn on Wireless debugging on your phone and make sure it's on the same Wi-Fi as this Mac, or plug it in.")
            }
            return
        }
        var args = ["--serial", serial, "--window-title", "My Phone",
                    "--max-size=1920", "--max-fps=60", "--video-bit-rate=6M", "--keyboard=uhid"]
        DispatchQueue.main.sync {
            // Leave room under the window for the navigation bar.
            guard let s = NSScreen.screens.first else { return }
            let title = NSWindow.frameRect(forContentRect: .zero, styleMask: .titled).height
            let top = s.frame.maxY - s.visibleFrame.maxY + title
            let room = s.visibleFrame.height - title - NavBar.height - NavBar.gap * 2
            let saved = (UserDefaults.standard.string(forKey: "window") ?? "").split(separator: " ").compactMap { Int($0) }
            if saved.count == 4, NSScreen.screens.contains(where: {
                $0.frame.contains(NSPoint(x: CGFloat(saved[0] + saved[2] / 2), y: s.frame.height - CGFloat(saved[1]) - 10))
            }) {
                args += ["--window-x=\(saved[0])", "--window-y=\(saved[1])", "--window-width=\(saved[2])", "--window-height=\(saved[3])"]
            } else {
                args += ["--window-y=\(Int(top))", "--window-height=\(Int(room))"]
            }
        }
        if UserDefaults.standard.bool(forKey: "screenOff") { args += ["--turn-screen-off"] }
        let p = makeProcess("scrcpy", args)
        if let icons = Bundle.main.resourcePath { p.environment?["SCRCPY_ICON_DIR"] = icons + "/icons" }
        if let lib = Bundle.main.path(forResource: "scroll", ofType: "dylib") {
            p.environment?["DYLD_INSERT_LIBRARIES"] = lib
            // Change with: defaults write local.myphone scroll -float 0.7
            let speed = UserDefaults.standard.double(forKey: "scroll")
            p.environment?["MYPHONE_SCROLL"] = String(speed > 0 ? speed : 1.0)
        }
        do { try p.run() } catch {
            ask("Couldn't start scrcpy", error.localizedDescription)
            return
        }
        DispatchQueue.main.async {
            mirror = p
            NSApp.setActivationPolicy(.accessory) // scrcpy shows its own Dock icon
            companion = Companion(serial: serial, pid: p.processIdentifier)
            companion?.begin()
        }
        p.waitUntilExit()
        DispatchQueue.main.async { companion?.end(); companion = nil }
        if p.terminationReason == .exit && p.terminationStatus == 1 {
            ask("Couldn't open your phone", "Unlock your phone, check it's still connected, and try again.")
        } else {
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}

class Delegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ n: Notification) { start() }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows f: Bool) -> Bool {
        if let p = mirror, p.isRunning {
            NSRunningApplication(processIdentifier: p.processIdentifier)?.activate(options: [.activateAllWindows])
        }
        return false
    }
    func applicationWillTerminate(_ n: Notification) {
        companion?.end()
        if let p = mirror, p.isRunning { p.terminate() }
    }
}

UserDefaults.standard.register(defaults: ["screenOff": true])
let delegate = Delegate()
NSApplication.shared.delegate = delegate
NSApp.setActivationPolicy(.regular)
NSApp.run()
