import AVFoundation
import CoreMedia
import GlassCore
import GlassPlayback
import Network
import SwiftUI

/// Rear speaker test (experimental, off by default). Sends the rear channels of a
/// TrueHD Atmos film, a reference of the front, and the player's clock to a laptop
/// on the home network (tools/rear-speaker-test), which plays the rears and
/// measures how late the Sonos Arc is.
///
/// Off, nothing here runs: no listener, no tap, no timer. On, it only reads: the
/// tap copies segments the engine already made, and the network side drops audio
/// rather than wait. The settings stay on this Apple TV and are never synced.
@MainActor
final class RearSpeakerTest: ObservableObject {
    static let shared = RearSpeakerTest()

    private static let enabledKey = "rearSpeakerTest.enabled.v1"
    private static let codeKey = "rearSpeakerTest.code.v1"
    private static let layoutKey = "rearSpeakerTest.atmosLayout.v1"

    @Published private(set) var isOn = UserDefaults.standard.bool(forKey: RearSpeakerTest.enabledKey)
    @Published private(set) var address = "Starting…"
    @Published private(set) var code = ""
    @Published private(set) var laptop = "Not connected"

    private var server: RearSpeakerServer?

    /// The bed TrueHD Atmos is rendered into; the next film opened uses it.
    /// Always 5.1.2 while the test is off.
    static var atmosLayout: AtmosLayout {
        AtmosLayout(stored: UserDefaults.standard.string(forKey: layoutKey),
                    testOn: UserDefaults.standard.bool(forKey: enabledKey))
    }

    static func setAtmosLayout(_ layout: AtmosLayout) {
        UserDefaults.standard.set(layout.rawValue, forKey: layoutKey)
        shared.objectWillChange.send()
    }

    func setOn(_ on: Bool) {
        guard on != isOn else { return }
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        isOn = on
        if on {
            UserDefaults.standard.removeObject(forKey: Self.codeKey)
            startIfOn()
        } else {
            // Off means Glass as it was: 7.1.4 goes too, and doesn't come back by itself.
            UserDefaults.standard.removeObject(forKey: Self.layoutKey)
            server?.stop()
            server = nil
            laptop = "Not connected"
        }
    }

    /// Idempotent. Called when Settings shows the switch, when the app comes to
    /// the front and when a film opens.
    func startIfOn() {
        guard isOn else { return }
        if let server {
            server.ensureListening()
            return
        }
        let stored = UserDefaults.standard.string(forKey: Self.codeKey) ?? ""
        let code = RearSpeakerGate.isCode(stored) ? stored : RearSpeakerGate.makeCode()
        UserDefaults.standard.set(code, forKey: Self.codeKey)
        self.code = code
        address = "Starting…"
        let server = RearSpeakerServer(code: code) { [weak self] status in
            Task { @MainActor in self?.show(status) }
        }
        self.server = server
        server.ensureListening()
    }

    private func show(_ status: RearSpeakerServer.Status) {
        guard isOn else { return }
        switch status {
        case .listening(let port):
            guard let ip = PhoneInputServer.lanAddress() else {
                address = "Connect this Apple TV to your network"
                return
            }
            // The laptop tries the usual ports itself.
            address = RearSpeakerWire.ports.contains(port) ? ip : "\(ip):\(port)"
        case .failed: address = "Couldn't start"
        case .laptop(let connected): laptop = connected ? "Connected" : "Not connected"
        }
    }

    /// A sender for one engine adapter; nil while the switch is off, and then the
    /// adapter does exactly what it did before.
    func makeSession(core: AetherEngine, bedLayout: @escaping @MainActor () -> String?) -> RearSpeakerSession? {
        guard isOn else { return nil }
        startIfOn()
        return server.map { RearSpeakerSession(core: core, server: $0, bedLayout: bedLayout) }
    }
}

// MARK: - One film

/// Follows one `AetherPlaybackEngine`: reads the player's clock ten times a
/// second, keeps the tap installed while a laptop listens, and reports events.
@MainActor
final class RearSpeakerSession {
    private weak var core: AetherEngine?
    private let server: RearSpeakerServer
    private let bedLayout: @MainActor () -> String?
    private var item: UInt32 = 0
    private var ticker: Task<Void, Never>?
    private var tap: Task<Void, Never>?
    private var tapNumber = 0
    private var tapListener: UInt64 = 0
    private var tapInstalledAt = -Double.infinity
    private var playing: Bool?
    private var buffering = false
    private var sentStatus: Double?
    private var bed = RearSpeakerBed()
    private var untimedSeen = 0

    init(core: AetherEngine, server: RearSpeakerServer, bedLayout: @escaping @MainActor () -> String?) {
        self.core = core
        self.server = server
        self.bedLayout = bedLayout
    }

    // MARK: What the adapter reports

