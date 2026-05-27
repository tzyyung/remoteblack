# Exact Display Restore Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 黑屏/還原改為精確還原顯示設定 + crash 復原:預設 gamma 模式完全不碰 DDC 硬體亮度,可選 DDC 關背光模式,兩者都把黑屏前狀態快照並在還原/啟動時精確貼回。

**Architecture:** 把純邏輯(模式選擇、快照持久化模型)抽到新 library target `RemoteBlackCore` 並用 `swift test` 做 TDD;`DisplayController` 改用這些型別,blank/restore 改為逐螢幕快照+精確 replay;顯示硬體行為用實機 gamma 探針 + log 驗證。Mode A 先做完且可獨立出貨,Mode B 再疊加。

**Tech Stack:** Swift 5.9 / SwiftPM、CoreGraphics(gamma `CGGetDisplayTransferByTable`/`CGSetDisplayTransferByTable`)、IOKit(DDC via `CDDCBridge`)、DisplayServices(內建面板)、XCTest。

參考既有檔案:
- `Sources/RemoteBlack/DisplayController.swift`(主要改動)
- `Sources/RemoteBlack/DDC/Arm64DDC.swift`(`getBrightness`/`setBrightness` 既有,不改)
- `Sources/RemoteBlack/AppDelegate.swift`(啟動還原接線)
- `Sources/RemoteBlack/MenuBar/MenuBarController.swift`(模式切換選單)
- 規格:`docs/superpowers/specs/2026-05-27-exact-display-restore-design.md`

驗證用既有探針:`/tmp/gammaprobe.swift`(逐螢幕 dump gamma 表;本 session 已建立)。

---

## File Structure

新增:
- `Sources/RemoteBlackCore/BlankMode.swift` — 模式 enum + UserDefaults-backed store(純 Foundation)
- `Sources/RemoteBlackCore/BlankSnapshot.swift` — 快照 Codable 模型 + 檔案持久化(純 Foundation)
- `Tests/RemoteBlackCoreTests/BlankModeTests.swift`
- `Tests/RemoteBlackCoreTests/BlankSnapshotTests.swift`

修改:
- `Package.swift` — 加 `RemoteBlackCore` library target、`RemoteBlackCoreTests` test target,executable 依賴 Core
- `Sources/RemoteBlack/DisplayController.swift` — 模式感知 blank、精確 restore、逐螢幕快照、持久化、啟動還原
- `Sources/RemoteBlack/AppDelegate.swift` — 啟動改呼叫 DisplayController 的啟動還原
- `Sources/RemoteBlack/MenuBar/MenuBarController.swift` — 加「真‧關背光 (DDC)」勾選項

責任邊界:Core 只放可在無顯示器環境下測的純資料/邏輯;所有 CoreGraphics/IOKit 呼叫留在 executable 的 `DisplayController`。

---

## Task 1: 抽出 RemoteBlackCore + BlankMode (TDD)

**Files:**
- Modify: `Package.swift`
- Create: `Sources/RemoteBlackCore/BlankMode.swift`
- Test: `Tests/RemoteBlackCoreTests/BlankModeTests.swift`

- [ ] **Step 1: 改 Package.swift 加 Core 與 test target**

把 `Package.swift` 的 `targets:` 改成(executable 加 `RemoteBlackCore` 依賴):

```swift
    targets: [
        .systemLibrary(
            name: "CDDCBridge",
            path: "Sources/CDDCBridge"
        ),
        .target(
            name: "RemoteBlackCore",
            path: "Sources/RemoteBlackCore"
        ),
        .executableTarget(
            name: "RemoteBlack",
            dependencies: ["CDDCBridge", "RemoteBlackCore"],
            path: "Sources/RemoteBlack",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("AppKit"),
                .unsafeFlags([
                    "-F", "/System/Library/PrivateFrameworks",
                    "-framework", "DisplayServices"
                ])
            ]
        ),
        .testTarget(
            name: "RemoteBlackCoreTests",
            dependencies: ["RemoteBlackCore"],
            path: "Tests/RemoteBlackCoreTests"
        )
    ]
```

- [ ] **Step 2: 寫失敗測試 BlankModeTests.swift**

```swift
import XCTest
@testable import RemoteBlackCore

final class BlankModeTests: XCTestCase {
    private func freshDefaults() -> UserDefaults {
        let d = UserDefaults(suiteName: "rb-test-\(UUID().uuidString)")!
        return d
    }

    func testDefaultIsGammaOnly() {
        let store = BlankModeStore(defaults: freshDefaults())
        XCTAssertEqual(store.mode, .gammaOnly)
    }

    func testSetAndGetDDC() {
        let store = BlankModeStore(defaults: freshDefaults())
        store.mode = .ddcBacklightOff
        XCTAssertEqual(store.mode, .ddcBacklightOff)
    }

    func testUnknownRawValueFallsBackToGamma() {
        let d = freshDefaults()
        d.set("garbage", forKey: "blankMode")
        let store = BlankModeStore(defaults: d)
        XCTAssertEqual(store.mode, .gammaOnly)
    }
}
```

