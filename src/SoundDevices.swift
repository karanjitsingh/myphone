import AppKit
import CoreAudio

// A microphone or speaker, and the menu for picking one.
struct SoundDevice {
    let id: AudioDeviceID, uid: String, name: String, kind: UInt32

    private static func get<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: T) -> T? {
        var at = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var v = value, size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutablePointer(to: &v) { AudioObjectGetPropertyData(object, &at, 0, nil, &size, $0) } == noErr ? v : nil
    }

    private static func text(_ d: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String {
        (get(d, selector, nil as Unmanaged<CFString>?) ?? nil)?.takeRetainedValue() as String? ?? ""
    }

    // Leaves out combined ("aggregate") devices, which echo cancellation can't use.
    static func all(input: Bool) -> [SoundDevice] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var at = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        AudioObjectGetPropertyDataSize(system, &at, 0, nil, &size)
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard !ids.isEmpty, AudioObjectGetPropertyData(system, &at, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { d in
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: input ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput,
                                                     mElement: kAudioObjectPropertyElementMain)
            var n: UInt32 = 0
            let kind = get(d, kAudioDevicePropertyTransportType, UInt32(0)) ?? 0
            guard AudioObjectGetPropertyDataSize(d, &streams, 0, nil, &n) == noErr, n > 0, kind != kAudioDeviceTransportTypeAggregate else { return nil }
            return SoundDevice(id: d, uid: text(d, kAudioDevicePropertyDeviceUID), name: text(d, kAudioObjectPropertyName), kind: kind)
        }
    }

    // What the Mac uses, or the built-in one if that's a combined device.
    static func standard(input: Bool, _ devices: [SoundDevice]) -> SoundDevice? {
        let id = get(AudioObjectID(kAudioObjectSystemObject), input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice, AudioDeviceID(0))
        return devices.first { $0.id == id } ?? devices.first { $0.kind == kAudioDeviceTransportTypeBuiltIn } ?? devices.first
    }

    // The picked one while it's connected, otherwise the standard one.
    static func current(input: Bool) -> SoundDevice? {
        let devices = all(input: input), uid = UserDefaults.standard.string(forKey: input ? "microphone" : "speaker")
        return devices.first { $0.uid == uid } ?? standard(input: input, devices)
    }
}

// What can be picked, including the Mac's default.
struct SoundChoice: Identifiable {
    let id: String, title: String, key: String, uid: String, on: Bool

    static func all(input: Bool) -> [SoundChoice] {
        let devices = SoundDevice.all(input: input), key = input ? "microphone" : "speaker"
        let picked = devices.first { $0.uid == UserDefaults.standard.string(forKey: key) }
        let standard = "Default" + (SoundDevice.standard(input: input, devices).map { " (\($0.name))" } ?? "")
        return [SoundChoice(id: key, title: standard, key: key, uid: "", on: picked == nil)]
            + devices.map { SoundChoice(id: key + $0.uid, title: $0.name, key: key, uid: $0.uid, on: $0.uid == picked?.uid) }
    }

    func pick() {
        UserDefaults.standard.set(uid.isEmpty ? nil : uid, forKey: key)
        Calls.shared.changeDevices()
    }
}

// The same choices as a menu, for the call pop-up.
final class SoundMenu: NSObject {
    static let shared = SoundMenu()

    func open(_ kinds: [Bool] = [true, false]) { // true for microphones, false for speakers
        let menu = NSMenu()
        menu.appearance = NSAppearance(named: .darkAqua)
        for input in kinds {
            if menu.items.count > 0 { menu.addItem(.separator()) }
            menu.addItem(.sectionHeader(title: input ? "Microphone" : "Speaker"))
            for c in SoundChoice.all(input: input) {
                let i = NSMenuItem(title: c.title, action: #selector(pick(_:)), keyEquivalent: "")
                i.target = self
                i.representedObject = c
                i.state = c.on ? .on : .off
                menu.addItem(i)
            }
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    @objc private func pick(_ i: NSMenuItem) { (i.representedObject as? SoundChoice)?.pick() }
}