    func filmOpened() {
        stopTap()
        item = server.nextItem()
        playing = nil
        buffering = false
        sentStatus = nil
        bed = RearSpeakerBed()
        send(.filmOpened)
        guard ticker == nil else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let listening = self.tick()
                try? await Task.sleep(nanoseconds: listening ? 100_000_000 : 500_000_000)
            }
        }
    }

    /// The sound sent so far belongs to another track. A new generation makes the
    /// laptop drop it, whatever is still on its way.
    func audioTrackChanged() {
        guard ticker != nil else { return }
        stopTap()
        item = server.nextItem()
        bed.trackChanged(now: Self.hostSeconds())
        sentStatus = 0
        send(.audioStatus, value: 0)
    }

    func stateChanged(_ state: PlaybackState) {
        switch state {
        case .playing where playing != true:
            playing = true
            send(.played)
            sendClock()
        case .paused where playing != false:
            playing = false
            send(.paused)
            sendClock()
        default: break
        }
    }

    func bufferingChanged(_ now: Bool) {
        guard now != buffering else { return }
        buffering = now
        send(now ? .bufferingStarted : .bufferingEnded)
        sendClock()
    }

    func seekStarted() { send(.seekStarted) }

    func seekLanded() {
        send(.seekLanded)
        sendClock()
    }

    func rateChanged(_ rate: Float) { send(.rateChanged, value: Double(rate)) }

    func stopped() {
        ticker?.cancel()
        ticker = nil
        stopTap()
        send(.stopped)
    }

    // MARK: Clock and sound

    /// Returns whether a laptop is listening.
    private func tick() -> Bool {
        let listener = server.listener
        guard listener != 0 else {
            stopTap()
            sentStatus = nil
            return false
        }
        let now = Self.hostSeconds()
        let status = bed.update(reported: bedLayout(), now: now)?.wireValue ?? 0
        if listener != tapListener || sentStatus != status {
            sentStatus = status
            send(.audioStatus, value: status)
        }
        sendClock()
        if listener != tapListener {
            // A new laptop needs the sound from the playhead on, not from here + 10 s.
            stopTap()
            tapListener = listener
        }
        if status != 0, tap == nil, now - tapInstalledAt > 1 { installTap() }
        if status == 0 { stopTap() }
        reportUntimed()
        return true
    }

    /// Segments the tap left out because their exact time isn't known.
    private func reportUntimed() {
        let count = tap == nil ? 0 : core?.audioTapUntimedSegments ?? 0
        if count > untimedSeen { send(.audioUntimed, value: Double(count - untimedSeen)) }
        untimedSeen = count
    }

    /// The stream ends by itself on an audio-track switch or a reload; `tick`
    /// installs a new one a second later.
    private func installTap() {
        guard let core else { return }
        tapInstalledAt = Self.hostSeconds()
        let stream = core.installAudioTap(channels: .rearsAndFront)
        let server = self.server
        let item = self.item
        tapNumber += 1
        let number = tapNumber
        untimedSeen = 0
        tap = Task.detached(priority: .utility) { [weak self] in
            var told = false
            for await buffer in stream {
                if Task.isCancelled { break }
                if !Self.forward(buffer, item: item, to: server), !told {
                    told = true
                    await self?.unlabelled(number)
                }
            }
            guard !Task.isCancelled else { return }
            await self?.tapEnded(number)
        }
    }

    private func tapEnded(_ number: Int) {
        if number == tapNumber { tap = nil }
    }

    private func unlabelled(_ number: Int) {
        if number == tapNumber, tap != nil { send(.audioUnlabelled) }
    }

    private func stopTap() {
        guard let running = tap else { return }
        running.cancel()
        tap = nil
        core?.removeAudioTap()
    }

    /// False when the sound has no labelled rears: it arrives as the mono downmix.
    private nonisolated static func forward(_ tapped: AudioTapBuffer, item: UInt32, to server: RearSpeakerServer) -> Bool {
        guard tapped.channels == .rearsAndFront else { return false }
        let frames = Int(tapped.buffer.frameLength)
        guard frames > 0, let planes = tapped.buffer.floatChannelData else { return true }
        var samples = [Int16](repeating: 0, count: frames * 3)
        for c in 0..<3 {
            let plane = planes[c]
            for i in 0..<frames { samples[i * 3 + c] = RearSpeakerWire.int16(plane[i]) }
        }
        server.sendAudio(RearSpeakerWire.audio(item: item, sourceTime: tapped.sourceTime,
                                               discontinuity: tapped.discontinuity, channels: 3, samples: samples))
        return true
    }

    /// Where the player is at a known instant. The item's timebase is what AVPlayer
    /// schedules sound by; the engine's axis map turns it into the source time the
    /// tapped sound is stamped with, including where AVPlayer placed the segment.
    private func sendClock() {
        guard server.listener != 0, let core, let timebase = core.currentAVPlayerItem?.timebase else { return }
        for _ in 0..<3 {
            let before = Self.hostSeconds()
            let itemTime = CMTimebaseGetTime(timebase).seconds
            let after = Self.hostSeconds()
            guard let host = RearSpeakerClockSample.host(before: before, after: after) else { continue }
            guard itemTime.isFinite,
                  let shift = core.presentationAxisMap.shiftSeconds(atItemSeconds: itemTime) else { return }
            server.send(RearSpeakerWire.timeline(item: item, hostNanos: RearSpeakerClockSample.nanos(host),
                                                 sourceTime: itemTime + shift,
                                                 rate: CMTimebaseGetEffectiveRate(timebase), axisShift: shift))
            return
        }
    }

    private func send(_ kind: RearSpeakerWire.EventKind, value: Double = 0) {
        server.send(RearSpeakerWire.event(kind, item: item,
                                          hostNanos: RearSpeakerClockSample.nanos(Self.hostSeconds()), value: value))
    }

    nonisolated static func hostSeconds() -> Double {
        CMClockGetTime(CMClockGetHostTimeClock()).seconds
    }
}

