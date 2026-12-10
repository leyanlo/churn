import CryptoKit
import Foundation
import Network
import Security

struct Track: Decodable, Equatable {
    let title: String?
    let artist: String?
    #if !DIRECT
    // The legacy bridge sends progress-only messages and an empty object to clear the track.
    let elapsed: Double?
    #endif
}

#if !DIRECT
struct Pairing: Decodable {
    let host: String
    let fingerprint: Data
    let token: Data

    static func load() throws -> Pairing {
        let url = Bundle.main.url(forResource: "Bridge", withExtension: "plist")!
        return try PropertyListDecoder().decode(Self.self, from: Data(contentsOf: url))
    }
}

// TCP frames are read exactly, even when a packet spans multiple TLS records.
// Keep network reads and audio scheduling independent of the OpenGL render loop.
// Only the UI callbacks and consumption of due visualizer samples run on main.
final class Bridge {
    var onReady: () -> Void = {}
    var onTrack: (Track) -> Void = { _ in }
    var onArtwork: (Data) -> Void = { _ in }
    var onDisconnect: () -> Void = {}
    private var connection: NWConnection?
    private let queue = DispatchQueue(label: "Churn.audio", qos: .userInitiated)
    private lazy var playback = Playback(queue: queue)
    private var watchdog: DispatchSourceTimer?
    private var heartbeat: DispatchSourceTimer?
    private var session = 0

    // Main-thread entry points. Stop synchronously before releasing the audio session.
    func stop() {
        queue.sync {
            session += 1
            close()
        }
    }

    func render(at target: TimeInterval, feed: (Data) -> Void) -> Bool {
        var due: [Data] = []
        let live = queue.sync { playback.render(at: target) { due.append($0) } }
        due.forEach(feed)
        return live
    }

    private func notify(_ action: @escaping (Bridge) -> Void) {
        // Only a main-thread call to stop() can advance the session.
        DispatchQueue.main.async { [weak self, session] in
            guard let self, self.session == session else { return }
            action(self)
        }
    }

    func start() throws {
        let pairing = try Pairing.load()
        stop()
        queue.async { self.connect(pairing) }
    }

    private func connect(_ pairing: Pairing) {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
            let trust = sec_trust_copy_ref(trust).takeRetainedValue()
            guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
                  let leaf = chain.first else { complete(false); return }
            let digest = SHA256.hash(data: SecCertificateCopyData(leaf) as Data)
            complete(Data(digest) == pairing.fingerprint)
        }, .global())
        let client = NWConnection(host: NWEndpoint.Host(pairing.host), port: 15682,
                                  using: NWParameters(tls: tls, tcp: NWProtocolTCP.Options()))
        connection = client
        client.stateUpdateHandler = { [weak self, weak client] state in
            guard let self, let client, self.connection === client else { return }
            switch state {
            case .ready:
                client.send(content: pairing.token, completion: .contentProcessed { [weak self, weak client] error in
                    guard let self, let client, self.connection === client else { return }
                    if error != nil { self.fail(); return }
                    self.read(4) { header in
                        guard header == Data("CHN4".utf8) else { self.fail(); return }
                        self.startHeartbeat()
                        self.notify { $0.onReady() }
                        self.next()
                    }
                })
            case .failed, .cancelled: self.fail()
            default: break
            }
        }
        client.start(queue: queue)
        armWatchdog()
    }

    private func startHeartbeat() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 3, repeating: 3)
        timer.setEventHandler { [weak connection] in
            connection?.send(content: Data([0]), completion: .idempotent)
        }
        heartbeat = timer
        timer.resume()
    }

    private func close() {
        heartbeat?.cancel()
        heartbeat = nil
        watchdog?.cancel()
        watchdog = nil
        connection?.cancel()
        connection = nil
        playback.stop()
    }

    private func fail() {
        close()
        notify { $0.onDisconnect() }
    }

    private func armWatchdog() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 8)
        timer.setEventHandler { [weak self, weak connection] in
            guard let self, let connection, self.connection === connection else { return }
            self.fail()
        }
        watchdog = timer
        timer.resume()
    }

    private func next() {
        read(1) { [self] tag in
            switch tag.first {
            case 0: next()
            case 1:
                read(882 * 4) { [self] block in
                    do { try playback.enqueue(block) } catch { fail(); return }
                    next()
                }
            case 2:
                read(2) { [self] length in
                    let count = length.reduce(0) { ($0 << 8) | Int($1) }
                    guard (2...8192).contains(count) else { fail(); return }
                    read(count) { [self] payload in
                        guard let track = try? JSONDecoder().decode(Track.self, from: payload) else {
                            fail(); return
                        }
                        if track.title != nil || track.artist != nil || track.elapsed == nil {
                            notify { $0.onTrack(track) }
                        }
                        next()
                    }
                }
            case 3:
                read(4) { [self] length in
                    let count = length.reduce(0) { ($0 << 8) | Int($1) }
                    guard count <= 2 * 1024 * 1024 else { fail(); return }
                    if count == 0 { notify { $0.onArtwork(Data()) }; next(); return }
                    read(count) { [self] image in
                        notify { $0.onArtwork(image) }
                        next()
                    }
                }
            default: fail()
            }
        }
    }

    private func read(_ count: Int, then consume: @escaping (Data) -> Void) {
        guard let client = connection else { return }
        client.receive(minimumIncompleteLength: count, maximumLength: count) { [weak self, weak client] data, _, _, error in
            guard let self, let client, self.connection === client else { return }
            guard error == nil, let data, data.count == count else { self.fail(); return }
            self.watchdog?.schedule(deadline: .now() + 8)
            consume(data)
        }
    }
}
#endif
