import AVFoundation
import AudioToolbox
import CoreAudio

// Sound passed between threads. Starts after a little has arrived, and skips ahead if it falls behind.
final class SoundQueue {
    private var lock = os_unfair_lock_s()
    private var samples: [Float], head = 0, count = 0, started = false
    private let start: Int, most: Int

    init(start: Int, most: Int) {
        self.start = start
        self.most = most
        samples = [Float](repeating: 0, count: most * 2)
    }

    func write(_ p: UnsafeBufferPointer<Float>) {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        for v in p {
            samples[(head + count) % samples.count] = v
            if count < samples.count { count += 1 } else { head = (head + 1) % samples.count }
        }
        if count > most { // too much delay
            head = (head + count - start) % samples.count
            count = start
        }
    }

    // Fills the rest with silence. Returns how much was real.
    @discardableResult func read(_ p: UnsafeMutableBufferPointer<Float>) -> Int {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        if !started && count >= start { started = true }
        let n = started ? min(count, p.count) : 0
        for i in 0..<n { p[i] = samples[(head + i) % samples.count] }
        for i in n..<max(n, p.count) { p[i] = 0 }
        head = (head + n) % samples.count
        count -= n
        if started && n < p.count { started = false } // ran out: build up a little again
        return n
    }
}

struct SoundError: LocalizedError {
    let step: String, code: OSStatus
    var errorDescription: String? { "\(step): \(code)" }
}

// The Mac's microphone and speakers during a call, with echo cancellation so callers don't hear themselves.
// Sound both ways is what the phone takes: 16 kHz, mono, sent 20 ms at a time.
final class CallAudio {
    var muted = false
    private(set) var heard = 0 // samples from the microphone
    private var unit: AudioUnit?
    private let caller = SoundQueue(start: 960, most: 4000) // 60 ms, 250 ms
    private let mic = SoundQueue(start: 1, most: 16000)
    private var scratch = [Float](repeating: 0, count: 8192)
    private var left: [Int16] = []
    private var timer: DispatchSourceTimer?
    private let work = DispatchQueue(label: "call audio", qos: .userInteractive)
    private let send: (Data) -> Void
    private var listener: AudioObjectPropertyListenerBlock?
    private static let watched = [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice]

    init(send: @escaping (Data) -> Void) { self.send = send }

