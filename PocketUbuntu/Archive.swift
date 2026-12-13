import Foundation
import Compression

enum Archive {
    static func inflate(_ data: Data, expectedSize: Int = 0) -> Data? {
        if data.isEmpty { return Data() }
        var capacity = max(expectedSize, data.count * 4, 65536)
        for _ in 0..<8 {
            var destination = [UInt8](repeating: 0, count: capacity)
            let written = data.withUnsafeBytes { source -> Int in
                guard let base = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(&destination, capacity, base, data.count, nil, COMPRESSION_ZLIB)
            }
            if written > 0 && written < capacity {
                return Data(destination.prefix(written))
            }
            if written == 0 && capacity > data.count * 64 {
                return nil
            }
            capacity *= 4
            if capacity > 512 * 1024 * 1024 { return nil }
        }
        return nil
    }

    static func gunzip(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.count > 18, bytes[0] == 0x1f, bytes[1] == 0x8b, bytes[2] == 8 else { return nil }
        let flags = bytes[3]
        var offset = 10
        if flags & 0x04 != 0 {
            guard offset + 2 <= bytes.count else { return nil }
            let extraLength = Int(bytes[offset]) + Int(bytes[offset + 1]) * 256
            offset += 2 + extraLength
        }
        if flags & 0x08 != 0 {
            while offset < bytes.count && bytes[offset] != 0 { offset += 1 }
            offset += 1
        }
        if flags & 0x10 != 0 {
            while offset < bytes.count && bytes[offset] != 0 { offset += 1 }
            offset += 1
        }
        if flags & 0x02 != 0 { offset += 2 }
        guard offset < bytes.count - 8 else { return nil }
        let isize = Int(bytes[bytes.count - 4]) + Int(bytes[bytes.count - 3]) * 256 + Int(bytes[bytes.count - 2]) * 65536 + Int(bytes[bytes.count - 1]) * 16777216
        return inflate(Data(bytes[offset..<(bytes.count - 8)]), expectedSize: isize)
    }

    private static func safeJoin(_ base: URL, _ entry: String) -> URL? {
        let parts = entry.split(separator: "/").map(String.init).filter { $0 != "." && !$0.isEmpty }
        if parts.contains("..") { return nil }
        var url = base
        for part in parts { url.appendPathComponent(part) }
        return url
    }

    @discardableResult
    static func extractTar(_ data: Data, to base: URL) -> [String] {
        let fm = FileManager.default
        try? fm.createDirectory(at: base, withIntermediateDirectories: true)
        var names: [String] = []
        var offset = 0
        var longName: String?
        while offset + 512 <= data.count {
            let header = data.subdata(in: offset..<(offset + 512))
            if header.allSatisfy({ $0 == 0 }) { break }
            func field(_ start: Int, _ length: Int) -> String {
                let slice = header.subdata(in: start..<(start + length))
                let text = String(data: slice, encoding: .utf8) ?? ""
                return text.trimmingCharacters(in: CharacterSet(charactersIn: "\0 "))
            }
            var name = field(0, 100)
            let prefix = field(345, 155)
            if !prefix.isEmpty { name = prefix + "/" + name }
            if let long = longName { name = long; longName = nil }
            let sizeText = field(124, 12)
            let size = Int(sizeText, radix: 8) ?? 0
            let type = header[156]
            let bodyStart = offset + 512
            let bodyEnd = min(bodyStart + size, data.count)
            let body = bodyStart <= bodyEnd ? data.subdata(in: bodyStart..<bodyEnd) : Data()
            if type == UInt8(ascii: "L") {
                longName = String(data: body, encoding: .utf8)?.trimmingCharacters(in: CharacterSet(charactersIn: "\0\n"))
            } else if type == UInt8(ascii: "x") || type == UInt8(ascii: "g") {
                if let text = String(data: body, encoding: .utf8) {
                    for line in text.split(separator: "\n") where line.contains(" path=") {
                        longName = String(line.split(separator: "=", maxSplits: 1).last ?? "")
                    }
                }
            } else if !name.isEmpty, let target = safeJoin(base, name) {
                if type == UInt8(ascii: "5") || name.hasSuffix("/") {
                    try? fm.createDirectory(at: target, withIntermediateDirectories: true)
                } else if type == UInt8(ascii: "0") || type == 0 {
                    try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? body.write(to: target)
                    names.append(name)
                }
            }
            offset = bodyStart + ((size + 511) / 512) * 512
        }
        return names
    }

