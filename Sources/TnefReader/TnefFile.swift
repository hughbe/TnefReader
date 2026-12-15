//
//  TnefFile.swift
//
//
//  Created by Hugh Bellamy on 14/12/2026.
//

import DataStream
import Foundation
import MAPI

/// [MS-OXTNEF] A TNEF stream, such as a winmail.dat attachment: a message with its properties, recipients and attachments.
///
/// A `TnefFile` is a SwiftMAPI `MessageStorage`, so SwiftMAPI's accessors read it, such as `subject`, `htmlBody` and
/// `attachment(contentId:)`. Properties come from the MAPI properties in the stream; where a property is missing, from
/// the older attribute that holds the same information, such as attSubject for PidTagSubject.
///
/// Reading never stops at damage that leaves the rest readable: what it found is in `issues`.
public struct TnefFile: Sendable, MessageWithAttachments {
    /// [MS-OXTNEF] 2.1.3.1 TNEF_SIGNATURE: the first four bytes of every TNEF stream, 78 9F 3E 22.
    public static let signature: UInt32 = 0x223E_9F78

    /// The Key field of the header: a number the writer chose, used only by legacy writers.
    public let key: UInt16

    /// The message's attributes, in the order they're stored. Each attachment's are in its `attributes`.
    public let attributes: [TnefAttribute]

    /// The message's MAPI properties, from attMsgProps, as stored.
    public let properties: [TnefProperty]

    /// Properties that the message's other attributes hold, such as PidTagSubject from attSubject. A property in
    /// `properties` takes precedence over one here.
    public let attributeProperties: [TnefProperty]

    /// The message's recipients, from attRecipTable.
    public let recipients: [TnefRecipient]

    /// The message's attachments, in order.
    public let attachments: [TnefAttachment]

    /// Damage found while reading, such as a wrong checksum or a stream that ends inside an attribute.
    public let issues: [TnefIssue]

    /// The size in bytes of the stream that was read.
    public let size: Int

    /// The code page PtypString8 values and the text of attributes are decoded with: attOemCodepage if it can decode them,
    /// and Windows-1252 otherwise.
    public let string8CodePage: UInt32

    public var readableAttachments: [TnefAttachment] {
        return attachments
    }

    /// The version in attTnefVersion, normally 0x00010000.
    public var version: UInt32? {
        return attribute(.tnefVersion).flatMap { TnefFile.readUInt32($0.data) }
    }

    /// The code page in attOemCodepage, as stored. ``string8CodePage`` is the one text is decoded with.
    public var oemCodepage: UInt32? {
        return attribute(.oemCodepage).flatMap { TnefFile.readUInt32($0.data) }
    }

    /// The message's first attribute with the given ID.
    public func attribute(_ id: TnefAttributeId) -> TnefAttribute? {
        return attributes.first { $0.id == id }
    }

    /// The property with the given ID, from attMsgProps or else from the other attributes.
    public func property(id: UInt16) -> TnefProperty? {
        return TnefFile.property(id: id, in: properties, attributeProperties)
    }

    /// The named property with the given name.
    public func property(name: NamedProperty) -> TnefProperty? {
        return properties.first { $0.name == name }
    }

    public func getProperty<T>(id: UInt16) -> T? {
        return TnefFile.value(property(id: id))
    }

    public func getProperty<T>(name: NamedProperty) -> T? {
        return TnefFile.value(property(name: name))
    }

    /// Reads a TNEF stream.
    ///
    /// - Throws: `TnefError.notTnef` if the data doesn't start with the TNEF signature.
    public init(data: Data) throws {
        try self.init(data: data, depth: 0)
    }

    public init(contentsOf url: URL) throws {
        try self.init(data: Data(contentsOf: url, options: .mappedIfSafe))
    }

    /// The deepest nesting of attached messages that is read; deeper ones are kept as bytes.
    static let maximumDepth = 32