    func start() throws {
        try open()
        // Headphones connected or removed mid-call.
        let l: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.reopen() }
        for w in CallAudio.watched {
            var at = AudioObjectPropertyAddress(mSelector: w, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &at, .main, l)
        }
        listener = l
        let t = DispatchSource.makeTimerSource(queue: work)
        t.schedule(deadline: .now(), repeating: .milliseconds(10), leeway: .milliseconds(1))
        t.setEventHandler { [weak self] in self?.sendMic() }
        t.resume()
        timer = t
    }

    // Moves to the microphone and speakers now chosen.
    func reopen() {
        guard timer != nil else { return }
        close()
        do { try open() } catch { logger.notice("call sound stopped: \(error.localizedDescription, privacy: .public)") }
    }

    private func open() throws {
        var kind = AudioComponentDescription(componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_VoiceProcessingIO,
                                             componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        var made: AudioUnit?
        guard let c = AudioComponentFindNext(nil, &kind), AudioComponentInstanceNew(c, &made) == noErr, let u = made else {
            throw SoundError(step: "create", code: -1)
        }
        func set<T>(_ step: String, _ id: AudioUnitPropertyID, _ scope: AudioUnitScope, _ element: AudioUnitElement, _ value: T) throws {
            let r = withUnsafeBytes(of: value) { AudioUnitSetProperty(u, id, scope, element, $0.baseAddress, UInt32($0.count)) }
            if r != noErr { throw SoundError(step: step, code: r) }
        }
        do {
            // Element 1 is the microphone, 0 the speakers.
            if let d = SoundDevice.current(input: true) { try set("microphone", kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 1, d.id) }
            if let d = SoundDevice.current(input: false) { try set("speakers", kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, d.id) }
            let voice = AudioStreamBasicDescription(mSampleRate: 16000, mFormatID: kAudioFormatLinearPCM,
                                                    mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
                                                    mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
                                                    mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
            try set("microphone format", kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, voice)
            try set("speaker format", kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, voice)
            let me = Unmanaged.passUnretained(self).toOpaque()
            try set("microphone callback", kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0, AURenderCallbackStruct(inputProc: { me, flags, time, _, frames, _ in
                Unmanaged<CallAudio>.fromOpaque(me).takeUnretainedValue().record(flags, time, frames)
            }, inputProcRefCon: me))
            try set("speaker callback", kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, AURenderCallbackStruct(inputProc: { me, flags, _, _, frames, list in
                guard let p = list?.pointee.mBuffers.mData?.assumingMemoryBound(to: Float.self) else { return noErr }
                let n = Unmanaged<CallAudio>.fromOpaque(me).takeUnretainedValue().caller.read(UnsafeMutableBufferPointer(start: p, count: Int(frames)))
                if n == 0 { flags.pointee.insert(.unitRenderAction_OutputIsSilence) }
                return noErr
            }, inputProcRefCon: me))
            // This can fail for a moment while macOS sets the devices up.
            var r: OSStatus = noErr
            for attempt in 0..<5 {
                if attempt > 0 { Thread.sleep(forTimeInterval: 0.1) }
                r = AudioUnitInitialize(u)
                if r == noErr { break }
            }
            if r != noErr { throw SoundError(step: "prepare", code: r) }
            unit = u
            r = AudioOutputUnitStart(u)
            if r != noErr { unit = nil; AudioUnitUninitialize(u); throw SoundError(step: "start", code: r) }
        } catch {
            AudioComponentInstanceDispose(u)
            throw error
        }
    }

    private func record(_ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>, _ time: UnsafePointer<AudioTimeStamp>, _ frames: UInt32) -> OSStatus {
        guard let u = unit, Int(frames) <= scratch.count else { return noErr }
        return scratch.withUnsafeMutableBufferPointer { b in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: frames * 4, mData: b.baseAddress))
            let r = AudioUnitRender(u, flags, time, 1, frames, &list)
            if r == noErr { mic.write(UnsafeBufferPointer(start: b.baseAddress, count: Int(frames))) }
            return r
        }
    }

    private func sendMic() {
        var b = [Float](repeating: 0, count: 1600)
        let n = b.withUnsafeMutableBufferPointer { mic.read($0) }
        guard n > 0 else { return }
        heard += n
        left += b[0..<n].map { Int16(max(-1, min(1, $0)) * 32767) }
        while left.count >= 320 {
            send(muted ? Data(count: 640) : left[0..<320].withUnsafeBytes { Data($0) })
            left.removeFirst(320)
        }
    }

    func play(_ d: Data) {
        let f = d.withUnsafeBytes { $0.bindMemory(to: Int16.self).map { Float(Int16(littleEndian: $0)) / 32768 } }
        f.withUnsafeBufferPointer { caller.write($0) }
    }

    private func close() {
        guard let u = unit else { return }
        AudioOutputUnitStop(u)
        AudioUnitUninitialize(u)
        unit = nil
        AudioComponentInstanceDispose(u)
    }

    func stop() {
        timer?.cancel()
        timer = nil
        if let l = listener {
            for w in CallAudio.watched {
                var at = AudioObjectPropertyAddress(mSelector: w, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
                AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &at, .main, l)
            }
            listener = nil
        }
        close()
    }

    // For --test-sound: uses the microphone for a second, plays nothing and keeps nothing.
    static func test() {
        let a = CallAudio { _ in }
        do {
            try a.start()
            Thread.sleep(forTimeInterval: 1)
            logger.notice("sound test: ok, \(a.heard) samples from the microphone, allowed \(AVCaptureDevice.authorizationStatus(for: .audio) == .authorized)")
        } catch { logger.notice("sound test: \(error.localizedDescription, privacy: .public)") }
        a.stop()
    }
}