// MARK: - Network

/// One laptop at a time: a stream connection (sound, clock readings, events) and
/// clock connections (pings). All state lives on `queue`; the few values other
/// threads read are behind `lock`.
final class RearSpeakerServer: @unchecked Sendable {
    enum Status: Sendable {
        case listening(port: UInt16)
        case failed
        case laptop(connected: Bool)
    }

    private final class Client {
        let connection: NWConnection
        var reader = RearSpeakerReader()
        var role: RearSpeakerWire.Role?
        init(_ connection: NWConnection) { self.connection = connection }
    }

    private static let maxClients = 6
    private static let allPorts = RearSpeakerWire.ports + [0]

    private let queue = DispatchQueue(label: "glass.rear-speaker-test", qos: .userInteractive)
    private let onStatus: @Sendable (Status) -> Void
    private var gate: RearSpeakerGate
    private var tcp: NWListener?
    private var wasReady = false
    private var stopped = false
    private var clients: [ObjectIdentifier: Client] = [:]
    private var stream: Client?

    private let lock = NSLock()
    private var budget = RearSpeakerBudget()
    private var listenerID: UInt64 = 0
    private var lastListenerID: UInt64 = 0
    private var lastItem: UInt32 = 0

    init(code: String, onStatus: @escaping @Sendable (Status) -> Void) {
        gate = RearSpeakerGate(code: code)
        self.onStatus = onStatus
    }

