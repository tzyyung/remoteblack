# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

RemoteBlack is a macOS menu-bar app (Apple Silicon) that blanks the local
screen when a remote-control session is detected, while keeping the *remote*
viewer's image intact. It exists so someone screen-sharing into this Mac can
work without the physical display in front of the machine showing the same
thing to bystanders.

The defining constraint: blanking must be invisible to screen-capture APIs.
That's why the primary blanking mechanism is the **GPU gamma table**, not a
black overlay window — ScreenCaptureKit / CGDisplayStream read the framebuffer
*before* gamma is applied, so the remote stream still shows the real desktop.

## Build & run

```bash
./setup-cert.sh   # run ONCE — creates a stable self-signed codesign identity
./build.sh        # SPM release build → packages build/RemoteBlack.app
./install.sh      # copies the .app to /Applications (kills any running copy first)
./uninstall.sh    # removes /Applications/RemoteBlack.app
open build/RemoteBlack.app   # run without installing
swift build -c release       # compile only, no .app bundle
```

There is **no test target and no linter** — `swift build` is the only check.
Verification is manual: launch the app, trigger a blank, confirm restore.

### Why `setup-cert.sh` matters

macOS binds TCC permission grants to the code-signing identity. Ad-hoc signing
falls back to the binary's cdhash, which changes on every rebuild and silently
drops every previously-granted permission. `setup-cert.sh` imports a stable
self-signed cert (`RemoteBlack Self-Signed`) so grants survive rebuilds.
`build.sh` auto-detects it and falls back to ad-hoc only if it's missing.

## Architecture

Plain AppKit + SwiftPM, no storyboards/SwiftUI. `main.swift` sets
`.accessory` activation policy (no Dock icon; `LSUIElement` in Info.plist) and
hands off to `AppDelegate`, which owns and wires everything together via
closures — the components never reference each other directly.

| File | Responsibility |
|---|---|
| `AppDelegate.swift` | Orchestrator. Holds enabled/blanked/session state, connects monitor → display → UI, installs safety nets. |
| `SessionMonitor.swift` | Polls every 1.5s for on-screen windows owned by `TeamViewer_Desktop` (the session render surfaces); fires `onStateChange` on edges only. See the file header for why process/socket presence does NOT work. |
| `DisplayController.swift` | All brightness/blanking logic. Per-display strategy selection (see below). |
| `DDC/Arm64DDC.swift` | DDC/CI wire protocol over Apple Silicon I²C. Ported from MonitorControl (MIT). |
| `Hotkey/HotkeyManager.swift` | Global ⌘⌃⌥B (blank) / ⌘⌃⌥R (restore) via Carbon. |
| `MenuBar/MenuBarController.swift` | NSStatusItem + menu. Pure presentation, state via getter closures. |
| `MenuBar/StatusPanel.swift` | Optional floating debug panel. |
| `Sources/CDDCBridge/` | C system-library target exposing private IOKit (`IOAVService*`) + DisplayServices symbols to Swift. |

### Blanking strategy (`DisplayController`)

Per display, one of three targets is chosen each refresh:

- **Built-in Apple panels** → `DisplayServices` private framework (true backlight off).
- **External monitors** → DDC/CI **and** gamma table, both. DDC is the "right"
  way (real backlight off) but unreliable — cheap USB-C→HDMI adapters strip the
  I²C channel and writes return success without reaching the panel. Gamma is
  the always-works safety net (host-side GPU, public Quartz API).
- Anything else → gamma.

On blank: snapshot current brightness + gamma tables, then write 0 to all
targets in parallel. On restore: write saved brightness, then
`CGDisplayRestoreColorSyncSettings()` to let macOS reapply the calibrated
profile (gentler than replaying a possibly-stale snapshot).

### Restore safety nets — do not weaken these

A gamma table set to black **survives process death**. If the app dies while
blanked, the user is stuck staring at black with no way out. Four guards exist:

1. `CGDisplayRestoreColorSyncSettings()` on launch (recover from a prior crash).
2. `applicationWillTerminate` → `display.restoreSync()` (**synchronous** — the
   process exits the moment it returns, so async would never run).
3. POSIX signal handlers (SIGTERM/SIGINT/SIGHUP) that reset gamma and `_exit(0)`.
4. Global Carbon hot-keys for manual emergency restore.

When touching shutdown/restore paths, preserve all four. Any async restore on a
termination path is a bug.

## Non-obvious implementation notes

- **Carbon (not NSEvent) for hot-keys** is deliberate: Carbon hot-keys need no
  Accessibility/Input-Monitoring TCC grant and consume the event. Emergency
  recovery must not depend on a permission prompt the user can't see while blanked.
- **`Arm64DDC.discoverExternalServices()` intentionally leaks `io_service_t`
  handles** — releasing them made `IOAVService` writes return success without
  dimming the panel. Don't add `IOObjectRelease` inside the discover loop.
- **DDC reads are avoided** (only DisplayServices is read for the brightness
  snapshot) — DDC reads are pathologically slow (~6s observed) on many panels.
- **DisplayServices** is a private framework linked via `-F
  /System/Library/PrivateFrameworks` (see `Package.swift` `unsafeFlags`).
- **No sandbox** (`RemoteBlack.entitlements`) — required for `pgrep`, private
  IOKit, and gamma APIs.
- Audible cues (`Tink` on blank, `Glass` on restore) fire because once gamma=0
  the screen shows nothing — the cue is the only feedback during blanking.
- Session detection keys on the on-screen render windows of
  `TeamViewer_Desktop`, NOT process presence: that process is a persistent
  agent (`-RunAsAgent YES`) whose PID never changes across connect/disconnect,
  and the real session connection is held by the root `TeamViewer_Service`
  (invisible to user space). To target a different remote tool, change
  `sessionOwnerName` in `SessionMonitor` (default `"TeamViewer_Desktop"`).
