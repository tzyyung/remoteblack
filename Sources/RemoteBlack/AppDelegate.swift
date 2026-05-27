import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let monitor = SessionMonitor()
    private let display = DisplayController()
    private let hotkeys = HotkeyManager()
    private let statusPanel = StatusPanel()
    private var menuBar: MenuBarController!

    private var enabled = true
    private var lastSessionActive = false
    private var isBlanked = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Crash recovery: if a previous run died (SIGKILL, force quit) while
        // blanked, gamma is still 0 and the user is stuck on a dark screen.
        // restoreOnLaunch replays the persisted pre-blank snapshot exactly
        // (no-op when there's no snapshot, i.e. last exit was clean).
        // Runs BEFORE session monitoring starts, so we restore first and let
        // detection re-blank only if a session is actually active.
        display.restoreOnLaunch()
        installSignalHandlers()

        menuBar = MenuBarController(
            getEnabled: { [weak self] in self?.enabled ?? false },
            setEnabled: { [weak self] in self?.enabled = $0 },
            getSessionActive: { [weak self] in self?.lastSessionActive ?? false },
            getBlanked: { [weak self] in self?.isBlanked ?? false },
            manualBlank: { [weak self] in self?.blank() },
            manualRestore: { [weak self] in self?.restore() },
            toggleStatusPanel: { [weak self] in self?.toggleStatusPanel() },
            isStatusPanelVisible: { [weak self] in self?.statusPanel.isVisible ?? false },
            getDDCMode: { [weak self] in self?.display.isDDCMode ?? false },
            setDDCMode: { [weak self] in self?.display.isDDCMode = $0 },
            quit: { NSApp.terminate(nil) }
        )

        monitor.onStateChange = { [weak self] active in
            guard let self else { return }
            self.log("onStateChange(active=\(active)): enabled=\(self.enabled) isBlanked=\(self.isBlanked) lastSessionActive=\(self.lastSessionActive)")
            self.lastSessionActive = active
            self.refreshUI(lastEvent: active ? "session up" : "session down")
            guard self.enabled else {
                self.log("onStateChange: guarded out (enabled=false) — no blank/restore")
                return
            }
            if active { self.blank(source: "session") } else { self.restore(source: "session") }
        }
        monitor.start()

        hotkeys.onBlank = { [weak self] in self?.blank() }
        hotkeys.onRestore = { [weak self] in self?.restore() }
        hotkeys.install()
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Synchronous: the process exits as soon as this returns, so an
        // async dispatch would never get to run — that would strand the
        // user at brightness 0.
        display.restoreSync()
    }

    private func blank(source: String = "manual") {
        log("blank(source=\(source)): isBlanked \(isBlanked)→true lastSessionActive=\(lastSessionActive)")
        // Cue BEFORE we start the work — once gamma=0 is in effect the
        // user can't see anything else, so any audible signal needs to
        // fire while the speakers are still associated with a visible
        // screen (psychologically — the speakers obviously still play).
        NSSound(named: "Tink")?.play()
        isBlanked = true
        refreshUI(lastEvent: "blank")
        display.blank { [weak self] in self?.refreshUI() }
    }

    private func restore(source: String = "manual") {
        log("restore(source=\(source)): isBlanked \(isBlanked)→false lastSessionActive=\(lastSessionActive)")
        NSSound(named: "Glass")?.play()
        isBlanked = false
        display.restore { [weak self] in
            self?.refreshUI(lastEvent: "restore")
        }
    }

    private func toggleStatusPanel() {
        if statusPanel.isVisible {
            statusPanel.hide()
        } else {
            statusPanel.show()
            refreshUI()
        }
        menuBar.refresh()
    }

    private func refreshUI(lastEvent: String? = nil) {
        statusPanel.update(blanked: isBlanked,
                           sessionActive: lastSessionActive,
                           lastEvent: lastEvent)
        menuBar.refresh()
    }

    /// Catch SIGTERM/SIGINT/SIGHUP and reset gamma synchronously before
    /// the process dies. Without this, sending the app any termination
    /// signal other than the normal Cocoa Quit menu would skip
    /// `applicationWillTerminate` and leave the user staring at a black
    /// screen.
    private func installSignalHandlers() {
        let signals: [Int32] = [SIGTERM, SIGINT, SIGHUP]
        for s in signals {
            signal(s) { _ in
                CGDisplayRestoreColorSyncSettings()
                _exit(0)
            }
        }
    }

    private func log(_ message: String) {
        FileHandle.standardError.write(Data("[RemoteBlack] \(message)\n".utf8))
    }
}
