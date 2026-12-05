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

final class SoundMenu: NSObject {
    static let shared = SoundMenu()

    func open() {
        let menu = NSMenu()
        for input in [true, false] {
            if !input { menu.addItem(.separator()) }
            menu.addItem(.sectionHeader(title: input ? "Microphone" : "Speaker"))
            let devices = SoundDevice.all(input: input), key = input ? "microphone" : "speaker"
            let picked = devices.first { $0.uid == UserDefaults.standard.string(forKey: key) }
            add(menu, "Same as Mac" + (SoundDevice.standard(input: input, devices).map { " (\($0.name))" } ?? ""), key, "", picked == nil)
            for d in devices { add(menu, d.name, key, d.uid, d.uid == picked?.uid) }
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    private func add(_ menu: NSMenu, _ title: String, _ key: String, _ uid: String, _ on: Bool) {
        let i = NSMenuItem(title: title, action: #selector(pick(_:)), keyEquivalent: "")
        i.target = self
        i.representedObject = [key, uid]
        i.state = on ? .on : .off
        menu.addItem(i)
    }

    @objc private func pick(_ i: NSMenuItem) {
        guard let v = i.representedObject as? [String], v.count == 2 else { return }
        UserDefaults.standard.set(v[1].isEmpty ? nil : v[1], forKey: v[0])
        Calls.shared.changeDevices()
    }
}
