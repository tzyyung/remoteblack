import AppKit

/// Owns the NSStatusItem and its menu. Pure presentation: state comes in
/// via getter closures from AppDelegate, user actions go back via action
/// closures. No business logic lives here.
final class MenuBarController {
    private let statusItem: NSStatusItem
    private let menu = NSMenu()

    private let getEnabled: () -> Bool
    private let setEnabled: (Bool) -> Void
    private let getSessionActive: () -> Bool
    private let getBlanked: () -> Bool
    private let manualBlank: () -> Void
    private let manualRestore: () -> Void
    private let toggleStatusPanel: () -> Void
    private let isStatusPanelVisible: () -> Bool
    private let getDDCMode: () -> Bool
    private let setDDCMode: (Bool) -> Void
    private let quit: () -> Void

    private var statusLabelItem: NSMenuItem!
    private var enabledItem: NSMenuItem!
    private var panelItem: NSMenuItem!
    private var ddcItem: NSMenuItem!
    private var blankItem: NSMenuItem!
    private var restoreItem: NSMenuItem!

    init(getEnabled: @escaping () -> Bool,
         setEnabled: @escaping (Bool) -> Void,
         getSessionActive: @escaping () -> Bool,
         getBlanked: @escaping () -> Bool,
         manualBlank: @escaping () -> Void,
         manualRestore: @escaping () -> Void,
         toggleStatusPanel: @escaping () -> Void,
         isStatusPanelVisible: @escaping () -> Bool,
         getDDCMode: @escaping () -> Bool,
         setDDCMode: @escaping (Bool) -> Void,
         quit: @escaping () -> Void) {
        self.getEnabled = getEnabled
        self.setEnabled = setEnabled
        self.getSessionActive = getSessionActive
        self.getBlanked = getBlanked
        self.manualBlank = manualBlank
        self.manualRestore = manualRestore
        self.toggleStatusPanel = toggleStatusPanel
        self.isStatusPanelVisible = isStatusPanelVisible
        self.getDDCMode = getDDCMode
        self.setDDCMode = setDDCMode
        self.quit = quit

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        buildMenu()
        refresh()
    }

    func refresh() {
        let active = getSessionActive()
        let blanked = getBlanked()
        let enabled = getEnabled()

        applyStatusBarIcon(blanked: blanked, sessionActive: active)

        statusItem.button?.toolTip = blanked
            ? "RemoteBlack — BLANKED"
            : (active ? "RemoteBlack — session active" : "RemoteBlack — idle")

        statusLabelItem.title = blanked
            ? "Status: BLANKED"
            : (active ? "Remote session: active" : "Remote session: idle")

        enabledItem.state = enabled ? .on : .off
        panelItem.state = isStatusPanelVisible() ? .on : .off
        ddcItem.state = getDDCMode() ? .on : .off
    }

    /// Traffic-light status badge.
    /// - 🟢 green  → idle, everything normal
    /// - 🟡 yellow → remote session detected, not yet blanked (caution)
    /// - 🔴 red    → screen currently blanked
    ///
    /// We draw the circle ourselves instead of using an SF Symbol because
    /// NSStatusItem treats symbol images as templates and strips their
    /// color — `isTemplate = false` plus `contentTintColor` *should*
    /// preserve it, but in practice the symbol kept rendering as a black
    /// dot. Drawing into a non-template NSImage avoids the whole class
    /// of quirks.
    private func applyStatusBarIcon(blanked: Bool, sessionActive: Bool) {
        let color: NSColor
        if blanked {
            color = .systemRed
        } else if sessionActive {
            color = .systemYellow
        } else {
            color = .systemGreen
        }
        statusItem.button?.image = makeDotImage(color: color)
        statusItem.button?.title = ""
    }

    private func makeDotImage(color: NSColor, diameter: CGFloat = 12) -> NSImage {
        let size = NSSize(width: diameter, height: diameter)
        let image = NSImage(size: size, flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5)).fill()
            return true
        }
        image.isTemplate = false
        return image
    }

    private func buildMenu() {
        statusLabelItem = NSMenuItem(title: "Remote session: —",
                                     action: nil, keyEquivalent: "")
        statusLabelItem.isEnabled = false
        menu.addItem(statusLabelItem)

        menu.addItem(.separator())

        enabledItem = NSMenuItem(title: "Auto-blank on session",
                                 action: #selector(toggleEnabled),
                                 keyEquivalent: "")
        enabledItem.target = self
        menu.addItem(enabledItem)

        panelItem = NSMenuItem(title: "Show status window",
                               action: #selector(togglePanel),
                               keyEquivalent: "")
        panelItem.target = self
        menu.addItem(panelItem)

        ddcItem = NSMenuItem(title: "真‧關背光 (DDC)",
                             action: #selector(toggleDDC),
                             keyEquivalent: "")
        ddcItem.target = self
        menu.addItem(ddcItem)

        menu.addItem(.separator())

        // The shortcuts shown here mirror the global Carbon hot-keys in
        // HotkeyManager. The local menu item shortcut is a visual hint;
        // the real handler is global and works even with the menu closed.
        blankItem = NSMenuItem(title: "Blank now",
                               action: #selector(triggerBlank),
                               keyEquivalent: "b")
        blankItem.keyEquivalentModifierMask = [.command, .control, .option]
        blankItem.target = self
        menu.addItem(blankItem)

        restoreItem = NSMenuItem(title: "Restore brightness",
                                 action: #selector(triggerRestore),
                                 keyEquivalent: "r")
        restoreItem.keyEquivalentModifierMask = [.command, .control, .option]
        restoreItem.target = self
        menu.addItem(restoreItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit RemoteBlack",
                                  action: #selector(triggerQuit),
                                  keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    @objc private func toggleEnabled() {
        setEnabled(!getEnabled())
        refresh()
    }

    @objc private func toggleDDC() {
        setDDCMode(!getDDCMode())
        refresh()
    }

    @objc private func togglePanel()    { toggleStatusPanel() }
    @objc private func triggerBlank()   { manualBlank() }
    @objc private func triggerRestore() { manualRestore() }
    @objc private func triggerQuit()    { quit() }
}
