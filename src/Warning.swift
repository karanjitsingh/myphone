import AppKit

struct Problem {
    var title: String, detail: String
    var connection = true // clears by itself once the phone answers again
}

// What's stopping the phone from opening, shown on the menu bar icon and over an open phone window.
final class Trouble: ObservableObject {
    static let shared = Trouble()
    @Published private(set) var problem: Problem?
    @Published private(set) var retrying = false
    private(set) var frozen: Resume? // the phone window still open on its last picture
    private var round = 0
    var onChange = {}

    // Call on the main thread, once nothing is trying to connect any more.
    func show(_ p: Problem, _ resume: Resume?) {
        problem = p
        retrying = false
        switching = false
        busy = false
        frozen = nil
        if var r = resume, let old = r.old, old.isRunning {
            r.avoid = nil
            r.tries = 0
            frozen = r
            if bridge == nil, let w = windowOf(old.processIdentifier) {
                bridge = Bridge(frame: w.frame, link: .searching, inFront: false, above: w.number)
            }
            bridge?.warn(p, over: old.processIdentifier) { Trouble.shared.retry() }
        } else {
            bridge?.close()
            bridge = nil
            opening?.fail(p) { Trouble.shared.retry() }
        }
        onChange()
        round += 1
        if p.connection { watch(round) }
    }

    func clear() {
        guard problem != nil else { return }
        problem = nil
        retrying = false
        round += 1
        onChange()
    }

    func retry(asked: Bool = true) {
        guard !busy else { return }
        busy = true
        retrying = problem != nil
        round += 1
        onChange()
        opening?.search()
        guard var r = frozen, let old = r.old, old.isRunning else { frozen = nil; start(); return }
        frozen = nil
        switching = true
        cancelled = false
        // Don't take over from another app when the phone comes back by itself.
        r.previousApp = NSWorkspace.shared.frontmostApplication
        r.frontmost = asked || r.previousApp?.processIdentifier == old.processIdentifier
        bridge?.search()
        start(r)
    }

    // The frozen window was closed, so there's nothing left to cover.
    func closed(_ p: Process) {
        guard frozen?.old === p else { return }
        frozen = nil
        bridge?.close()
        bridge = nil
    }

    // Clears the warning when the window of a new session appears.
    func clear(whenOpen p: Process) {
        guard problem != nil, p.isRunning, mirror === p, let c = companion else { return }
        if c.windowNumber != nil { clear(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.clear(whenOpen: p) }
    }

    private func watch(_ r: Int) {
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { [self] in
            guard DispatchQueue.main.sync(execute: { r == round }) else { return }
            let phone = UserDefaults.standard.string(forKey: "phone")
            let ready = lines(["devices"]).filter { $0.count >= 2 && $0[1] == "device" && (phone == nil || belongs($0[0], to: phone!)) }
            let back = ready.map({ $0[0] }).min { rank($0) < rank($1) }.map(answers) ?? false
            DispatchQueue.main.async { [self] in
                guard r == round else { return }
                if !back { watch(r) } else if frozen != nil { retry(asked: false) } else { clear() }
            }
        }
    }
}

// A process's main window, in AppKit coordinates.
func windowOf(_ pid: pid_t) -> (number: Int, frame: NSRect)? {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]],
          let screen = NSScreen.screens.first else { return nil }
    for w in list where (w[kCGWindowOwnerPID as String] as? pid_t) == pid && (w[kCGWindowLayer as String] as? Int) == 0 {
        guard let n = w[kCGWindowNumber as String] as? Int, let b = w[kCGWindowBounds as String] as? NSDictionary,
              let r = CGRect(dictionaryRepresentation: b), r.width > 100, r.height > 100 else { continue }
        return (n, NSRect(x: r.minX, y: screen.frame.height - r.maxY, width: r.width, height: r.height))
    }
    return nil
}

// Shows the problem on the menu bar icon, and over the phone window if one is still open.
func warn(_ title: String, _ detail: String, connection: Bool = true, _ resume: Resume? = nil) {
    DispatchQueue.main.async { Trouble.shared.show(Problem(title: title, detail: detail, connection: connection), resume) }
}
