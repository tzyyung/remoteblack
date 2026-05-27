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