    internal init(data: Data, depth: Int) throws {
        var dataStream = DataStream(data)
        guard let signature: UInt32 = try? dataStream.read(endianess: .littleEndian), signature == TnefFile.signature else {
            throw TnefError.notTnef
        }
        guard let key: UInt16 = try? dataStream.read(endianess: .littleEndian) else {
            throw TnefError.notTnef
        }

        self.key = key
        self.size = data.count

        // [MS-OXTNEF] 2.1.3.1 Each attribute: AttrLevel (1 byte), ID (4), Length (4), the data, then a 2-byte checksum.
        var messageAttributes: [TnefAttribute] = []
        var attachmentAttributes: [[TnefAttribute]] = []
        var issues: [TnefIssue] = []
        while dataStream.remainingCount > 0 {
            let offset = dataStream.position
            guard dataStream.remainingCount >= 9,
                  let level: UInt8 = try? dataStream.read(),
                  let id: UInt32 = try? dataStream.read(endianess: .littleEndian),
                  let length: UInt32 = try? dataStream.read(endianess: .littleEndian),
                  UInt64(length) + 2 <= UInt64(dataStream.remainingCount),
                  let bytes = try? dataStream.readBytes(count: Int(length)),
                  let checksum: UInt16 = try? dataStream.read(endianess: .littleEndian) else {
                issues.append(TnefIssue(offset: offset, kind: offset + 9 > data.count ? .trailingData(count: data.count - offset) : .truncated))
                break
            }

            let attributeData = Data(bytes)
            let attribute = TnefAttribute(level: level, id: TnefAttributeId(rawValue: id), offset: offset, data: attributeData,
                                          checksum: checksum, computedChecksum: TnefAttribute.checksum(attributeData))
            if !attribute.isChecksumValid {
                issues.append(TnefIssue(offset: offset, kind: .badChecksum(attribute: attribute.id, stored: checksum,
                                                                             computed: attribute.computedChecksum)))
            }

            switch level {
            case TnefAttribute.messageLevel:
                messageAttributes.append(attribute)
            case TnefAttribute.attachmentLevel:
                // [MS-OXTNEF] 2.1.3.2 Each attachment starts with attAttachRenddata.
                if attribute.id == .attachRenddata || attachmentAttributes.isEmpty {
                    if attribute.id != .attachRenddata {
                        issues.append(TnefIssue(offset: offset, kind: .attachmentWithoutRenddata))
                    }
                    attachmentAttributes.append([])
                }
                attachmentAttributes[attachmentAttributes.count - 1].append(attribute)
            default:
                issues.append(TnefIssue(offset: offset, kind: .unknownLevel(level)))
                messageAttributes.append(attribute)
            }
        }

        // [MS-OXTNEF] 2.1.3.3.15 attOemCodepage: the code page of the stream's 8-bit text.
        let codePage = messageAttributes.first { $0.id == .oemCodepage }.flatMap { TnefFile.readUInt32($0.data) }
        let string8CodePage = codePage.flatMap { String8.isSupported(codePage: $0) ? $0 : nil } ?? String8.defaultCodePage
        let reader = TnefPropertyReader(codePage: string8CodePage, depth: depth)

        var properties: [TnefProperty] = []
        var recipients: [TnefRecipient] = []
        for attribute in messageAttributes {
            switch attribute.id {
            case .msgProps:
                var propertyStream = DataStream(attribute.data)
                let (list, isDamaged) = reader.readList(&propertyStream)
                properties += list
                if isDamaged {
                    issues.append(TnefIssue(offset: attribute.offset, kind: .damagedProperties(attribute: attribute.id)))
                }
            case .recipTable:
                // [MS-OXTNEF] 2.1.3.3.14 attRecipTable: a count of rows, then each row as a property list.
                var rowStream = DataStream(attribute.data)
                var isDamaged = false
                if let count: UInt32 = try? rowStream.read(endianess: .littleEndian) {
                    for _ in 0..<count {
                        let (list, rowIsDamaged) = reader.readList(&rowStream)
                        if !list.isEmpty || !rowIsDamaged {
                            recipients.append(TnefRecipient(properties: list))
                        }
                        if rowIsDamaged {
                            isDamaged = true
                            break
                        }
                    }
                } else {
                    isDamaged = true
                }
                if isDamaged {
                    issues.append(TnefIssue(offset: attribute.offset, kind: .damagedProperties(attribute: attribute.id)))
                }
            default:
                break
            }
        }

        self.string8CodePage = string8CodePage
        self.attributes = messageAttributes
        self.properties = properties
        self.attributeProperties = TnefLegacyAttributes.messageProperties(messageAttributes, codePage: string8CodePage)
        self.recipients = recipients
        self.attachments = attachmentAttributes.map { attributes in
            TnefAttachment(attributes: attributes, reader: reader, issues: &issues)
        }
        self.issues = issues
    }