- [ ] **Step 3: 跑測試確認失敗**

Run: `swift test --filter BlankModeTests`
Expected: 編譯失敗(`BlankMode` / `BlankModeStore` 未定義)。

- [ ] **Step 4: 實作 BlankMode.swift**

```swift
import Foundation

/// 黑屏機制模式。預設 gamma-only:只用 host 端 gamma 壓黑,不碰螢幕硬體亮度。
public enum BlankMode: String {
    case gammaOnly = "gamma"
    case ddcBacklightOff = "ddc"
}

/// UserDefaults-backed 模式儲存。注入 UserDefaults 以利測試。
public struct BlankModeStore {
    private let defaults: UserDefaults
    private let key = "blankMode"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var mode: BlankMode {
        get { BlankMode(rawValue: defaults.string(forKey: key) ?? "") ?? .gammaOnly }
        nonmutating set { defaults.set(newValue.rawValue, forKey: key) }
    }
}
```

- [ ] **Step 5: 跑測試確認通過**

Run: `swift test --filter BlankModeTests`
Expected: 3 tests PASS。

- [ ] **Step 6: 確認 app 仍可建置**

Run: `swift build`
Expected: Build complete(executable 仍編得起來)。

- [ ] **Step 7: Commit**

```bash
git add Package.swift Sources/RemoteBlackCore/BlankMode.swift Tests/RemoteBlackCoreTests/BlankModeTests.swift
git commit -m "feat: add RemoteBlackCore target with BlankMode"
```

---

## Task 2: BlankSnapshot 模型 + 檔案持久化 (TDD)

**Files:**
- Create: `Sources/RemoteBlackCore/BlankSnapshot.swift`
- Test: `Tests/RemoteBlackCoreTests/BlankSnapshotTests.swift`

- [ ] **Step 1: 寫失敗測試 BlankSnapshotTests.swift**

```swift
import XCTest
@testable import RemoteBlackCore

final class BlankSnapshotTests: XCTestCase {
    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("rb-snap-\(UUID().uuidString).plist")
    }

    private func sample() -> BlankSnapshot {
        BlankSnapshot(
            mode: "gamma",
            gamma: [DisplayGamma(displayID: 2,
                                 table: GammaTable(red: [0, 0.5, 1],
                                                   green: [0, 0.5, 1],
                                                   blue: [0, 0.5, 1]))],
            ddcBrightness: [ServiceBrightness(serviceIndex: 0, rawCurrent: 75)],
            displayServicesBrightness: [DisplayBrightness(displayID: 1, normalized: 0.8)]
        )
    }

    func testRoundTrip() throws {
        let url = tempURL()
        let store = SnapshotStore(fileURL: url)
        let snap = sample()
        try store.save(snap)
        let loaded = store.load()
        XCTAssertEqual(loaded, snap)
        store.clear()
    }

    func testLoadMissingReturnsNil() {
        let store = SnapshotStore(fileURL: tempURL())
        XCTAssertNil(store.load())
    }

    func testClearRemovesFile() throws {
        let url = tempURL()
        let store = SnapshotStore(fileURL: url)
        try store.save(sample())
        XCTAssertNotNil(store.load())
        store.clear()
        XCTAssertNil(store.load())
    }
}
```

- [ ] **Step 2: 跑測試確認失敗**

Run: `swift test --filter BlankSnapshotTests`
Expected: 編譯失敗(型別未定義)。

- [ ] **Step 3: 實作 BlankSnapshot.swift**

用陣列而非字典存,避開 Codable 非 String/Int key 的編碼怪異。

