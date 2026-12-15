//
//  TnefProperty.swift
//
//
//  Created by Hugh Bellamy on 14/12/2026.
//

import DataStream
import Foundation
import MAPI
import WindowsDataTypes

/// [MS-OXTNEF] 2.1.3.4 A MAPI property of a message, recipient or attachment, as a TNEF stream stores it in attMsgProps,
/// attRecipTable or attAttachment.
public struct TnefProperty: Sendable {
    /// The property ID, such as 0x0037 for PidTagSubject. For a named property this is the ID the writer gave it in this
    /// stream, 0x8000 or above: see `name`.
    public let id: UInt16

    /// The property type, such as 0x001F for PtypString, as stored.
    public let type: UInt16

    /// The property's name, for a named property.
    public let name: NamedProperty?

    public let value: Value

    /// The property tag: the ID in the high 16 bits and the type in the low 16 bits, such as 0x0037001F.
    public var tag: UInt32 {
        return UInt32(id) << 16 | UInt32(type)
    }

    /// [MS-OXCDATA] 2.11.1 A property value.
    public indirect enum Value: Sendable {
        case null
        case integer16(Int16)
        case integer32(Int32)
        case floating32(Float)
        case floating64(Double)
        /// A PtypCurrency: the amount in ten-thousandths.
        case currency(Int64)
        /// A PtypFloatingTime: days since 30 December 1899.
        case floatingTime(Double)
        case errorCode(UInt32)
        case boolean(Bool)
        /// A PtypObject: the interface it was saved as (such as IID_IStorage) and its data.
        case object(iid: GUID, data: Data)
        /// A PtypObject saved as IID_IMessage: an attached message, and its bytes, which are a TNEF stream.
        case embeddedMessage(TnefFile, data: Data)
        case integer64(Int64)
        case string(String)
        /// A PtypString8: its bytes, and their text in the stream's code page.
        case string8(Data, String)
        case time(Date)
        case guid(GUID)
        case binary(Data)
        case multipleInteger16([Int16])
        case multipleInteger32([Int32])
        case multipleFloating32([Float])
        case multipleFloating64([Double])
        case multipleCurrency([Int64])
        case multipleFloatingTime([Double])
        case multipleInteger64([Int64])
        case multipleString([String])
        case multipleString8([String])
        case multipleTime([Date])
        case multipleGuid([GUID])
        case multipleBinary([Data])
        /// A value of a type TNEF doesn't define, such as PtypServerId, as its bytes.
        case unknown(Data)

        /// The value as the Swift type a `MessageStorage` gives for its property type, so that SwiftMAPI's accessors
        /// read it: the same types MsgReader gives for a .msg file.
        public var anyValue: Any? {
            switch self {
            case .null: return nil
            case let .integer16(value): return value
            case let .integer32(value): return value
            case let .floating32(value): return value
            case let .floating64(value): return value
            case let .currency(value): return Double(value) / 10000
            case let .floatingTime(value): return Date(floatingTime: value)
            case let .errorCode(value): return value
            case let .boolean(value): return value
            case let .object(_, data): return data
            case let .embeddedMessage(_, data): return data
            case let .integer64(value): return value
            case let .string(value): return value
            case let .string8(_, value): return value
            case let .time(value): return value
            case let .guid(value): return value
            case let .binary(value): return value
            case let .multipleInteger16(value): return value
            case let .multipleInteger32(value): return value
            case let .multipleFloating32(value): return value
            case let .multipleFloating64(value): return value
            case let .multipleCurrency(value): return value.map { Double($0) / 10000 }
            case let .multipleFloatingTime(value): return value.compactMap(Date.init(floatingTime:))
            case let .multipleInteger64(value): return value
            case let .multipleString(value): return value
            case let .multipleString8(value): return value
            case let .multipleTime(value): return value
            case let .multipleGuid(value): return value
            case let .multipleBinary(value): return value
            case let .unknown(value): return value
            }
        }
    }
}

/// Reads the MAPI properties of [MS-OXTNEF] 2.1.3.4.
internal struct TnefPropertyReader {
    /// The code page of the stream's PtypString8 values.
    let codePage: UInt32
    let depth: Int

    /// IID_IMessage: a PtypObject that is an attached message.
    static let iidMessage = GUID(0x0002_0307, 0x0000, 0x0000, 0xC000, 0x0000_0000_0046)

