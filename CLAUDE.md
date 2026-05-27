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

`RemoteBlackCore` (pure logic: blank mode + snapshot persistence) has unit
tests — run `swift test`. The display/IOKit code can't be unit-tested without
hardware; verify it on-machine (launch the app, blank, confirm *exact* restore).
No linter — `swift build` is the only style check.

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
| `DisplayController.swift` | All blanking/restore logic: mode selection, per-display gamma/DDC/DisplayServices, exact-restore snapshot + crash recovery. |
| `Sources/RemoteBlackCore/` | Pure, unit-tested logic (Foundation only): `BlankMode`/`BlankModeStore` + `BlankSnapshot`/`SnapshotStore`. Shared by the app and `swift test`. |
| `DDC/Arm64DDC.swift` | DDC/CI wire protocol over Apple Silicon I²C. Ported from MonitorControl (MIT). |
| `Hotkey/HotkeyManager.swift` | Global ⌘⌃⌥B (blank) / ⌘⌃⌥R (restore) via Carbon. |
| `MenuBar/MenuBarController.swift` | NSStatusItem + menu. Pure presentation, state via getter closures. |
| `MenuBar/StatusPanel.swift` | Optional floating debug panel. |
| `Sources/CDDCBridge/` | C system-library target exposing private IOKit (`IOAVService*`) + DisplayServices symbols to Swift. |

### Blanking strategy (`DisplayController`)

Two modes, toggled by the "真‧關背光 (DDC)" menu item (persisted as `blankMode`
in UserDefaults via `RemoteBlackCore.BlankModeStore`; default = gamma-only):

- **gamma-only (default)** — external displays are blanked with a host-side
  gamma table set to 0; the monitor's hardware (DDC) brightness is never
  touched, so it cannot be left wrong. Built-in Apple panels use
  `DisplayServices` (fast, exact). DDC is not even discovered in this mode.
- **DDC backlight-off (opt-in)** — gamma=0 first (instant, for privacy), then
  the external backlights are turned off via DDC for a truly dark panel.

Restore is **exact**, not a profile reset. Before blanking, the current gamma
table (and, in DDC mode, each external's raw brightness; plus any built-in
brightness) is snapshotted in memory AND persisted to
`~/Library/Application Support/RemoteBlack/blank-state.plist`. Restore replays
the captured gamma via `CGSetDisplayTransferByTable` and writes brightnesses
back to their exact pre-blank values. `CGDisplayRestoreColorSyncSettings()` is
only a fallback when no gamma snapshot exists.

The snapshot guards (`if saved… != nil { continue }`) are load-bearing: never
re-capture while already blanked, or you'd save the all-black table as "good"
and restore to black.

### Restore & crash recovery — do not weaken these

The persisted snapshot exists so a crash while blanked can be recovered. Guards:

1. `display.restoreOnLaunch()` on launch — replays the persisted snapshot
   exactly *before* session monitoring starts, then clears it. (Empirically
   this macOS auto-resets **gamma** when the setting process dies, so gamma-mode
   crashes also self-heal — but **DDC backlight-off persists across death**, so
   launch restore is essential there.)
2. `applicationWillTerminate` → `display.restoreSync()` (**synchronous** — the
   process exits the moment it returns, so async would never run).
3. POSIX signal handlers (SIGTERM/SIGINT/SIGHUP) → `CGDisplayRestoreColorSyncSettings()`
   + `_exit(0)`. A signal handler can't safely do file IO or DDC writes, so this
   is only the coarse emergency gamma reset.
4. Global Carbon hot-keys for manual emergency restore.

Any async restore on a termination path is a bug.

## Non-obvious implementation notes

- **Carbon (not NSEvent) for hot-keys** is deliberate: Carbon hot-keys need no
  Accessibility/Input-Monitoring TCC grant and consume the event. Emergency
  recovery must not depend on a permission prompt the user can't see while blanked.
- **`Arm64DDC.discoverExternalServices()` intentionally leaks `io_service_t`
  handles** — releasing them made `IOAVService` writes return success without
  dimming the panel. Don't add `IOObjectRelease` inside the discover loop.
- **DDC is opt-in; its reads are slow** (~seconds). In DDC mode the
  backlight-off pass runs *after* the instant gamma blank and captures
  brightness in the background, so the slow reads aren't seen. The snapshot is
  persisted *before* zeroing backlights so a mid-blank crash can still recover.
  Default gamma-only mode never touches DDC.
- **DisplayServices** is a private framework linked via `-F
  /System/Library/PrivateFrameworks` (see `Package.swift` `unsafeFlags`).
- **No sandbox** (`RemoteBlack.entitlements`) — required for private IOKit
  (DDC), DisplayServices, and unrestricted CoreGraphics window-list + gamma APIs.
- Audible cues (`Tink` on blank, `Glass` on restore) fire because once gamma=0
  the screen shows nothing — the cue is the only feedback during blanking.
- Session detection keys on the on-screen render windows of
  `TeamViewer_Desktop`, NOT process presence: that process is a persistent
  agent (`-RunAsAgent YES`) whose PID never changes across connect/disconnect,
  and the real session connection is held by the root `TeamViewer_Service`
  (invisible to user space). To target a different remote tool, change
  `sessionOwnerName` in `SessionMonitor` (default `"TeamViewer_Desktop"`).