```swift
import Foundation

public struct GammaTable: Codable, Equatable {
    public let red: [Float]
    public let green: [Float]
    public let blue: [Float]
    public init(red: [Float], green: [Float], blue: [Float]) {
        self.red = red; self.green = green; self.blue = blue
    }
}

public struct DisplayGamma: Codable, Equatable {
    public let displayID: UInt32
    public let table: GammaTable
    public init(displayID: UInt32, table: GammaTable) {
        self.displayID = displayID; self.table = table
    }
}

/// 單一 DDC service 的原始 VCP 亮度值(0x10 luminance current)。存原始值以精確寫回,
/// 不做 0–1 正規化(避免假設 max==100)。
public struct ServiceBrightness: Codable, Equatable {
    public let serviceIndex: Int
    public let rawCurrent: Int
    public init(serviceIndex: Int, rawCurrent: Int) {
        self.serviceIndex = serviceIndex; self.rawCurrent = rawCurrent
    }
}

public struct DisplayBrightness: Codable, Equatable {
    public let displayID: UInt32
    public let normalized: Double
    public init(displayID: UInt32, normalized: Double) {
        self.displayID = displayID; self.normalized = normalized
    }
}

/// 黑屏前的完整快照。檔案存在 ⇔ 「上次處於黑屏中」。
public struct BlankSnapshot: Codable, Equatable {
    public var mode: String
    public var gamma: [DisplayGamma]
    public var ddcBrightness: [ServiceBrightness]
    public var displayServicesBrightness: [DisplayBrightness]
    public init(mode: String,
                gamma: [DisplayGamma],
                ddcBrightness: [ServiceBrightness],
                displayServicesBrightness: [DisplayBrightness]) {
        self.mode = mode
        self.gamma = gamma
        self.ddcBrightness = ddcBrightness
        self.displayServicesBrightness = displayServicesBrightness
    }
}

/// 把快照存到/讀自一個 plist 檔。預設位置在 Application Support。
public struct SnapshotStore {
    private let fileURL: URL
    public init(fileURL: URL) { self.fileURL = fileURL }

    public static func defaultURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask)[0]
            .appendingPathComponent("RemoteBlack", isDirectory: true)
        return base.appendingPathComponent("blank-state.plist")
    }

    public func save(_ snapshot: BlankSnapshot) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        let data = try PropertyListEncoder().encode(snapshot)
        try data.write(to: fileURL, options: .atomic)
    }

    public func load() -> BlankSnapshot? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? PropertyListDecoder().decode(BlankSnapshot.self, from: data)
    }

    public func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}
```

- [ ] **Step 4: 跑測試確認通過**

Run: `swift test --filter BlankSnapshotTests`
Expected: 3 tests PASS。

- [ ] **Step 5: Commit**

```bash
git add Sources/RemoteBlackCore/BlankSnapshot.swift Tests/RemoteBlackCoreTests/BlankSnapshotTests.swift
git commit -m "feat: add BlankSnapshot model and file persistence"
```

---

## Task 3: DisplayController 改用快照型別 + 精確 gamma replay（Mode A 核心）

這一步把「還原 = ColorSync reset」改成「還原 = 貼回快照表」,並改用 Core 的 `GammaTable`。先不動 DDC/模式,只把 gamma round-trip 做對。

**Files:**
- Modify: `Sources/RemoteBlack/DisplayController.swift`

- [ ] **Step 1: import Core 並移除私有 GammaTable**

在檔案頂端 import 區(`import CDDCBridge` 下方)加:

```swift
import RemoteBlackCore
```

刪除 `DisplayController` 內的私有 `private struct GammaTable { ... }`(改用 `RemoteBlackCore.GammaTable`)。

- [ ] **Step 2: 加精確套用/讀取 gamma 的 helper**

在 `writeGamma` 附近新增兩個明確函式,取代用 `normalized>=0.999` 夾帶 replay 的舊技巧:

```swift
/// 讀目前 gamma 表為 Core 的 GammaTable;失敗回 nil。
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

/// 精確貼回一張 gamma 表。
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

/// 把某台壓成全黑(2 點全 0 ramp)。
@discardableResult
private func blackOutGamma(_ id: CGDirectDisplayID) -> Bool {
    let zeros: [CGGammaValue] = [0.0, 0.0]
    return zeros.withUnsafeBufferPointer { p in
        CGSetDisplayTransferByTable(id, 2, p.baseAddress, p.baseAddress, p.baseAddress) == .success
    }
}
```

- [ ] **Step 3: 改 savedGamma 型別並修 snapshotCurrentGamma**

把欄位宣告改為使用 Core 型別:

```swift
private var savedGamma: [CGDirectDisplayID: GammaTable] = [:]
```

把 `snapshotCurrentGamma()` 改成用 `captureGamma`(保留「已存就不覆蓋」守衛——這是防止在已黑屏狀態下把全 0 存成原狀的關鍵不變量):

```swift
private func snapshotCurrentGamma() {
    for t in targets {
        guard case .gamma(let id) = t.target else { continue }
        if savedGamma[id] != nil { continue }   // 守衛:絕不在已黑屏時覆蓋成黑表
        if let table = captureGamma(id) { savedGamma[id] = table }
    }
}
```

- [ ] **Step 4: 改 writeGamma → 只負責壓黑;restore 改 replay**

把 `write(target:normalized:)` 內的 `.gamma` 分支改為:blank(normalized≈0)時 `blackOutGamma`,其餘交給 restore 流程。最簡潔做法是讓 `.gamma` 在 `write` 裡只處理壓黑:

```swift
case .gamma(let id):
    return blackOutGamma(id)
```

