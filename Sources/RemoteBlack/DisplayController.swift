import Foundation
import CoreGraphics
import CDDCBridge
import RemoteBlackCore

/// Blanks the local display(s) while keeping the remote viewer's image
/// intact, and restores the user's *exact* pre-blank state afterwards.
///
/// Two modes (see `BlankMode`, persisted in UserDefaults):
/// - **gammaOnly (default)** — blank by setting a host-side gamma table to
///   0. Never touches a monitor's hardware (DDC) brightness, so there is
///   nothing on the monitor that can be left wrong. Built-in Apple panels
///   use DisplayServices (fast, exact, reliably restorable).
/// - **ddcBacklightOff** — additionally turn external backlights off via
///   DDC for a truly dark panel; the pre-blank DDC brightness is captured
///   and written back on restore. (Layered in a later step.)
///
/// Remote visibility: screen-capture APIs read the framebuffer *before* the
/// gamma LUT is applied, so gamma=0 makes the physical panel black while
/// TeamViewer / Screen Sharing still see the original image.
///
/// Restore is exact: the gamma table captured before blanking is replayed
/// via `CGSetDisplayTransferByTable`, rather than resetting to the
/// calibrated ColorSync profile (which would drop any custom gamma).
final class DisplayController {
    private enum Target {
        case ddc(IOAVService)
        case displayServices(CGDirectDisplayID)
        case gamma(CGDirectDisplayID)
    }

    private struct TargetInfo {
        let target: Target
        let label: String
    }

    private let modeStore = BlankModeStore()
    private var mode: BlankMode { modeStore.mode }

    private let workQueue = DispatchQueue(label: "com.anson.RemoteBlack.display",
                                          qos: .userInitiated)
    private var targets: [TargetInfo] = []
    private var savedGamma: [CGDirectDisplayID: GammaTable] = [:]
    private var savedDSBrightness: [CGDirectDisplayID: Double] = [:]
    private var savedDDC: [Int: Int] = [:]   // DDC service index -> raw VCP brightness
    private var reconfigCallbackInstalled = false
    private let snapshotStore = SnapshotStore(fileURL: SnapshotStore.defaultURL())

    init() {
        workQueue.sync { performRefresh() }
        installReconfigCallback()
    }

    var hasTargets: Bool { !targets.isEmpty }
    var targetCount: Int { targets.count }

    /// Toggle between gamma-only (false) and DDC backlight-off (true).
    /// Persisted; takes effect on the next blank/restore cycle.
    var isDDCMode: Bool {
        get { modeStore.mode == .ddcBacklightOff }
        set { modeStore.mode = newValue ? .ddcBacklightOff : .gammaOnly }
    }

    func blank(completion: (() -> Void)? = nil) {
        workQueue.async { [weak self] in
            guard let self else { return }
            let t0 = Date()
            self.performRefresh()
            if self.targets.isEmpty {
                self.log("blank: no controllable displays found")
                DispatchQueue.main.async { completion?() }
                return
            }
            // Capture exact pre-blank state BEFORE we change anything. The
            // per-id guards inside these ensure we never overwrite a good
            // snapshot with an already-blacked table on a repeated blank.
            self.snapshotCurrentBrightness()
            self.snapshotCurrentGamma()

            // Pass 1 — instant blank: gamma (+ built-in DisplayServices).
            for t in self.targets {
                switch t.target {
                case .gamma(let id):
                    self.log("blank: \(t.label) \(self.blackOutGamma(id) ? "ok" : "FAIL")")
                case .displayServices(let id):
                    self.log("blank: \(t.label) \(DisplayServicesSetBrightness(id, 0) == 0 ? "ok" : "FAIL")")
                case .ddc:
                    break
                }
            }

            // Pass 2 (DDC mode only) — capture each external's current
            // brightness and PERSIST, *then* zero the backlights. Capturing
            // and saving before zeroing means a crash mid-way can still
            // recover exact brightness. DDC reads are slow (~seconds) but the
            // screen is already dark from gamma, so the delay isn't seen.
            var ddcServices: [(Int, IOAVService)] = []
            var ddcIdx = 0
            for t in self.targets {
                guard case .ddc(let service) = t.target else { continue }
                let idx = ddcIdx; ddcIdx += 1
                ddcServices.append((idx, service))
                if self.savedDDC[idx] == nil,
                   let (current, _) = Arm64DDC.getBrightness(service: service) {
                    self.savedDDC[idx] = Int(current)
                    self.log("blank: DDC #\(idx) captured brightness \(current)")
                }
            }
            // Persist the pre-blank snapshot (gamma + DDC + built-in) so a
            // crash while blanked can be recovered exactly on next launch.
            try? self.snapshotStore.save(self.currentSnapshot())
            for (idx, service) in ddcServices {
                self.log("blank: DDC #\(idx) → 0 \(Arm64DDC.setBrightness(service: service, value: 0) ? "ok" : "FAIL")")
            }
            self.log(String(format: "blank: done in %.0fms",
                            Date().timeIntervalSince(t0) * 1000))
            DispatchQueue.main.async { completion?() }
        }
    }

