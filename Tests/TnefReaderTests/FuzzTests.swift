//
//  FuzzTests.swift
//
//
//  TnefReader reads damaged streams rather than failing, so a damaged stream must never crash or hang it. These tests
//  damage real streams (attribute headers, property lists, value sizes, attached messages) and use the whole API on the
//  result, including SwiftMAPI's accessors.
//
//  Each run is the same. The default takes a few seconds; set FUZZ_ITERATIONS for a long run, for example
//  FUZZ_ITERATIONS=100000 swift test --filter FuzzTests.
//

import Foundation
import MAPI
import TnefReader
import XCTest

final class FuzzTests: XCTestCase {
    /// SplitMix64: the same sequence on every platform, so a failure can be reproduced.
    struct Generator: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private static var iterations: Int {
        return ProcessInfo.processInfo.environment["FUZZ_ITERATIONS"].flatMap(Int.init) ?? 1_500
    }

    private static let seedNames = [
        "jstedfast/MimeKit/two-files.tnef",
        "jstedfast/MimeKit/triples.tnef",
        "jstedfast/MimeKit/multi-name-property.tnef",
        "jstedfast/MimeKit/unicode-mapi-attr-name.tnef",
        "jstedfast/MimeKit/multi-value-attribute.tnef",
        "jstedfast/MimeKit/MAPI_OBJECT.tnef",
        "apache/poi/bug52400-winmail-simple.dat",
    ]

    private static func seeds() throws -> [[UInt8]] {
        return try seedNames.map { [UInt8](try Data(contentsOf: SampleTests.url($0))) }
    }

    /// The task attached to christmas.tnef: a stream that was itself an attached message.
    private static func embeddedSeed() throws -> [UInt8] {
        let file = try SampleTests.file("jstedfast/MimeKit/christmas.tnef")
        return [UInt8](try XCTUnwrap(file.attachments[1].data))
    }

    /// The offsets of each attribute's header, by walking the stream as it's stored.
    private static func attributeOffsets(_ bytes: [UInt8]) -> [Int] {
        var offsets: [Int] = []
        var position = 6
        while position + 9 <= bytes.count {
            offsets.append(position)
            let length = Int(bytes[position + 5]) | Int(bytes[position + 6]) << 8 | Int(bytes[position + 7]) << 16 | Int(bytes[position + 8]) << 24
            position += 9 + length + 2
        }
        return offsets
    }

    private static let interesting: [UInt32] = [0, 1, 2, 3, 4, 7, 8, 15, 16, 0x7F, 0x80, 0xFF, 0x100, 0xFFFF, 0x10000,
                                                0x7FFF_FFFF, 0x8000_0000, 0xFFFF_FFF0, 0xFFFF_FFFF]