刪除舊的 `writeGamma(displayID:normalized:)` 函式。

把 `performRestore()` 改為**逐台 replay 快照**,沒有快照才 fallback:

```swift
private func performRestore() {
    performRefresh()
    // gamma:逐台貼回快照表
    var restoredAnyGamma = false
    for t in targets {
        guard case .gamma(let id) = t.target else { continue }
        if let table = savedGamma[id], applyGamma(table, to: id) {
            restoredAnyGamma = true
            log("restore: gamma #\(id) replayed (\(table.red.count) pts)")
        } else {
            log("restore: gamma #\(id) no snapshot, will fallback ColorSync")
        }
    }
    // 沒有任何 gamma 快照可用時才用 ColorSync 當保險
    if !restoredAnyGamma {
        CGDisplayRestoreColorSyncSettings()
    }
    savedGamma.removeAll()
}
```

> 註:DisplayServices(內建)亮度還原在 Task 5 處理;此步先把 gamma round-trip 做對。`writeAllParallel(normalized:)` 的呼叫先保留(Task 4 會移除亮度全域值邏輯)。

- [ ] **Step 5: 建置**

Run: `swift build`
Expected: Build complete。修正任何因型別改動的編譯錯誤(例如殘留引用舊 `writeGamma`)。

- [ ] **Step 6: 實機驗證 gamma round-trip 精確**

打包安裝並以 log 模式啟動:

```bash
./build.sh && ./install.sh
/Applications/RemoteBlack.app/Contents/MacOS/RemoteBlack > /tmp/rblack.log 2>&1 &
```

量「黑屏前」gamma:

```bash
swift /tmp/gammaprobe.swift > /tmp/gamma-before.txt; cat /tmp/gamma-before.txt
```

用選單「Blank now」(或 ⌘⌃⌥B)→「Restore brightness」(⌘⌃⌥R)各一次後,再量:

```bash
swift /tmp/gammaprobe.swift > /tmp/gamma-after.txt
diff /tmp/gamma-before.txt /tmp/gamma-after.txt && echo "IDENTICAL ✓" || echo "DIFF ✗"
```

Expected: `IDENTICAL ✓`(還原後 gamma 與黑屏前逐點相同)。`/tmp/rblack.log` 應出現 `restore: gamma #N replayed`。

- [ ] **Step 7: Commit**

```bash
git add Sources/RemoteBlack/DisplayController.swift
git commit -m "feat: exact gamma restore via snapshot replay"
```

---

## Task 4: Mode A — 不碰 DDC;逐螢幕 DisplayServices 亮度(移除全域亮度值)

**Files:**
- Modify: `Sources/RemoteBlack/DisplayController.swift`

- [ ] **Step 1: 加模式欄位**

在欄位區加(import 已在 Task 3 完成):

```swift
private let modeStore = BlankModeStore()
private var mode: BlankMode { modeStore.mode }
```

移除舊的全域亮度狀態與 UserDefaults key:

```swift
// 刪除:
// private let defaults = UserDefaults.standard
// private let savedBrightnessKey = "savedBrightnessNormalized"
// private var savedNormalizedBrightness: Double
```

並把 `init()` 改為(不再讀全域亮度):

```swift
init() {
    workQueue.sync { performRefresh() }
    installReconfigCallback()
}
```

- [ ] **Step 2: performRefresh 在 gamma 模式略過 DDC**

把 `performRefresh()` 開頭的 DDC 探測包進模式判斷(gamma 模式不蒐集、也不寫 DDC,順便避開 io_service 洩漏):

```swift
private func performRefresh() {
    var collected: [TargetInfo] = []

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
```

- [ ] **Step 3: 逐螢幕 DisplayServices 亮度快照(取代單一全域值)**

加欄位:

```swift
private var savedDSBrightness: [CGDirectDisplayID: Double] = [:]
```

把 `snapshotCurrentBrightness()` 改成逐台存(保留「已存不覆蓋」守衛):

```swift
private func snapshotCurrentBrightness() {
    for t in targets {
        guard case .displayServices(let id) = t.target else { continue }
        if savedDSBrightness[id] != nil { continue }
        var value: Float = 0
        if DisplayServicesGetBrightness(id, &value) == 0, value > 0.05 {
            savedDSBrightness[id] = Double(value)
        }
    }
}
```

- [ ] **Step 4: blank 改為:gamma 壓黑 +(DS 面板)亮度 0;不再用 writeAllParallel(0)**

把 `blank(completion:)` 的寫入段改成逐 target 處理(gamma → blackOut;DS → 設 0;DDC 在 Task 7 處理):

