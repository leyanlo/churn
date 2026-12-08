import Foundation

struct Request {
    let method: String
    let sequence: UInt32
    let headers: [String: String]
    let body: Data

    static func next(_ buffer: inout Data) throws -> Request? {
        guard let separator = buffer.range(of: Data([13, 10, 13, 10])) else {
            guard buffer.count <= 16384 else { throw ReceiverError.invalid }
            return nil
        }
        guard separator.lowerBound - buffer.startIndex <= 16384,
              let text = String(data: buffer[..<separator.lowerBound], encoding: .utf8) else {
            throw ReceiverError.invalid
        }
        let lines = text.components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count == 3, first[2] == "RTSP/1.0" else { throw ReceiverError.invalid }
        var headers = [String: String]()
        for line in lines.dropFirst() {
            guard let index = line.firstIndex(of: ":") else { throw ReceiverError.invalid }
            let name = line[..<index].lowercased()
            guard headers[name] == nil else { throw ReceiverError.invalid }
            headers[name] = line[line.index(after: index)...].trimmingCharacters(in: .whitespaces)
        }
        guard let seq = UInt32(headers["cseq"] ?? ""),
              let size = Int(headers["content-length"] ?? "0"), (0...2_097_152).contains(size) else {
            throw ReceiverError.invalid
        }
        let end = separator.upperBound + size
        guard end <= buffer.endIndex else { return nil }
        let body = buffer.subdata(in: separator.upperBound..<end)
        buffer.removeSubrange(buffer.startIndex..<end)
        return Request(method: String(first[0]), sequence: seq, headers: headers, body: body)
    }

    func reply(_ status: String, _ fields: [String], _ text: String) -> Data {
        let head = ["RTSP/1.0 \(status)", "CSeq: \(sequence)", "Server: AirTunes/105.1",
                    "Apple-Jack-Status: connected; type=analog", "Content-Length: \(text.utf8.count)"]
        return Data((head + fields + ["", text]).joined(separator: "\r\n").utf8)
    }
}

extension Track {
    static func metadata(_ bytes: Data) -> Track? {
        var title: String?, artist: String?, length: Double?
        var i = 0
        while i + 8 <= bytes.count {
            let tag = String(decoding: bytes[i..<i+4], as: UTF8.self)
            let n = bytes[i+4..<i+8].reduce(0) { $0 << 8 | Int($1) }
            i += 8
            guard n <= bytes.count - i else { return nil }
            if tag == "mlit" { continue }
            let value = bytes[i..<i+n]
            switch tag {
            case "minm": title = String(decoding: value.prefix(2048), as: UTF8.self)
            case "asar": artist = String(decoding: value.prefix(2048), as: UTF8.self)
            case "astm" where n == 4:
                let ms = value.reduce(0) { $0 << 8 | Int($1) }
                if ms > 0 && ms < 86_400_000 { length = Double(ms) / 1000 }
            default: break
            }
            i += n
        }
        guard title != nil || artist != nil else { return nil }
        return Track(title: title, artist: artist, elapsed: nil, duration: length)
    }

    static func progress(_ value: String) -> Track? {
        let numbers = value.split(separator: "/", omittingEmptySubsequences: false)
        guard numbers.count == 3, let start = UInt32(numbers[0]), let current = UInt32(numbers[1]),
              let end = UInt32(numbers[2]) else { return nil }
        let elapsed = current &- start, length = end &- start
        guard length > 0, length < 86_400 * 44_100, elapsed <= length else { return nil }
        return Track(title: nil, artist: nil, elapsed: Double(elapsed) / 44100, duration: Double(length) / 44100)
    }
}
