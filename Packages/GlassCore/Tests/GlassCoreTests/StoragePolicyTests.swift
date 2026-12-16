import XCTest
import GlassCore

final class StoragePolicyTests: XCTestCase {
    func testClearCacheNeverTouchesLibraryProgressOrSnapshots() {
        for name in ["OrivioData", "orivio-home-catalogs.p0.json", "orivio-home-catalogs-movie.p1.json"] {
            XCTAssertEqual(StoragePolicy.bucket(cachesEntry: name), .kept, name)
        }
        for name in ["collections-library.json", "avatar-catalog.json"] {
            XCTAssertEqual(StoragePolicy.bucket(orivioCacheEntry: name), .kept, name)
        }
        XCTAssertFalse(StorageBucket.kept.clearable)
        XCTAssertFalse(StorageBucket.other.clearable, "system folders are counted, never deleted")
        XCTAssertEqual(StoragePolicy.bucket(cachesEntry: "Snapshots"), .other)
    }

    func testDiagnosticsAreCountedButLeftToTheirOwnToggle() {
        XCTAssertEqual(StoragePolicy.bucket(cachesEntry: "glass-diagnostics"), .diagnostics)
        XCTAssertEqual(StoragePolicy.bucket(cachesEntry: "glass-playback.log"), .diagnostics)
        XCTAssertFalse(StorageBucket.diagnostics.clearable)
    }

    func testCachesAndEngineTempAreClearable() {
        XCTAssertEqual(StoragePolicy.bucket(cachesEntry: "URLCache"), .imagesAndData)
        XCTAssertEqual(StoragePolicy.bucket(orivioCacheEntry: "focus-art"), .imagesAndData)
        XCTAssertEqual(StoragePolicy.bucket(orivioCacheEntry: "scrub"), .imagesAndData)
        XCTAssertEqual(StoragePolicy.bucket(cachesEntry: "hybrid-cache"), .engineTemp)
        XCTAssertEqual(StoragePolicy.bucket(tmpEntry: "aether-segments"), .engineTemp)
        XCTAssertEqual(StoragePolicy.bucket(tmpEntry: "aether-software-packets"), .engineTemp)
        XCTAssertEqual(StoragePolicy.bucket(tmpEntry: "dv-remux-1234"), .engineTemp)
        XCTAssertNil(StoragePolicy.bucket(tmpEntry: "com.apple.something"))
        XCTAssertTrue(StorageBucket.imagesAndData.clearable)
        XCTAssertTrue(StorageBucket.engineTemp.clearable)
    }

    func testOnlyFinishedHybridCacheFilesAreClearable() {
        XCTAssertFalse(StoragePolicy.clearableHybridCacheFile("current.bin"))
        XCTAssertTrue(StoragePolicy.clearableHybridCacheFile("expired-0F1E.bin"))
    }

    func testUsageTotalsBreakdownAndDiagnosticLine() {
        var usage = StorageUsage()
        usage.add(180_000_000, to: .imagesAndData)
        usage.add(4_200_000, to: .diagnostics)
        usage.add(2_000_000, to: .kept)
        usage.add(-5, to: .engineTemp)
        XCTAssertEqual(usage.total, 186_200_000)
        XCTAssertEqual(usage.clearable, 180_000_000)
        XCTAssertEqual(usage.breakdown, "Images and data 180 MB · Engine temp 0.0 MB · Diagnostics 4.2 MB")
        XCTAssertEqual(StoragePolicy.format(bytes: 1_240_000_000), "1.2 GB")
        XCTAssertTrue(usage.diagnosticLine.hasPrefix("total=186200000 imagesAndData=180000000"))
        XCTAssertFalse(usage.diagnosticLine.contains("/"), "no paths")
    }
}