```swift
func blank(completion: (() -> Void)? = nil) {
    workQueue.async { [weak self] in
        guard let self else { return }
        self.performRefresh()
        if self.targets.isEmpty {
            self.log("blank: no controllable displays found")
            DispatchQueue.main.async { completion?() }
            return
        }
        self.snapshotCurrentBrightness()
        self.snapshotCurrentGamma()
        for t in self.targets {
            switch t.target {
            case .gamma(let id):
                let ok = self.blackOutGamma(id)
                self.log("blank: \(t.label) \(ok ? "ok" : "FAIL")")
            case .displayServices(let id):
                let ok = DisplayServicesSetBrightness(id, 0) == 0
                self.log("blank: \(t.label) \(ok ? "ok" : "FAIL")")
            case .ddc:
                break // Task 7
            }
        }
        DispatchQueue.main.async { completion?() }
    }
}
```

- [ ] **Step 5: restore 加回 DS 亮度;清 DS 快照**

在 `performRestore()` 結尾(`savedGamma.removeAll()` 前)加:

```swift
    for (id, value) in savedDSBrightness {
        _ = DisplayServicesSetBrightness(id, Float(value))
        log("restore: DS #\(id) → \(value)")
    }
    savedDSBrightness.removeAll()
```

刪除不再使用的 `writeAllParallel`、`read(target:)`、`write(target:normalized:)`(若已無其他呼叫者)。`snapshotCurrentBrightness` 內已不呼叫它們。

- [ ] **Step 6: 建置**

Run: `swift build`
Expected: Build complete。清掉殘留未使用函式的警告/錯誤。

- [ ] **Step 7: 實機驗證 — DDC 亮度全程不被碰**

記下外接螢幕目前 OSD 亮度(肉眼/螢幕選單)。重啟 app(gamma 模式為預設):

```bash
./build.sh && ./install.sh
/Applications/RemoteBlack.app/Contents/MacOS/RemoteBlack > /tmp/rblack.log 2>&1 &
```

Blank now → Restore brightness。
Expected:
- 螢幕硬體亮度(OSD)在 blank/restore 前後**完全沒變**(不再被打成 50%)。
- gamma round-trip 仍精確(重跑 Task 3 Step 6 的 before/after diff → IDENTICAL)。
- `/tmp/rblack.log` 的 `refreshTargets[gamma]` 不含任何 `DDC #`。

- [ ] **Step 8: Commit**

```bash
git add Sources/RemoteBlack/DisplayController.swift
git commit -m "feat: gamma-only mode never touches DDC; per-display DisplayServices brightness"
```

---

## Task 5: 黑屏狀態持久化(save on blank / clear on restore)

**Files:**
- Modify: `Sources/RemoteBlack/DisplayController.swift`

- [ ] **Step 1: 加 SnapshotStore 欄位與組裝 helper**

```swift
private let snapshotStore = SnapshotStore(fileURL: SnapshotStore.defaultURL())

/// 把目前記憶體快照組成可持久化的 BlankSnapshot。
private func currentSnapshot() -> BlankSnapshot {
    let gamma = savedGamma.map { DisplayGamma(displayID: $0.key, table: $0.value) }
    let ds = savedDSBrightness.map { DisplayBrightness(displayID: $0.key, normalized: $0.value) }
    return BlankSnapshot(mode: mode.rawValue,
                         gamma: gamma,
                         ddcBrightness: savedDDC.map {
                             ServiceBrightness(serviceIndex: $0.key, rawCurrent: $0.value)
                         },
                         displayServicesBrightness: ds)
}
```

> 註:`savedDDC` 欄位在 Task 7 才加。本步先讓 Mode A 路徑運作:Task 7 之前 `savedDDC` 不存在,故此步先把 `ddcBrightness:` 寫成 `[]`,Task 7 再改回上面版本。先用:

```swift
                         ddcBrightness: [],
```

- [ ] **Step 2: blank 結尾持久化;restore 清除**

在 `blank(...)` 寫完所有 target 後(`completion` 前)加:

```swift
        try? self.snapshotStore.save(self.currentSnapshot())
```

在 `performRestore()` 結尾(清完記憶體快照後)加:

```swift
    snapshotStore.clear()
```

- [ ] **Step 3: 建置 + 驗證檔案生成/清除**

Run: `swift build && ./build.sh && ./install.sh`
啟動後 Blank now,檢查檔案存在:

```bash
ls -l ~/Library/Application\ Support/RemoteBlack/blank-state.plist && echo "saved ✓"
```
Expected: 檔案存在。
Restore brightness 後:

```bash
ls ~/Library/Application\ Support/RemoteBlack/blank-state.plist 2>/dev/null && echo "STILL THERE ✗" || echo "cleared ✓"
```
Expected: `cleared ✓`。

- [ ] **Step 4: Commit**

```bash
git add Sources/RemoteBlack/DisplayController.swift
git commit -m "feat: persist blank snapshot to disk on blank, clear on restore"
```

---