    /// [MS-OXTNEF] 2.1.3.4.1 MsgPropertyList: a count, then that many properties. Reads as many as it can: if the list is
    /// damaged, the properties before the damage and true.
    func readList(_ dataStream: inout DataStream) -> (properties: [TnefProperty], isDamaged: Bool) {
        guard let count: UInt32 = try? dataStream.read(endianess: .littleEndian) else {
            return ([], true)
        }

        var properties: [TnefProperty] = []
        // Each property takes at least 8 bytes, so a count beyond that is damage, not a reason to allocate.
        properties.reserveCapacity(Int(min(UInt64(count), UInt64(dataStream.remainingCount / 8))))
        for _ in 0..<count {
            guard let property = try? read(&dataStream) else {
                return (properties, true)
            }

            properties.append(property)
        }
        return (properties, false)
    }

    /// [MS-OXTNEF] 2.1.3.4.1 MsgPropertyValue.
    func read(_ dataStream: inout DataStream) throws -> TnefProperty {
        let type: UInt16 = try dataStream.read(endianess: .littleEndian)
        let id: UInt16 = try dataStream.read(endianess: .littleEndian)
        var name: NamedProperty?
        if id >= 0x8000 {
            // PropertyName: a GUID, the kind of name, then the number or the string.
            let guid = try GUID(dataStream: &dataStream)
            let kind: UInt32 = try dataStream.read(endianess: .littleEndian)
            switch kind {
            case 0x0000_0000:
                name = NamedProperty(guid: guid, lid: try dataStream.read(endianess: .littleEndian))
            case 0x0000_0001:
                let bytes = try readPadded(&dataStream, count: try readSize(&dataStream))
                name = NamedProperty(guid: guid, name: CodePage.decodeString(bytes))
            default:
                throw TnefError.corrupted
            }
        }

        return TnefProperty(id: id, type: type, name: name, value: try readValue(&dataStream, type: type))
    }

    /// A 32-bit size or count, which must fit in what's left of the stream.
    private func readSize(_ dataStream: inout DataStream) throws -> Int {
        let size: UInt32 = try dataStream.read(endianess: .littleEndian)
        guard UInt64(size) <= UInt64(dataStream.remainingCount) else {
            throw TnefError.corrupted
        }
        return Int(size)
    }

    private func readPadded(_ dataStream: inout DataStream, count: Int) throws -> Data {
        guard count >= 0, count <= dataStream.remainingCount else {
            throw TnefError.corrupted
        }

        let data = Data(try dataStream.readBytes(count: count))
        let padding = (4 - count % 4) % 4
        if padding > 0 {
            // A writer may leave out the padding after the last value.
            _ = try? dataStream.readBytes(count: min(padding, dataStream.remainingCount))
        }
        return data
    }

    /// A fixed-size value takes a multiple of 4 bytes: a 16-bit value is followed by 2 bytes of padding.
    private func readInteger16(_ dataStream: inout DataStream) throws -> Int16 {
        let value: Int16 = try dataStream.read(endianess: .littleEndian)
        _ = try dataStream.readBytes(count: 2)
        return value
    }

    private func readCount(_ dataStream: inout DataStream, minimumSize: Int) throws -> Int {
        let count = try readSize(&dataStream)
        guard count <= dataStream.remainingCount / minimumSize else {
            throw TnefError.corrupted
        }
        return count
    }

    /// Variable-size values are each a 32-bit size, the bytes and padding to a multiple of 4 bytes.
    private func readVariable(_ dataStream: inout DataStream) throws -> [Data] {
        let count = try readCount(&dataStream, minimumSize: 4)
        var values: [Data] = []
        values.reserveCapacity(count)
        for _ in 0..<count {
            values.append(try readPadded(&dataStream, count: try readSize(&dataStream)))
        }
        return values
    }

    private func readSingleVariable(_ dataStream: inout DataStream) throws -> Data {
        // Even a single-valued string, binary or object property has a count of values, which is 1.
        guard let value = try readVariable(&dataStream).first else {
            throw TnefError.corrupted
        }
        return value
    }

    private func readMultiple<T>(_ dataStream: inout DataStream, size: Int, _ read: (inout DataStream) throws -> T) throws -> [T] {
        let count = try readCount(&dataStream, minimumSize: size)
        var values: [T] = []
        values.reserveCapacity(count)
        for _ in 0..<count {
            values.append(try read(&dataStream))
        }
        return values
    }

    private func readString8(_ data: Data) -> String {
        return CodePage.decodeString8(data, codePage: codePage)
    }