    func restore(completion: (() -> Void)? = nil) {
        workQueue.async { [weak self] in
            self?.performRestore()
            DispatchQueue.main.async { completion?() }
        }
    }

    /// Synchronous restore for `applicationWillTerminate`. Critical: without
    /// this, gamma changes survive process death and the user is stuck with
    /// a black screen until they log out.
    func restoreSync() {
        workQueue.sync { performRestore() }
    }

    /// Called once at launch, before session monitoring starts. If a blank
    /// snapshot is on disk (we were blanked when the process died), replay it
    /// exactly and clear it — this is the crash-recovery path, since a
    /// SIGKILL while blanked leaves gamma=0 with no chance to restore. With
    /// no snapshot there is nothing to recover, so we touch nothing.
    func restoreOnLaunch() {
        workQueue.sync {
            guard let snap = snapshotStore.load() else { return }
            performRefresh()
            let active = Set(activeDisplayIDs())
            var restoredAnyGamma = false
            for dg in snap.gamma where active.contains(dg.displayID) {
                if applyGamma(dg.table, to: dg.displayID) {
                    restoredAnyGamma = true
                    log("launch-restore: gamma #\(dg.displayID) replayed")
                }
            }
            // If the snapshot expected gamma restores but none landed (e.g.
            // display IDs changed after a reboot), panels may be stuck black —
            // reset to the calibrated profile as a safety net.
            if !snap.gamma.isEmpty && !restoredAnyGamma {
                CGDisplayRestoreColorSyncSettings()
                log("launch-restore: gamma replay failed, ColorSync reset")
            }
            for db in snap.displayServicesBrightness where active.contains(db.displayID) {
                _ = DisplayServicesSetBrightness(db.displayID, Float(db.normalized))
                log("launch-restore: DS #\(db.displayID) → \(db.normalized)")
            }
            // DDC (DDC-mode crash recovery): backlight-off is a monitor
            // hardware setting that DOES persist across process death, so
            // this is the path that genuinely un-darkens the panel. Map
            // captured brightnesses back onto freshly-discovered services by
            // index (best-effort; order is stable within a boot).
            if snap.mode == BlankMode.ddcBacklightOff.rawValue {
                let services = Arm64DDC.discoverExternalServices()
                for sb in snap.ddcBrightness where sb.serviceIndex < services.count {
                    _ = Arm64DDC.setBrightness(service: services[sb.serviceIndex],
                                               value: UInt16(sb.rawCurrent))
                    log("launch-restore: DDC #\(sb.serviceIndex) → \(sb.rawCurrent)")
                }
            }
            snapshotStore.clear()
        }
    }

    // MARK: - Internals (run on workQueue)

    private func performRefresh() {
        var collected: [TargetInfo] = []

        // DDC services are only needed in DDC mode. (Discovery also leaks a
        // few io_service_t handles by design — skip it when unused.)
        if mode == .ddcBacklightOff {
            for (i, service) in Arm64DDC.discoverExternalServices().enumerated() {
                collected.append(TargetInfo(target: .ddc(service), label: "DDC #\(i)"))
            }
        }

        for id in activeDisplayIDs() {
            if CGDisplayIsBuiltin(id) != 0,
               DisplayServicesCanChangeBrightness(id) != 0 {
                collected.append(TargetInfo(target: .displayServices(id), label: "DS #\(id)"))
            } else {
                collected.append(TargetInfo(target: .gamma(id), label: "Gamma #\(id)"))
            }
        }
        targets = collected
        log("refreshTargets[\(mode.rawValue)]: " + targets.map { $0.label }.joined(separator: ", "))
    }

    private func performRestore() {
        performRefresh()

        // gamma: replay the exact table captured before blanking.
        var hasGammaTarget = false
        var restoredAnyGamma = false
        for t in targets {
            guard case .gamma(let id) = t.target else { continue }
            hasGammaTarget = true
            if let table = savedGamma[id], applyGamma(table, to: id) {
                restoredAnyGamma = true
                log("restore: gamma #\(id) replayed (\(table.red.count) pts)")
            }
        }
        // Only reset to the calibrated profile if we have gamma displays but
        // no snapshot to replay (e.g. nothing was captured).
        if hasGammaTarget && !restoredAnyGamma {
            CGDisplayRestoreColorSyncSettings()
            log("restore: no gamma snapshot, fell back to ColorSync reset")
        }

        // DisplayServices (built-in) brightness back to captured value.
        for (id, value) in savedDSBrightness {
            _ = DisplayServicesSetBrightness(id, Float(value))
            log("restore: DS #\(id) → \(value)")
        }

        // DDC (DDC mode): write each external's captured raw brightness back.
        var ddcIdx = 0
        for t in targets {
            guard case .ddc(let service) = t.target else { continue }
            let idx = ddcIdx; ddcIdx += 1
            if let raw = savedDDC[idx] {
                _ = Arm64DDC.setBrightness(service: service, value: UInt16(raw))
                log("restore: DDC #\(idx) → \(raw)")
            }
        }

        savedGamma.removeAll()
        savedDSBrightness.removeAll()
        savedDDC.removeAll()
        snapshotStore.clear()
    }

