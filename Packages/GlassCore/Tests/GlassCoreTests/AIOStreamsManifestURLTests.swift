import XCTest
@testable import GlassCore

final class AIOStreamsManifestURLTests: XCTestCase {
    func testEmpty() {
        XCTAssertEqual(AIOStreamsManifestURL.parse("   "), .failure(.empty))
        XCTAssertEqual(AIOStreamsManifestURL.parse(""), .failure(.empty))
    }

    func testRejectsNonHTTPSchemes() {
        XCTAssertEqual(AIOStreamsManifestURL.parse("ftp://aiostreams.fortheweak.cloud/a"), .failure(.unsupportedScheme("ftp")))
        XCTAssertEqual(AIOStreamsManifestURL.parse("file:///tmp/manifest.json"), .failure(.unsupportedScheme("file")))
        XCTAssertEqual(AIOStreamsManifestURL.parse("javascript:alert(1)"), .failure(.unsupportedScheme("javascript")))
    }

    func testFortheweakNormalizesAndKeepsQuery() {
        let parsed = tryParse("https://AIOSTREAMS.fortheweak.cloud/AbC12/")
        XCTAssertEqual(parsed.kind, .fortheweak)
        XCTAssertEqual(parsed.host, "aiostreams.fortheweak.cloud")
        XCTAssertEqual(parsed.normalized, "https://aiostreams.fortheweak.cloud/AbC12/manifest.json")

        let query = tryParse("https://aiostreams.fortheweak.cloud/uuid/manifest.json?foo=1")
        XCTAssertEqual(query.normalized, "https://aiostreams.fortheweak.cloud/uuid/manifest.json?foo=1")
        XCTAssertEqual(query.kind, .fortheweak)
    }

    func testStremioSchemeBecomesHTTPS() {
        let parsed = tryParse("stremio://aiostreams.fortheweak.cloud/uuid/manifest.json")
        XCTAssertEqual(parsed.normalized, "https://aiostreams.fortheweak.cloud/uuid/manifest.json")
        XCTAssertEqual(parsed.kind, .fortheweak)
    }

    func testIdempotentManifestPath() {
        let once = tryParse("https://aiostreams.fortheweak.cloud/uuid/manifest.json")
        let twice = tryParse(once.normalized)
        XCTAssertEqual(once, twice)
    }

    func testLANGetsHTTPAndManifestSuffix() {
        let parsed = tryParse("192.168.1.20:3000/cfg")
        XCTAssertEqual(parsed.kind, .lan)
        XCTAssertEqual(parsed.normalized, "http://192.168.1.20:3000/cfg/manifest.json")

        let ten = tryParse("http://10.0.0.5/a/")
        XCTAssertEqual(ten.kind, .lan)
        XCTAssertEqual(ten.normalized, "http://10.0.0.5/a/manifest.json")

        let docker = tryParse("172.16.0.8:8080/x")
        XCTAssertEqual(docker.kind, .lan)
        XCTAssertEqual(docker.normalized, "http://172.16.0.8:8080/x/manifest.json")

        XCTAssertEqual(tryParse("http://127.0.0.1:3000/m").kind, .lan)
        XCTAssertEqual(tryParse("media.local/aio").kind, .lan)
    }

    func testTailscaleMagicDNSAndCGNAT() {
        let magic = tryParse("https://glass.tailnet.ts.net/aio/manifest.json")
        XCTAssertEqual(magic.kind, .tailscale)
        XCTAssertEqual(magic.normalized, "https://glass.tailnet.ts.net/aio/manifest.json")

        let bare = tryParse("glass.tailnet.ts.net/aio")
        XCTAssertEqual(bare.kind, .tailscale)
        XCTAssertEqual(bare.normalized, "http://glass.tailnet.ts.net/aio/manifest.json")

        let cgnat = tryParse("http://100.100.1.5:3000/a/manifest.json")
        XCTAssertEqual(cgnat.kind, .tailscale)
        XCTAssertEqual(cgnat.normalized, "http://100.100.1.5:3000/a/manifest.json")

        XCTAssertEqual(tryParse("http://100.63.0.1/a").kind, .other)
        XCTAssertEqual(tryParse("http://100.128.0.1/a").kind, .other)
    }

    func testHostWithPortIsNotAScheme() {
        XCTAssertEqual(tryParse("media.local:3000/aio").normalized, "http://media.local:3000/aio/manifest.json")
        XCTAssertEqual(tryParse("glass.tailnet.ts.net:8080").normalized, "http://glass.tailnet.ts.net:8080/manifest.json")
        XCTAssertEqual(tryParse("localhost:3000?x=1").normalized, "http://localhost:3000/manifest.json?x=1")
        XCTAssertEqual(tryParse("example.org:8443/cfg").normalized, "https://example.org:8443/cfg/manifest.json")
        XCTAssertEqual(AIOStreamsManifestURL.parse("media.local:65536/aio"), .failure(.invalid))
        XCTAssertEqual(AIOStreamsManifestURL.parse("ftp:1234"), .failure(.unsupportedScheme("ftp")))
    }

    func testEncodedConfigurationRemainsOnePathComponent() {
        let parsed = tryParse("media.local:3000/a%2Fb%3Fc%252F%23/?key=a%2Fb#fragment")
        XCTAssertEqual(parsed.normalized, "http://media.local:3000/a%2Fb%3Fc%252F%23/manifest.json?key=a%2Fb")
        XCTAssertEqual(tryParse(parsed.normalized), parsed)
        XCTAssertEqual(tryParse("example.org/notmanifest.json").normalized,
                       "https://example.org/notmanifest.json/manifest.json")
    }

    func testOtherHostsStayValid() {
        let parsed = tryParse("https://example.com/addon")
        XCTAssertEqual(parsed.kind, .other)
        XCTAssertEqual(parsed.normalized, "https://example.com/addon/manifest.json")
    }

    func testInvalid() {
        XCTAssertEqual(AIOStreamsManifestURL.parse("https://"), .failure(.invalid))
        XCTAssertEqual(AIOStreamsManifestURL.parse("::::"), .failure(.invalid))
        XCTAssertEqual(AIOStreamsManifestURL.parse("http://"), .failure(.invalid))
    }

    private func tryParse(_ raw: String) -> AIOStreamsManifestURL.Parsed {
        guard case .success(let parsed) = AIOStreamsManifestURL.parse(raw) else {
            XCTFail("expected success for \(raw)")
            return .init(normalized: "", host: "", kind: .other)
        }
        return parsed
    }
}
