import AppKit
import IOKit
import SwiftUI

enum SetupStep: Int, CaseIterable { case plug, developer, debugging, tools, allow, share, wifi, done }

final class SetupModel: ObservableObject {
    @Published var step = SetupStep.plug
    @Published var success: String? // shown for a moment before the next step
    @Published var brew = false
    @Published var copied = false
    @Published var working = false // waiting for the phone after a button was pressed
    @Published var failed = false
    var onNext = {}, onSkip = {}

    var command: String {
        brew ? "\(bin)brew install scrcpy android-platform-tools"
            : "/bin/bash -c \"$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)\""
    }
}

private struct Page {
    var icon: String, title: String, lines: [String]
    var hint = ""
    var waiting: String? // what the app is watching for
    var next: String?, skip: String?
}

struct SetupView: View {
    @ObservedObject var model: SetupModel

    private var page: Page {
        switch model.step {
        case .plug: return Page(icon: "cable.connector", title: "Plug in your phone",
            lines: ["Connect your Android phone to this Mac with a USB cable.", "If the Mac asks to allow the accessory, click **Allow**."],
            hint: "Nothing happening? Unlock the phone, or try another cable. Some only charge.", waiting: "Looking for your phone…")
        case .developer: return Page(icon: "hammer.fill", title: "Turn on developer options",
            lines: ["On your phone, open **Settings**, then **About phone**.", "On a Samsung, also open **Software information**.",
                    "Tap **Build number** 7 times, until it says you're a developer."],
            hint: "The Mac can't see this one, so tell it when you're done.", next: "I've done it")
        case .debugging: return Page(icon: "switch.2", title: "Turn on USB debugging",
            lines: ["Go back to the main **Settings** list and open **Developer options**. It's usually at the bottom, or under **System**.",
                    "Turn on **USB debugging** and tap **OK**."],
            hint: "Can't turn it on? On a Samsung, first turn off **Auto Blocker** in **Settings**, **Security and privacy**.", waiting: "Waiting for USB debugging…")
        case .tools: return Page(icon: "terminal.fill", title: model.brew ? "Install the phone tools" : "Install Homebrew",
            lines: ["Click the button below. It copies a line and opens Terminal.",
                    "In Terminal, press **Cmd+V**, then **Return**." + (model.brew ? "" : " Type your Mac password if it asks. It stays invisible.")],
            hint: (model.brew ? "My Phone needs two free tools." : "My Phone needs two free tools that come from Homebrew.") + " This can take a few minutes.", waiting: model.copied ? "Waiting for Terminal to finish…" : nil, next: model.copied ? "Copy again" : "Copy and open Terminal")
        case .allow: return Page(icon: "hand.tap.fill", title: "Allow this Mac",
            lines: ["Unlock your phone. It's asking whether to allow USB debugging.", "Tick **Always allow from this computer**, then tap **Allow**."],
            hint: "No question? Unplug the cable and plug it back in.", waiting: "Waiting for you to tap Allow…")
        case .wifi:
            return Page(icon: "wifi", title: "Go wireless",
                lines: ["Make sure your phone is on the same Wi-Fi as this Mac, then click **Connect**."],
                hint: model.failed ? "Couldn't reach your phone over Wi-Fi. Check it's on the same network as this Mac, then try again."
                    : "Your phone won't ask whether to trust the network. Keep **USB debugging** on: My Phone needs it, even with no cable.",
                waiting: model.working ? "Connecting…" : nil, next: model.working ? nil : model.failed ? "Try again" : "Connect", skip: "Use the cable")
        case .share: return Page(icon: "iphone.gen3", title: "Add My Phone to your phone",
            lines: ["Adds **Send to Mac** to your phone's Share menu, for photos, files and links.",
                    "Lets your Mac reconnect by itself after your phone restarts, on Wi-Fi networks you've used together.",
                    "Gives you a **Reset** button on the phone, if its sound ever gets stuck."],
            hint: model.failed ? "That didn't work. Check your phone for a message, then try again." : "",
            waiting: model.working ? "Installing…" : nil, next: model.working ? nil : "Install", skip: model.working ? nil : "Not now")
        case .done: return Page(icon: "checkmark.seal.fill", title: "You're all set",
            lines: ["My Phone lives in the menu bar at the top of your screen. If your Mac asks about notifications, allow them to see your phone's here."], next: "Open my phone")
        }
    }

