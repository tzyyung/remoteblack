import Foundation
import CoreGraphics
import CDDCBridge

/// High-level brightness control abstracting over the protocols macOS
/// uses to talk to displays. We pick a strategy per-display:
///
/// - **Built-in Apple panels** → `DisplayServices` (real backlight off).
/// - **External monitors** → DDC *and* gamma table together. DDC turns
///   off the backlight when it works; gamma blanks the framebuffer
///   output, which works even when DDC is silently swallowed by a USB-C
///   → HDMI adapter (a real situation on this user's dev machine).
///
/// Why both for externals: DDC is the "right" answer (true backlight
/// off, lower power) but unreliable in the wild — cheap adapters strip
/// the I²C channel and writes return IOReturn=0 without ever reaching
/// the panel. Gamma is the safety net: it's a public Quartz API that
/// always works because the GPU applies it on the host side. Screen
/// capture APIs (ScreenCaptureKit / CGDisplayStream) read the
/// framebuffer *before* gamma is applied, so remote viewers in
/// TeamViewer / Screen Sharing should still see the original image —
/// that's the whole point of preferring gamma over a black overlay
/// window.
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

    private struct GammaTable {
        let red: [CGGammaValue]
        let green: [CGGammaValue]
        let blue: [CGGammaValue]
    }

    private let defaults = UserDefaults.standard
    private let savedBrightnessKey = "savedBrightnessNormalized"

    private let workQueue = DispatchQueue(label: "com.anson.RemoteBlack.display",
                                          qos: .userInitiated)
    private var targets: [TargetInfo] = []
    private var savedNormalizedBrightness: Double
    private var savedGamma: [CGDirectDisplayID: GammaTable] = [:]
    private var reconfigCallbackInstalled = false

    init() {
        let stored = defaults.double(forKey: savedBrightnessKey)
        self.savedNormalizedBrightness = stored > 0.01 ? stored : 0.5
        workQueue.sync { performRefresh() }
        installReconfigCallback()
    }

    var hasTargets: Bool { !targets.isEmpty }
    var targetCount: Int { targets.count }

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
            self.snapshotCurrentBrightness()
            self.snapshotCurrentGamma()
            let t1 = Date()
            self.log(String(format: "blank: refresh+snapshot took %.0fms",
                            t1.timeIntervalSince(t0) * 1000))
            self.writeAllParallel(normalized: 0.0, label: "blank")
            let t2 = Date()
            self.log(String(format: "blank: write took %.0fms, total %.0fms",
                            t2.timeIntervalSince(t1) * 1000,
                            t2.timeIntervalSince(t0) * 1000))
            DispatchQueue.main.async { completion?() }
        }
    }

    func restore(completion: (() -> Void)? = nil) {
        workQueue.async { [weak self] in
            self?.performRestore()
            DispatchQueue.main.async { completion?() }
        }
    }

    /// Synchronous restore for `applicationWillTerminate`. Critical:
    /// without this, gamma changes survive process death and the user is
    /// stuck with a black screen until they log out.
    func restoreSync() {
        workQueue.sync { performRestore() }
    }

    // MARK: - Internals (run on workQueue)

    private func performRefresh() {
        var collected: [TargetInfo] = []

        // 1. DDC for external monitors. Best-effort — may silently fail
        //    on USB-C/HDMI adapter setups, the gamma path below covers us.
        for (i, service) in Arm64DDC.discoverExternalServices().enumerated() {
            collected.append(TargetInfo(target: .ddc(service), label: "DDC #\(i)"))
        }

        // 2. Per-display strategy by built-in vs external.
        for id in activeDisplayIDs() {
            if CGDisplayIsBuiltin(id) != 0,
               DisplayServicesCanChangeBrightness(id) != 0 {
                collected.append(TargetInfo(target: .displayServices(id),
                                            label: "DS #\(id)"))
            } else {
                collected.append(TargetInfo(target: .gamma(id),
                                            label: "Gamma #\(id)"))
            }
        }
        targets = collected
        log("refreshTargets: " + targets.map { $0.label }.joined(separator: ", "))
    }

    private func performRestore() {
        performRefresh()
        if targets.isEmpty { return }
        writeAllParallel(normalized: savedNormalizedBrightness, label: "restore")
        // After restoring brightness, let macOS reset any gamma we touched
        // back to the calibrated profile. This is gentler than reapplying
        // our snapshot table, which may have been stale.
        CGDisplayRestoreColorSyncSettings()
        savedGamma.removeAll()
    }

    /// Reads brightness from a DisplayServices target. Avoids DDC reads —
    /// those are pathologically slow on many panels (6s observed) and we
    /// rarely have an Apple display *and* an external on the same setup
    /// at different brightness anyway.
    private func snapshotCurrentBrightness() {
        for t in targets {
            if case .displayServices = t.target,
               let current = read(target: t.target),
               current > 0.05 {
                savedNormalizedBrightness = current
                defaults.set(current, forKey: savedBrightnessKey)
                log("blank: snapshotted brightness \(current) from \(t.label)")
                return
            }
        }
    }

    /// For every gamma target, save the current calibration table so we
    /// can restore exactly what the user had (including any ColorSync
    /// profile they've selected) when we un-blank.
    private func snapshotCurrentGamma() {
        for t in targets {
            guard case .gamma(let id) = t.target else { continue }
            if savedGamma[id] != nil { continue } // already snapped
            let capacity = Int(CGDisplayGammaTableCapacity(id))
            guard capacity > 0 else { continue }
            var red = [CGGammaValue](repeating: 0, count: capacity)
            var green = [CGGammaValue](repeating: 0, count: capacity)
            var blue = [CGGammaValue](repeating: 0, count: capacity)
            var sampleCount: UInt32 = 0
            let err = CGGetDisplayTransferByTable(
                id, UInt32(capacity),
                &red, &green, &blue,
                &sampleCount
            )
            guard err == .success, sampleCount > 0 else { continue }
            savedGamma[id] = GammaTable(
                red: Array(red.prefix(Int(sampleCount))),
                green: Array(green.prefix(Int(sampleCount))),
                blue: Array(blue.prefix(Int(sampleCount)))
            )
        }
    }

    private func writeAllParallel(normalized: Double, label: String) {
        let group = DispatchGroup()
        let writeQueue = DispatchQueue(label: "com.anson.RemoteBlack.write",
                                       qos: .userInitiated,
                                       attributes: .concurrent)
        for t in targets {
            group.enter()
            writeQueue.async { [weak self] in
                defer { group.leave() }
                guard let self else { return }
                let s = Date()
                let ok = self.write(target: t.target, normalized: normalized)
                let ms = Date().timeIntervalSince(s) * 1000
                self.log(String(format: "%@: %@ → %.2f (%@, %.0fms)",
                                label, t.label, normalized,
                                ok ? "ok" : "FAIL", ms))
            }
        }
        group.wait()
    }

    private func read(target: Target) -> Double? {
        switch target {
        case .ddc(let service):
            guard let (current, maxV) = Arm64DDC.getBrightness(service: service),
                  maxV > 0 else { return nil }
            return Double(current) / Double(maxV)
        case .displayServices(let id):
            var value: Float = 0
            return DisplayServicesGetBrightness(id, &value) == 0 ? Double(value) : nil
        case .gamma:
            return nil
        }
    }

    private func write(target: Target, normalized: Double) -> Bool {
        let clamped = max(0.0, min(1.0, normalized))
        switch target {
        case .ddc(let service):
            return Arm64DDC.setBrightness(service: service, value: UInt16(clamped * 100))
        case .displayServices(let id):
            return DisplayServicesSetBrightness(id, Float(clamped)) == 0
        case .gamma(let id):
            return writeGamma(displayID: id, normalized: clamped)
        }
    }

    /// Apply a flat gamma table that scales every output pixel down. At
    /// `normalized == 0` we send all-zeros (full black). At normalized 1
    /// we restore the snapshotted calibration. Intermediate values are
    /// supported but the menu only ever sends 0 or the saved level.
    private func writeGamma(displayID id: CGDirectDisplayID, normalized: Double) -> Bool {
        if normalized >= 0.999, let saved = savedGamma[id] {
            let count = saved.red.count
            return saved.red.withUnsafeBufferPointer { r in
                saved.green.withUnsafeBufferPointer { g in
                    saved.blue.withUnsafeBufferPointer { b in
                        CGSetDisplayTransferByTable(
                            id, UInt32(count),
                            r.baseAddress, g.baseAddress, b.baseAddress
                        ) == .success
                    }
                }
            }
        }
        // Black-out: a 2-entry ramp of all zeros is enough — the GPU
        // interpolates and every output sample lands at 0.
        let zeros: [CGGammaValue] = [0.0, 0.0]
        return zeros.withUnsafeBufferPointer { ptr in
            CGSetDisplayTransferByTable(
                id, 2,
                ptr.baseAddress, ptr.baseAddress, ptr.baseAddress
            ) == .success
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
