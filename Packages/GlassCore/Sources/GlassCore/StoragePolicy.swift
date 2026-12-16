import Foundation

/// Where Glass's on-disk bytes go, for Settings › Playback › Cache and the
/// `[storage]` diagnostics line.
public enum StorageBucket: String, CaseIterable, Sendable {
    /// The shared URLCache (artwork, API responses) and derived art caches.
    case imagesAndData
    /// Player scratch, hybrid-cache leftovers and AetherEngine's temp spools.
    case engineTemp
    /// glass-diagnostics (removed by turning Capture diagnostics off, not by Clear cache).
    case diagnostics
    /// Watch progress, history, settings overflow, collections, the Home
    /// snapshot and the avatar catalog. Never cleared.
    case kept
    /// Anything else in the container (system folders). Counted, never touched.
    case other

    public var label: String {
        switch self {
        case .imagesAndData: return "Images and data"
        case .engineTemp: return "Engine temp"
        case .diagnostics: return "Diagnostics"
        case .kept: return "Library and progress"
        case .other: return "Other"
        }
    }

    /// Whether "Clear cache" may delete it.
    public var clearable: Bool { self == .imagesAndData || self == .engineTemp }
}

public enum StoragePolicy {
    /// AetherEngine session folders in tmp. The engine removes its own at the
    /// end of a session; after a kill they wait for the launch sweep.
    public static let engineTempFolders = ["aether-segments", "aether-software-packets"]
    /// The scrub-preview cache nothing writes any more.
    public static let deadOrivioCacheEntries = ["scrub"]

    /// A top-level entry of `Library/Caches`.
    public static func bucket(cachesEntry name: String) -> StorageBucket {
        switch name {
        case "URLCache": return .imagesAndData
        case "hybrid-cache", "player-scratch": return .engineTemp
        case "glass-diagnostics", "debug.log": return .diagnostics
        case "OrivioData": return .kept
        default:
            if name.hasPrefix("orivio-home-catalogs") { return .kept }
            if name.hasPrefix("glass-playback") { return .diagnostics }
            return .other
        }
    }

    /// An entry of `Library/Caches/OrivioCache`: collections and the avatar
    /// catalog are kept; focus art, palettes and the dead scrub folder are cache.
    public static func bucket(orivioCacheEntry name: String) -> StorageBucket {
        if name.hasPrefix("collections") || name.hasPrefix("avatar-catalog") { return .kept }
        return .imagesAndData
    }

    /// An entry of the app's tmp directory; nil when it isn't Glass's or the engine's.
    public static func bucket(tmpEntry name: String) -> StorageBucket? {
        if engineTempFolders.contains(name) || name == "aether-fel-history" { return .engineTemp }
        for prefix in ["dv-remux-", "CFNetworkDownload_", "orivio-"] where name.hasPrefix(prefix) { return .engineTemp }
        return nil
    }

    /// Only finished hybrid-cache files may go; `current.bin` belongs to a live session.
    public static func clearableHybridCacheFile(_ name: String) -> Bool {
        name.hasPrefix("expired-")
    }

    /// "412 MB" / "1.2 GB", decimal units like tvOS's own storage screen.
    public static func format(bytes: Int64) -> String {
        let mb = Double(max(0, bytes)) / 1_000_000
        if mb >= 1000 { return String(format: "%.1f GB", mb / 1000) }
        if mb >= 10 { return "\(Int(mb.rounded())) MB" }
        return String(format: "%.1f MB", mb)
    }
}

/// One measurement of Glass's storage, by bucket.
public struct StorageUsage: Equatable, Sendable {
    public private(set) var bytes: [StorageBucket: Int64] = [:]

    public init() {}

    public mutating func add(_ value: Int64, to bucket: StorageBucket) {
        bytes[bucket, default: 0] += max(0, value)
    }

    public subscript(bucket: StorageBucket) -> Int64 { bytes[bucket] ?? 0 }

    public var total: Int64 { bytes.values.reduce(0, +) }
    /// What "Clear cache" can give back.
    public var clearable: Int64 { StorageBucket.allCases.filter(\.clearable).reduce(0) { $0 + self[$1] } }

    /// "Images and data 180 MB · Engine temp 0.0 MB · Diagnostics 4.2 MB"
    public var breakdown: String {
        [StorageBucket.imagesAndData, .engineTemp, .diagnostics]
            .map { "\($0.label) \(StoragePolicy.format(bytes: self[$0]))" }
            .joined(separator: " · ")
    }

    /// Byte counts per bucket, no paths.
    public var diagnosticLine: String {
        "total=\(total) " + StorageBucket.allCases.map { "\($0.rawValue)=\(self[$0])" }.joined(separator: " ")
    }
}
