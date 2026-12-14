//
//  TnefAttribute.swift
//
//
//  Created by Hugh Bellamy on 14/12/2026.
//

import Foundation

/// [MS-OXTNEF] 2.1.3.1 One attribute of a TNEF stream, exactly as it is stored: its level, ID, data and checksum.
///
/// Most attributes are older encodings of MAPI properties, which `TnefFile` and `TnefAttachment` also give as properties.
/// The attributes themselves are here for anyone who needs to see what the file holds, such as a forensic examiner.
public struct TnefAttribute: Sendable {
    /// AttrLevel: 0x01 for an attribute of the message, 0x02 for one of an attachment. Any other value is kept as found.
    public let level: UInt8

    /// The attribute's ID: the attribute type in the high 16 bits and its tag in the low 16 bits, such as 0x00018004 for
    /// attSubject.
    public let id: TnefAttributeId

    /// The offset of the attribute's AttrLevel byte from the start of the TNEF stream.
    public let offset: Int

    /// The attribute's data, as stored.
    public let data: Data

    /// The Checksum field: what the writer computed.
    public let checksum: UInt16

    /// The checksum of `data` as [MS-OXTNEF] 2.1.3.1 defines it: the sum of its bytes, modulo 65536.
    public let computedChecksum: UInt16

    /// Whether the stored checksum is that of the data.
    public var isChecksumValid: Bool {
        return checksum == computedChecksum
    }

    public var isMessageAttribute: Bool {
        return level == TnefAttribute.messageLevel
    }

    public var isAttachmentAttribute: Bool {
        return level == TnefAttribute.attachmentLevel
    }

    static let messageLevel: UInt8 = 0x01
    static let attachmentLevel: UInt8 = 0x02

    static func checksum(_ data: Data) -> UInt16 {
        var sum: UInt16 = 0
        for byte in data {
            sum &+= UInt16(byte)
        }
        return sum
    }
}

/// [MS-OXTNEF] 2.1.3.3 An attribute ID: the attribute's type in the high 16 bits and its tag in the low 16 bits.
public struct TnefAttributeId: RawRepresentable, Hashable, Sendable, CustomStringConvertible {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    /// The type of the attribute's data, such as `TnefAttributeType.string`.
    public var type: TnefAttributeType {
        return TnefAttributeType(rawValue: UInt16(rawValue >> 16))
    }

    /// The attribute's tag: the ID without its type.
    public var tag: UInt16 {
        return UInt16(rawValue & 0xFFFF)
    }

    /// The name [MS-OXTNEF] gives the attribute, such as "attSubject", or nil if it isn't one the specification defines.
    public var name: String? {
        return TnefAttributeId.names[rawValue]
    }

    public var description: String {
        let hex = String(rawValue, radix: 16, uppercase: true)
        return name ?? "0x" + String(repeating: "0", count: max(0, 8 - hex.count)) + hex
    }

