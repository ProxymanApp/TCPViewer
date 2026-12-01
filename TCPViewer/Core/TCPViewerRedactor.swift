//
//  TCPViewerRedactor.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 1/12/26.
//

import CryptoKit
import Foundation
import SystemConfiguration

/// Keeps what's personal out of the app log and a bug report's diagnostics. A packet tool's logs could tell someone's
/// network, the sites they visit and the devices they own, so every line goes through two passes:
/// 1. The values TCP Viewer knows (`knownValues`): this Mac's user names, its computer names and home folder, a
///    license's email, the plugged-in devices' names, UDIDs and serials.
/// 2. Whatever is shaped like something personal, whoever's it is (`shapes`): emails, URLs, host names, IP and MAC
///    addresses, UUIDs and device IDs, home folder paths, Android serials in interface IDs.
struct TCPViewerRedactor {
    private let known: [(value: String, replacement: String)]
    private let knownRegex: NSRegularExpression?

    /// `knownValues`: each value and what replaces it, as whole words in any case. Values under 3 characters are left
    /// out: they'd eat into other words.
    init(knownValues: [(String, String)] = TCPViewerRedactor.macValues()) {
        var known: [(value: String, replacement: String)] = []
        for (value, replacement) in knownValues {
            let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard value.count >= 3, !known.contains(where: { $0.value.caseInsensitiveCompare(value) == .orderedSame }) else { continue }
            known.append((value, replacement))
        }
        // Longest first: "Noah's iPhone 17" before "Noah's iPhone".
        known.sort { $0.value.count > $1.value.count }
        self.known = known
        let alternatives = known.map { NSRegularExpression.escapedPattern(for: $0.value) }.joined(separator: "|")
        knownRegex = known.isEmpty ? nil : try? NSRegularExpression(
            pattern: #"(?<![\p{L}\p{N}])(?:"# + alternatives + #")(?![\p{L}\p{N}])"#,
            options: [.caseInsensitive]
        )
    }

    /// `text` without anything personal: the known values replaced, then every `shapes` match.
    func redact(_ text: String) -> String {
        Self.shapes.reduce(replaceKnown(in: text)) { $1.apply(to: $0) }
    }

    // The known values, as whole words in any case, each by its replacement.
    private func replaceKnown(in text: String) -> String {
        guard let knownRegex else { return text }
        let ns = text as NSString
        let matches = knownRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        let result = NSMutableString(string: text)
        for match in matches.reversed() {
            let found = ns.substring(with: match.range)
            let replacement = known.first { $0.value.caseInsensitiveCompare(found) == .orderedSame }?.replacement ?? "[redacted]"
            result.replaceCharacters(in: match.range, with: replacement)
        }
        return result as String
    }

    // MARK: Shapes

    /// A pattern and what replaces each of its matches (nil keeps the match).
    struct Shape {
        let regex: NSRegularExpression
        let replacement: (String) -> String?

        init(_ pattern: String, _ replacement: @escaping (String) -> String?) {
            regex = try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
            self.replacement = replacement
        }

        init(_ pattern: String, _ fixed: String) {
            self.init(pattern) { _ in fixed }
        }

        /// `text` with every match replaced, from the end so earlier ranges stay valid.
        func apply(to text: String) -> String {
            let ns = text as NSString
            let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { return text }
            let result = NSMutableString(string: text)
            for match in matches.reversed() {
                guard let new = replacement(ns.substring(with: match.range)) else { continue }
                result.replaceCharacters(in: match.range, with: new)
            }
            return result as String
        }
    }

