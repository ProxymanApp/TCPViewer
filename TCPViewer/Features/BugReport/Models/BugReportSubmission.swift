//
//  BugReportSubmission.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 1/12/26.
//

import Foundation

/// The Report a Bug sheet's report, as the server's `POST /api/bug-reports` takes it: a description, the reporter's
/// email, pictures and movies, and the diagnostics when the user allows them.
struct BugReportSubmission: Equatable {
    /// A picture or movie on disk.
    struct Attachment: Equatable, Identifiable {
        let id: UUID
        let url: URL
        /// What the email calls it: "TCP Viewer Window.png".
        let name: String
        let bytes: Int
        let media: BugReportMedia

        init(id: UUID = UUID(), url: URL, name: String, bytes: Int, media: BugReportMedia) {
            self.id = id
            self.url = url
            self.name = name
            self.bytes = bytes
            self.media = media
        }

        /// A regular file whose first bytes are a picture or movie the server takes; nil for anything else (scripts,
        /// apps, archives, folders, pipes…), whatever its name says.
        static func file(at url: URL) -> Attachment? {
            let resolved = url.resolvingSymlinksInPath()
            guard let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, let bytes = values.fileSize, bytes > 0,
                  let handle = try? FileHandle(forReadingFrom: resolved) else {
                return nil
            }
            defer { try? handle.close() }
            guard let head = try? handle.read(upToCount: BugReportMedia.sniffBytes), let media = BugReportMedia(head) else {
                return nil
            }
            return Attachment(url: resolved, name: url.lastPathComponent, bytes: bytes, media: media)
        }
    }

    /// What every temporary file and folder of a report starts with, so a later sheet removes those a quit left.
    static let temporaryPrefix = "TCPViewer-Bug-Report-"

    /// The server's limits.
    static let maxAttachmentBytes = 50 * 1024 * 1024
    static let maxAttachments = 10
    static let maxDescriptionLength = 10_000
    /// The diagnostics' JSON, under the server's 2 MB per field.
    static let maxDiagnosticsBytes = 1_900_000

    var email: String
    var description: String
    var attachments: [Attachment]
    /// File name → text, only when the user allowed them.
    var diagnostics: [String: String]?

    var attachmentBytes: Int { attachments.reduce(0) { $0 + $1.bytes } }

    var trimmedEmail: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Roughly what the server takes: something@domain.tld, no spaces.
    static func isEmail(_ value: String) -> Bool {
        let email = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return email.count <= 254
            && email.range(of: #"^[^\s@<>()\[\]",;:\\]{1,64}@[^\s@<>()\[\]",;:\\.]+(\.[^\s@<>()\[\]",;:\\.]+)+$"#,
                           options: .regularExpression) != nil
    }

    /// What's missing before it can be sent, for the Send button's tooltip; nil when it can be sent.
    var problem: String? {
        if description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Describe the bug." }
        // UTF-16 code units, as the server counts them (an emoji is two or more).
        if description.utf16.count > Self.maxDescriptionLength { return "The description is too long." }
        if !Self.isEmail(email) { return "Enter your email address." }
        if attachments.count > Self.maxAttachments { return "Attach \(Self.maxAttachments) files at most." }
        if attachmentBytes > Self.maxAttachmentBytes { return "Attachments can be 50 MB at most, all together." }
        return nil
    }

    /// The diagnostics as the server wants them: a JSON object of text files. While it's too big, the longest file
    /// loses its oldest lines (a log's newest lines are at its end).
    static func diagnosticsJSON(_ files: [String: String], maxBytes: Int = maxDiagnosticsBytes) -> String? {
        var files = files
        while true {
            guard let data = try? JSONSerialization.data(withJSONObject: files, options: [.sortedKeys]) else { return nil }
            if data.count <= maxBytes { return String(decoding: data, as: UTF8.self) }
            guard let (name, text) = files.max(by: { $0.value.utf8.count < $1.value.utf8.count }), text.count > 1 else {
                return nil
            }
            // Drop at least a quarter at a time, and restart at a line's beginning.
            let excess = data.count - maxBytes
            var kept = text.suffix(max(0, text.count - max(excess, text.count / 4)))
            if let newline = kept.firstIndex(of: "\n") { kept = kept[kept.index(after: newline)...] }
            files[name] = "…\n" + kept
        }
    }
}

/// What the server accepts, recognized from a file's first bytes as the server does: never by its name or type.
enum BugReportMedia: String, Equatable {
    case png, jpeg, gif, webp, heic, avif, mov, mp4

    static let sniffBytes = 16

    init?(_ head: Data) {
        let bytes = [UInt8](head.prefix(Self.sniffBytes))
        func ascii(_ range: Range<Int>) -> String? {
            bytes.count >= range.upperBound ? String(decoding: bytes[range], as: UTF8.self) : nil
        }
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { self = .png; return }
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { self = .jpeg; return }
        if ascii(0..<6) == "GIF87a" || ascii(0..<6) == "GIF89a" { self = .gif; return }
        if ascii(0..<4) == "RIFF", ascii(8..<12) == "WEBP" { self = .webp; return }
        // An ISO base media file: an `ftyp` box first, at least 16 bytes long (the server's rule too).
        guard ascii(4..<8) == "ftyp", let brand = ascii(8..<12),
              bytes.prefix(4).reduce(UInt32(0), { $0 << 8 | UInt32($1) }) >= 16 else { return nil }
        switch brand {
        case "heic", "heix", "heim", "heis", "hevc", "hevx", "hevm", "hevs", "mif1", "msf1": self = .heic
        case "avif", "avis": self = .avif
        case "qt  ": self = .mov
        case "isom", "iso2", "iso3", "iso4", "iso5", "iso6", "mp41", "mp42", "avc1", "M4V ", "M4VH", "M4VP", "MSNV", "dash":
            self = .mp4
        default: return nil
        }
    }

    var isVideo: Bool { self == .mov || self == .mp4 }

    var mimeType: String {
        switch self {
        case .png: "image/png"
        case .jpeg: "image/jpeg"
        case .gif: "image/gif"
        case .webp: "image/webp"
        case .heic: "image/heic"
        case .avif: "image/avif"
        case .mov: "video/quicktime"
        case .mp4: "video/mp4"
        }
    }
}
