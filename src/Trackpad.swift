import Foundation

// Reads raw trackpad touches, since macOS doesn't pass three-finger swipes to apps.
// Uses Apple's private MultitouchSupport framework.
enum Swipe { case left, right, up }

private typealias Callback = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32
private var handler: ((Swipe) -> Void)?
private var origin: (x: Float, y: Float)?
private var finished = false // ignore everything until all fingers lift
var onTouches: (([(x: Float, y: Float)]) -> Void)? // used for testing

private let contact: Callback = { _, data, count, _, _ in
    var t: [(x: Float, y: Float)] = []
    if let data = data {
        for i in 0..<Int(count) {
            let p = data + i * 96
            let state = p.load(fromByteOffset: 20, as: Int32.self)
            if state == 3 || state == 4 {
                t.append((p.load(fromByteOffset: 32, as: Float.self), p.load(fromByteOffset: 36, as: Float.self)))
            }
        }
    }
    onTouches?(t)
    if t.isEmpty { origin = nil; finished = false; return 0 }
    if t.count > 3 { finished = true }
    guard t.count == 3, !finished else { origin = nil; return 0 }
    let x = t.reduce(0) { $0 + $1.x } / 3, y = t.reduce(0) { $0 + $1.y } / 3
    guard let o = origin else { origin = (x, y); return 0 }
    let dx = (x - o.x) * 1.5, dy = y - o.y // trackpads are wider than tall
    var swipe: Swipe?
    if abs(dx) > 0.15 && abs(dx) > abs(dy) * 1.3 { swipe = dx > 0 ? .right : .left }
    else if dy > 0.15 && dy > abs(dx) * 1.3 { swipe = .up }
    if let s = swipe {
        finished = true
        DispatchQueue.main.async { handler?(s) }
    }
    return 0
}

private var devices: [UnsafeMutableRawPointer] = []
private var deviceList: CFArray?

@discardableResult
func startSwipes(_ h: @escaping (Swipe) -> Void) -> Int {
    handler = h
    guard devices.isEmpty,
          let lib = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW),
          let list = dlsym(lib, "MTDeviceCreateList"),
          let register = dlsym(lib, "MTRegisterContactFrameCallback"),
          let start = dlsym(lib, "MTDeviceStart") else { return devices.count }
    let createList = unsafeBitCast(list, to: (@convention(c) () -> Unmanaged<CFArray>?).self)
    let reg = unsafeBitCast(register, to: (@convention(c) (UnsafeMutableRawPointer, Callback) -> Void).self)
    let run = unsafeBitCast(start, to: (@convention(c) (UnsafeMutableRawPointer, Int32) -> Int32).self)
    guard let array = createList()?.takeRetainedValue() else { return 0 }
    deviceList = array
    for i in 0..<CFArrayGetCount(array) {
        guard let d = CFArrayGetValueAtIndex(array, i) else { continue }
        let dev = UnsafeMutableRawPointer(mutating: d)
        reg(dev, contact)
        _ = run(dev, 0)
        devices.append(dev)
    }
    return devices.count
}

func stopSwipes() { handler = nil }
