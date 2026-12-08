import Foundation
import Network

// One sender, with a bounded reordering window ahead of Playback's local audio clock.
final class Stream {
    let audio: Datagram
    let control: Datagram
    let timing: Datagram
    private let clock: DispatchSourceTimer
    private let decoder: ClassicAudio
    private var expected: UInt16?
    private var requested: UInt16?
    private var packets = [UInt16: Data]()
    private var staging = Data()
    private var playing = false
    private var failures = 0
    var onPCM: (Data) -> Void = { _ in }

    init(local: NWEndpoint, remote: NWEndpoint, transport: String, decoder: ClassicAudio,
         queue: DispatchQueue) throws {
        let fields = transport.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        func port(_ key: String) throws -> UInt16 {
            guard let pair = fields.first(where: { $0.hasPrefix(key + "=") }),
                  let number = UInt16(pair.dropFirst(key.count + 1)), number >= 1024 else {
                throw ReceiverError.transport
            }
            return number
        }
        guard fields.first == "RTP/AVP/UDP" else { throw ReceiverError.unsupported }
        self.decoder = decoder
        audio = try Datagram(local: local, remote: remote, destinationPort: 0, queue: queue)
        control = try Datagram(local: local, remote: remote, destinationPort: port("control_port"), queue: queue)
        timing = try Datagram(local: local, remote: remote, destinationPort: port("timing_port"), queue: queue)
        clock = DispatchSource.makeTimerSource(queue: queue)
        audio.handle = { [weak self] in self?.receive($0) }
        control.handle = { [weak self] data in
            // Resent RTP packets have an extra four-byte control header.
            if data.count > 16, data[1] & 0x7f == 0x56 { self?.receive(Data(data.dropFirst(4))) }
        }
        clock.setEventHandler { [weak self] in
            var message = [UInt8](repeating: 0, count: 32)
            message[0] = 0x80
            message[1] = 0xd2
            message[3] = 7
            let now = Date().timeIntervalSince1970
            var seconds = (UInt32(truncatingIfNeeded: Int(now)) &+ 2_208_988_800).bigEndian
            var fraction = UInt32((now - floor(now)) * 4294967296).bigEndian
            withUnsafeBytes(of: &seconds) { message.replaceSubrange(24..<28, with: $0) }
            withUnsafeBytes(of: &fraction) { message.replaceSubrange(28..<32, with: $0) }
            self?.timing.send(message)
        }
        clock.schedule(deadline: .now(), repeating: 3)
        clock.resume()
    }

    deinit { clock.cancel() }

    func reset(playing: Bool, next: UInt16? = nil) {
        packets.removeAll()
        staging.removeAll()
        expected = next
        requested = nil
        self.playing = playing
    }

    private func receive(_ data: Data) {
        guard playing, data.count > 12, data[0] == 0x80, data[1] & 0x7f == 96 else { return }
        let seq = UInt16(data[2]) << 8 | UInt16(data[3])
        var first = expected ?? seq
        let distance = Int(Int16(bitPattern: seq &- first))
        guard distance >= 0 else { return }
        if distance > 64 {
            packets.removeAll()
            first = seq
        }
        packets[seq] = Data(data.dropFirst(12))
        if first != seq && requested != first {
            requested = first
            control.send([0x80, 0xd5, 0, 1, UInt8(first >> 8), UInt8(truncatingIfNeeded: first),
                          0, UInt8(seq &- first)])
        }
        while true {
            if let packet = packets.removeValue(forKey: first) {
                if let samples = decoder.decode(packet) {
                    staging.append(samples)
                } else {
                    failures += 1
                    if failures == 1 { print("Direct audio decode failed") }
                    staging.append(Data(count: decoder.frames * 4))
                }
            } else if Int(Int16(bitPattern: seq &- first)) >= 12 {
                staging.append(Data(count: decoder.frames * 4))
            } else {
                break
            }
            first &+= 1
            while staging.count >= 882 * 4 {
                onPCM(Data(staging.prefix(882 * 4)))
                staging.removeFirst(882 * 4)
            }
        }
        expected = first
    }
}
