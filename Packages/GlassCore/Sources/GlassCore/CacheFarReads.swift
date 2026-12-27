import Foundation

/// Small reads that landed beyond the end of the cache file, held in memory.
///
/// Opening a film reads its index from the END of the file: 512 KB, then
/// another 2 to 3 MB. Written to disk at that offset, a few hundred KB make
/// the filesystem extend the cache file across the whole film first, on the
/// queue that serves the player. These stay out of the file's coverage, so
/// the download still fetches the same bytes to disk when it gets there.
public struct FarReadMemory: Sendable {
    /// Several films' worth of index; a read that doesn't fit goes to disk.
    public static let capBytes = 16 * 1_048_576

    private struct Block: Sendable {
        var start: Int64
        var data: Data
        var end: Int64 { start + Int64(data.count) }
    }
    private var blocks: [Block] = []

    public init() {}

    public var bytes: Int { blocks.reduce(0) { $0 + $1.data.count } }

    /// Whether writing at `start` would leave a gap after the file's end.
    public static func belongs(start: Int64, fileEnd: Int64) -> Bool { start > fileEnd }

    /// False, with nothing changed, when it doesn't fit.
    public mutating func hold(_ data: Data, at start: Int64) -> Bool {
        guard !data.isEmpty else { return false }
        let new = Block(start: start, data: data)
        if blocks.contains(where: { $0.start <= new.start && new.end <= $0.end }) { return true }
        // The second index read usually contains the first.
        let kept = blocks.filter { !(new.start <= $0.start && $0.end <= new.end) }
        guard kept.reduce(data.count, { $0 + $1.data.count }) <= Self.capBytes else { return false }
        blocks = kept + [new]
        return true
    }

    /// How far these bytes run on from `offset`; `offset` itself when none do.
    public func end(from offset: Int64) -> Int64 {
        blocks.filter { $0.start <= offset && offset < $0.end }.map(\.end).max() ?? offset
    }

    /// Up to `count` bytes at `offset`, or nil when none are held.
    public func read(at offset: Int64, upTo count: Int) -> Data? {
        guard count > 0,
              let block = blocks.filter({ $0.start <= offset && offset < $0.end }).max(by: { $0.end < $1.end })
        else { return nil }
        let from = block.data.startIndex + Int(offset - block.start)
        return block.data.subdata(in: from..<min(from + count, block.data.endIndex))
    }

    public mutating func removeAll() { blocks = [] }
}
