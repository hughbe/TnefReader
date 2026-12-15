//
//  TnefAttachment.swift
//
//
//  Created by Hugh Bellamy on 14/12/2026.
//

import DataStream
import Foundation
import MAPI

/// [MS-OXTNEF] 2.1.3.2 An attachment of a TNEF stream: its attributes and MAPI properties.
///
/// A `TnefAttachment` is a SwiftMAPI `MessageStorage`, so SwiftMAPI's attachment accessors read it, such as
/// `attachLongFilename`, `attachMimeTag` and `attachContentId`.
public struct TnefAttachment: Sendable, MessageStorage {
    /// The attachment's attributes, in the order they're stored, starting with attAttachRenddata.
    public let attributes: [TnefAttribute]

    /// The attachment's MAPI properties, from attAttachment, as stored.
    public let properties: [TnefProperty]

    /// Properties that the attachment's other attributes hold, such as PidTagAttachDataBinary from attAttachData. A
    /// property in `properties` takes precedence over one here.
    public let attributeProperties: [TnefProperty]

    /// The attachment's first attribute with the given ID.
    public func attribute(_ id: TnefAttributeId) -> TnefAttribute? {
        return attributes.first { $0.id == id }
    }

    public func property(id: UInt16) -> TnefProperty? {
        return TnefFile.property(id: id, in: properties, attributeProperties)
    }

    public func property(name: NamedProperty) -> TnefProperty? {
        return properties.first { $0.name == name }
    }

    public func getProperty<T>(id: UInt16) -> T? {
        return TnefFile.value(property(id: id))
    }

    public func getProperty<T>(name: NamedProperty) -> T? {
        return TnefFile.value(property(name: name))
    }

    /// The attachment's file name: PidTagAttachLongFilename, or else PidTagAttachFilename (attAttachTitle), or else
    /// PidTagDisplayName.
    public var fileName: String? {
        return [attachLongFilename, attachFilename, displayName].compactMap { $0 }.first { !$0.isEmpty }
    }

    /// The attachment's contents: for a file, PidTagAttachDataBinary or else attAttachData; for an attached message, the
    /// message as a TNEF stream; for an OLE object, its data.
    public var data: Data? {
        return attachDataBinary
    }

    /// The attached message, for an attachment that is a message (PidTagAttachDataObject saved as IID_IMessage).
    public var embeddedMessage: TnefFile? {
        for property in properties where property.id == PropertyId.tagAttachDataBinary.rawValue {
            if case let .embeddedMessage(message, _) = property.value {
                return message
            }
        }
        return nil
    }

    internal init(attributes: [TnefAttribute], reader: TnefPropertyReader, issues: inout [TnefIssue]) {
        var properties: [TnefProperty] = []
        for attribute in attributes where attribute.id == .attachment {
            var dataStream = DataStream(attribute.data)
            let (list, isDamaged) = reader.readList(&dataStream)
            properties += list
            if isDamaged {
                issues.append(TnefIssue(offset: attribute.offset, kind: .damagedProperties(attribute: attribute.id)))
            }
        }

        self.attributes = attributes
        self.properties = properties
        self.attributeProperties = TnefLegacyAttributes.attachmentProperties(attributes, encoding: reader.encoding)
    }
}

/// [MS-OXTNEF] 2.1.3.3.14 One row of attRecipTable: a recipient's MAPI properties.
///
/// A `TnefRecipient` is a SwiftMAPI `MessageStorage`, so SwiftMAPI's recipient accessors read it, such as `displayName`,
/// `emailAddress` and `recipientType`.
public struct TnefRecipient: Sendable, MessageStorage {
    public let properties: [TnefProperty]

    public func property(id: UInt16) -> TnefProperty? {
        return TnefFile.property(id: id, in: properties, [])
    }

    public func property(name: NamedProperty) -> TnefProperty? {
        return properties.first { $0.name == name }
    }

    public func getProperty<T>(id: UInt16) -> T? {
        return TnefFile.value(property(id: id))
    }

    public func getProperty<T>(name: NamedProperty) -> T? {
        return TnefFile.value(property(name: name))
    }
}
