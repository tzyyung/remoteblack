import Foundation
import CoreGraphics

/// Detects an active remote-control session by watching for the on-screen
/// render windows that `TeamViewer_Desktop` creates only while a session is
/// actually connected.
///
/// Why windows and not process presence (the previous approach): on Apple
/// Silicon `TeamViewer_Desktop` runs as a persistent agent (`-RunAsAgent
/// YES`) — alive with a stable PID whenever TeamViewer is installed, whether
/// or not anyone is connected. Its presence, and its localhost IPC sockets,
/// therefore say *nothing* about session state; the real session connection
/// is held by the root `TeamViewer_Service` and isn't observable from user
/// space. The one thing that does track the session in user space is the
/// full-screen GPU surface `TeamViewer_Desktop` puts on screen to mirror the
/// display — it appears on connect and disappears on disconnect.
///
/// Verified empirically: across connect → disconnect → reconnect the
/// on-screen window count for owner `TeamViewer_Desktop` went 2 → 0 → 2 while
/// the process PID never changed once.
///
/// Enumerating windows by owner + on-screen flag needs no Screen Recording
/// permission (only reading window *titles* does), so this stays unprivileged.
///
/// We key on `TeamViewer_Desktop` specifically, not the main `TeamViewer`
/// GUI: during the reconnect handshake the GUI briefly shows a window before
/// any session exists, which would otherwise read as a false "active".
///
/// Known limitation: if TeamViewer's own "show black screen on this end"
/// privacy option is enabled, the render surface may not be created — in
/// that case TeamViewer is already blanking and RemoteBlack isn't needed.
final class SessionMonitor {
    var onStateChange: ((Bool) -> Void)?

    private let pollInterval: TimeInterval
    private let sessionOwnerName: String
    private var timer: DispatchSourceTimer?
    private var wasActive = false
    private var lastSignature = ""

    init(pollInterval: TimeInterval = 1.5,
         sessionOwnerName: String = "TeamViewer_Desktop") {
        self.pollInterval = pollInterval
        self.sessionOwnerName = sessionOwnerName
    }

    func start() {
        let t = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        t.schedule(deadline: .now() + .milliseconds(200),
                   repeating: pollInterval,
                   leeway: .milliseconds(200))
        t.setEventHandler { [weak self] in self?.tick() }
        timer = t
        t.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    private func tick() {
        let windows = onscreenSessionWindows()
        let active = !windows.isEmpty

        // Diagnostic: log the on-screen render-window set whenever it changes.
        let signature = "\(windows.count): " + windows.sorted().joined(separator: " ")
        if signature != lastSignature {
            log("windows: active=\(active) [\(signature)]")
            lastSignature = signature
        }

        guard active != wasActive else { return }
        wasActive = active
        log("transition: \(active ? "idle→active" : "active→idle")")
        DispatchQueue.main.async { [weak self] in
            self?.onStateChange?(active)
        }
    }

    /// On-screen windows owned by the session-render helper, described as
    /// `L<layer>:<w>x<h>` for the diagnostic log. Empty ⇒ no live session.
    private func onscreenSessionWindows() -> [String] {
        guard let list = CGWindowListCopyWindowInfo(CGWindowListOption(rawValue: 0),
                                                    kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var result: [String] = []
        for w in list {
            guard (w[kCGWindowOwnerName as String] as? String) == sessionOwnerName else { continue }
            guard (w[kCGWindowIsOnscreen as String] as? Bool) ?? false else { continue }
            let layer = (w[kCGWindowLayer as String] as? Int) ?? 0
            var wd = 0, ht = 0
            if let b = w[kCGWindowBounds as String] as? [String: Any] {
                wd = Int((b["Width"] as? Double) ?? 0)
                ht = Int((b["Height"] as? Double) ?? 0)
            }
            result.append("L\(layer):\(wd)x\(ht)")
        }
        return result
    }

    private func log(_ message: String) {
        FileHandle.standardError.write(Data("[RemoteBlack] \(message)\n".utf8))
    }
}