## Task 6: 啟動先還原（crash 復原）

**Files:**
- Modify: `Sources/RemoteBlack/DisplayController.swift`
- Modify: `Sources/RemoteBlack/AppDelegate.swift`

- [ ] **Step 1: DisplayController 加 restoreOnLaunch()**

```swift
/// 啟動時呼叫:若磁碟上有未清的黑屏快照(代表上次黑屏中崩潰),精確貼回後清除。
/// 沒有快照則做一次 ColorSync reset 當保險。
func restoreOnLaunch() {
    workQueue.sync {
        guard let snap = snapshotStore.load() else {
            CGDisplayRestoreColorSyncSettings()
            return
        }
        let active = Set(activeDisplayIDs())
        var restoredAny = false
        for dg in snap.gamma where active.contains(dg.displayID) {
            if applyGamma(dg.table, to: dg.displayID) {
                restoredAny = true
                log("launch-restore: gamma #\(dg.displayID) replayed")
            }
        }
        for db in snap.displayServicesBrightness where active.contains(db.displayID) {
            _ = DisplayServicesSetBrightness(db.displayID, Float(db.normalized))
            log("launch-restore: DS #\(db.displayID) → \(db.normalized)")
        }
        // DDC 亮度的 launch 還原在 Task 7 加。
        if !restoredAny { CGDisplayRestoreColorSyncSettings() }
        snapshotStore.clear()
    }
}
```

- [ ] **Step 2: AppDelegate 啟動改呼叫它**

把 `applicationDidFinishLaunching` 開頭那行:

```swift
        CGDisplayRestoreColorSyncSettings()
```

換成:

```swift
        display.restoreOnLaunch()
```

(`installSignalHandlers()` 內的 `CGDisplayRestoreColorSyncSettings()` 保留——訊號處理器要同步、且無法安全做檔案 IO,維持用 ColorSync reset 當緊急保險。)

- [ ] **Step 3: 建置**

Run: `swift build`
Expected: Build complete。

- [ ] **Step 4: 實機 crash 復原驗證**

```bash
./build.sh && ./install.sh
swift /tmp/gammaprobe.swift > /tmp/gamma-before.txt
/Applications/RemoteBlack.app/Contents/MacOS/RemoteBlack > /tmp/rblack.log 2>&1 &
```
Blank now(螢幕應變黑)。確認快照檔在,然後**模擬崩潰**(SIGKILL 不會觸發任何清理):

```bash
kill -9 $(pgrep -x RemoteBlack)
swift /tmp/gammaprobe.swift   # 此時應仍是全黑(gamma 殘留),驗證「若不復原會卡黑」
```
Expected: 此時 gamma 為壓黑狀態(證明殘留)。
重新啟動:

```bash
/Applications/RemoteBlack.app/Contents/MacOS/RemoteBlack > /tmp/rblack.log 2>&1 &
sleep 2
swift /tmp/gammaprobe.swift > /tmp/gamma-after.txt
diff /tmp/gamma-before.txt /tmp/gamma-after.txt && echo "RESTORED ✓" || echo "DIFF ✗"
grep launch-restore /tmp/rblack.log
```
Expected: `RESTORED ✓`、log 有 `launch-restore: gamma #N replayed`、`blank-state.plist` 已被清除。

- [ ] **Step 5: Commit**

```bash
git add Sources/RemoteBlack/DisplayController.swift Sources/RemoteBlack/AppDelegate.swift
git commit -m "feat: restore exact display state on launch (crash recovery)"
```

---

## Task 7: Mode B — DDC 關背光 + 亮度精確 capture/restore

**Files:**
- Modify: `Sources/RemoteBlack/DisplayController.swift`

- [ ] **Step 1: 加 DDC 亮度快照欄位**

```swift
// key = service 在 targets 中的出現順序(DDC #N 的 N);value = 原始 VCP current
private var savedDDC: [Int: Int] = [:]
```

把 Task 5 Step 1 的 `currentSnapshot()` 內 `ddcBrightness: []` 改回:

```swift
                         ddcBrightness: savedDDC.map {
                             ServiceBrightness(serviceIndex: $0.key, rawCurrent: $0.value)
                         },
```

- [ ] **Step 2: blank 的 .ddc 分支:先讀回亮度(快照)再寫 0**

`.ddc` service 沒有 displayID,用它在 targets 中的 DDC 序號當 key。改 `blank(...)` 的 switch:先算出每個 DDC 的序號。把 `.ddc` 分支實作為:

