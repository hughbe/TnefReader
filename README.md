# TnefReader

A Swift reader for TNEF streams, as [MS-OXTNEF](https://learn.microsoft.com/en-us/openspecs/exchange_server_protocols/ms-oxtnef/) defines them: the `winmail.dat` (`application/ms-tnef`) attachments Outlook and Exchange add to email, which hold the message's formatting, its attachments and, for meeting requests and tasks, their details.

It reads what it can of damaged streams rather than failing, and lists what it found in `issues` for forensic use. Every attribute is kept as stored, with its offset and checksum.

## Installation

```swift
.package(url: "https://github.com/hughbe/TnefReader", from: "1.0.0")
```

## Usage

```swift
import MAPI
import TnefReader

let file = try TnefFile(contentsOf: url)   // Or TnefFile(data:), such as a winmail.dat attachment's body

for attachment in file.attachments {
    print(attachment.fileName ?? "-", attachment.data?.count ?? 0)

    // An attached message, such as a forwarded email or a task, is a TNEF stream of its own.
    if let message = attachment.embeddedMessage {
        print(message.subject ?? "-")
    }
}
```

A `TnefFile` is a [SwiftMAPI](https://github.com/hughbe/SwiftMAPI) `MessageStorage`, as MsgReader's messages are, so SwiftMAPI's accessors read it:

```swift
file.subject
file.messageClass        // "IPM.Note", "IPM.Appointment", ...
file.htmlBody            // PidTagBodyHtml, or the HTML Outlook keeps inside the RTF body
file.rtfBody             // The decompressed RTF body
file.recipients.map { $0.displayName }

// The inline image an HTML body refers to.
let image = file.attachment(contentId: "cid:image001.png@01D2951D.C5191030")
```

A property comes from the MAPI properties in the stream (`attMsgProps`, `attAttachment`, `attRecipTable`) or, if they don't have it, from the older attribute that holds the same information, such as `attSubject` for PidTagSubject or `attAttachData` for an attachment's contents.

### For forensic use

```swift
file.issues               // Wrong checksums, truncation, data after the last attribute, damaged property lists

for attribute in file.attributes + file.attachments.flatMap(\.attributes) {
    print(attribute.offset, attribute.id, attribute.data.count, attribute.isChecksumValid)
}

file.properties           // The MAPI properties exactly as stored, named properties with their names
file.attributeProperties  // The properties read from the other attributes
file.key                  // The header's legacy key
file.oemCodepage          // attOemCodepage as stored
file.string8CodePage      // The code page 8-bit text is decoded with: attOemCodepage if it can, else Windows-1252
```

A PtypString8 value is SwiftMAPI's `String8`: its text, its bytes as stored and the code page, so `string(codePage:)` can decode it again when a stream names the wrong code page. Text is decoded with [CodePages](https://github.com/hughbe/CodePages), the same way on every platform, as MsgReader does.

## Testing

The tests compare what it reads with what other readers read from the same files: the attachments, RTF, HTML and text bodies the `tnef` tool extracted from [MimeKit](https://github.com/jstedfast/MimeKit)'s samples (MIT licence), and those of [Apache POI](https://github.com/apache/poi)'s samples (Apache 2.0 licence). Those samples are in `Tests/TnefReaderTests/Samples`, in folders named for where they come from.

Fuzz tests damage real streams and use the whole API on the result. For a long run:

```bash
FUZZ_ITERATIONS=100000 swift test -c release --filter FuzzTests
```
