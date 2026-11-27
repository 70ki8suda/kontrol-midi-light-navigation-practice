import Foundation

/// Minimal MessagePack value model — enough for NI's msgpack-RPC IPC.
public indirect enum MsgPackValue: Sendable, Equatable, CustomStringConvertible {
    case `nil`
    case bool(Bool)
    case int(Int64)
    case uint(UInt64)
    case double(Double)
    case string(String)
    case binary([UInt8])
    case array([MsgPackValue])
    case map([(MsgPackValue, MsgPackValue)])

    public static func == (lhs: MsgPackValue, rhs: MsgPackValue) -> Bool {
        switch (lhs, rhs) {
        case (.nil, .nil): return true
        case let (.bool(a), .bool(b)): return a == b
        case let (.int(a), .int(b)): return a == b
        case let (.uint(a), .uint(b)): return a == b
        case let (.int(a), .uint(b)), let (.uint(b), .int(a)): return a >= 0 && UInt64(a) == b
        case let (.double(a), .double(b)): return a == b
        case let (.string(a), .string(b)): return a == b
        case let (.binary(a), .binary(b)): return a == b
        case let (.array(a), .array(b)): return a == b
        case let (.map(a), .map(b)):
            return a.count == b.count && zip(a, b).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
        default: return false
        }
    }

    public subscript(index: Int) -> MsgPackValue? {
        guard case .array(let items) = self, items.indices.contains(index) else { return nil }
        return items[index]
    }

    public subscript(key: String) -> MsgPackValue? {
        guard case .map(let pairs) = self else { return nil }
        return pairs.first { $0.0 == .string(key) }?.1
    }

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var intValue: Int? {
        switch self {
        case .int(let v): return Int(exactly: v)
        case .uint(let v): return Int(exactly: v)
        default: return nil
        }
    }

    public var arrayValue: [MsgPackValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    public var description: String {
        switch self {
        case .nil: return "nil"
        case .bool(let b): return "\(b)"
        case .int(let v): return "\(v)"
        case .uint(let v): return "\(v)"
        case .double(let v): return "\(v)"
        case .string(let s): return "\"\(s)\""
        case .binary(let b): return "bin(\(b.count))"
        case .array(let a): return "[" + a.map(\.description).joined(separator: ", ") + "]"
        case .map(let m): return "{" + m.map { "\($0.0): \($0.1)" }.joined(separator: ", ") + "}"
        }
    }
}

public enum MsgPackError: Error, Equatable {
    case truncated
    case unsupportedType(UInt8)
    case tooDeep
}

public enum MsgPack {
    public static func encode(_ value: MsgPackValue) -> [UInt8] {
        var out: [UInt8] = []
        encode(value, into: &out)
        return out
    }

    private static func encode(_ value: MsgPackValue, into out: inout [UInt8]) {
        switch value {
        case .nil: out.append(0xC0)
        case .bool(let b): out.append(b ? 0xC3 : 0xC2)
        case .uint(let v): encodeUInt(v, into: &out)
        case .int(let v):
            if v >= 0 { encodeUInt(UInt64(v), into: &out) }
            else if v >= -32 { out.append(UInt8(bitPattern: Int8(v))) }
            else if v >= Int64(Int8.min) { out += [0xD0, UInt8(bitPattern: Int8(v))] }
            else if v >= Int64(Int16.min) { out.append(0xD1); out += be(UInt64(UInt16(bitPattern: Int16(v))), 2) }
            else if v >= Int64(Int32.min) { out.append(0xD2); out += be(UInt64(UInt32(bitPattern: Int32(v))), 4) }
            else { out.append(0xD3); out += be(UInt64(bitPattern: v), 8) }
        case .double(let d): out.append(0xCB); out += be(d.bitPattern, 8)
        case .string(let s):
            let bytes = Array(s.utf8)
            if bytes.count < 32 { out.append(0xA0 | UInt8(bytes.count)) }
            else if bytes.count <= 0xFF { out += [0xD9, UInt8(bytes.count)] }
            else if bytes.count <= 0xFFFF { out.append(0xDA); out += be(UInt64(bytes.count), 2) }
            else { out.append(0xDB); out += be(UInt64(bytes.count), 4) }
            out += bytes
        case .binary(let bytes):
            if bytes.count <= 0xFF { out += [0xC4, UInt8(bytes.count)] }
            else if bytes.count <= 0xFFFF { out.append(0xC5); out += be(UInt64(bytes.count), 2) }
            else { out.append(0xC6); out += be(UInt64(bytes.count), 4) }
            out += bytes
        case .array(let items):
            if items.count < 16 { out.append(0x90 | UInt8(items.count)) }
            else if items.count <= 0xFFFF { out.append(0xDC); out += be(UInt64(items.count), 2) }
            else { out.append(0xDD); out += be(UInt64(items.count), 4) }
            for item in items { encode(item, into: &out) }
        case .map(let pairs):
            if pairs.count < 16 { out.append(0x80 | UInt8(pairs.count)) }
            else if pairs.count <= 0xFFFF { out.append(0xDE); out += be(UInt64(pairs.count), 2) }
            else { out.append(0xDF); out += be(UInt64(pairs.count), 4) }
            for (k, v) in pairs { encode(k, into: &out); encode(v, into: &out) }
        }
    }

    private static func encodeUInt(_ v: UInt64, into out: inout [UInt8]) {
        if v < 0x80 { out.append(UInt8(v)) }
        else if v <= 0xFF { out += [0xCC, UInt8(v)] }
        else if v <= 0xFFFF { out.append(0xCD); out += be(v, 2) }
        else if v <= 0xFFFF_FFFF { out.append(0xCE); out += be(v, 4) }
        else { out.append(0xCF); out += be(v, 8) }
    }

    private static func be(_ v: UInt64, _ count: Int) -> [UInt8] {
        (0..<count).reversed().map { UInt8(truncatingIfNeeded: v >> (UInt64($0) * 8)) }
    }
}

public struct MsgPackDecoder {
    private let bytes: [UInt8]
    private var offset = 0
    private var depth = 0
    /// Real messages nest a handful of levels; this stops hostile input from exhausting the stack.
    public static let maxDepth = 64

    public init(_ bytes: [UInt8]) { self.bytes = bytes }

    public var isAtEnd: Bool { offset >= bytes.count }

    public mutating func decode() throws -> MsgPackValue {
        let b = try byte()
        switch b {
        case 0x00...0x7F: return .uint(UInt64(b))
        case 0x80...0x8F: return try map(Int(b & 0x0F))
        case 0x90...0x9F: return try array(Int(b & 0x0F))
        case 0xA0...0xBF: return try string(Int(b & 0x1F))
        case 0xC0: return .nil
        case 0xC2: return .bool(false)
        case 0xC3: return .bool(true)
        case 0xC4: return .binary(try take(Int(try uint(1))))
        case 0xC5: return .binary(try take(Int(try uint(2))))
        case 0xC6: return .binary(try take(Int(try uint(4))))
        case 0xCA: return .double(Double(Float(bitPattern: UInt32(try uint(4)))))
        case 0xCB: return .double(Double(bitPattern: try uint(8)))
        case 0xCC: return .uint(try uint(1))
        case 0xCD: return .uint(try uint(2))
        case 0xCE: return .uint(try uint(4))
        case 0xCF: return .uint(try uint(8))
        case 0xD0: return signed(Int64(Int8(bitPattern: UInt8(try uint(1)))))
        case 0xD1: return signed(Int64(Int16(bitPattern: UInt16(try uint(2)))))
        case 0xD2: return signed(Int64(Int32(bitPattern: UInt32(try uint(4)))))
        case 0xD3: return signed(Int64(bitPattern: try uint(8)))
        case 0xD9: return try string(Int(try uint(1)))
        case 0xDA: return try string(Int(try uint(2)))
        case 0xDB: return try string(Int(try uint(4)))
        case 0xDC: return try array(Int(try uint(2)))
        case 0xDD: return try array(Int(try uint(4)))
        case 0xDE: return try map(Int(try uint(2)))
        case 0xDF: return try map(Int(try uint(4)))
        case 0xE0...0xFF: return .int(Int64(Int8(bitPattern: b)))
        default:
            // fixext/ext types are not used by the protocol; skip safely if ever needed.
            throw MsgPackError.unsupportedType(b)
        }
    }

    private func signed(_ v: Int64) -> MsgPackValue { v >= 0 ? .uint(UInt64(v)) : .int(v) }

    private mutating func byte() throws -> UInt8 {
        guard offset < bytes.count else { throw MsgPackError.truncated }
        defer { offset += 1 }
        return bytes[offset]
    }

    private mutating func take(_ n: Int) throws -> [UInt8] {
        guard n >= 0, offset + n <= bytes.count else { throw MsgPackError.truncated }
        defer { offset += n }
        return Array(bytes[offset..<offset + n])
    }

    private mutating func uint(_ n: Int) throws -> UInt64 {
        try take(n).reduce(0) { $0 << 8 | UInt64($1) }
    }

    private mutating func string(_ n: Int) throws -> MsgPackValue {
        .string(String(decoding: try take(n), as: UTF8.self))
    }

    private mutating func array(_ n: Int) throws -> MsgPackValue {
        depth += 1
        defer { depth -= 1 }
        guard depth <= Self.maxDepth else { throw MsgPackError.tooDeep }
        // Each element needs at least one byte; reject impossible counts before allocating.
        guard n <= bytes.count - offset else { throw MsgPackError.truncated }
        var items: [MsgPackValue] = []
        items.reserveCapacity(n)
        for _ in 0..<n { items.append(try decode()) }
        return .array(items)
    }

    private mutating func map(_ n: Int) throws -> MsgPackValue {
        depth += 1
        defer { depth -= 1 }
        guard depth <= Self.maxDepth else { throw MsgPackError.tooDeep }
        guard n * 2 <= bytes.count - offset else { throw MsgPackError.truncated }
        var pairs: [(MsgPackValue, MsgPackValue)] = []
        for _ in 0..<n { pairs.append((try decode(), try decode())) }
        return .map(pairs)
    }
}