    private static func write(_ value: UInt32, at offset: Int, in bytes: inout [UInt8]) {
        for index in 0..<4 where offset + index < bytes.count {
            bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (8 * index))
        }
    }

    static func mutate(_ seed: [UInt8], _ generator: inout Generator) -> [UInt8] {
        var bytes = seed
        for _ in 0..<Int.random(in: 1...4, using: &generator) {
            guard !bytes.isEmpty else {
                break
            }
            // Where the attributes are now, after any earlier mutation.
            let offsets = attributeOffsets(bytes)
            switch Int.random(in: 0..<9, using: &generator) {
            case 0:
                // Flip bytes anywhere.
                for _ in 0..<Int.random(in: 1...8, using: &generator) {
                    bytes[Int.random(in: 0..<bytes.count, using: &generator)] ^= UInt8.random(in: 1...255, using: &generator)
                }
            case 1:
                // An attribute's length.
                if let offset = offsets.randomElement(using: &generator) {
                    write(interesting.randomElement(using: &generator)!, at: offset + 5, in: &bytes)
                }
            case 2:
                // An attribute's level or ID.
                if let offset = offsets.randomElement(using: &generator) {
                    if Bool.random(using: &generator) {
                        bytes[offset] = UInt8.random(in: 0...3, using: &generator)
                    } else {
                        let ids: [UInt32] = [0x0006_9003, 0x0006_9004, 0x0006_9005, 0x0006_9002, 0x0006_800F, 0x0000_8000,
                                             0x0003_8005, 0x0001_8004, 0x0007_8008, 0x0004_800D, 0x0006_9007]
                        write(ids.randomElement(using: &generator)!, at: offset + 1, in: &bytes)
                    }
                }
            case 3:
                // A 32-bit count or size inside a property list.
                if let offset = offsets.randomElement(using: &generator) {
                    let length = Int(bytes[offset + 5]) | Int(bytes[offset + 6]) << 8
                    if length >= 4 {
                        let inside = offset + 9 + 4 * Int.random(in: 0..<(length / 4), using: &generator)
                        write(interesting.randomElement(using: &generator)!, at: inside, in: &bytes)
                    }
                }
            case 4:
                // A property type.
                if let offset = offsets.randomElement(using: &generator) {
                    let length = Int(bytes[offset + 5]) | Int(bytes[offset + 6]) << 8
                    if length >= 8 {
                        let inside = offset + 9 + 4 * Int.random(in: 0..<(length / 4), using: &generator)
                        let types: [UInt16] = [0x0002, 0x0003, 0x000B, 0x000D, 0x001E, 0x001F, 0x0040, 0x0048, 0x0102,
                                               0x1003, 0x101F, 0x1102, 0x1048, 0x00FB, 0x0000, 0xFFFF]
                        let type = types.randomElement(using: &generator)!
                        if inside + 1 < bytes.count {
                            bytes[inside] = UInt8(type & 0xFF)
                            bytes[inside + 1] = UInt8(type >> 8)
                        }
                    }
                }
            case 5:
                // Truncate.
                bytes.removeLast(Int.random(in: 0..<bytes.count, using: &generator))
            case 6:
                // Delete or duplicate a run of bytes.
                let start = Int.random(in: 0..<bytes.count, using: &generator)
                let count = min(Int.random(in: 1...64, using: &generator), bytes.count - start)
                if Bool.random(using: &generator) {
                    bytes.removeSubrange(start..<start + count)
                } else {
                    bytes.insert(contentsOf: bytes[start..<start + count], at: start)
                }
            case 7:
                // Drop or repeat a whole attribute.
                if offsets.count > 1, let offset = offsets.dropFirst().randomElement(using: &generator),
                   let next = offsets.first(where: { $0 > offset }) ?? Optional(bytes.count), next <= bytes.count {
                    let attribute = Array(bytes[offset..<next])
                    if Bool.random(using: &generator) {
                        bytes.removeSubrange(offset..<next)
                    } else {
                        bytes.insert(contentsOf: attribute, at: offset)
                    }
                }
            default:
                // Random bytes at the end.
                bytes += (0..<Int.random(in: 1...32, using: &generator)).map { _ in UInt8.random(in: 0...255, using: &generator) }
            }
        }
        return bytes
    }

    /// Uses everything a reader might: every property, recipient and attachment, recursively, and SwiftMAPI's accessors.
    static func exercise(_ file: TnefFile, depth: Int = 0) {
        _ = file.issues.map { $0.description }
        _ = file.attributes.map { ($0.id.description, $0.isChecksumValid, $0.data.count) }
        _ = (file.version, file.oemCodepage, file.subject, file.messageClass, file.clientSubmitTime, file.senderName,
             file.senderEmailAddress, file.body, file.htmlBody, file.rtfBody, file.rtfEncapsulation, file.importance,
             file.messageFlags, file.internetCodepage)
        _ = file.security
        _ = file.attachment(contentId: "cid:image001.png@01D0")
        _ = file.attachment(url: "image001.png")
        for property in file.properties + file.attributeProperties {
            _ = (property.tag, property.name?.description, property.value.anyValue)
        }
        for recipient in file.recipients {
            _ = (recipient.displayName, recipient.emailAddress, recipient.recipientType, recipient.properties.count)
        }
        for attachment in file.attachments {
            _ = (attachment.fileName, attachment.data?.count, attachment.attachMethod, attachment.attachMimeTag,
                 attachment.attachContentId, attachment.creationTime, attachment.attributes.count)
            if depth < 4, let message = attachment.embeddedMessage {
                exercise(message, depth: depth + 1)
            }
        }
    }

    func testSeedsAreValid() throws {
        for (name, seed) in zip(Self.seedNames, try Self.seeds()) {
            let file = try TnefFile(data: Data(seed))
            XCTAssertFalse(file.properties.isEmpty, name)
            XCTAssertGreaterThanOrEqual(Self.attributeOffsets(seed).count, 3, name)
        }
        XCTAssertEqual("Build a train table", try TnefFile(data: Data(try Self.embeddedSeed())).subject)
    }

    func testDamagedStreams() throws {
        let seeds = try Self.seeds() + [try Self.embeddedSeed()]
        var generator = Generator(state: 0x544E_4546)
        var read = 0
        for _ in 0..<Self.iterations {
            let seed = seeds.randomElement(using: &generator)!
            let bytes = Self.mutate(seed, &generator)
            if let file = try? TnefFile(data: Data(bytes)) {
                Self.exercise(file)
                read += 1
            }
        }
        XCTAssertGreaterThan(read, Self.iterations / 2)
    }

    /// Random bytes after a valid header.
    func testRandomStreams() {
        var generator = Generator(state: 0x7EF)
        for _ in 0..<Self.iterations {
            var bytes: [UInt8] = [0x78, 0x9F, 0x3E, 0x22, 0x00, 0x00]
            bytes += (0..<Int.random(in: 0...512, using: &generator)).map { _ in UInt8.random(in: 0...255, using: &generator) }
            if let file = try? TnefFile(data: Data(bytes)) {
                Self.exercise(file)
            }
        }
    }

    /// Attached messages nested far deeper than the reader follows.
    func testDeeplyNestedMessages() throws {
        func attribute(_ level: UInt8, _ id: UInt32, _ data: [UInt8]) -> [UInt8] {
            var bytes = [level]
            for value in [id, UInt32(data.count)] {
                bytes += (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
            }
            let checksum = data.reduce(UInt16(0)) { $0 &+ UInt16($1) }
            return bytes + data + [UInt8(checksum & 0xFF), UInt8(checksum >> 8)]
        }
        func le32(_ value: Int) -> [UInt8] {
            return (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
        }

        let header: [UInt8] = [0x78, 0x9F, 0x3E, 0x22, 0x01, 0x00]
        let iidMessage: [UInt8] = [0x07, 0x03, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46]
        var stream = header
        for _ in 0..<100 {
            let object = iidMessage + stream
            let padding = [UInt8](repeating: 0, count: (4 - object.count % 4) % 4)
            // One property: PtypObject PidTagAttachDataObject, one value.
            // Built in steps: Swift 5.9 can't type-check one long expression of arrays in reasonable time.
            let tag: [UInt8] = [0x0D, 0x00, 0x01, 0x37]
            var properties: [UInt8] = le32(1)
            properties += tag
            properties += le32(1)
            properties += le32(object.count)
            properties += object
            properties += padding
            let renddata: [UInt8] = [1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
            stream = header
            stream += attribute(2, 0x0006_9002, renddata)
            stream += attribute(2, 0x0006_9005, properties)
        }

        var file = try TnefFile(data: Data(stream))
        var depth = 0
        while let message = file.attachments.first?.embeddedMessage {
            file = message
            depth += 1
        }
        XCTAssertEqual(32, depth)
        XCTAssertNotNil(file.attachments.first?.data)
    }
}