    var body: some View {
        let p = page
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach(SetupStep.allCases, id: \.rawValue) { s in
                    Capsule().fill(s.rawValue <= model.step.rawValue ? Color.accentColor : Color.primary.opacity(0.12)).frame(height: 4)
                }
            }
            .accessibilityElement().accessibilityLabel("Step \(model.step.rawValue + 1) of \(SetupStep.allCases.count)")
            Spacer(minLength: 16)
            if let s = model.success {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 64)).foregroundColor(.green)
                Text(s).font(.system(size: 20, weight: .semibold)).padding(.top, 14)
            } else {
                Image(systemName: p.icon).font(.system(size: 46)).foregroundColor(model.step == .done ? .green : .accentColor).frame(height: 60)
                Text(p.title).font(.system(size: 24, weight: .bold)).padding(.top, 14).padding(.bottom, 12)
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(p.lines.enumerated()), id: \.offset) { i, line in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            if p.lines.count > 1 { Text("\(i + 1)").font(.system(size: 14, weight: .bold)).foregroundColor(.accentColor) }
                            text(line).font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .frame(maxWidth: 360, alignment: .leading)
                if !p.hint.isEmpty {
                    text(p.hint).font(.system(size: 12)).foregroundColor(model.failed ? .orange : .secondary)
                        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 360, alignment: .leading).padding(.top, 14)
                }
            }
            Spacer(minLength: 16)
            HStack(spacing: 10) {
                if model.success == nil {
                    if let w = p.waiting {
                        ProgressView().controlSize(.small)
                        Text(w).font(.system(size: 12)).foregroundColor(.secondary)
                    }
                    Spacer()
                    if let s = p.skip { Button(s, action: model.onSkip) }
                    if let n = p.next { Button(n, action: model.onNext).keyboardShortcut(.defaultAction) }
                }
            }
            .frame(height: 32).controlSize(.large)
        }
        .padding(.horizontal, 28).padding(.top, 36).padding(.bottom, 22)
        .frame(width: 500, height: 480)
    }

    private func text(_ s: String) -> Text { Text(LocalizedStringKey(s)) } // reads **bold**
}

// Walks through connecting a phone, one step at a time. Opens by itself until one has been set up.
final class Setup: NSObject, NSWindowDelegate {
    static let shared = Setup()
    static var needed: Bool { UserDefaults.standard.string(forKey: "phone") == nil }

    // What has been confirmed so far. The step follows from it, so unplugging the phone goes back a step.
    struct Facts {
        var plugged = false, debugging = false, tools = false
        var phone: String?, usb = false, wifi = false, share = false
        var developer = false, skipWifi = false, skipShare = false

        var step: SetupStep {
            if phone == nil || !(usb || wifi) {
                if !plugged { return .plug }
                if !debugging { return developer ? .debugging : .developer }
                return tools ? .allow : .tools
            }
            if !share && !skipShare { return .share } // first, so the Mac can reconnect after the phone restarts
            return wifi || skipWifi ? .done : .wifi
        }
    }

    let model = SetupModel()
    private(set) var facts = Facts()
    private var window: NSWindow?
    private var round = 0

