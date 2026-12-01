//
//  BugReportGitHubIssue.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 1/12/26.
//

import Foundation

/// Open GitHub Issue: TCP Viewer's New Issue page on GitHub, filled in with the description and a generic
/// environment (versions and the Mac's model, never a name, address or path). The user reviews it and submits it
/// from their own account; nothing is sent before that. Attachments can't go in a link: Finder shows them to drag in.
struct BugReportGitHubIssue: Equatable {
    static let tracker = URL(string: "https://github.com/ProxymanApp/TCPViewer")!
    /// GitHub answers 414 above about 8 KB of URL: a longer report loses its end (the environment, first, stays).
    static let maxURLLength = 8000

    let title: String
    let body: String
    let url: URL
    /// The body didn't fit in the link: the page has its beginning only.
    let shortened: Bool

    /// `description` is redacted with `redactor` first, like the diagnostics.
    init(description: String, environment: [String], redactor: TCPViewerRedactor) {
        let text = redactor.redact(description.trimmingCharacters(in: .whitespacesAndNewlines))
        let firstLine = text.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? ""
        let short = firstLine.count > 70 ? String(firstLine.prefix(69)).trimmingCharacters(in: .whitespaces) + "…" : firstLine
        title = short.isEmpty ? "[Bug] Bug report" : short.lowercased().hasPrefix("[bug") ? short : "[Bug] \(short)"
        body = [
            "**Environment**\n" + environment.map { "- \($0)" }.joined(separator: "\n"),
            "**What happened**\n" + text,
            "_Reported from TCP Viewer's Report a Bug window._",
        ].joined(separator: "\n\n")

        if let url = Self.newIssue(title: title, body: body), url.absoluteString.count <= Self.maxURLLength {
            self.url = url
            shortened = false
        } else {
            // The longest beginning of the body that fits, with a note where it was cut.
            let note = "\n\n…\n\n_Shortened to fit GitHub's link._"
            var low = 0, high = body.count
            while low < high {
                let mid = (low + high + 1) / 2
                let fits = Self.newIssue(title: title, body: String(body.prefix(mid)) + note)
                    .map { $0.absoluteString.count <= Self.maxURLLength } ?? false
                if fits { low = mid } else { high = mid - 1 }
            }
            url = Self.newIssue(title: title, body: String(body.prefix(low)) + note) ?? Self.tracker
            shortened = true
        }
    }

    /// The New Issue page with these fields. Every character but unreserved ASCII is escaped: a "+" left as is reads
    /// as a space, and "&" or "#" would end the field.
    static func newIssue(title: String, body: String) -> URL? {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        func escape(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "" }
        return URL(string: tracker.absoluteString + "/issues/new?labels=bug&title=\(escape(title))&body=\(escape(body))")
    }
}
