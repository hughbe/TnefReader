//
//  SampleTests.swift
//
//
//  Created by Hugh Bellamy on 14/12/2026.
//
//  Checks the reader against other readers' output for the same files:
//  - jstedfast/MimeKit (MIT): each sample's folder holds what the `tnef` tool extracted from it (its attachments, with
//    duplicate names numbered, and message.rtf, the decompressed RTF body), and its .snapshot what MimeKit read.
//  - apache/poi (Apache 2.0): quick-contents holds the attachments and RTF body of quick-winmail.dat.
//

import Foundation
import MAPI
import TnefReader
import XCTest

final class SampleTests: XCTestCase {
    /// The Samples folder. Looked up by name, because where a copied folder lands in the bundle differs between build systems.
    static var resources: URL {
        return Bundle.module.url(forResource: "Samples", withExtension: nil)!
    }

    static func url(_ path: String) -> URL {
        return resources.appendingPathComponent(path)
    }

    static func file(_ path: String) throws -> TnefFile {
        return try TnefFile(contentsOf: url(path))
    }

    /// Each attachment's name as the `tnef` tool saves it: a name that more than one attachment has gets ".1", ".2"...
    private static func savedNames(_ file: TnefFile) -> [String] {
        let names = file.attachments.map { $0.fileName ?? "" }
        var seen: [String: Int] = [:]
        return names.map { name in
            guard names.filter({ $0 == name }).count > 1 else {
                return name
            }
            seen[name, default: 0] += 1
            return "\(name).\(seen[name]!)"
        }
    }

    /// MimeKit's repository stores the extracted text files with their line endings converted from CR LF to LF, so where an
    /// expected file has no CR LF, ours is compared after the same conversion.
    private func assertSameContents(_ expected: Data, _ actual: Data?, _ message: String,
                                    file path: StaticString = #filePath, line: UInt = #line) {
        guard let actual = actual, actual != expected else {
            XCTAssertEqual(expected, actual, message, file: path, line: line)
            return
        }

        let crlf = Data([0x0D, 0x0A])
        XCTAssertNil(expected.range(of: crlf), message, file: path, line: line)
        var converted = Data()
        converted.reserveCapacity(actual.count)
        var index = actual.startIndex
        while index < actual.endIndex {
            if actual[index] == 0x0D, actual.index(after: index) < actual.endIndex, actual[actual.index(after: index)] == 0x0A {
                index = actual.index(after: index)
                continue
            }
            converted.append(actual[index])
            index = actual.index(after: index)
        }
        XCTAssertEqual(expected, converted, message + " (CR LF as LF)", file: path, line: line)
    }

    /// Bodies the `tnef` tool saves: message.rtf (the decompressed RTF), message.html (PidTagBodyHtml) and message.txt
    /// (PidTagBody).
    private static let bodies: [String: UInt16] = ["message.rtf": 0, "message.html": 0x1013, "message.txt": 0x1000]

