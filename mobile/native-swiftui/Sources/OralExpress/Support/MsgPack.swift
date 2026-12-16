//  MsgPack.swift
//  极简 MessagePack 解码器（零依赖），用于加载题库 .msgpack 二进制文件。
//  仅覆盖题库需要的类型：nil / bool / int / uint / float / str / bin / array / map(string key)。

import Foundation

enum MsgPack {

    enum Value {
        case nilValue
        case bool(Bool)
        case int(Int64)
        case uint(UInt64)
        case double(Double)
        case string(String)
        case binary(Data)
        case array([Value])
        case map([String: Value])
    }

    // MARK: - 题库读取

    static func decodeSentencePack(_ data: Data) -> SentencePack? {
        guard let root = try? parse(data), case let .map(map) = root else { return nil }
        guard case let .array(list)? = map["sentences"] else { return nil }

        var sentences: [Sentence] = []
        sentences.reserveCapacity(list.count)
        for element in list {
            guard case let .map(fields) = element,
                  let id = intValue(fields["id"]),
                  let zh = stringValue(fields["zh"]),
                  let en = stringValue(fields["en"]) else { continue }
            sentences.append(Sentence(id: id,
                                      zh: zh,
                                      en: en,
                                      alts: stringArray(fields["alts"]),
                                      len: stringValue(fields["len"]),
                                      grammar: stringValue(fields["grammar"])))
        }
        return SentencePack(version: intValue(map["version"]),
                            total: intValue(map["total"]),
                            sentences: sentences)
    }

    private static func intValue(_ value: Value?) -> Int? {
        switch value {
        case let .int(i)?: return Int(i)
        case let .uint(u)?: return Int(u)
        case let .double(d)?: return Int(d)
        default: return nil
        }
    }

    private static func stringValue(_ value: Value?) -> String? {
        if case let .string(s)? = value { return s }
        return nil
    }

    private static func stringArray(_ value: Value?) -> [String] {
        guard case let .array(list)? = value else { return [] }
        return list.compactMap { if case let .string(s) = $0 { return s } else { return nil } }
    }

    // MARK: - 解析

    private struct Reader {
        let bytes: UnsafeRawBufferPointer
        var offset: Int = 0

        var isAtEnd: Bool { offset >= bytes.count }

        mutating func next() throws -> UInt8 {
            guard offset < bytes.count else { throw ParseError.truncated }
            defer { offset += 1 }
            return bytes[offset]
        }

        mutating func take(_ count: Int) throws -> UnsafeRawBufferPointer {
            guard count >= 0, offset + count <= bytes.count else { throw ParseError.truncated }
            defer { offset += count }
            return UnsafeRawBufferPointer(rebasing: bytes[offset..<(offset + count)])
        }

        mutating func bigEndian<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
            let count = MemoryLayout<T>.size
            let slice = try take(count)
            var value: T = 0
            for i in 0..<count {
                value = (value << 8) | T(slice[i])
            }
            return value
        }
    }

    enum ParseError: Error {
        case truncated
        case unsupported(UInt8)
        case typeMismatch
    }

    private static func parse(_ data: Data) throws -> Value {
        try data.withUnsafeBytes { raw -> Value in
            var reader = Reader(bytes: raw)
            return try parseValue(&reader)
        }
    }

    private static func parseValue(_ reader: inout Reader) throws -> Value {
        let prefix = try reader.next()

        switch prefix {
        case 0x00...0x7f:
            return .int(Int64(prefix))
        case 0xe0...0xff:
            return .int(Int64(Int8(bitPattern: prefix)))
        case 0x80...0x8f:
            return try parseMap(&reader, count: Int(prefix & 0x0f))
        case 0x90...0x9f:
            return try parseArray(&reader, count: Int(prefix & 0x0f))
        case 0xa0...0xbf:
            return try parseString(&reader, count: Int(prefix & 0x1f))
        case 0xc0:
            return .nilValue
        case 0xc2:
            return .bool(false)
        case 0xc3:
            return .bool(true)
        case 0xc4:
            let count = Int(try reader.next())
            return .binary(Data(try reader.take(count)))
        case 0xc5:
            let count = Int(try reader.bigEndian(UInt16.self))
            return .binary(Data(try reader.take(count)))
        case 0xc6:
            let count = Int(try reader.bigEndian(UInt32.self))
            return .binary(Data(try reader.take(count)))
        case 0xca:
            return .double(Double(Float(bitPattern: try reader.bigEndian(UInt32.self))))
        case 0xcb:
            return .double(Double(bitPattern: try reader.bigEndian(UInt64.self)))
        case 0xcc:
            return .uint(UInt64(try reader.next()))
        case 0xcd:
            return .uint(UInt64(try reader.bigEndian(UInt16.self)))
        case 0xce:
            return .uint(UInt64(try reader.bigEndian(UInt32.self)))
        case 0xcf:
            return .uint(try reader.bigEndian(UInt64.self))
        case 0xd0:
            return .int(Int64(Int8(bitPattern: try reader.next())))
        case 0xd1:
            return .int(Int64(Int16(bitPattern: try reader.bigEndian(UInt16.self))))
        case 0xd2:
            return .int(Int64(Int32(bitPattern: try reader.bigEndian(UInt32.self))))
        case 0xd3:
            return .int(Int64(bitPattern: try reader.bigEndian(UInt64.self)))
        case 0xd9:
            return try parseString(&reader, count: Int(try reader.next()))
        case 0xda:
            return try parseString(&reader, count: Int(try reader.bigEndian(UInt16.self)))
        case 0xdb:
            return try parseString(&reader, count: Int(try reader.bigEndian(UInt32.self)))
        case 0xdc:
            return try parseArray(&reader, count: Int(try reader.bigEndian(UInt16.self)))
        case 0xdd:
            return try parseArray(&reader, count: Int(try reader.bigEndian(UInt32.self)))
        case 0xde:
            return try parseMap(&reader, count: Int(try reader.bigEndian(UInt16.self)))
        case 0xdf:
            return try parseMap(&reader, count: Int(try reader.bigEndian(UInt32.self)))
        default:
            throw ParseError.unsupported(prefix)
        }
    }

    private static func parseString(_ reader: inout Reader, count: Int) throws -> Value {
        let slice = try reader.take(count)
        let data = Data(slice)
        guard let text = String(data: data, encoding: .utf8) else { throw ParseError.typeMismatch }
        return .string(text)
    }

    private static func parseArray(_ reader: inout Reader, count: Int) throws -> Value {
        var items: [Value] = []
        items.reserveCapacity(max(0, count))
        for _ in 0..<count {
            items.append(try parseValue(&reader))
        }
        return .array(items)
    }

    private static func parseMap(_ reader: inout Reader, count: Int) throws -> Value {
        var map: [String: Value] = [:]
        map.reserveCapacity(max(0, count))
        for _ in 0..<count {
            let keyValue = try parseValue(&reader)
            guard case let .string(key) = keyValue else { throw ParseError.typeMismatch }
            map[key] = try parseValue(&reader)
        }
        return .map(map)
    }
}
