import XCTest
@testable import RemoteBlackCore

final class BlankModeTests: XCTestCase {
    private func freshDefaults() -> UserDefaults {
        UserDefaults(suiteName: "rb-test-\(UUID().uuidString)")!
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
