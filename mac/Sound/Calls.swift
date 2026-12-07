import AppKit
import AVFoundation
import SwiftUI

final class CallModel: ObservableObject {
    enum Phase { case ringing, answering, talking, onPhone }
    @Published var phase = Phase.ringing
    @Published var name = ""
    @Published var muted = false
    @Published var since: Date?
    @Published var problem: String?
    var onAnswer = {}, onEnd = {}, onMute = {}, onDevices = {}, onMove = {}, onHide = {}
}

struct CallView: View {
    @ObservedObject var model: CallModel

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "phone.fill").font(.system(size: 17)).frame(width: 40, height: 40)
                .background(Circle().fill(Color.white.opacity(0.14)))
            VStack(alignment: .leading, spacing: 2) {
                Text(model.name.isEmpty ? "Unknown caller" : model.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                detail.font(.system(size: 12)).opacity(0.75).lineLimit(2)
            }
            Spacer(minLength: 4)
            switch model.phase {
            case .ringing:
                round("phone.down.fill", .red, "Decline", model.onEnd)
                round("phone.fill", .green, "Answer", model.onAnswer)
            case .answering:
                ProgressView().controlSize(.small)
                round("phone.down.fill", .red, "Hang up", model.onEnd)
            case .talking:
                round(model.muted ? "mic.slash.fill" : "mic.fill", model.muted ? .orange : Color.white.opacity(0.2), model.muted ? "Unmute" : "Mute", model.onMute)
                Button(action: model.onDevices) {
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).frame(width: 18, height: 36).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Microphone and speaker").accessibilityLabel("Microphone and speaker").padding(.leading, -8)
                round("iphone", Color.white.opacity(0.2), "Move to phone", model.onMove)
                round("phone.down.fill", .red, "Hang up", model.onEnd)
            case .onPhone:
                round("laptopcomputer", .green, "Talk on Mac", model.onAnswer)
                round("xmark", Color.white.opacity(0.2), "Hide", model.onHide)
            }
        }
        .foregroundColor(.white)
        .padding(.horizontal, 14)
        .frame(width: 380, height: 72)
    }

    @ViewBuilder private var detail: some View {
        if let p = model.problem { Text(p) } else {
            switch model.phase {
            case .ringing: Text("Incoming call")
            case .answering: Text("Connecting…")
            case .onPhone: Text("On your phone")
            case .talking:
                TimelineView(.periodic(from: .now, by: 1)) { t in
                    let s = max(0, Int(t.date.timeIntervalSince(model.since ?? t.date)))
                    Text(String(format: "%d:%02d", s / 60, s % 60)).monospacedDigit()
                }
            }
        }
    }

    private func round(_ icon: String, _ color: Color, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 14, weight: .semibold)).frame(width: 36, height: 36)
                .background(Circle().fill(color)).contentShape(Circle())
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(help)
    }
}

private final class CallHost: NSHostingView<CallView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// Answers the phone's calls on the Mac. The phone's half is phone/helper/Call.java.
final class Calls {
    static let shared = Calls()
    let model = CallModel()
    private var helper: Process?
    var onChange: (Bool) -> Void = { _ in } // whether there is a call
    private var input: Pipe?
    private var buffer = Data()
    private var audio: CallAudio?
    private var panel: NSPanel?
    private var ring: Timer?
    private var rings = false, wanted = false, hidden = false
    private let writing = DispatchQueue(label: "call sending", qos: .userInteractive)

    init() {
        model.onAnswer = { [weak self] in self?.answer() }
        model.onEnd = { [weak self] in self?.tell("end") }
        model.onMute = { [weak self] in
            guard let self = self else { return }
            self.model.muted.toggle()
            self.audio?.muted = self.model.muted
        }
        model.onDevices = { SoundMenu.shared.open() }
        model.onMove = { [weak self] in self?.moveToPhone(nil) }
        model.onHide = { [weak self] in self?.hidden = true; self?.panel?.orderOut(nil) }
    }

    func unhide() {
        guard hidden, helper != nil else { return }
        hidden = false
        show()
    }

    func changeDevices() { audio?.reopen() }

    var onMac: Bool { audio != nil }
    var active: Bool { helper != nil && (model.phase == .talking || model.phase == .onPhone || model.phase == .answering) }
    func talkOnMac() { if helper != nil, model.phase == .onPhone { answer() } }
    func moveBack() { if onMac { moveToPhone(nil) } }

    static func askForMicrophone() { AVCaptureDevice.requestAccess(for: .audio) { _ in } }

