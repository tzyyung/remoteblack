import Foundation

/// Polls for an active TeamViewer remote session by checking whether the
/// `TeamViewer_Desktop` helper process exists. That process is spawned only
/// while a session is connected, so its presence is a reliable signal —
/// much cleaner than parsing log files or sniffing TCP traffic (the latter
/// can't distinguish standby keepalive from an actual session).
final class SessionMonitor {
    var onStateChange: ((Bool) -> Void)?

    private let pollInterval: TimeInterval
    private let targetProcessNames: [String]
    private var timer: DispatchSourceTimer?
    private var wasActive = false

    init(pollInterval: TimeInterval = 1.5,
         targetProcessNames: [String] = ["TeamViewer_Desktop"]) {
        self.pollInterval = pollInterval
        self.targetProcessNames = targetProcessNames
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
        let active = targetProcessNames.contains { processExists(named: $0) }
        guard active != wasActive else { return }
        wasActive = active
        DispatchQueue.main.async { [weak self] in
            self?.onStateChange?(active)
        }
    }

    private func processExists(named name: String) -> Bool {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        task.arguments = ["-x", name]
        task.standardOutput = Pipe()
        task.standardError = Pipe()
        do {
            try task.run()
            task.waitUntilExit()
            return task.terminationStatus == 0
        } catch {
            return false
        }
    }
}
