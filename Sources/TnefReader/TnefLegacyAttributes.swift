//
//  TnefLegacyAttributes.swift
//
//
//  Created by Hugh Bellamy on 14/12/2026.
//

import DataStream
import Foundation
import MAPI

/// [MS-OXTNEF] 2.1.3.3 The MAPI properties that attributes other than attMsgProps and attAttachment hold. A writer may
/// store a property only as its attribute, such as the subject as attSubject.
internal enum TnefLegacyAttributes {
    static func messageProperties(_ attributes: [TnefAttribute], codePage: UInt32) -> [TnefProperty] {
        var properties: [TnefProperty] = []
        func add(_ id: PropertyId, _ type: PropertyType, _ value: TnefProperty.Value?) {
            if let value = value, !properties.contains(where: { $0.id == id.rawValue }) {
                properties.append(TnefProperty(id: id.rawValue, type: type.rawValue, name: nil, value: value))
            }
        }

        for attribute in attributes {
            let data = attribute.data
            switch attribute.id {
            case .subject:
                add(.tagSubject, .string8, string8(data, codePage))
            case .body:
                add(.tagBody, .string8, string8(data, codePage))
            case .messageClass:
                add(.tagMessageClass, .string8, string8(data, codePage).map(mapMessageClass))
            case .originalMessageClass:
                add(.tagOriginalMessageClass, .string8, string8(data, codePage).map(mapMessageClass))
            case .dateSent:
                add(.tagClientSubmitTime, .time, date(data).map { .time($0) })
            case .dateRecd:
                add(.tagMessageDeliveryTime, .time, date(data).map { .time($0) })
            case .dateModified:
                add(.tagLastModificationTime, .time, date(data).map { .time($0) })
            case .dateStart:
                add(.tagStartDate, .time, date(data).map { .time($0) })
            case .dateEnd:
                add(.tagEndDate, .time, date(data).map { .time($0) })
            case .priority:
                // [MS-OXTNEF] 2.1.3.3.4 attPriority: 1 is high, 2 normal and 3 low; PidTagImportance is 2, 1 and 0.
                if let priority = uint16(data), (1...3).contains(priority) {
                    add(.tagImportance, .integer32, .integer32(Int32(3 - priority)))
                }
            case .requestRes:
                if let value = uint16(data) {
                    add(.tagResponseRequested, .boolean, .boolean(value != 0))
                }
            case .aidOwner:
                if let value = TnefFile.readUInt32(data) {
                    add(.tagOwnerAppointmentId, .integer32, .integer32(Int32(bitPattern: value)))
                }
            case .from:
                // [MS-OXTNEF] 2.1.3.3.2 attFrom: a TRP structure with the sender's display name and address.
                if let (name, address) = triple(data, codePage) {
                    add(.tagSenderName, .string8, name.map { .string8($0) })
                    if let address = address {
                        // The address is "TYPE:address", such as "SMTP:jane@example.com". The type is ASCII, so the bytes
                        // are split where its text is.
                        let parts = address.string.split(separator: ":", maxSplits: 1).map(String.init)
                        if parts.count == 2, !parts[0].contains("@"), parts[0].unicodeScalars.allSatisfy(\.isASCII),
                           address.bytes.count > parts[0].utf8.count,
                           address.bytes[address.bytes.startIndex + parts[0].utf8.count] == UInt8(ascii: ":") {
                            let split = address.bytes.startIndex + parts[0].utf8.count
                            add(.tagSenderAddressType, .string8, .string8(String8(bytes: address.bytes[..<split], codePage: codePage)))
                            add(.tagSenderEmailAddress, .string8, .string8(String8(bytes: address.bytes[(split + 1)...], codePage: codePage)))
                        } else {
                            add(.tagSenderEmailAddress, .string8, .string8(address))
                        }
                    }
                }
            default:
                break
            }
        }
        return properties
    }

