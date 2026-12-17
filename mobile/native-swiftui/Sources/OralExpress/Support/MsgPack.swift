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

    // MARK: - 按需加载（字节索引）

    /// 建立「句子 id → 该句在文件中的字节区间」索引。
    /// 只做字节扫描、不物化任何句子内容，20k 句索引约 300KB 内存、几十毫秒完成。
    static func buildSentenceIndex(_ data: Data) -> [Int: Range<Int>]? {
        data.withUnsafeBytes { raw -> [Int: Range<Int>]? in
            var reader = Reader(bytes: raw)
            do {
                let prefix = try reader.next()
                guard (0x80...0x8f).contains(prefix) else { return nil }
                let fieldCount = Int(prefix & 0x0f)
                for _ in 0..<fieldCount {
                    let keyValue = try parseValue(&reader)
                    guard case let .string(key) = keyValue else { return nil }
                    if key == "sentences" {
                        return try indexSentenceArray(&reader)
                    }
                    try skipValue(&reader)
                }
            } catch {
                return nil
            }
            return nil
        }
    }

    /// 从索引里取出单句（只在需要时分配对象）。
    static func decodeSentence(_ data: Data, range: Range<Int>) -> Sentence? {
        guard range.lowerBound >= 0, range.upperBound <= data.count, !range.isEmpty else { return nil }
        return data.withUnsafeBytes { raw -> Sentence? in
            let slice = UnsafeRawBufferPointer(rebasing: raw[range])
            var reader = Reader(bytes: slice)
            guard case let .map(fields)? = try? parseValue(&reader),
                  let id = intValue(fields["id"]),
                  let zh = stringValue(fields["zh"]),
                  let en = stringValue(fields["en"]) else { return nil }
            return Sentence(id: id,
                            zh: zh,
                            en: en,
                            alts: stringArray(fields["alts"]),
                            len: stringValue(fields["len"]),
                            grammar: stringValue(fields["grammar"]))
        }
    }

    /// 只取句子的中文原句（按长度分档用）：不物化 en / alts，避免全库解码的内存与耗时。
    static func decodeZh(_ data: Data, range: Range<Int>) -> String? {
        guard range.lowerBound >= 0, range.upperBound <= data.count, !range.isEmpty else { return nil }
        return data.withUnsafeBytes { raw -> String? in
            let slice = UnsafeRawBufferPointer(rebasing: raw[range])
            var reader = Reader(bytes: slice)
            guard let prefix = try? reader.next() else { return nil }
            let count: Int
            switch prefix {
            case 0x80...0x8f: count = Int(prefix & 0x0f)
            case 0xde: count = Int((try? reader.bigEndian(UInt16.self)) ?? 0)
            default: return nil
            }
            for _ in 0..<count {
                guard let keyValue = try? parseValue(&reader),
                      case let .string(key) = keyValue else { return nil }
                if key == "zh" {
                    guard let value = try? parseValue(&reader),
                          case let .string(text) = value else { return nil }
                    return text
                }
                guard (try? skipValue(&reader)) != nil else { return nil }
            }
            return nil
        }
    }

    private static func indexSentenceArray(_ reader: inout Reader) throws -> [Int: Range<Int>] {        let prefix = try reader.next()
        let count: Int
        switch prefix {
        case 0x90...0x9f: count = Int(prefix & 0x0f)
        case 0xdc: count = Int(try reader.bigEndian(UInt16.self))
        case 0xdd: count = Int(try reader.bigEndian(UInt32.self))
        default: throw ParseError.typeMismatch
        }
        var index: [Int: Range<Int>] = [:]
        index.reserveCapacity(count)
        for _ in 0..<count {
            let start = reader.offset
            let mapPrefix = try reader.next()
            guard (0x80...0x8f).contains(mapPrefix) else { throw ParseError.typeMismatch }
            let fields = Int(mapPrefix & 0x0f)
            var id: Int?
            for _ in 0..<fields {
                let keyValue = try parseValue(&reader)
                guard case let .string(key) = keyValue else { throw ParseError.typeMismatch }
                if key == "id" {
                    id = intValue(try parseValue(&reader))
                } else {
                    try skipValue(&reader)
                }
            }
            if let id { index[id] = start..<reader.offset }
        }
        return index
    }

    /// 跳过任意值（不分配对象），供索引扫描使用。
    private static func skipValue(_ reader: inout Reader) throws {
        let prefix = try reader.next()
        switch prefix {
        case 0x00...0x7f, 0xe0...0xff, 0xc0, 0xc2, 0xc3:
            return
        case 0x80...0x8f:
            try skipMap(&reader, count: Int(prefix & 0x0f))
        case 0x90...0x9f:
            try skipArray(&reader, count: Int(prefix & 0x0f))
        case 0xa0...0xbf:
            _ = try reader.take(Int(prefix & 0x1f))
        case 0xc4:
            _ = try reader.take(Int(try reader.next()))
        case 0xc5:
            _ = try reader.take(Int(try reader.bigEndian(UInt16.self)))
        case 0xc6:
            _ = try reader.take(Int(try reader.bigEndian(UInt32.self)))
        case 0xca:
            _ = try reader.take(4)
        case 0xcb:
            _ = try reader.take(8)
        case 0xcc, 0xd0:
            _ = try reader.take(1)
        case 0xcd, 0xd1:
            _ = try reader.take(2)
        case 0xce, 0xd2:
            _ = try reader.take(4)
        case 0xcf, 0xd3:
            _ = try reader.take(8)
        case 0xd9:
            _ = try reader.take(Int(try reader.next()))
        case 0xda:
            _ = try reader.take(Int(try reader.bigEndian(UInt16.self)))
        case 0xdb:
            _ = try reader.take(Int(try reader.bigEndian(UInt32.self)))
        case 0xdc:
            try skipArray(&reader, count: Int(try reader.bigEndian(UInt16.self)))
        case 0xdd:
            try skipArray(&reader, count: Int(try reader.bigEndian(UInt32.self)))
        case 0xde:
            try skipMap(&reader, count: Int(try reader.bigEndian(UInt16.self)))
        case 0xdf:
            try skipMap(&reader, count: Int(try reader.bigEndian(UInt32.self)))
        default:
            throw ParseError.unsupported(prefix)
        }
    }

    private static func skipArray(_ reader: inout Reader, count: Int) throws {
        for _ in 0..<count {
            try skipValue(&reader)
        }
    }

    private static func skipMap(_ reader: inout Reader, count: Int) throws {
        for _ in 0..<count {
            try skipValue(&reader)
            try skipValue(&reader)
        }
    }

    private static func intValue(_ value: Value?) -> Int? {        switch value {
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
