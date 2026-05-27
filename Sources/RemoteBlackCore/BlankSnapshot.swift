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
/// 不做 0–1 正規化(避免假設 max == 100)。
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
