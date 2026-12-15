import XCTest
import GlassCore

final class AddonRetryTests: XCTestCase {
    func testOnlyListedStatusesRetry() {
        for status in 100...599 {
            let expected: TimeInterval? = [429, 502, 503, 504].contains(status) ? 0.5 : nil
            XCTAssertEqual(AddonRetry.delay(status: status, retryAfter: nil), expected, "HTTP \(status)")
        }
        XCTAssertNil(AddonRetry.delay(status: 500, retryAfter: "1"))
    }

    func testTransportAllowlistExcludesCancellationTimeoutOfflineAndDecode() {
        for code: URLError.Code in [.networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed] {
            XCTAssertEqual(AddonRetry.delay(error: URLError(code)), 0.5)
        }
        for code: URLError.Code in [.cancelled, .timedOut, .notConnectedToInternet, .badURL, .badServerResponse,
                                    .secureConnectionFailed, .cannotDecodeContentData] {
            XCTAssertNil(AddonRetry.delay(error: URLError(code)))
        }
        XCTAssertNil(AddonRetry.delay(error: CancellationError()))
        XCTAssertNil(AddonRetry.delay(error: DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: ""))))
    }

    func testRetryAfterSecondsAndMalformedHeaders() {
        for (value, expected) in [("0", 0.0), (" 1 ", 1), ("2", 2), ("3600", 2), ("", 0.5),
                                  ("-1", 0.5), ("later", 0.5), ("1e3", 0.5)] {
            XCTAssertEqual(AddonRetry.delay(status: 429, retryAfter: value), expected, value)
        }
    }

    func testRetryAfterHTTPDateIsRelativeAndBounded() {
        let now = Date(timeIntervalSince1970: 10)
        for (second, expected) in [("09", 0.0), ("11", 1), ("59", 2)] {
            let value = "Thu, 01 Jan 1970 00:00:\(second) GMT"
            XCTAssertEqual(AddonRetry.delay(status: 503, retryAfter: value, now: now), expected)
        }
    }
}
