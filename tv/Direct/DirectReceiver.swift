import Foundation
import Network

final class DirectReceiver {
    var onReady: () -> Void = {}
    var onTrack: (Track) -> Void = { _ in }
    var onArtwork: (Data) -> Void = { _ in }
    var onDisconnect: () -> Void = { }

    private let queue = DispatchQueue(label: "Churn.direct", qos: .userInitiated)
    private lazy var playback = Playback(queue: queue)
    private var listener: NWListener?
    private var connection: NWConnection?
    private var decoder: ClassicAudio?
    private var stream: Stream?
    private var input = Data()
    private var expiry: DispatchSourceTimer?
    private var generation = 0
    private var volume: Float = -15
    private var lastProgress: (time: TimeInterval, track: Track)?
    private let diagnostics = CommandLine.arguments.contains("--audio-diagnostics")

    func start() throws {
        stop()
        let identity = try ClassicIdentity()
        let parameters = NWParameters.tcp
        #if targetEnvironment(simulator)
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: 15683)
        #endif
        let server = try NWListener(using: parameters)
        #if !targetEnvironment(simulator)
        let id = identity.address.map { String(format: "%02X", $0) }.joined()
        let fields = ["txtvers":"1", "ch":"2", "cn":"0,1", "et":"0,1", "sv":"false",
                      "da":"true", "sr":"44100", "ss":"16", "pw":"false", "vn":"3",
                      "tp":"UDP", "md":"0,1,2", "vs":"105.1", "sm":"false", "ek":"1"]
        server.service = NWListener.Service(name: id + "@Churn Direct", type: "_raop._tcp",
                                            txtRecord: NWTXTRecord(fields))
        server.serviceRegistrationUpdateHandler = { [weak self, weak server] update in
            guard let self, let server, self.listener === server else { return }
            if case .add = update {
                if self.diagnostics { print("Direct advertised"); fflush(stdout) }
                self.notify { $0.onReady() }
            }
        }
        #endif
        server.stateUpdateHandler = { [weak self, weak server] state in
            guard let self, let server, self.listener === server else { return }
            switch state {
            case .ready:
                if self.diagnostics { print("Direct listening on \(server.port?.rawValue ?? 0)") }
                #if targetEnvironment(simulator)
                self.notify { $0.onReady() }
                #endif
            case .failed, .waiting:
                if self.diagnostics { print("Direct listener \(state)"); fflush(stdout) }
                self.notify { $0.onDisconnect() }
            default: break
            }
        }
        server.newConnectionHandler = { [weak self, weak server] peer in
            guard let self, let server, self.listener === server, self.connection == nil else {
                peer.cancel()
                return
            }
            self.connection = peer
            self.volume = -15
            self.playback.setVolume(self.volume)
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.setEventHandler { [weak self, weak peer] in
                guard let self, let peer, self.connection === peer else { return }
                self.endSession()
            }
            timer.schedule(deadline: .now() + 15)
            self.expiry = timer
            timer.resume()
            peer.start(queue: self.queue)
            self.read(peer, identity)
        }
        queue.sync { listener = server; server.start(queue: queue) }
    }

    func stop() {
        queue.sync {
            generation += 1
            listener?.cancel()
            listener = nil
            endSession()
        }
    }

    private func endSession() {
        connection?.cancel()
        connection = nil
        stream = nil
        decoder = nil
        lastProgress = nil
        input.removeAll()
        expiry?.cancel()
        expiry = nil
        playback.stop()
        notify { $0.onTrack(Track(title: nil, artist: nil, elapsed: nil, duration: nil)) }
    }

    func render(at target: TimeInterval, feed: (Data) -> Void) -> Bool {
        var due: [Data] = []
        let live = queue.sync { playback.render(at: target) { due.append($0) } }
        due.forEach(feed)
        return live
    }

    private func notify(_ action: @escaping (DirectReceiver) -> Void) {
        DispatchQueue.main.async { [weak self, generation] in
            guard let self, self.generation == generation else { return }
            action(self)
        }
    }

    private func read(_ peer: NWConnection, _ identity: ClassicIdentity) {
        peer.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self, weak peer] data, _, eof, error in
            guard let self, let peer, self.connection === peer else { return }
            guard let data, !data.isEmpty, error == nil else { self.endSession(); return }
            self.input.append(data)
            do {
                while let request = try Request.next(&self.input) {
                    self.expiry?.schedule(deadline: .now() + (self.stream == nil ? 15 : 90))
                    if self.diagnostics { print("Direct \(request.method.prefix(16))"); fflush(stdout) }
                    let response = try self.handle(request, peer, identity)
                    let close = request.method == "TEARDOWN"
                    peer.send(content: response, completion: .contentProcessed { [weak self, weak peer] error in
                        guard let self, let peer, self.connection === peer else { return }
                        if close || error != nil { self.endSession() }
                    })
                    if close { return }
                }
                if eof { self.endSession() } else { self.read(peer, identity) }
            } catch {
                if self.diagnostics { print("Direct session ended \(error)"); fflush(stdout) }
                self.endSession()
            }
        }
    }

    private func handle(_ request: Request, _ peer: NWConnection, _ identity: ClassicIdentity) throws -> Data {
        guard let local = peer.currentPath?.localEndpoint, let ip = local.ipBytes else { throw ReceiverError.transport }
        var headers = [String]()
        var response = ""
        if let challenge = request.headers["apple-challenge"] {
            headers.append("Apple-Response: " + (try identity.response(to: challenge, localIP: ip)))
        }
        switch request.method {
        case "OPTIONS":
            headers.append("Public: ANNOUNCE, SETUP, RECORD, PAUSE, FLUSH, TEARDOWN, OPTIONS, GET_PARAMETER, SET_PARAMETER")
        case "ANNOUNCE":
            guard request.body.count < 16384, stream == nil else { throw ReceiverError.invalid }
            decoder = try ClassicAudio(sdp: request.body, identity: identity)
        case "SETUP":
            guard let decoder, let transport = request.headers["transport"], stream == nil else {
                throw ReceiverError.invalid
            }
            let session = try Stream(local: local, remote: peer.endpoint, transport: transport,
                                     decoder: decoder, queue: queue)
            session.onPCM = { [weak self] block in
                guard let self else { return }
                self.expiry?.schedule(deadline: .now() + 90)
                do { try self.playback.enqueue(block) } catch { self.endSession() }
            }
            stream = session
            headers.append("Session: 1")
            headers.append("Transport: RTP/AVP/UDP;unicast;mode=record;server_port=\(session.audio.port);control_port=\(session.control.port);timing_port=\(session.timing.port)")
        case "RECORD", "PAUSE", "FLUSH":
            guard let stream else { throw ReceiverError.invalid }
            let next = request.headers["rtp-info"]?.split(separator: ";")
                .first(where: { $0.hasPrefix("seq=") }).flatMap { UInt16($0.dropFirst(4)) }
            playback.stop()
            stream.reset(playing: request.method != "PAUSE", next: next)
            if request.method == "RECORD" { headers.append("Audio-Latency: 14700") }
        case "SET_PARAMETER": parameters(request)
        case "GET_PARAMETER":
            if String(decoding: request.body, as: UTF8.self).hasPrefix("volume") {
                headers.append("Content-Type: text/parameters")
                response = "volume: \(volume)\r\n"
            }
        case "TEARDOWN": headers.append("Connection: close")
        default: return request.reply("501 Not Implemented", headers, "")
        }
        return request.reply("200 OK", headers, response)
    }

    private func parameters(_ request: Request) {
        let body = request.body
        switch request.headers["content-type"]?.lowercased() {
        case "image/jpeg", "image/png", "image/none":
            notify { $0.onArtwork(body) }
        case "application/x-dmap-tagged":
            guard let item = Track.metadata(body) else { return }
            let pending = lastProgress
            lastProgress = nil
            notify { receiver in
                receiver.onTrack(item)
                if let pending, ProcessInfo.processInfo.systemUptime - pending.time < 1,
                   abs((pending.track.duration ?? 0) - (item.duration ?? pending.track.duration ?? 0)) < 1 {
                    receiver.onTrack(pending.track)
                }
            }
        case "text/parameters":
            guard body.count < 16384 else { return }
            for line in String(decoding: body, as: UTF8.self).split(whereSeparator: \.isNewline) {
                let fields = line.split(separator: ":", maxSplits: 1)
                guard fields.count == 2 else { continue }
                let value = fields[1].trimmingCharacters(in: .whitespaces)
                if fields[0] == "volume", let db = Float(value), db.isFinite {
                    volume = min(db, 0)
                    playback.setVolume(volume)
                } else if fields[0] == "progress", let progress = Track.progress(value) {
                    lastProgress = (ProcessInfo.processInfo.systemUptime, progress)
                    notify { $0.onTrack(progress) }
                }
            }
        default: break
        }
    }
}