    /// The connected laptop's number, 0 for none. A new connection gets a new one.
    var listener: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return listenerID
    }

    func nextItem() -> UInt32 {
        lock.lock()
        defer { lock.unlock() }
        lastItem &+= 1
        return lastItem
    }

    // MARK: Listening

    /// Also the way back after the system closed the listener in the background.
    func ensureListening() {
        queue.async { [self] in
            guard !stopped else { return }
            switch tcp?.state {
            case .setup: return
            case .ready:
                // Told again: the network can have come up, or changed, since.
                if let port = tcp?.port?.rawValue { onStatus(.listening(port: port)) }
                return
            default: break
            }
            tcp?.cancel()
            tcp = nil
            listen(on: Self.allPorts)
        }
    }

    func stop() {
        queue.async { [self] in
            stopped = true
            tcp?.cancel()
            tcp = nil
            for client in clients.values { client.connection.cancel() }
            clients.removeAll()
            detachStream()
        }
    }

    /// A busy port only shows up as `.failed` after the start, so the next one is
    /// tried from there (as in `PhoneInputServer`).
    private func listen(on ports: [UInt16]) {
        guard !stopped, let port = ports.first else {
            onStatus(.failed)
            return
        }
        let rest = Array(ports.dropFirst())
        wasReady = false
        let options = NWProtocolTCP.Options()
        options.noDelay = true
        options.enableKeepalive = true
        options.keepaliveIdle = 5
        options.keepaliveInterval = 5
        options.keepaliveCount = 3
        let parameters = NWParameters(tls: nil, tcp: options)
        parameters.allowLocalEndpointReuse = true
        guard let made = try? NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port) ?? .any) else {
            listen(on: rest)
            return
        }
        made.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        made.stateUpdateHandler = { [weak self, weak made] state in
            guard let self, let made, self.tcp === made else { return }
            switch state {
            case .ready:
                self.wasReady = true
                if let port = made.port?.rawValue { self.onStatus(.listening(port: port)) }
            case .failed:
                made.cancel()
                self.tcp = nil
                // Busy port: the next one. Closed by the system later: start over.
                self.listen(on: self.wasReady ? Self.allPorts : rest)
            case .cancelled:
                self.tcp = nil
            default: break
            }
        }
        tcp = made
        made.start(queue: queue)
    }

    // MARK: Connections (on `queue`)

    private func accept(_ connection: NWConnection) {
        guard !stopped, clients.count < Self.maxClients else {
            connection.cancel()
            return
        }
        let client = Client(connection)
        let id = ObjectIdentifier(client)
        clients[id] = client
        connection.stateUpdateHandler = { [weak self, weak client] state in
            guard let self, let client else { return }
            switch state {
            case .failed, .cancelled: self.drop(client)
            default: break
            }
        }
        connection.start(queue: queue)
        receive(client)
        queue.asyncAfter(deadline: .now() + 5) { [weak self, weak client] in
            guard let self, let client, client.role == nil else { return }
            self.drop(client)
        }
    }

    private func drop(_ client: Client) {
        guard clients.removeValue(forKey: ObjectIdentifier(client)) != nil else { return }
        client.connection.cancel()
        if stream === client { detachStream() }
    }

    private func detachStream() {
        stream = nil
        lock.lock()
        listenerID = 0
        budget.reset()
        lock.unlock()
        onStatus(.laptop(connected: false))
    }

    private func receive(_ client: Client) {
        client.connection.receive(minimumIncompleteLength: 1, maximumLength: 4_096) { [weak self, weak client] data, _, done, error in
            // First, so a ping's stamp doesn't include the parsing.
            let arrived = RearSpeakerSession.hostSeconds()
            guard let self, let client else { return }
            if let data, !data.isEmpty {
                client.reader.append(data)
                do {
                    while let message = try client.reader.next() {
                        guard self.handle(message, from: client, arrived: arrived) else { return }
                    }
                } catch {
                    self.drop(client)
                    return
                }
            }
            if done || error != nil {
                self.drop(client)
            } else {
                self.receive(client)
            }
        }
    }

    /// False once the connection is finished.
    private func handle(_ message: RearSpeakerReader.Message, from client: Client, arrived: Double) -> Bool {
        switch message {
        case .hello(let role, let code):
            guard client.role == nil else {
                drop(client)
                return false
            }
            let answer = gate.check(code, now: arrived)
            guard answer == .accepted else {
                client.connection.send(content: RearSpeakerWire.welcome(answer), completion: .contentProcessed { [weak self, weak client] _ in
                    guard let self, let client else { return }
                    self.drop(client)
                })
                return false
            }
            client.role = role
            client.connection.send(content: RearSpeakerWire.welcome(answer), completion: .contentProcessed { _ in })
            if role == .stream { attach(client) }
            return true
        case .ping(let sequence, let clientNanos):
            guard client.role == .clock else {
                drop(client)
                return false
            }
            let reply = RearSpeakerWire.pong(sequence: sequence, clientNanos: clientNanos,
                                             received: RearSpeakerClockSample.nanos(arrived),
                                             sent: RearSpeakerClockSample.nanos(RearSpeakerSession.hostSeconds()))
            client.connection.send(content: reply, completion: .contentProcessed { _ in })
            return true
        }
    }

    /// The newest laptop wins; the one before it is dropped.
    private func attach(_ client: Client) {
        if let old = stream { drop(old) }
        // The laptop opens its stream first, so any clock connection here belongs
        // to one that vanished without a goodbye.
        for stale in Array(clients.values) where stale.role == .clock { drop(stale) }
        stream = client
        lock.lock()
        lastListenerID += 1
        listenerID = lastListenerID
        budget.reset()
        lock.unlock()
        onStatus(.laptop(connected: true))
    }

    // MARK: Sending (any thread)

    /// Clock readings and events: small, and never dropped for the budget.
    func send(_ message: Data) {
        guard listener != 0 else { return }
        queue.async { [self] in
            stream?.connection.send(content: message, completion: .contentProcessed { _ in })
        }
    }

    /// Sound: dropped when the network is behind.
    func sendAudio(_ message: Data) {
        lock.lock()
        let target = listenerID
        let fits = target != 0 && budget.take(message.count)
        lock.unlock()
        guard fits else { return }
        queue.async { [self] in
            guard let stream, listener == target else {
                release(message.count, from: target)
                return
            }
            stream.connection.send(content: message, completion: .contentProcessed { [weak self] _ in
                self?.release(message.count, from: target)
            })
        }
    }

    private func release(_ bytes: Int, from target: UInt64) {
        lock.lock()
        let current = target == listenerID
        if current { budget.give(bytes) }
        let dropped = current ? budget.takeDropped() : 0
        lock.unlock()
        guard dropped > 0 else { return }
        send(RearSpeakerWire.event(.audioDropped, item: 0,
                                   hostNanos: RearSpeakerClockSample.nanos(RearSpeakerSession.hostSeconds()),
                                   value: Double(dropped)))
    }
}
