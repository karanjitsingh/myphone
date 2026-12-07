import AppKit
import os

// Running adb and other tools. adb can hang after the Mac sleeps, so everything here has a time limit.

let logger = Logger(subsystem: "local.myphone", category: "app") // never logs notification text, clipboard contents or file names
let bin = "/opt/homebrew/bin/"

// scrcpy's own messages, for finding out why a session ended: ~/Library/Logs/My Phone/scrcpy.log
func scrcpyLog() -> FileHandle {
    let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/My Phone")
    let url = dir.appendingPathComponent("scrcpy.log")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    if let a = try? FileManager.default.attributesOfItem(atPath: url.path), (a[.size] as? Int ?? 0) > 2_000_000 { try? FileManager.default.removeItem(at: url) }
    if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
    guard let h = try? FileHandle(forWritingTo: url) else { return FileHandle.nullDevice }
    h.seekToEndOfFile()
    return h
}

func makeProcess(_ tool: String, _ args: [String]) -> Process {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: bin + tool)
    p.arguments = args
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = bin + ":/usr/bin:/bin:/usr/sbin:/sbin"
    // Lets adb keep sending without waiting for each piece to be confirmed, so Wi-Fi round trips don't slow the video.
    // It only applies to an adb server started with it; see restartAdbIfSlow.
    env["ADB_BURST_MODE"] = "1"
    p.environment = env
    p.standardInput = FileHandle.nullDevice
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    return p
}

// An adb server started some other way (another app, or before this setting existed) doesn't use burst mode,
// which makes the phone several times slower over Wi-Fi. Restart it once so it does.
func restartAdbIfSlow() {
    let status = lines(["server-status"]).joined().joined()
    guard status.contains("burst_mode: false") else { return }
    quiet(["kill-server"])
    quiet(["start-server"])
    logger.notice("restarted adb in burst mode")
}

func pkill(_ args: [String]) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
    p.arguments = args
    if (try? p.run()) != nil { p.waitUntilExit() }
}

// After the Mac sleeps, adb can wait forever on a connection that no longer works.
func limit(_ p: Process, _ seconds: Double) {
    DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { if p.isRunning { p.terminate() } }
}

func quiet(_ args: [String], timeout: Double = 15) {
    let p = makeProcess("adb", args)
    if (try? p.run()) != nil { limit(p, timeout); p.waitUntilExit() }
}

// False if adb lists the phone but it doesn't answer; that also resets the connection.
func answers(_ serial: String) -> Bool {
    if lines(["-s", serial, "shell", "echo ok"], timeout: 4).first?.first == "ok" { return true }
    quiet(["-s", serial, "reconnect"], timeout: 4)
    return false
}

func lines(_ args: [String], timeout: Double = 10) -> [[String]] {
    let p = makeProcess("adb", args)
    let pipe = Pipe()
    p.standardOutput = pipe
    guard (try? p.run()) != nil else { return [] }
    limit(p, timeout)
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: data, as: UTF8.self).split(separator: "\n")
        .map { $0.split(separator: "\t").map { $0.trimmingCharacters(in: .whitespaces) } }
}

func close(_ p: Process, file: String = #fileID, line: Int = #line) {
    if p.isRunning { logger.notice("closing \(p.executableURL?.lastPathComponent ?? "", privacy: .public) (\(file, privacy: .public):\(line))"); p.terminate() }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
}