```swift
            case .ddc(let service):
                // 先讀回原始亮度(慢,但 gamma 已先壓黑保護隱私),再寫 0
                let idx = self.ddcIndex(of: t, in: self.targets)
                if self.savedDDC[idx] == nil,
                   let (current, _) = Arm64DDC.getBrightness(service: service) {
                    self.savedDDC[idx] = Int(current)
                    self.log("blank: \(t.label) captured brightness \(current)")
                }
                let ok = Arm64DDC.write(service: service, command: Arm64DDC.VCP_LUMINANCE, value: 0)
                self.log("blank: \(t.label) → 0 \(ok ? "ok" : "FAIL")")
```

加 helper:

```swift
private func ddcIndex(of info: TargetInfo, in list: [TargetInfo]) -> Int {
    var n = 0
    for t in list {
        if case .ddc = t.target {
            if t.label == info.label { return n }
            n += 1
        }
    }
    return 0
}
```

> 註:`Arm64DDC.write(service:command:value:)` 與 `VCP_LUMINANCE` 為既有 public/internal 成員,直接用以原始值寫入。

- [ ] **Step 3: restore 寫回 DDC 原始亮度**

在 `performRestore()` 內(gamma replay 之後),加 DDC 寫回:

```swift
    for t in targets {
        guard case .ddc(let service) = t.target else { continue }
        let idx = ddcIndex(of: t, in: targets)
        if let raw = savedDDC[idx] {
            _ = Arm64DDC.write(service: service, command: Arm64DDC.VCP_LUMINANCE, value: UInt16(raw))
            log("restore: \(t.label) → \(raw)")
        }
    }
    savedDDC.removeAll()
```

- [ ] **Step 4: launch 還原也補 DDC**

在 `restoreOnLaunch()` 內(DS 還原之後、`if !restoredAny` 之前)加:對 mode==ddc 的快照,依序對發現的 DDC service 寫回:

```swift
        if snap.mode == BlankMode.ddcBacklightOff.rawValue {
            let services = Arm64DDC.discoverExternalServices()
            for sb in snap.ddcBrightness where sb.serviceIndex < services.count {
                _ = Arm64DDC.write(service: services[sb.serviceIndex],
                                   command: Arm64DDC.VCP_LUMINANCE,
                                   value: UInt16(sb.rawCurrent))
                log("launch-restore: DDC #\(sb.serviceIndex) → \(sb.rawCurrent)")
            }
        }
```

- [ ] **Step 5: 建置**

Run: `swift build`
Expected: Build complete。

- [ ] **Step 6: 實機驗證(需手動切到 DDC 模式)**

暫時用 `defaults` 模擬選單切換(選單在 Task 8):

```bash
defaults write com.anson.RemoteBlack blankMode ddc
./build.sh && ./install.sh
/Applications/RemoteBlack.app/Contents/MacOS/RemoteBlack > /tmp/rblack.log 2>&1 &
```
記下外接螢幕 OSD 亮度。Blank now(gamma 先黑,約數秒後背光關)→ Restore。
Expected:
- log 出現 `captured brightness N` 與 `restore: DDC #k → N`(N 相同)。
- 還原後螢幕亮度回到原值(非 50%)。
測完切回 gamma:`defaults write com.anson.RemoteBlack blankMode gamma`

- [ ] **Step 7: Commit**

```bash
git add Sources/RemoteBlack/DisplayController.swift
git commit -m "feat: DDC backlight-off mode with exact brightness capture/restore"
```

---

## Task 8: 選單切換「真‧關背光 (DDC)」

**Files:**
- Modify: `Sources/RemoteBlack/MenuBar/MenuBarController.swift`
- Modify: `Sources/RemoteBlack/AppDelegate.swift`

- [ ] **Step 1: MenuBarController 加 closure 與選單項**

在 `MenuBarController` 的 stored closures 區加兩個:

```swift
    private let getDDCMode: () -> Bool
    private let setDDCMode: (Bool) -> Void
```

`init` 參數列尾端加(對應賦值):

```swift
         getDDCMode: @escaping () -> Bool,
         setDDCMode: @escaping (Bool) -> Void,
```
```swift
        self.getDDCMode = getDDCMode
        self.setDDCMode = setDDCMode
```

加 stored item:`private var ddcItem: NSMenuItem!`

在 `buildMenu()` 的 `panelItem` 之後加:

```swift
        ddcItem = NSMenuItem(title: "真‧關背光 (DDC)",
                             action: #selector(toggleDDC),
                             keyEquivalent: "")
        ddcItem.target = self
        menu.addItem(ddcItem)
```

在 `refresh()` 末端加:

```swift
        ddcItem.state = getDDCMode() ? .on : .off
```

加 action:

```swift
    @objc private func toggleDDC() {
        setDDCMode(!getDDCMode())
        refresh()
    }
```

- [ ] **Step 2: AppDelegate 接線 + DisplayController 暴露模式 setter**

在 `DisplayController` 加(讓 AppDelegate 能讀/寫模式):

