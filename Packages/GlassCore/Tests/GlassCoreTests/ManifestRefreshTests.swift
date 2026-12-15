import XCTest
import GlassCore

final class ManifestRefreshTests: XCTestCase {
    func testDueOnFirstLoadAndAfterTenMinutes() {
        let last = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(ManifestRefresh.isDue(lastAttempt: nil, now: last))
        for elapsed in [0.0, 60, 599.99] {
            XCTAssertFalse(ManifestRefresh.isDue(lastAttempt: last, now: last.addingTimeInterval(elapsed)))
        }
        for elapsed in [600.0, 601, -60] {
            XCTAssertTrue(ManifestRefresh.isDue(lastAttempt: last, now: last.addingTimeInterval(elapsed)))
        }
    }

    func testOnlyChangedValidSameIDManifestReplacesStoredValue() {
        struct Manifest: Equatable {
            var id = "aio"
            var placeholder = false
            var catalogs = ["movies", "shows"]
        }
        let original = Manifest()
        func replace(_ fetched: Manifest?) -> Bool {
            ManifestRefresh.shouldReplace(original, with: fetched, id: \.id, isPlaceholder: \.placeholder)
        }
        XCTAssertFalse(replace(nil))
        XCTAssertFalse(replace(original))
        XCTAssertFalse(replace(Manifest(placeholder: true)))
        XCTAssertFalse(replace(Manifest(id: "different")))
        XCTAssertTrue(replace(Manifest(catalogs: ["shows", "movies"])))
        XCTAssertTrue(replace(Manifest(catalogs: ["movies", "new"])))
        XCTAssertTrue(replace(Manifest(catalogs: ["movies"])))
    }
}
