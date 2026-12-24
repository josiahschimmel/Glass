import Foundation

/// What the rear-speaker test sends between Glass (the server) and the laptop
/// (tools/rear-speaker-test, `wire.h`). Little-endian. Every message is
/// "GRST", version, type, two zero bytes, body length (UInt32), then the body.
/// No titles, addresses or links are ever part of a message.
public enum RearSpeakerWire {
    public static let version: UInt8 = 1
    public static let headerSize = 12
    /// The laptop only ever sends a hello and pings.
    public static let maxClientBody = 64
    /// Tried in this order by Glass and by the laptop.
    public static let ports: [UInt16] = [8777, 8778, 8779]

    public enum MessageType: UInt8, Sendable {
        case hello = 1, welcome, ping, pong, audio, timeline, event
    }

    /// The laptop opens two connections: one for sound and events, one that
    /// carries nothing but clock pings, so queued audio can't delay them.
    public enum Role: UInt8, Sendable { case stream = 0, clock = 1 }

    public enum Welcome: UInt8, Sendable { case accepted = 0, wrongCode = 1, tryLater = 2 }

    public enum EventKind: UInt8, Sendable {
        case filmOpened = 1, played, paused, seekStarted, seekLanded, rateChanged, stopped
        /// value: 512 or 714 while a TrueHD Atmos bed plays, 0 otherwise.
        case audioStatus
        case bufferingStarted, bufferingEnded
        /// value: audio messages dropped because the network was behind.
        case audioDropped
        /// value: film segments left out because their exact time isn't known.
        case audioUntimed
        /// The film's sound came without channel labels or surrounds, so no rears.
        case audioUnlabelled
    }

    public static func welcome(_ result: Welcome) -> Data {
        message(.welcome) { $0.append(result.rawValue) }
    }

    /// Clock reply: the laptop's stamp back, and the host clock at receive and at send.
    public static func pong(sequence: UInt32, clientNanos: UInt64, received: UInt64, sent: UInt64) -> Data {
        message(.pong) {
            put(sequence, into: &$0)
            put(clientNanos, into: &$0)
            put(received, into: &$0)
            put(sent, into: &$0)
        }
    }

    /// Rear left, rear right and the front reference as interleaved 16-bit.
    /// `sourceTime` is the source second of the first frame. `item` is the playback
    /// generation: it only ever goes up, once per film and once per audio track,
    /// and the laptop throws away anything from an older one.
    public static func audio(item: UInt32, sourceTime: Double, discontinuity: Bool, channels: Int, samples: [Int16]) -> Data {
        let width = max(1, channels)
        return message(.audio, reserving: 20 + samples.count * 2) {
            put(item, into: &$0)
            put(UInt32(samples.count / width), into: &$0)
            $0.append(UInt8(clamping: width))
            $0.append(discontinuity ? 1 : 0)
            put(UInt16(0), into: &$0)
            put(sourceTime.bitPattern, into: &$0)
            for sample in samples { put(UInt16(bitPattern: sample), into: &$0) }
        }
    }

    /// "At `hostNanos` the player was at `sourceTime`, moving at `rate`."
    /// `axisShift` is the engine's source-minus-item offset there, for the report.
    public static func timeline(item: UInt32, hostNanos: UInt64, sourceTime: Double, rate: Double, axisShift: Double) -> Data {
        message(.timeline) {
            put(item, into: &$0)
            put(hostNanos, into: &$0)
            put(sourceTime.bitPattern, into: &$0)
            put(rate.bitPattern, into: &$0)
            put(axisShift.bitPattern, into: &$0)
        }
    }

    public static func event(_ kind: EventKind, item: UInt32, hostNanos: UInt64, value: Double = 0) -> Data {
        message(.event) {
            put(item, into: &$0)
            $0.append(kind.rawValue)
            $0.append(contentsOf: [0, 0, 0])
            put(hostNanos, into: &$0)
            put(value.bitPattern, into: &$0)
        }
    }

    /// Float samples in [-1, 1] as 16-bit; anything outside is clipped and NaN is silence.
    public static func int16(_ value: Float) -> Int16 {
        guard value.isFinite else { return 0 }
        return Int16(max(-32_767, min(32_767, (value * 32_767).rounded())))
    }

    private static func message(_ type: MessageType, reserving body: Int = 64, _ fill: (inout Data) -> Void) -> Data {
        var payload = Data(capacity: body)
        fill(&payload)
        var out = Data(capacity: headerSize + payload.count)
        out.append(contentsOf: Array("GRST".utf8))
        out.append(version)
        out.append(type.rawValue)
        out.append(contentsOf: [0, 0])
        put(UInt32(payload.count), into: &out)
        out.append(payload)
        return out
    }

    private static func put<T: FixedWidthInteger>(_ value: T, into data: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }
}

/// Cuts the laptop's byte stream into messages. Anything malformed is an
/// error, and the connection is dropped.
public struct RearSpeakerReader: Sendable {
    public enum Message: Equatable, Sendable {
        case hello(role: RearSpeakerWire.Role, code: String)
        case ping(sequence: UInt32, clientNanos: UInt64)
    }

    public struct Malformed: Error, Equatable {
        public init() {}
    }

    private var buffer: [UInt8] = []

    public init() {}

    public mutating func append(_ data: Data) {
        buffer.append(contentsOf: data)
    }

    /// The next whole message, nil until more bytes arrive.
    public mutating func next() throws -> Message? {
        guard buffer.count >= RearSpeakerWire.headerSize else { return nil }
        guard Array(buffer[0..<4]) == Array("GRST".utf8), buffer[4] == RearSpeakerWire.version else { throw Malformed() }
        let length = Int(integer(at: 8, as: UInt32.self))
        guard length <= RearSpeakerWire.maxClientBody else { throw Malformed() }
        let end = RearSpeakerWire.headerSize + length
        guard buffer.count >= end else { return nil }
        defer { buffer.removeFirst(end) }
        let body = RearSpeakerWire.headerSize
        switch RearSpeakerWire.MessageType(rawValue: buffer[5]) {
        case .hello:
            guard length == 7, let role = RearSpeakerWire.Role(rawValue: buffer[body]),
                  let code = String(bytes: buffer[(body + 1)..<end], encoding: .ascii) else { throw Malformed() }
            return .hello(role: role, code: code)
        case .ping:
            guard length == 12 else { throw Malformed() }
            return .ping(sequence: integer(at: body, as: UInt32.self), clientNanos: integer(at: body + 4, as: UInt64.self))
        default:
            throw Malformed()
        }
    }

    private func integer<T: FixedWidthInteger>(at offset: Int, as type: T.Type) -> T {
        var value: T = 0
        for i in 0..<MemoryLayout<T>.size { value |= T(truncatingIfNeeded: buffer[offset + i]) << (8 * i) }
        return value
    }
}