    private func readTime(_ dataStream: inout DataStream) throws -> Date {
        return try FILETIME(dataStream: &dataStream).date
    }

    private func readValue(_ dataStream: inout DataStream, type: UInt16) throws -> TnefProperty.Value {
        switch PropertyType(rawValue: type) {
        case .null:
            _ = try dataStream.readBytes(count: 4)
            return .null
        case .integer16:
            return .integer16(try readInteger16(&dataStream))
        case .integer32:
            return .integer32(try dataStream.read(endianess: .littleEndian))
        case .floating32:
            return .floating32(Float(bitPattern: try dataStream.read(endianess: .littleEndian)))
        case .floating64:
            return .floating64(Double(bitPattern: try dataStream.read(endianess: .littleEndian)))
        case .currency:
            return .currency(try dataStream.read(endianess: .littleEndian))
        case .floatingTime:
            return .floatingTime(Double(bitPattern: try dataStream.read(endianess: .littleEndian)))
        case .errorCode:
            return .errorCode(try dataStream.read(endianess: .littleEndian))
        case .boolean:
            // A 16-bit value, padded to 4 bytes.
            return .boolean(try readInteger16(&dataStream) != 0)
        case .integer64:
            return .integer64(try dataStream.read(endianess: .littleEndian))
        case .time:
            return .time(try readTime(&dataStream))
        case .guid:
            return .guid(try GUID(dataStream: &dataStream))
        case .string:
            return .string(CodePage.decodeString(try readSingleVariable(&dataStream)))
        case .string8:
            let data = try readSingleVariable(&dataStream)
            return .string8(CodePage.string8Bytes(data), readString8(data))
        case .binary:
            return .binary(try readSingleVariable(&dataStream))
        case .objectOrEmbeddedTable:
            return readObject(try readSingleVariable(&dataStream))
        case .multipleInteger16:
            return .multipleInteger16(try readMultiple(&dataStream, size: 4) { try readInteger16(&$0) })
        case .multipleInteger32:
            return .multipleInteger32(try readMultiple(&dataStream, size: 4) { try $0.read(endianess: .littleEndian) })
        case .multipleFloating32:
            return .multipleFloating32(try readMultiple(&dataStream, size: 4) { Float(bitPattern: try $0.read(endianess: .littleEndian)) })
        case .multipleFloating64:
            return .multipleFloating64(try readMultiple(&dataStream, size: 8) { Double(bitPattern: try $0.read(endianess: .littleEndian)) })
        case .multipleCurrency:
            return .multipleCurrency(try readMultiple(&dataStream, size: 8) { try $0.read(endianess: .littleEndian) })
        case .multipleFloatingTime:
            return .multipleFloatingTime(try readMultiple(&dataStream, size: 8) { Double(bitPattern: try $0.read(endianess: .littleEndian)) })
        case .multipleInteger64:
            return .multipleInteger64(try readMultiple(&dataStream, size: 8) { try $0.read(endianess: .littleEndian) })
        case .multipleTime:
            return .multipleTime(try readMultiple(&dataStream, size: 8) { try readTime(&$0) })
        case .multipleGuid:
            return .multipleGuid(try readMultiple(&dataStream, size: 16) { try GUID(dataStream: &$0) })
        case .multipleString:
            return .multipleString(try readVariable(&dataStream).map(CodePage.decodeString))
        case .multipleString8:
            return .multipleString8(try readVariable(&dataStream).map(readString8))
        case .multipleBinary:
            return .multipleBinary(try readVariable(&dataStream))
        case .serverId, .restriction, .ruleAction:
            // Not types TNEF defines; their stores write them as variable-size values.
            return .unknown(try readSingleVariable(&dataStream))
        case .unspecified, .unknown, .none:
            // The size of a value of an unknown type isn't known, so the rest of the list can't be read.
            throw TnefError.corrupted
        }
    }

    private func readObject(_ data: Data) -> TnefProperty.Value {
        var dataStream = DataStream(data)
        guard let iid = try? GUID(dataStream: &dataStream) else {
            return .unknown(data)
        }

        let rest = data.dropFirst(16)
        // An attached message is a TNEF stream of its own. Limit the nesting so a crafted file can't exhaust the stack.
        if iid == TnefPropertyReader.iidMessage, depth < TnefFile.maximumDepth,
           let message = try? TnefFile(data: Data(rest), depth: depth + 1) {
            return .embeddedMessage(message, data: Data(rest))
        }

        return .object(iid: iid, data: Data(rest))
    }
}