```swift
var isDDCMode: Bool {
    get { modeStore.mode == .ddcBacklightOff }
    set { modeStore.mode = newValue ? .ddcBacklightOff : .gammaOnly }
}
```

在 `AppDelegate` 建立 `MenuBarController` 的呼叫加上兩個參數:

```swift
            getDDCMode: { [weak self] in self?.display.isDDCMode ?? false },
            setDDCMode: { [weak self] in self?.display.isDDCMode = $0 },
```

- [ ] **Step 3: 建置**

Run: `swift build`
Expected: Build complete。

- [ ] **Step 4: 實機驗證選單**

```bash
./build.sh && ./install.sh
open /Applications/RemoteBlack.app
```
點選單應看到「真‧關背光 (DDC)」可勾選;勾選後 Blank now 走 DDC 模式(log 有 DDC 行),取消勾選走 gamma 模式。重啟 app 後勾選狀態保留(UserDefaults)。

- [ ] **Step 5: Commit**

```bash
git add Sources/RemoteBlack/MenuBar/MenuBarController.swift Sources/RemoteBlack/AppDelegate.swift
git commit -m "feat: menu toggle for DDC backlight-off mode"
```

---

## Task 9: 端到端整合驗證 + 更新 CLAUDE.md

**Files:**
- Modify: `CLAUDE.md`

- [ ] **Step 1: gamma 模式完整流程(session 驅動 + crash)**

```bash
defaults write com.anson.RemoteBlack blankMode gamma
swift /tmp/gammaprobe.swift > /tmp/g0.txt
./build.sh && ./install.sh
/Applications/RemoteBlack.app/Contents/MacOS/RemoteBlack > /tmp/rblack.log 2>&1 &
```
- 用 TeamViewer 斷線/重連一輪 → log 應有 `transition` 與 `blank/restore(source=session)`;還原後 `swift /tmp/gammaprobe.swift` 與 `/tmp/g0.txt` diff 為 IDENTICAL、外接 OSD 亮度未變。
- 黑屏中 `kill -9`,重啟 → 自動 `launch-restore`,gamma 與 `/tmp/g0.txt` IDENTICAL。

Expected: 兩者皆精確還原。

- [ ] **Step 2: 更新 CLAUDE.md 的 DisplayController 段落**

把 `CLAUDE.md` 中描述 blank 策略的段落更新為:預設 gamma-only(不碰 DDC)、可選 DDC 模式、還原改為快照 replay、啟動 crash 復原、`~/Library/Application Support/RemoteBlack/blank-state.plist` 持久化。

- [ ] **Step 3: Commit**

```bash
git add CLAUDE.md
git commit -m "docs: update CLAUDE.md for exact-restore blank/restore mechanism"
```

---

## Self-Review

**Spec coverage:**
- 模式切換(預設 gamma)→ Task 1(BlankMode)+ Task 8(選單)。✓
- gamma-only 不碰 DDC → Task 4。✓
- 精確 gamma 還原(replay 非 ColorSync reset)→ Task 3。✓
- 逐螢幕亮度(取代全域值)→ Task 4(DS)、Task 7(DDC raw)。✓
- 持久化 + crash 啟動還原 → Task 5 + Task 6(+Task 7 DDC 部分)。✓
- DDC 模式 read-before-write-0、背景讀、寫回 → Task 7。✓
- 內建面板走 DisplayServices → Task 4。✓
- 「已黑屏不重拍快照」不變量 → Task 3 Step 3 / Task 4 Step 3(`if ... != nil continue` 守衛)。✓
- 邊界:啟動還原只對 active 且 ID 對得上的 display → Task 6 Step 1(`active.contains`)。✓

**Placeholder scan:** 無 TBD/TODO;每個改動步驟皆附完整程式碼或精確替換內容。Task 5 Step 1 對 `savedDDC` 的前向相依已明確標註「先寫 `[]`,Task 7 改回」,避免引用未定義欄位。✓

**Type consistency:**
- `GammaTable`(Core)欄位 `red/green/blue: [Float]`,`captureGamma`/`applyGamma` 一致使用。✓
- `BlankSnapshot` 欄位 `mode/gamma/ddcBrightness/displayServicesBrightness` 與 `currentSnapshot()`、`restoreOnLaunch()` 一致。✓
- `ServiceBrightness.rawCurrent: Int` 與 `savedDDC: [Int:Int]`、`Arm64DDC.write(value: UInt16)` 轉換一致(`UInt16(raw)`)。✓
- `BlankModeStore.mode` / `BlankMode.rawValue`("gamma"/"ddc")與 `defaults write blankMode` 驗證步驟一致。✓
- `DisplayController.isDDCMode` 與選單 `getDDCMode/setDDCMode` closure 一致。✓

無未解決相依;Mode A(Task 1–6)可獨立出貨,Mode B(7–8)為疊加。