    static func attachmentProperties(_ attributes: [TnefAttribute], codePage: UInt32) -> [TnefProperty] {
        var properties: [TnefProperty] = []
        func add(_ id: PropertyId, _ type: PropertyType, _ value: TnefProperty.Value?) {
            if let value = value, !properties.contains(where: { $0.id == id.rawValue }) {
                properties.append(TnefProperty(id: id.rawValue, type: type.rawValue, name: nil, value: value))
            }
        }

        for attribute in attributes {
            let data = attribute.data
            switch attribute.id {
            case .attachData:
                add(.tagAttachDataBinary, .binary, .binary(data))
            case .attachTitle:
                add(.tagAttachFilename, .string8, string8(data, codePage))
            case .attachTransportFilename:
                add(.tagAttachTransportName, .string8, string8(data, codePage))
            case .attachMetaFile:
                add(.tagAttachRendering, .binary, .binary(data))
            case .attachCreateDate:
                add(.tagCreationTime, .time, date(data).map { .time($0) })
            case .attachModifyDate:
                add(.tagLastModificationTime, .time, date(data).map { .time($0) })
            case .attachRenddata:
                // [MS-OXTNEF] 2.1.3.3.20 attAttachRenddata: the attachment's type (1 a file, 2 an OLE object) and its
                // rendering position.
                var dataStream = DataStream(data)
                if let type: UInt16 = try? dataStream.read(endianess: .littleEndian),
                   let position: UInt32 = try? dataStream.read(endianess: .littleEndian) {
                    switch type {
                    case 0x0001: add(.tagAttachMethod, .integer32, .integer32(1))
                    case 0x0002: add(.tagAttachMethod, .integer32, .integer32(6))
                    default: break
                    }
                    add(.tagRenderingPosition, .integer32, .integer32(Int32(bitPattern: position)))
                }
            default:
                break
            }
        }
        return properties
    }

    private static func uint16(_ data: Data) -> UInt16? {
        var dataStream = DataStream(data)
        return try? dataStream.read(endianess: .littleEndian)
    }

    private static func string8(_ data: Data, _ codePage: UInt32) -> TnefProperty.Value? {
        return .string8(String8(bytes: data, codePage: codePage))
    }

    /// [MS-OXTNEF] 2.1.3.3.1 DTR: year, month, day, hour, minute, second and day of the week, each 16 bits, in UTC.
    static func date(_ data: Data) -> Date? {
        var dataStream = DataStream(data)
        var fields: [Int] = []
        for _ in 0..<6 {
            guard let field: UInt16 = try? dataStream.read(endianess: .littleEndian) else {
                return nil
            }
            fields.append(Int(field))
        }

        var components = DateComponents()
        components.year = fields[0]
        components.month = fields[1]
        components.day = fields[2]
        components.hour = fields[3]
        components.minute = fields[4]
        components.second = fields[5]
        guard (1...12).contains(fields[1]), (1...31).contains(fields[2]), fields[3] < 24, fields[4] < 60, fields[5] < 61 else {
            return nil
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: components)
    }

    /// [MS-OXTNEF] 2.1.3.3.2 TRP: a header of four 16-bit fields (the type, the size of what follows, the size of the
    /// display name and the size of the address), then the display name and the address, each ending with a zero byte.
    private static func triple(_ data: Data, _ codePage: UInt32) -> (String8?, String8?)? {
        var dataStream = DataStream(data)
        guard let _: UInt16 = try? dataStream.read(endianess: .littleEndian),
              let _: UInt16 = try? dataStream.read(endianess: .littleEndian),
              let nameLength: UInt16 = try? dataStream.read(endianess: .littleEndian),
              let addressLength: UInt16 = try? dataStream.read(endianess: .littleEndian),
              Int(nameLength) + Int(addressLength) <= dataStream.remainingCount,
              let name = try? dataStream.readBytes(count: Int(nameLength)),
              let address = try? dataStream.readBytes(count: Int(addressLength)) else {
            return nil
        }

        func text(_ bytes: [UInt8]) -> String8? {
            let string = String8(bytes: Data(bytes), codePage: codePage)
            return string.string.isEmpty ? nil : string
        }
        return (text(name), text(address))
    }

    /// [MS-OXTNEF] 2.1.3.3.6 attMessageClass: the MAPI message class for each of the older class names.
    static func mapMessageClass(_ value: TnefProperty.Value) -> TnefProperty.Value {
        guard case let .string8(string8) = value else {
            return value
        }

        let mapped: String
        switch string8.string {
        case "IPM.Microsoft Mail.Note": mapped = "IPM.Note"
        case "IPM.Microsoft Mail.Read Receipt": mapped = "Report.IPM.Note.IPNRN"
        case "IPM.Microsoft Mail.Non-Delivery": mapped = "Report.IPM.Note.NDR"
        case "IPM.Microsoft Schedule.MtgRespP": mapped = "IPM.Schedule.Meeting.Resp.Pos"
        case "IPM.Microsoft Schedule.MtgRespN": mapped = "IPM.Schedule.Meeting.Resp.Neg"
        case "IPM.Microsoft Schedule.MtgRespA": mapped = "IPM.Schedule.Meeting.Resp.Tent"
        case "IPM.Microsoft Schedule.MtgReq": mapped = "IPM.Schedule.Meeting.Request"
        case "IPM.Microsoft Schedule.MtgCncl": mapped = "IPM.Schedule.Meeting.Canceled"
        default: return value
        }
        // The new class names are ASCII, which every code page a PtypString8 can use encodes the same way.
        return .string8(String8(bytes: Data(mapped.utf8), codePage: string8.codePage))
    }
}