    private func checkExtracted(_ file: TnefFile, folder: URL, file path: StaticString = #filePath, line: UInt = #line) throws {
        let extracted = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)).subtracting(Self.bodies.keys)
        let names = Self.savedNames(file)
        XCTAssertEqual(extracted, Set(names), folder.lastPathComponent, file: path, line: line)
        for (attachment, name) in zip(file.attachments, names) where extracted.contains(name) {
            let expected = try Data(contentsOf: folder.appendingPathComponent(name))
            assertSameContents(expected, attachment.data, "\(folder.lastPathComponent)/\(name)", file: path, line: line)
        }

        for (name, id) in Self.bodies {
            let url = folder.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else {
                continue
            }
            let body: Data? = id == 0 ? file.rtfBody : file.getProperty(id: id)
            assertSameContents(try Data(contentsOf: url), body, "\(folder.lastPathComponent)/\(name)", file: path, line: line)
        }
    }

    func testMatchesTnefTool() throws {
        let folder = Self.url("jstedfast/MimeKit")
        var checked = 0
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) where name.hasSuffix(".tnef") {
            let extracted = folder.appendingPathComponent(String(name.dropLast(5)))
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: extracted.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                continue
            }

            try checkExtracted(try TnefFile(contentsOf: folder.appendingPathComponent(name)), folder: extracted)
            checked += 1
        }
        XCTAssertGreaterThanOrEqual(checked, 15)
    }

    func testMatchesApachePoi() throws {
        let file = try Self.file("apache/poi/quick-winmail.dat")
        XCTAssertEqual(["quick.doc", "quick.html", "quick.pdf", "quick.txt", "quick.xml"], file.attachments.map { $0.fileName })
        try checkExtracted(file, folder: Self.url("apache/poi/quick-contents"))
    }

    /// Subject and sent date, as MimeKit read them.
    func testMatchesMimeKitSnapshots() throws {
        let folder = Self.url("jstedfast/MimeKit")
        let formatter = ISO8601DateFormatter()
        var checked = 0
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) where name.hasSuffix(".snapshot") {
            let snapshot = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
            let header = snapshot.components(separatedBy: "\n").prefix { !$0.hasPrefix("  Multipart") && !$0.hasPrefix("  TextPart") }
            let file = try TnefFile(contentsOf: folder.appendingPathComponent(name.replacingOccurrences(of: ".snapshot", with: ".tnef")))
            for line in header {
                if line.hasPrefix("  Subject: ") {
                    XCTAssertEqual(String(line.dropFirst(11)), file.subject ?? "", name)
                    checked += 1
                } else if line.hasPrefix("  Date: "), let date = formatter.date(from: String(line.dropFirst(8))) {
                    // The snapshot's date is to the second.
                    let sent = file.clientSubmitTime.map { Date(timeIntervalSince1970: $0.timeIntervalSince1970.rounded(.down)) }
                    XCTAssertEqual(date, sent, name)
                    checked += 1
                }
            }
        }
        XCTAssertGreaterThan(checked, 20)
    }

    func testTwoFiles() throws {
        let file = try Self.file("jstedfast/MimeKit/two-files.tnef")
        XCTAssertEqual(0x00010000, file.version)
        XCTAssertEqual(1252, file.oemCodepage)
        XCTAssertEqual(1252, file.string8CodePage)
        XCTAssertEqual("IPM.Note", file.messageClass)
        XCTAssertEqual("two files", file.subject)
        // A PtypString8 keeps its bytes and the code page they were decoded with.
        guard case let .string8(subject)? = (file.properties + file.attributeProperties).first(where: { $0.id == 0x0037 })?.value else {
            return XCTFail("Expected a PtypString8 PidTagSubject")
        }
        XCTAssertEqual("two files", subject.string)
        XCTAssertEqual(1252, subject.codePage)
        XCTAssertEqual(Data("two files".utf8), subject.bytes)
        XCTAssertEqual([], file.issues)

        let attachment = file.attachments[0]
        XCTAssertEqual(.attachRenddata, attachment.attributes.first?.id)
        XCTAssertEqual("AUTHORS", attachment.fileName)
        XCTAssertEqual("application/octet-stream", attachment.attachMimeTag)
        XCTAssertEqual(.byValue, attachment.attachMethod)
        XCTAssertTrue(file.attributes.allSatisfy { $0.isChecksumValid })
        XCTAssertEqual("attSubject", TnefAttributeId.subject.name)
        XCTAssertEqual("0x00051234", TnefAttributeId(rawValue: 0x0005_1234).description)
    }

    /// Unicode names of named properties, and of the message's own attributes.
    func testUnicode() throws {
        let file = try Self.file("jstedfast/MimeKit/unicode-mapi-attr-name.tnef")
        XCTAssertEqual("RE: [ZGLOSZENIE] THU#29044 Aktualizacja numerów w dodatkowych panelach", file.subject)
        XCTAssertEqual("Marcin Jabłonkowski", file.senderName)
        XCTAssertTrue(file.properties.contains { $0.name?.name != nil })

        let other = try Self.file("jstedfast/MimeKit/MAPI_ATTACH_DATA_OBJ.tnef")
        XCTAssertEqual("Bodø-damer på vei!", other.subject)
    }

    /// Attached messages are TNEF streams of their own, read recursively.
    func testEmbeddedMessages() throws {
        let file = try Self.file("jstedfast/MimeKit/christmas.tnef")
        XCTAssertEqual(3, file.attachments.count)
        XCTAssertNil(file.attachments[0].embeddedMessage)

        let task = try XCTUnwrap(file.attachments[1].embeddedMessage)
        XCTAssertEqual("IPM.Task", task.messageClass)
        XCTAssertEqual("Build a train table", task.subject)
        XCTAssertEqual(.embeddedMessage, file.attachments[1].attachMethod)

        let appointment = try XCTUnwrap(file.attachments[2].embeddedMessage)
        XCTAssertEqual("IPM.Appointment", appointment.messageClass)
        XCTAssertEqual("Christmas Celebration!", appointment.subject)
        XCTAssertEqual(["kitten-playing-with-a-christmas-tree.jpg"], appointment.attachments.map { $0.fileName })
        XCTAssertEqual(file.attachments[0].data, appointment.attachments[0].data)

        // The attached message's bytes are a TNEF stream that reads the same.
        let data = try XCTUnwrap(file.attachments[1].data)
        XCTAssertEqual("Build a train table", try TnefFile(data: data).subject)
    }

    /// Properties stored only as the older attributes, such as the subject as attSubject.
    func testAttributeProperties() throws {
        let file = try Self.file("jstedfast/MimeKit/two-files.tnef")
        XCTAssertNotNil(file.attribute(.subject))
        XCTAssertNil(file.properties.first { $0.id == 0x0037 })
        XCTAssertEqual("two files", file.subject)
        XCTAssertEqual("attSubject", file.attribute(.subject)?.id.name)

        let attachment = file.attachments[0]
        let created = try XCTUnwrap(attachment.attribute(.attachCreateDate))
        XCTAssertEqual(14, created.data.count)
        XCTAssertNotNil(attachment.creationTime)
        XCTAssertEqual(attachment.attribute(.attachData)?.data, attachment.data)
    }

    func testHtmlBody() throws {
        let file = try Self.file("apache/poi/bug52400-winmail-with-attachments.dat")
        XCTAssertEqual("TNEF test message with attachments", file.subject)
        XCTAssertEqual("Gaggletest2", file.senderName)
        XCTAssertEqual(["Gaggletest2"], file.recipients.map { $0.displayName })
        XCTAssertTrue(try XCTUnwrap(file.htmlBody).contains("<html"))
        XCTAssertEqual(["scion_tc_2007_maintenanceguide.pdf", "Duke_Wave.png"], file.attachments.map { $0.fileName })
        XCTAssertEqual("image/png", file.attachments[1].attachMimeTag)
    }

    /// A damaged stream gives what can be read, and says what's wrong.
    func testDamage() throws {
        let truncated = try Self.file("jstedfast/MimeKit/panic.tnef")
        XCTAssertEqual(3, truncated.attachments.count)
        XCTAssertEqual([TnefIssue.Kind.truncated], truncated.issues.map { $0.kind })

        let garbage = try Self.file("jstedfast/MimeKit/garbage-at-end.tnef")
        XCTAssertEqual("Report.IPM.Note.IPNRN", garbage.messageClass)
        XCTAssertEqual([TnefIssue.Kind.trailingData(count: 1)], garbage.issues.map { $0.kind })

        let checksum = try Self.file("apache/poi/oom.tnef")
        XCTAssertTrue(checksum.issues.contains { if case .badChecksum = $0.kind { return true }; return false })
        XCTAssertTrue(checksum.issues.contains { $0.kind == .damagedProperties(attribute: .msgProps) })

        XCTAssertThrowsError(try TnefFile(data: Data("not tnef".utf8))) { error in
            XCTAssertEqual(.notTnef, error as? TnefError)
        }
        XCTAssertThrowsError(try TnefFile(data: Data()))
    }
}