    @discardableResult
    static func extractTarGz(_ data: Data, to base: URL) -> [String] {
        guard let tar = gunzip(data) else { return [] }
        return extractTar(tar, to: base)
    }

    @discardableResult
    static func extractZip(_ data: Data, to base: URL) -> [String] {
        let fm = FileManager.default
        try? fm.createDirectory(at: base, withIntermediateDirectories: true)
        let bytes = [UInt8](data)
        func u16(_ offset: Int) -> Int {
            guard offset + 2 <= bytes.count else { return 0 }
            return Int(bytes[offset]) + Int(bytes[offset + 1]) * 256
        }
        func u32(_ offset: Int) -> Int {
            guard offset + 4 <= bytes.count else { return 0 }
            return Int(bytes[offset]) + Int(bytes[offset + 1]) * 256 + Int(bytes[offset + 2]) * 65536 + Int(bytes[offset + 3]) * 16777216
        }
        var names: [String] = []
        var offset = 0
        while offset + 30 <= bytes.count {
            guard u32(offset) == 0x04034b50 else { break }
            let method = u16(offset + 8)
            let compressedSize = u32(offset + 18)
            let nameLength = u16(offset + 26)
            let extraLength = u16(offset + 28)
            let nameStart = offset + 30
            guard nameStart + nameLength <= bytes.count else { break }
            let name = String(bytes: bytes[nameStart..<(nameStart + nameLength)], encoding: .utf8) ?? ""
            let bodyStart = nameStart + nameLength + extraLength
            let bodyEnd = min(bodyStart + compressedSize, bytes.count)
            if !name.isEmpty, let target = safeJoin(base, name) {
                if name.hasSuffix("/") {
                    try? fm.createDirectory(at: target, withIntermediateDirectories: true)
                } else {
                    let raw = Data(bytes[bodyStart..<bodyEnd])
                    let body: Data?
                    if method == 0 {
                        body = raw
                    } else if method == 8 {
                        body = inflate(raw)
                    } else {
                        body = nil
                    }
                    if let body = body {
                        try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try? body.write(to: target)
                        names.append(name)
                    }
                }
            }
            if compressedSize == 0 && nameLength == 0 { break }
            offset = bodyStart + compressedSize
        }
        return names
    }

    static func listZip(_ data: Data) -> [String] {
        let bytes = [UInt8](data)
        func u16(_ offset: Int) -> Int {
            guard offset + 2 <= bytes.count else { return 0 }
            return Int(bytes[offset]) + Int(bytes[offset + 1]) * 256
        }
        func u32(_ offset: Int) -> Int {
            guard offset + 4 <= bytes.count else { return 0 }
            return Int(bytes[offset]) + Int(bytes[offset + 1]) * 256 + Int(bytes[offset + 2]) * 65536 + Int(bytes[offset + 3]) * 16777216
        }
        var names: [String] = []
        var offset = 0
        while offset + 30 <= bytes.count && u32(offset) == 0x04034b50 {
            let compressedSize = u32(offset + 18)
            let nameLength = u16(offset + 26)
            let extraLength = u16(offset + 28)
            let nameStart = offset + 30
            guard nameStart + nameLength <= bytes.count else { break }
            if let name = String(bytes: bytes[nameStart..<(nameStart + nameLength)], encoding: .utf8) {
                names.append(name)
            }
            offset = nameStart + nameLength + extraLength + compressedSize
        }
        return names
    }
}