    static func readUInt32(_ data: Data) -> UInt32? {
        var dataStream = DataStream(data)
        return try? dataStream.read(endianess: .littleEndian)
    }

    static func property(id: UInt16, in properties: [TnefProperty], _ attributeProperties: [TnefProperty]) -> TnefProperty? {
        return properties.first { $0.id == id && $0.name == nil } ?? attributeProperties.first { $0.id == id }
    }

    /// The value as `T`, as `MessageStorage.getProperty` gives it. A string's value is also given as its bytes: a
    /// PtypString8's in its code page, a PtypString's as UTF-8.
    static func value<T>(_ property: TnefProperty?) -> T? {
        guard let property = property else {
            return nil
        }
        if T.self == Data.self {
            switch property.value {
            case let .string8(string8):
                return string8.bytes as? T
            case let .string(string):
                return Data(string.utf8) as? T
            default:
                break
            }
        }

        return property.value.anyValue as? T
    }
}

/// Why a stream couldn't be read at all.
public enum TnefError: Error, Equatable, Sendable {
    /// The data doesn't start with the TNEF signature.
    case notTnef
    /// A value couldn't be read.
    case corrupted
}

/// Damage found in a TNEF stream that didn't stop the rest being read.
public struct TnefIssue: Equatable, Sendable, CustomStringConvertible {
    /// The offset in the stream of the attribute the damage is in, or where the stream stops being readable.
    public let offset: Int

    public let kind: Kind

    public enum Kind: Equatable, Sendable {
        /// The attribute's Checksum field isn't the sum of its data's bytes. The data is read anyway.
        case badChecksum(attribute: TnefAttributeId, stored: UInt16, computed: UInt16)
        /// The stream ends inside an attribute, or an attribute's length runs past the end. Nothing after is read.
        case truncated
        /// Fewer bytes than an attribute's header remain at the end of the stream.
        case trailingData(count: Int)
        /// AttrLevel is neither 0x01 (message) nor 0x02 (attachment). The attribute is kept with the message's.
        case unknownLevel(UInt8)
        /// An attachment's attributes don't start with attAttachRenddata.
        case attachmentWithoutRenddata
        /// A property list in the attribute couldn't be read to its end. The properties before the damage are kept.
        case damagedProperties(attribute: TnefAttributeId)
    }

    public var description: String {
        switch kind {
        case let .badChecksum(attribute, stored, computed):
            return "\(attribute) at offset \(offset) has checksum \(stored), but its data sums to \(computed)"
        case .truncated:
            return "The stream ends inside the attribute at offset \(offset)"
        case let .trailingData(count):
            return "\(count) bytes at offset \(offset) are too few to be an attribute"
        case let .unknownLevel(level):
            return "The attribute at offset \(offset) has level \(level), which is neither message nor attachment"
        case .attachmentWithoutRenddata:
            return "The attachment at offset \(offset) doesn't start with attAttachRenddata"
        case let .damagedProperties(attribute):
            return "The properties in \(attribute) at offset \(offset) are damaged; those before the damage were read"
        }
    }
}