    func show() {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SetupView(model: model)))
            w.styleMask = [.titled, .closable, .fullSizeContentView]
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.title = "Set up My Phone"
            w.isReleasedWhenClosed = false
            w.delegate = self
            window = w
            model.onNext = { [weak self] in self?.next() }
            model.onSkip = { [weak self] in self?.skip() }
        }
        if window?.isVisible != true {
            begin()
            placeInCenter()
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func begin() {
        facts = Facts()
        model.success = nil
        model.copied = false
        model.step = .plug
        clearStep()
        round += 1
        let r = round
        Thread.detachNewThread { [self] in
            while DispatchQueue.main.sync(execute: { r == round }) {
                look(r)
                Thread.sleep(forTimeInterval: 0.8)
            }
        }
    }

    func windowWillClose(_ n: Notification) { round += 1 }

    // NSWindow.center() leaves it high on the screen; this puts it in the middle of the screen with the pointer.
    private func placeInCenter() {
        guard let w = window else { return }
        w.layoutIfNeeded()
        let m = NSEvent.mouseLocation
        guard let v = (NSScreen.screens.first { $0.frame.contains(m) } ?? NSScreen.main)?.visibleFrame else { w.center(); return }
        let s = w.frame.size
        w.setFrameOrigin(NSPoint(x: (v.midX - s.width / 2).rounded(), y: (v.midY - s.height / 2).rounded()))
    }

    private func main(_ f: @escaping () -> Void) { DispatchQueue.main.async(execute: f) }

    private func clearStep() {
        model.working = false
        model.failed = false
    }

    private func next() {
        switch model.step {
        case .developer: facts.developer = true; update()
        case .tools:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(model.command, forType: .string)
            model.copied = true
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"))
        case .wifi:
            guard let p = facts.phone else { return }
            model.working = true
            model.failed = false
            let r = round
            DispatchQueue.global().async { [self] in
                PhoneLink.start(p)
                PhoneLink.connect()
                // The next check moves on once it's connected.
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [self] in
                    if r == round, model.step == .wifi, model.working { model.working = false; model.failed = true }
                }
            }
        case .share: installShare()
        case .done: finish()
        default: break
        }
    }

    private func skip() {
        if model.step == .wifi { facts.skipWifi = true } else { facts.skipShare = true }
        update(quietly: true)
    }

    // Moves on once the current step is confirmed.
    private func update(quietly: Bool = false) {
        guard model.success == nil, facts.step != model.step else { return }
        let messages: [SetupStep: String] = [.plug: "Found your phone", .debugging: "USB debugging is on", .tools: "Tools installed",
                                             .allow: "This Mac is allowed", .wifi: "Connected over Wi-Fi", .share: "My Phone is on your phone"]
        guard !quietly, facts.step.rawValue > model.step.rawValue, let m = messages[model.step] else {
            model.step = facts.step
            clearStep()
            return
        }
        model.success = m
        let r = round
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [self] in
            guard r == round else { return }
            model.success = nil
            model.step = facts.step
            clearStep()
        }
    }

    // Checks everything the Mac can see. Runs off the main thread.
    private func look(_ r: Int) {
        var f = DispatchQueue.main.sync { facts }
        let fm = FileManager.default
        let brew = fm.isExecutableFile(atPath: bin + "brew")
        (f.plugged, f.debugging) = Setup.usbPhone()
        f.tools = fm.isExecutableFile(atPath: bin + "adb") && fm.isExecutableFile(atPath: bin + "scrcpy")
        f.usb = false
        f.wifi = false
        if f.tools {
            let devices = lines(["devices"]).filter { $0.count >= 2 && rank($0[0]) < 2 } // starts adb if needed
            let ready = devices.filter { $0[1] == "device" }.map { $0[0] }
            // Only a plugged-in phone counts as new; another one may be connected over Wi-Fi.
            if let d = ready.first(where: { !isWifi($0) }) {
                if f.phone != d { f.share = false }
                f.phone = d
                f.usb = true
            }
            if let p = f.phone {
                let wireless = ready.first { PhoneLink.isLink($0) && belongs($0, to: p) }
                f.wifi = wireless != nil
                if !f.share, let s = f.usb ? p : wireless {
                    f.share = lines(["-s", s, "shell", "pm path local.myphone.share"]).first?.first?.hasPrefix("package:") == true
                }
            }
        }
        main { [self] in
            guard r == round else { return }
            // Buttons may have been pressed meanwhile.
            f.developer = facts.developer
            f.skipWifi = facts.skipWifi
            f.skipShare = facts.skipShare
            facts = f
            if model.brew != brew { model.brew = brew; model.copied = false }
            update()
        }
    }


    private func installShare() {
        guard let p = facts.phone, let apk = Bundle.main.path(forResource: "share", ofType: "apk") else { model.failed = true; return }
        model.working = true
        model.failed = false
        let usb = facts.usb
        DispatchQueue.global().async { [self] in
            let s = usb ? p : lines(["devices"]).first { $0.count >= 2 && $0[1] == "device" && belongs($0[0], to: p) }?[0] ?? p
            let ok = lines(["-s", s, "install", "-r", apk], timeout: 90).contains { $0.first == "Success" }
            if ok { PhoneLink.prepareApp(s) }
            main { self.model.working = false; self.model.failed = !ok } // the next check moves on
        }
    }

    private func finish() {
        guard let p = facts.phone else { return }
        UserDefaults.standard.set(p, forKey: "phone")
        window?.close()
        PhoneNotifications.shared.stop()
        PhoneNotifications.shared.start()
        openPhone()
    }

    // Whether an Android phone is plugged in, and whether its USB debugging is on. Works before adb is installed.
    static func usbPhone() -> (plugged: Bool, debugging: Bool) {
        var all: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostInterface"), &all) == KERN_SUCCESS else { return (false, false) }
        defer { IOObjectRelease(all) }
        var plugged = false, debugging = false
        while case let i = IOIteratorNext(all), i != 0 {
            defer { IOObjectRelease(i) }
            func number(_ key: String) -> Int { IORegistryEntryCreateCFProperty(i, key as CFString, nil, 0)?.takeRetainedValue() as? Int ?? -1 }
            let kind = (number("bInterfaceClass"), number("bInterfaceSubClass"), number("bInterfaceProtocol"))
            let name = IORegistryEntryCreateCFProperty(i, "kUSBString" as CFString, nil, 0)?.takeRetainedValue() as? String
            if kind == (255, 66, 1) { plugged = true; debugging = true } // adb
            if number("idVendor") != 0x05ac, (kind.0 == 6 && kind.1 == 1) || name == "MTP" { plugged = true } // file transfer; iPhones have it too
        }
        return (plugged, debugging)
    }
}
