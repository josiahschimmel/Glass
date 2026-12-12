import Foundation

/// One AIOStreams manifest URL. v1 is aimed at `aiostreams.fortheweak.cloud`;
/// the same field accepts a LAN address or a Tailscale host later.
public enum AIOStreamsManifestURL {
    /// Shown as the settings placeholder. A configured install replaces the path.
    public static let example = "https://aiostreams.fortheweak.cloud/stremio/manifest.json"

    public enum HostKind: String, Equatable, Sendable {
        case fortheweak
        case lan
        case tailscale
        case other
    }

    public struct Parsed: Equatable, Sendable {
        public var normalized: String
        public var host: String
        public var kind: HostKind

        public init(normalized: String, host: String, kind: HostKind) {
            self.normalized = normalized
            self.host = host
            self.kind = kind
        }
    }

    public enum Failure: Error, Equatable, LocalizedError {
        case empty
        case unsupportedScheme(String)
        case invalid

        public var errorDescription: String? {
            switch self {
            case .empty: return "Enter an AIOStreams manifest URL."
            case .unsupportedScheme: return "Use an http or https manifest URL."
            case .invalid: return "That isn't a valid manifest URL."
            }
        }
    }

    public static func parse(_ raw: String) -> Result<Parsed, Failure> {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .failure(.empty) }
        if text.lowercased().hasPrefix("stremio://") {
            text = "https://" + text.dropFirst("stremio://".count)
        }
        if let scheme = explicitScheme(text) {
            guard scheme == "http" || scheme == "https" else {
                return .failure(.unsupportedScheme(scheme))
            }
        } else {
            let hostToken = String(text.prefix { !"/?#".contains($0) })
            let hostOnly = hostToken.split(separator: ":").first.map(String.init)?.lowercased() ?? ""
            let prefix = prefersHTTP(hostOnly) ? "http://" : "https://"
            text = prefix + text
        }

        guard var components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host?.lowercased(),
              !host.isEmpty,
              host.contains(".") || host == "localhost" || ipv4(host) != nil else {
            return .failure(.invalid)
        }
        components.scheme = scheme
        components.host = host
        components.fragment = nil

        if let port = components.port, !(1...65535).contains(port) { return .failure(.invalid) }

        // A configuration token can contain %2F. Decoding the path would split that token.
        var path = components.percentEncodedPath
        if path.hasSuffix("/") { path.removeLast() }
        if !path.hasSuffix("/manifest.json") { path += "/manifest.json" }
        components.percentEncodedPath = path

        guard let normalized = components.url?.absoluteString, !normalized.isEmpty else {
            return .failure(.invalid)
        }
        return .success(Parsed(normalized: normalized, host: host, kind: kind(for: host)))
    }

    /// `http:` / `https:` / `file:` — not the port in `192.168.1.20:3000`.
    private static func explicitScheme(_ text: String) -> String? {
        guard let match = text.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*:"#, options: .regularExpression) else { return nil }
        let token = text[match].dropLast().lowercased()
        if token == "localhost" || token.contains(".") {
            let port = text[match.upperBound...].prefix { !"/?#".contains($0) }
            if !port.isEmpty, port.allSatisfy({ $0.isASCII && $0.isNumber }) { return nil }
        }
        return token
    }

    // MARK: Host class

    static func kind(for host: String) -> HostKind {
        let host = host.lowercased()
        if host == "aiostreams.fortheweak.cloud" || host.hasSuffix(".aiostreams.fortheweak.cloud") {
            return .fortheweak
        }
        if host.hasSuffix(".ts.net") || host.hasSuffix(".tailscale.net") { return .tailscale }
        if let parts = ipv4(host) {
            if isTailscaleCGNAT(parts) { return .tailscale }
            if isLAN(parts) || host == "localhost" { return .lan }
        }
        if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".lan") || host.hasSuffix(".home.arpa") {
            return .lan
        }
        return .other
    }

    private static func prefersHTTP(_ host: String) -> Bool {
        switch kind(for: host) {
        case .lan, .tailscale: return true
        case .fortheweak, .other: return false
        }
    }

    static func ipv4(_ host: String) -> [Int]? {
        let parts = host.split(separator: ".").map(String.init)
        guard parts.count == 4 else { return nil }
        let nums = parts.compactMap { Int($0) }
        guard nums.count == 4, nums.allSatisfy({ (0...255).contains($0) }) else { return nil }
        return nums
    }

    /// Tailscale's CGNAT range, 100.64.0.0/10.
    private static func isTailscaleCGNAT(_ o: [Int]) -> Bool {
        o[0] == 100 && (64...127).contains(o[1])
    }

    private static func isLAN(_ o: [Int]) -> Bool {
        if o[0] == 10 || o[0] == 127 { return true }
        if o[0] == 192 && o[1] == 168 { return true }
        if o[0] == 172 && (16...31).contains(o[1]) { return true }
        if o[0] == 169 && o[1] == 254 { return true }
        return false
    }
}