    // A call notification appeared on the phone. Also happens for apps like WhatsApp; then the helper finds no call and ends.
    func begin(_ serial: String, name: String, rings: Bool) {
        DispatchQueue.main.async { [self] in
            if !name.isEmpty { model.name = name }
            guard helper == nil, let jar = Bundle.main.path(forResource: "phone", ofType: "jar") else { return }
            self.rings = rings
            wanted = false
            hidden = false
            buffer = Data()
            model.name = name
            model.problem = nil
            model.muted = false
            let p = makeProcess("adb", ["-s", serial, "shell",
                "CLASSPATH=/data/local/tmp/myphone-call.jar exec app_process / Call 2>/dev/null"])
            let output = Pipe(), stdin = Pipe()
            p.standardInput = stdin
            p.standardOutput = output
            output.fileHandleForReading.readabilityHandler = { [weak self] h in
                let d = h.availableData
                if d.isEmpty { h.readabilityHandler = nil }
                DispatchQueue.main.async {
                    guard let self = self, self.helper === p else { return }
                    if d.isEmpty { self.ended() } else { self.receive(d) }
                }
            }
            helper = p
            input = stdin
            DispatchQueue.global(qos: .userInitiated).async {
                quiet(["-s", serial, "push", jar, "/data/local/tmp/myphone-call.jar"])
                if (try? p.run()) == nil { DispatchQueue.main.async { if self.helper === p { self.ended() } } }
            }
        }
    }

    private func receive(_ d: Data) {
        buffer.append(d)
        while buffer.count >= 3 {
            let b = [UInt8](buffer.prefix(3)), size = Int(b[1]) << 8 | Int(b[2])
            guard buffer.count >= 3 + size else { return }
            let content = Data(buffer.dropFirst(3).prefix(size))
            buffer = Data(buffer.dropFirst(3 + size))
            let text = { String(decoding: content, as: UTF8.self) }
            switch b[0] {
            case UInt8(ascii: "A"): audio?.play(content)
            case UInt8(ascii: "S"): changed(text())
            case UInt8(ascii: "T"): startAudio()
            case UInt8(ascii: "L"): logger.notice("call: \(text(), privacy: .public)")
            case UInt8(ascii: "E"):
                logger.notice("call failed: \(text(), privacy: .public)")
                moveToPhone("Couldn't get the sound. Use your phone.")
            default: break
            }
            if helper == nil { return }
        }
    }

    private func changed(_ state: String) {
        logger.notice("call is \(state, privacy: .public)")
        onChange(state != "idle")
        switch state {
        case "ringing":
            model.phase = .ringing
            startRinging()
            show()
        case "active":
            stopRinging()
            if wanted { tell("talk") } else { model.phase = .onPhone; show() }
        default: ended()
        }
    }

    private func answer() {
        wanted = true
        stopRinging()
        model.problem = nil
        let ringing = model.phase == .ringing
        model.phase = .answering
        tell(ringing ? "answer" : "talk")
    }

    private func startAudio() {
        guard wanted, audio == nil else { return }
        let a = CallAudio { [weak self] in self?.write("A", $0) }
        do { try a.start() } catch {
            logger.notice("Mac sound failed: \(error.localizedDescription, privacy: .public)")
            moveToPhone("Couldn't use the Mac's sound. Use your phone.")
            return
        }
        audio = a
        MacSound.shared.update() // the call's sound replaces the phone's other sound
        model.since = Date()
        model.phase = .talking
        // Without it the caller hears nothing, so say so.
        if AVCaptureDevice.authorizationStatus(for: .audio) != .authorized { model.problem = "Allow the microphone in System Settings" }
    }

    private func moveToPhone(_ why: String?) {
        wanted = false
        audio?.stop()
        audio = nil
        MacSound.shared.update()
        tell("stop")
        model.problem = why
        model.phase = .onPhone
        show()
    }

    private func ended() {
        stopRinging()
        audio?.stop()
        audio = nil
        MacSound.shared.update()
        wanted = false
        if let f = input?.fileHandleForWriting { writing.async { try? f.close() } } // the phone's half ends with it
        input = nil
        if let h = helper, h.isRunning { h.terminate() }
        helper = nil
        panel?.orderOut(nil)
        onChange(false)
    }

    private func tell(_ command: String) { write("C", Data(command.utf8)) }

    private func write(_ type: Character, _ d: Data) {
        guard let f = input?.fileHandleForWriting else { return }
        writing.async {
            try? f.write(contentsOf: Data([type.asciiValue!, UInt8(d.count >> 8), UInt8(d.count & 255)]) + d)
        }
    }

    private func startRinging() {
        guard rings, ring == nil, !viewOnly else { return }
        NSSound(named: "Submarine")?.play()
        ring = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in NSSound(named: "Submarine")?.play() }
    }

    private func stopRinging() {
        ring?.invalidate()
        ring = nil
    }

    private func show() {
        guard !hidden else { return }
        let p = panel ?? makePanel()
        panel = p
        if let v = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            p.setFrameOrigin(NSPoint(x: v.maxX - p.frame.width - 14, y: v.maxY - p.frame.height - 14))
        }
        p.orderFrontRegardless()
    }

    private func makePanel() -> NSPanel {
        let r = NSRect(x: 0, y: 0, width: 380, height: 72)
        let p = NSPanel(contentRect: r, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.level = .statusBar
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.isMovableByWindowBackground = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let blur = NSVisualEffectView(frame: r)
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.appearance = NSAppearance(named: .darkAqua)
        blur.maskImage = roundedMask(22)
        let host = CallHost(rootView: CallView(model: model))
        host.frame = r
        blur.addSubview(host)
        p.contentView = blur
        return p
    }
}
