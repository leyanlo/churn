import AVFoundation
import Security

enum ReceiverError: Error { case invalid, unsupported, transport }

// Classic audio only. Never handle FairPlay content, screen mirroring or AirPlay 2.
struct ClassicIdentity {
    let address: Data
    private let key: SecKey

    init() throws {
        let defaults = UserDefaults.standard
        if let saved = defaults.data(forKey: "receiverID"), saved.count == 6 {
            address = saved
        } else {
            var bytes = (0..<6).map { _ in UInt8.random(in: 0...255) }
            bytes[0] = bytes[0] & 0xfc | 2
            address = Data(bytes)
            defaults.set(address, forKey: "receiverID")
        }
        let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA,
                                         kSecAttrKeyClass: kSecAttrKeyClassPrivate]
        guard let file = Bundle.main.url(forResource: "airport", withExtension: "key"),
              let der = Data(base64Encoded: try String(contentsOf: file, encoding: .ascii)
                .split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("-") }.joined()),
              let rsa = SecKeyCreateWithData(der as CFData, attributes as CFDictionary, nil)
        else { throw ReceiverError.invalid }
        key = rsa
    }

    func response(to challenge: String, localIP: Data) throws -> String {
        guard var payload = Self.decode(challenge), payload.count == 16 else { throw ReceiverError.invalid }
        payload.append(localIP)
        payload.append(address)
        if payload.count < 32 { payload.count = 32 }
        guard let signature = SecKeyCreateSignature(key, .rsaSignatureDigestPKCS1v15Raw,
                                                    payload as CFData, nil) else { throw ReceiverError.invalid }
        return (signature as Data).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    func sessionKey(_ value: String) throws -> Data {
        guard let sealed = Self.decode(value), sealed.count == SecKeyGetBlockSize(key),
              let raw = SecKeyCreateDecryptedData(key, .rsaEncryptionOAEPSHA1, sealed as CFData, nil),
              CFDataGetLength(raw) == 16 else { throw ReceiverError.invalid }
        return raw as Data
    }

    static func decode(_ text: String) -> Data? {
        Data(base64Encoded: text + String(repeating: "=", count: (4 - text.utf8.count % 4) % 4))
    }
}

final class ClassicAudio {
    private let cipher: (key: Data, iv: Data)?
    private let converter: AudioConverterRef?
    let frames: Int

    init(sdp: Data, identity: ClassicIdentity) throws {
        let lines = String(decoding: sdp, as: UTF8.self).split(whereSeparator: \.isNewline)
        func field(_ prefix: String) -> String? {
            lines.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
        }
        if let value = field("a=rsaaeskey:") {
            guard let iv = field("a=aesiv:").flatMap(ClassicIdentity.decode), iv.count == 16 else {
                throw ReceiverError.invalid
            }
            cipher = (try identity.sessionKey(value), iv)
        } else {
            guard field("a=fpaeskey:") == nil, field("a=aesiv:") == nil else { throw ReceiverError.unsupported }
            cipher = nil
        }
        guard let codec = field("a=rtpmap:") else { throw ReceiverError.invalid }
        if codec.hasSuffix(" L16/44100/2") {
            converter = nil
            frames = 352
            return
        }
        guard codec.contains(" AppleLossless"), let fmtp = field("a=fmtp:") else { throw ReceiverError.unsupported }
        let params = try fmtp.split(separator: " ").map { entry -> UInt32 in
            guard let n = UInt32(entry) else { throw ReceiverError.invalid }
            return n
        }
        guard params.count == 12, params[1] == 352, params[2] == 0, params[3] == 16,
              params[7] == 2, params[11] == 44100 else { throw ReceiverError.unsupported }
        frames = Int(params[1])
        var cookie = Data()
        for (i, width) in [4,1,1,1,1,1,1,2,4,4,4].enumerated() {
            var n = params[i+1].bigEndian
            withUnsafeBytes(of: &n) { cookie.append(contentsOf: $0.suffix(width)) }
        }
        guard let decoder = cookie.withUnsafeBytes({ OpenLossless($0.bindMemory(to: UInt8.self).baseAddress!) })
        else { throw ReceiverError.unsupported }
        converter = decoder
    }

    deinit {
        if let converter { AudioConverterDispose(converter) }
    }

    func decode(_ packet: Data) -> Data? {
        guard !packet.isEmpty, packet.count <= 4096 else { return nil }
        var bytes = Data(packet)
        if let (key, iv) = cipher {
            // Classic encrypts complete blocks independently for each RTP packet.
            let n = bytes.count / 16 * 16
            var written = 0
            let status = bytes.withUnsafeMutableBytes { out in
                packet.withUnsafeBytes { input in
                    key.withUnsafeBytes { k in
                        iv.withUnsafeBytes { v in
                            CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), 0, k.baseAddress, 16,
                                    v.baseAddress, input.baseAddress, n, out.baseAddress, n, &written)
                        }
                    }
                }
            }
            guard status == kCCSuccess, written == n else { return nil }
        }
        guard let converter else {
            guard bytes.count % 4 == 0 else { return nil }
            for i in stride(from: 0, to: bytes.count, by: 2) { bytes.swapAt(i, i+1) }
            return bytes
        }
        var pcm = Data(count: frames * 4)
        let decoded = pcm.withUnsafeMutableBytes { output in
            bytes.withUnsafeBytes { input in
                DecodeLossless(converter, input.baseAddress!, UInt32(input.count), output.baseAddress!)
            }
        }
        return decoded ? pcm : nil
    }
}
