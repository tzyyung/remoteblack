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
