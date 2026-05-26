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
        // Safety net: if a previous run died (crash, SIGKILL, force quit)
        // while gamma was set to black, the user would be stuck staring
        // at a dark screen with no obvious way out. Always reset the
        // calibration on launch. Cheap to call, no-op when gamma was
        // already at default.
        CGDisplayRestoreColorSyncSettings()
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
            quit: { NSApp.terminate(nil) }
        )

        monitor.onStateChange = { [weak self] active in
            guard let self else { return }
            self.lastSessionActive = active
            self.refreshUI(lastEvent: active ? "session up" : "session down")
            guard self.enabled else { return }
            if active { self.blank() } else { self.restore() }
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

    private func blank() {
        // Cue BEFORE we start the work — once gamma=0 is in effect the
        // user can't see anything else, so any audible signal needs to
        // fire while the speakers are still associated with a visible
        // screen (psychologically — the speakers obviously still play).
        NSSound(named: "Tink")?.play()
        isBlanked = true
        refreshUI(lastEvent: "blank")
        display.blank { [weak self] in self?.refreshUI() }
    }

    private func restore() {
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
}