    public static let owner = TnefAttributeId(rawValue: 0x0006_0000)
    public static let sentFor = TnefAttributeId(rawValue: 0x0006_0001)
    public static let delegate = TnefAttributeId(rawValue: 0x0006_0002)
    public static let dateStart = TnefAttributeId(rawValue: 0x0003_0006)
    public static let dateEnd = TnefAttributeId(rawValue: 0x0003_0007)
    public static let aidOwner = TnefAttributeId(rawValue: 0x0005_0008)
    public static let requestRes = TnefAttributeId(rawValue: 0x0004_0009)
    public static let from = TnefAttributeId(rawValue: 0x0000_8000)
    public static let subject = TnefAttributeId(rawValue: 0x0001_8004)
    public static let dateSent = TnefAttributeId(rawValue: 0x0003_8005)
    public static let dateRecd = TnefAttributeId(rawValue: 0x0003_8006)
    public static let messageStatus = TnefAttributeId(rawValue: 0x0006_8007)
    public static let messageClass = TnefAttributeId(rawValue: 0x0007_8008)
    public static let messageId = TnefAttributeId(rawValue: 0x0001_8009)
    public static let parentId = TnefAttributeId(rawValue: 0x0001_800A)
    public static let conversationId = TnefAttributeId(rawValue: 0x0001_800B)
    public static let body = TnefAttributeId(rawValue: 0x0002_800C)
    public static let priority = TnefAttributeId(rawValue: 0x0004_800D)
    public static let attachData = TnefAttributeId(rawValue: 0x0006_800F)
    public static let attachTitle = TnefAttributeId(rawValue: 0x0001_8010)
    public static let attachMetaFile = TnefAttributeId(rawValue: 0x0006_8011)
    public static let attachCreateDate = TnefAttributeId(rawValue: 0x0003_8012)
    public static let attachModifyDate = TnefAttributeId(rawValue: 0x0003_8013)
    public static let dateModified = TnefAttributeId(rawValue: 0x0003_8020)
    public static let attachTransportFilename = TnefAttributeId(rawValue: 0x0006_9001)
    public static let attachRenddata = TnefAttributeId(rawValue: 0x0006_9002)
    public static let msgProps = TnefAttributeId(rawValue: 0x0006_9003)
    public static let recipTable = TnefAttributeId(rawValue: 0x0006_9004)
    public static let attachment = TnefAttributeId(rawValue: 0x0006_9005)
    public static let tnefVersion = TnefAttributeId(rawValue: 0x0008_9006)
    public static let oemCodepage = TnefAttributeId(rawValue: 0x0006_9007)
    public static let originalMessageClass = TnefAttributeId(rawValue: 0x0007_0600)

    private static let names: [UInt32: String] = [
        owner.rawValue: "attOwner", sentFor.rawValue: "attSentFor", delegate.rawValue: "attDelegate",
        dateStart.rawValue: "attDateStart", dateEnd.rawValue: "attDateEnd", aidOwner.rawValue: "attAidOwner",
        requestRes.rawValue: "attRequestRes", from.rawValue: "attFrom", subject.rawValue: "attSubject",
        dateSent.rawValue: "attDateSent", dateRecd.rawValue: "attDateRecd", messageStatus.rawValue: "attMessageStatus",
        messageClass.rawValue: "attMessageClass", messageId.rawValue: "attMessageID", parentId.rawValue: "attParentID",
        conversationId.rawValue: "attConversationID", body.rawValue: "attBody", priority.rawValue: "attPriority",
        attachData.rawValue: "attAttachData", attachTitle.rawValue: "attAttachTitle",
        attachMetaFile.rawValue: "attAttachMetaFile", attachCreateDate.rawValue: "attAttachCreateDate",
        attachModifyDate.rawValue: "attAttachModifyDate", dateModified.rawValue: "attDateModified",
        attachTransportFilename.rawValue: "attAttachTransportFilename", attachRenddata.rawValue: "attAttachRenddata",
        msgProps.rawValue: "attMsgProps", recipTable.rawValue: "attRecipTable", attachment.rawValue: "attAttachment",
        tnefVersion.rawValue: "attTnefVersion", oemCodepage.rawValue: "attOemCodepage",
        originalMessageClass.rawValue: "attOriginalMessageClass",
    ]
}

/// [MS-OXTNEF] 2.1.3.3 The type of an attribute's data.
public struct TnefAttributeType: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt16

    public init(rawValue: UInt16) {
        self.rawValue = rawValue
    }

    /// atpTriples: a TRP structure, an address.
    public static let triples = TnefAttributeType(rawValue: 0x0000)
    /// atpString: 8-bit text in the stream's code page, ending with a zero byte.
    public static let string = TnefAttributeType(rawValue: 0x0001)
    /// atpText: 8-bit text in the stream's code page.
    public static let text = TnefAttributeType(rawValue: 0x0002)
    /// atpDate: a DTR structure.
    public static let date = TnefAttributeType(rawValue: 0x0003)
    /// atpShort: a 16-bit integer.
    public static let short = TnefAttributeType(rawValue: 0x0004)
    /// atpLong: a 32-bit integer.
    public static let long = TnefAttributeType(rawValue: 0x0005)
    /// atpByte: bytes.
    public static let byte = TnefAttributeType(rawValue: 0x0006)
    /// atpWord: a 16-bit value.
    public static let word = TnefAttributeType(rawValue: 0x0007)
    /// atpDword: a 32-bit value.
    public static let dword = TnefAttributeType(rawValue: 0x0008)
}