    /// Assemble the in-memory snapshot into a persistable `BlankSnapshot`.
    private func currentSnapshot() -> BlankSnapshot {
        BlankSnapshot(
            mode: mode.rawValue,
            gamma: savedGamma.map { DisplayGamma(displayID: $0.key, table: $0.value) },
            ddcBrightness: savedDDC.map { ServiceBrightness(serviceIndex: $0.key, rawCurrent: $0.value) },
            displayServicesBrightness: savedDSBrightness.map {
                DisplayBrightness(displayID: $0.key, normalized: $0.value)
            }
        )
    }

    /// Snapshot built-in panel brightness via DisplayServices (fast, exact).
    /// Per-id guard: never overwrite an existing snapshot with a blanked (0)
    /// value on a repeated blank.
    private func snapshotCurrentBrightness() {
        for t in targets {
            guard case .displayServices(let id) = t.target else { continue }
            if savedDSBrightness[id] != nil { continue }
            var value: Float = 0
            if DisplayServicesGetBrightness(id, &value) == 0, value > 0.05 {
                savedDSBrightness[id] = Double(value)
                log("blank: snapshotted DS #\(id) brightness \(value)")
            }
        }
    }

    /// Snapshot the current gamma table for every gamma display, so restore
    /// can replay it exactly. Per-id guard prevents overwriting a good
    /// snapshot with an already-blacked table.
    private func snapshotCurrentGamma() {
        for t in targets {
            guard case .gamma(let id) = t.target else { continue }
            if savedGamma[id] != nil { continue }
            if let table = captureGamma(id) { savedGamma[id] = table }
        }
    }

    // MARK: - Gamma primitives

    /// Read the current gamma transfer table as a Core `GammaTable`.
    private func captureGamma(_ id: CGDirectDisplayID) -> GammaTable? {
        let capacity = Int(CGDisplayGammaTableCapacity(id))
        guard capacity > 0 else { return nil }
        var r = [CGGammaValue](repeating: 0, count: capacity)
        var g = [CGGammaValue](repeating: 0, count: capacity)
        var b = [CGGammaValue](repeating: 0, count: capacity)
        var n: UInt32 = 0
        guard CGGetDisplayTransferByTable(id, UInt32(capacity), &r, &g, &b, &n) == .success,
              n > 0 else { return nil }
        let c = Int(n)
        return GammaTable(red: Array(r.prefix(c)),
                          green: Array(g.prefix(c)),
                          blue: Array(b.prefix(c)))
    }

    /// Replay an exact gamma table.
    @discardableResult
    private func applyGamma(_ t: GammaTable, to id: CGDirectDisplayID) -> Bool {
        let count = t.red.count
        return t.red.withUnsafeBufferPointer { r in
            t.green.withUnsafeBufferPointer { g in
                t.blue.withUnsafeBufferPointer { b in
                    CGSetDisplayTransferByTable(id, UInt32(count),
                                                r.baseAddress, g.baseAddress, b.baseAddress) == .success
                }
            }
        }
    }

    /// Black out a display: a 2-entry all-zero ramp; the GPU interpolates so
    /// every output sample lands at 0.
    @discardableResult
    private func blackOutGamma(_ id: CGDirectDisplayID) -> Bool {
        let zeros: [CGGammaValue] = [0.0, 0.0]
        return zeros.withUnsafeBufferPointer { p in
            CGSetDisplayTransferByTable(id, 2, p.baseAddress, p.baseAddress, p.baseAddress) == .success
        }
    }

    private func activeDisplayIDs() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return ids
    }

    private func log(_ message: String) {
        FileHandle.standardError.write(Data("[RemoteBlack] \(message)\n".utf8))
    }

    private func installReconfigCallback() {
        guard !reconfigCallbackInstalled else { return }
        let ptr = Unmanaged.passUnretained(self).toOpaque()
        let result = CGDisplayRegisterReconfigurationCallback(
            { _, flags, userInfo in
                guard let userInfo else { return }
                let interesting: CGDisplayChangeSummaryFlags =
                    [.addFlag, .removeFlag, .setMainFlag]
                guard !flags.intersection(interesting).isEmpty else { return }
                let me = Unmanaged<DisplayController>.fromOpaque(userInfo).takeUnretainedValue()
                me.workQueue.async { me.performRefresh() }
            },
            ptr
        )
        if result == .success {
            reconfigCallbackInstalled = true
        }
    }
}
