import AVFoundation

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

// Turns the microphone's sound into what the phone takes: 16 kHz, 16-bit, mono, 20 ms at a time.
final class Packer {
    static let rate = 16000.0, frame = 320
    private let converter: AVAudioConverter
    private let from: AVAudioFormat, to: AVAudioFormat
    private var left: [Int16] = []

    init?(rate: Double) {
        guard let f = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let t = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Packer.rate, channels: 1, interleaved: true),
              let c = AVAudioConverter(from: f, to: t) else { return nil }
        from = f; to = t; converter = c
    }

    func pack(_ input: [Float]) -> [Data] {
        guard !input.isEmpty, let b = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: AVAudioFrameCount(input.count)),
              let o = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: AVAudioFrameCount(Double(input.count) * to.sampleRate / from.sampleRate) + 64)
        else { return [] }
        b.frameLength = AVAudioFrameCount(input.count)
        input.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: input.count) }
        var given = false
        var error: NSError?
        converter.convert(to: o, error: &error) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true
            status.pointee = .haveData
            return b
        }
        left += UnsafeBufferPointer(start: o.int16ChannelData![0], count: Int(o.frameLength))
        var packets: [Data] = []
        while left.count >= Packer.frame {
            packets.append(left[0..<Packer.frame].withUnsafeBytes { Data($0) })
            left.removeFirst(Packer.frame)
        }
        return packets
    }
}

// The Mac's microphone and speakers during a call, with echo cancellation so callers don't hear themselves.
final class CallAudio {
    var muted = false
    private let engine = AVAudioEngine()
    private let caller = SoundQueue(start: 960, most: 4000) // 60 ms, 250 ms
    private let mic = SoundQueue(start: 1, most: 48000)
    private var packer: Packer?
    private var timer: DispatchSourceTimer?
    private let work = DispatchQueue(label: "call audio", qos: .userInteractive)
    private let send: (Data) -> Void
    private var observer: NSObjectProtocol?

    init(send: @escaping (Data) -> Void) { self.send = send }

    func start() throws {
        let input = engine.inputNode
        try input.setVoiceProcessingEnabled(true)
        guard let voice = AVAudioFormat(standardFormatWithSampleRate: Packer.rate, channels: 1) else { return }
        let queue = caller, mic = self.mic
        let speaker = AVAudioSourceNode(format: voice) { silent, _, frames, list in
            let b = UnsafeMutableAudioBufferListPointer(list)
            guard let p = b[0].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let n = queue.read(UnsafeMutableBufferPointer(start: p, count: Int(frames)))
            silent.pointee = ObjCBool(n == 0)
            return noErr
        }
        engine.attach(speaker)
        engine.connect(speaker, to: engine.mainMixerNode, format: voice)
        let format = input.outputFormat(forBus: 0)
        packer = Packer(rate: format.sampleRate)
        let sink = AVAudioSinkNode { _, frames, list in
            // The first channel is the cleaned-up voice.
            let b = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
            if let p = b[0].mData?.assumingMemoryBound(to: Float.self) { mic.write(UnsafeBufferPointer(start: p, count: Int(frames))) }
            return noErr
        }
        engine.attach(sink)
        engine.connect(input, to: sink, format: format)
        engine.prepare()
        try engine.start()
        // Headphones connected or removed mid-call.
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            guard let self = self, !self.engine.isRunning else { return }
            do { try self.engine.start() } catch { logger.notice("call sound stopped: \(error.localizedDescription, privacy: .public)") }
        }
        let t = DispatchSource.makeTimerSource(queue: work)
        t.schedule(deadline: .now(), repeating: .milliseconds(10), leeway: .milliseconds(1))
        t.setEventHandler { [weak self] in self?.sendMic() }
        t.resume()
        timer = t
    }

    private func sendMic() {
        var b = [Float](repeating: 0, count: 4800)
        let n = b.withUnsafeMutableBufferPointer { mic.read($0) }
        guard n > 0 else { return }
        for p in packer?.pack(Array(b[0..<n])) ?? [] { send(muted ? Data(count: p.count) : p) }
    }

    func play(_ d: Data) {
        let f = d.withUnsafeBytes { $0.bindMemory(to: Int16.self).map { Float(Int16(littleEndian: $0)) / 32768 } }
        f.withUnsafeBufferPointer { caller.write($0) }
    }

    func stop() {
        timer?.cancel()
        if let o = observer { NotificationCenter.default.removeObserver(o) }
        engine.stop()
    }
}