    /// Order matters: emails and URLs before host names, UUIDs before addresses, addresses before host names.
    static let shapes: [Shape] = [
        Shape(#"[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#, "[email]"),
        Shape(#"\b[a-z][a-z0-9+.-]{1,15}://[^\s"'<>)]+"#, "[URL]"),
        // An Android device's interface ID holds its serial ("adb:R58M123ABC").
        Shape(#"\badb:[^\s,;:)"'\]]+"#, "adb:[serial]"),
        // A UUID (license device IDs, simulators), an iPhone's 8-16 UDID, an old 40-hex one.
        Shape(#"\b[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}\b"#, "[UUID]"),
        Shape(#"\b[0-9A-F]{8}-[0-9A-F]{16}\b"#, "[UDID]"),
        Shape(#"\b[0-9A-F]{40}\b"#, "[UDID]"),
        // Anything in a home folder or on another volume, to the end of the line or a closing quote: folder and file
        // names hold spaces, and can say whose network a capture is. Then a home folder alone.
        Shape(#"(?:(?<![\w.~])~|/Users/(?!Shared/)[^/\s"'’”]+)/[^\n"'’”]+"#, "~/[path]"),
        Shape(#"/Users/(?!Shared/)[^/\s"'’”]+"#, "~"),
        Shape(#"/Volumes/[^\n"'’”]+"#, "/Volumes/[path]"),
        // Not a version written as such ("version 4.6.9.1", "v1.2.3.4"); a bare four-part version reads as an address.
        Shape(#"(?<![\d.])(?<!version )(?<!v)\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}(?![\d]|\.\d)"#, ipv4),
        // Colon-separated hex groups: IPv6 addresses (checked in `ipv6`, so times like 14:03:22 stay) and MAC addresses.
        Shape(#"(?<![\w:.%])(?:[0-9A-F]{0,4}:){2,7}[0-9A-F]{0,4}(?:%[\w]+)?(?![\w:])"#, ipv6),
        Shape(#"\b(?:[0-9A-F]{2}-){5}[0-9A-F]{2}\b"#, "[MAC]"),
        // Bonjour names ("Noahs-MacBook-Pro.local") come from a computer's or device's name.
        Shape(#"\b[A-Z0-9][A-Z0-9-]*\.local\b\.?"#, "[host].local"),
        // Host names under common top-level domains: the sites a capture saw. Not a bundle ID ("com.proxyman.tcpviewer"),
        // which starts with the domain, nor a file name ("Info.plist").
        Shape(#"\b(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+(?:com|net|org|io|dev|ai|co|me|info|biz|edu|gov|cloud|xyz|tv|us|uk|de|fr|jp|cn|vn|ru|in|br|au|ca|nl|es|it|kr|tw|sg|ch|se)\b(?!\.?[\w-])"#, "[host]"),
    ]

    /// Loopback and unspecified addresses stay; link-local and private addresses say which they are.
    static func ipv4(_ address: String) -> String? {
        let octets = address.split(separator: ".").compactMap { Int($0) }
        guard octets.count == 4, octets.allSatisfy({ $0 <= 255 }) else { return nil }
        switch (octets[0], octets[1]) {
        case (127, _), (0, _): return nil
        case (169, 254): return "[IPv4 link-local]"
        case (10, _), (192, 168): return "[IPv4 private]"
        case (172, let second) where (16...31).contains(second): return "[IPv4 private]"
        default: return "[IPv4]"
        }
    }

    /// An IPv6 address has eight groups or "::"; a MAC address six groups of one or two digits (arp leaves out
    /// leading zeros: "0:1a:2b:3:4d:5e"); "::1" stays.
    static func ipv6(_ candidate: String) -> String? {
        let address = candidate.split(separator: "%", maxSplits: 1).first.map(String.init) ?? candidate
        let groups = address.split(separator: ":", omittingEmptySubsequences: false)
        if groups.count == 6, groups.allSatisfy({ (1...2).contains($0.count) }) { return "[MAC]" }
        guard groups.count == 8 || address.contains("::"), groups.contains(where: { !$0.isEmpty }),
              !address.contains(":::") else { return nil }
        if address == "::1" { return nil }
        return address.lowercased().hasPrefix("fe80:") ? "[IPv6 link-local]" : "[IPv6]"
    }

    // MARK: Known values

    /// This Mac's own: its home folder, the user's names, the computer's names.
    static func macValues(
        userName: String = NSUserName(),
        fullUserName: String = NSFullUserName(),
        home: String = NSHomeDirectory(),
        computerNames: [String] = computerNames()
    ) -> [(String, String)] {
        [(home, "~"), (fullUserName, "[user]"), (userName, "[user]")] + computerNames.map { ($0, "[mac]") }
    }

    /// "Noah's MacBook Pro" and its Bonjour name, "Noahs-MacBook-Pro".
    static func computerNames() -> [String] {
        [SCDynamicStoreCopyComputerName(nil, nil) as String?, SCDynamicStoreCopyLocalHostName(nil) as String?].compactMap { $0 }
    }

    /// How diagnostics name a device without its name, UDID or serial: its kind and 4 hex digits of the ID hashed with
    /// this Mac's random salt ("iPhone#7f3a"), the same in every report from this Mac and meaningless anywhere else.
    static func deviceTag(kind: String, id: String, salt: String = deviceTagSalt) -> String {
        let digits = SHA256.hash(data: Data((salt + id).utf8)).prefix(2).map { String(format: "%02x", $0) }.joined()
        return "\(kind.replacingOccurrences(of: " ", with: "_"))#\(digits)"
    }

    /// Made once per Mac and never sent anywhere.
    static let deviceTagSalt: String = {
        let key = "TCPViewerDiagnosticsDeviceTagSalt"
        if let salt = UserDefaults.standard.string(forKey: key), !salt.isEmpty { return salt }
        let salt = UUID().uuidString
        UserDefaults.standard.set(salt, forKey: key)
        return salt
    }()
}
