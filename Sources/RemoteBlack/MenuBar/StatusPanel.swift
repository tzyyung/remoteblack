import AppKit

/// Small floating panel that shows the current state. Always on top so the
/// user can see it while testing without juggling windows.
///
/// Caveat: when the display is actually blanked (gamma=0), this panel is
/// also invisible — *everything* on the framebuffer is — so its job is
/// "confirm before/after states." Audible cues in `AppDelegate` cover the
/// during-blanked window.
final class StatusPanel {
    private let panel: NSPanel
    private let stateLabel = NSTextField(labelWithString: "—")
    private let sessionLabel = NSTextField(labelWithString: "—")
    private let lastEventLabel = NSTextField(labelWithString: "—")

    private let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    init() {
        let rect = NSRect(x: 0, y: 0, width: 220, height: 110)
        panel = NSPanel(
            contentRect: rect,
            styleMask: [.titled, .closable, .nonactivatingPanel, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.title = "RemoteBlack"
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true

        let stack = NSStackView(views: [
            row("State:",   stateLabel),
            row("Session:", sessionLabel),
            row("Last:",    lastEventLabel)
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView(frame: rect)
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor, constant: -8)
        ])
        panel.contentView = container
        positionInTopRight()
    }

    var isVisible: Bool { panel.isVisible }

    func show() {
        panel.orderFrontRegardless()
    }

    func hide() {
        panel.orderOut(nil)
    }

    func update(blanked: Bool, sessionActive: Bool, lastEvent: String?) {
        stateLabel.stringValue = blanked ? "BLANKED" : "normal"
        stateLabel.textColor = blanked ? .systemRed : .secondaryLabelColor
        sessionLabel.stringValue = sessionActive ? "active" : "idle"
        if let lastEvent {
            lastEventLabel.stringValue = "\(dateFormatter.string(from: Date())) \(lastEvent)"
        }
    }

    private func row(_ caption: String, _ value: NSTextField) -> NSView {
        let cap = NSTextField(labelWithString: caption)
        cap.textColor = .secondaryLabelColor
        cap.font = .systemFont(ofSize: 11)
        value.font = .systemFont(ofSize: 12, weight: .medium)
        let row = NSStackView(views: [cap, value])
        row.orientation = .horizontal
        row.spacing = 8
        return row
    }

    private func positionInTopRight() {
        guard let screen = NSScreen.main else { return }
        let visible = screen.visibleFrame
        let size = panel.frame.size
        let origin = NSPoint(
            x: visible.maxX - size.width - 16,
            y: visible.maxY - size.height - 16
        )
        panel.setFrameOrigin(origin)
    }
}
