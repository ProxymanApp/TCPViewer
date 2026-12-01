//
//  BugReportViewModel.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 1/12/26.
//

import AppKit

protocol BugReportViewModelDelegate: AnyObject {
    /// Anything the sheet shows changed: render it again.
    func bugReportViewModelDidChange(_ viewModel: BugReportViewModel)
}

/// What the Report a Bug sheet holds while it's open: the description, the email, pictures and movies (the window's
/// screenshot first) and whether to attach the diagnostics; then sending it, or opening a GitHub issue instead.
final class BugReportViewModel {
    enum Phase: Equatable {
        case editing
        /// How much of the report went out, 0…1.
        case sending(Double)
        case sent
    }

    static let emailDefaultsKey = "TCPViewerBugReportEmail"
    /// Each sheet's temporary folder: "TCPViewer-Bug-Report-<id>".
    static let folderPrefix = BugReportSubmission.temporaryPrefix
    static let screenshotName = "TCP Viewer Window.png"

    weak var delegate: BugReportViewModelDelegate?

    var description = "" { didSet { notify() } }
    var email: String { didSet { notify() } }
    var includesDiagnostics = true { didSet { notify() } }
    private(set) var attachments: [BugReportSubmission.Attachment] = []
    private(set) var phase = Phase.editing
    private(set) var error: String?
    /// Screenshots being saved: they join the attachments in a moment.
    private(set) var pendingScreenshots = 0

    let folder: URL
    private let sender: BugReportSender?
    private let defaults: UserDefaults
    private let fileManager: FileManager
    /// The diagnostics as they are now, redacted; calls back on the main queue.
    private let collectDiagnostics: (@escaping ([String: String]) -> Void) -> Void
    private let environment: () -> [String]
    private let openURL: (URL) -> Void
    private let revealInFinder: ([URL]) -> Void
    private let fileQueue = DispatchQueue(label: "com.proxyman.tcpviewer.BugReportFiles", qos: .userInitiated)
    private var operation: BugReportSendOperation?
    private var closed = false
    /// What Show Files showed: sent as it was, so what the user saw is what goes.
    private var shownDiagnostics: [String: String]?
    private var screenshotCount = 0

    init(
        email: String,
        sender: BugReportSender?,
        collectDiagnostics: @escaping (@escaping ([String: String]) -> Void) -> Void,
        environment: @escaping () -> [String],
        defaults: UserDefaults = .standard,
        fileManager: FileManager = .default,
        openURL: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) },
        revealInFinder: @escaping ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) }
    ) {
        self.email = email
        self.sender = sender
        self.collectDiagnostics = collectDiagnostics
        self.environment = environment
        self.defaults = defaults
        self.fileManager = fileManager
        self.openURL = openURL
        self.revealInFinder = revealInFinder
        folder = fileManager.temporaryDirectory.appendingPathComponent(Self.folderPrefix + UUID().uuidString, isDirectory: true)
        Self.removeLeftovers(fileManager: fileManager)
    }

    /// The email the sheet starts with: the last one used, else the license's.
    static func initialEmail(defaults: UserDefaults = .standard, licenseEmail: String?) -> String {
        defaults.string(forKey: emailDefaultsKey) ?? licenseEmail ?? ""
    }

    var submission: BugReportSubmission {
        BugReportSubmission(email: email, description: description, attachments: attachments, diagnostics: nil)
    }

    var isSending: Bool {
        if case .sending = phase { return true }
        return false
    }

    /// Why Send is off, for its tooltip; nil when it's on.
    var sendProblem: String? {
        if sender == nil { return "This build of TCP Viewer can't send reports. Use Open GitHub Issue instead." }
        if pendingScreenshots > 0 { return "Saving the window's screenshot…" }
        return submission.problem
    }

    var canAddAttachments: Bool { attachments.count + pendingScreenshots < BugReportSubmission.maxAttachments }

    // MARK: Attachments

    /// Adds a screenshot of the window, saved as a PNG off the main queue (a large Retina window takes a few hundred
    /// milliseconds to encode); it comes first the first time, last after that.
    func addScreenshot(_ image: CGImage) {
        guard !closed, canAddAttachments else { return }
        screenshotCount += 1
        let name = screenshotCount == 1 ? Self.screenshotName : "TCP Viewer Window \(screenshotCount).png"
        let url = folder.appendingPathComponent(name)
        let isFirst = screenshotCount == 1
        pendingScreenshots += 1
        notify()
        fileQueue.async { [weak self, folder, fileManager] in
            let saved = (try? fileManager.createDirectory(at: folder, withIntermediateDirectories: true)) != nil
                && BugReportWindowSnapshot.pngData(image).map { (try? $0.write(to: url)) != nil } == true
            let attachment = saved ? BugReportSubmission.Attachment.file(at: url) : nil
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.closed else { return }
                self.pendingScreenshots -= 1
                if let attachment {
                    if isFirst { self.attachments.insert(attachment, at: 0) } else { self.attachments.append(attachment) }
                } else {
                    self.error = "TCP Viewer couldn't save the window's screenshot."
                }
                self.notify()
            }
        }
    }

    /// Adds the images and videos that fit and says why each of the others wasn't added.
    func add(_ urls: [URL]) {
        error = nil
        var refused: [String] = [], tooMany: [String] = [], tooBig: [String] = []
        for url in urls {
            guard let attachment = BugReportSubmission.Attachment.file(at: url) else {
                refused.append(url.lastPathComponent)
                continue
            }
            guard !attachments.contains(where: { $0.url == attachment.url }) else { continue }
            guard attachments.count + pendingScreenshots < BugReportSubmission.maxAttachments else {
                tooMany.append(attachment.name)
                continue
            }
            guard submission.attachmentBytes + attachment.bytes <= BugReportSubmission.maxAttachmentBytes else {
                tooBig.append(attachment.name)
                continue
            }
            attachments.append(attachment)
        }
        let quoted = { (names: [String]) in names.map { "“\($0)”" }.joined(separator: ", ") }
        let problems = [
            refused.isEmpty ? nil : "Only images or videos can be attached: \(quoted(refused)).",
            tooMany.isEmpty ? nil : "\(BugReportSubmission.maxAttachments) files at most: \(quoted(tooMany)) not added.",
            tooBig.isEmpty ? nil : "Over \(BugReportSubmission.maxAttachmentBytes / 1024 / 1024) MB all together: \(quoted(tooBig)) not added.",
        ].compactMap { $0 }
        if !problems.isEmpty { error = problems.joined(separator: " ") }
        notify()
    }

    // Removes an attachment (its tile's remove button).
    func remove(id: BugReportSubmission.Attachment.ID) {
        attachments.removeAll { $0.id == id }
        error = nil
        notify()
    }

    // MARK: Sending

    // Sends the report, with the diagnostics when allowed (the ones Show Files showed, if it did).
    func send() {
        guard sendProblem == nil, !isSending, let sender else { return }
        defaults.set(submission.trimmedEmail, forKey: Self.emailDefaultsKey)
        error = nil
        phase = .sending(0)
        notify()
        let report = submission
        guard includesDiagnostics else { return start(report, with: sender) }
        if let shownDiagnostics { return start(report, diagnostics: shownDiagnostics, with: sender) }
        collectDiagnostics { [weak self] files in
            self?.start(report, diagnostics: files, with: sender)
        }
    }

    // Hands the report to the sender and follows its progress to Report Sent or an error.
    private func start(_ report: BugReportSubmission, diagnostics: [String: String]? = nil, with sender: BugReportSender) {
        guard !closed, isSending else { return }
        var report = report
        report.diagnostics = diagnostics
        operation = sender.send(report, progress: { [weak self] fraction in
            guard let self, self.isSending else { return }
            self.phase = .sending(fraction)
            self.notify()
        }, completion: { [weak self] result in
            guard let self, !self.closed else { return }
            self.operation = nil
            switch result {
            case .success(let id):
                TCPViewerAppLog.shared.info("bug-report", "sent report \(id)")
                self.phase = .sent
            case .failure(.cancelled):
                self.phase = .editing
            case .failure(let error):
                TCPViewerAppLog.shared.error("bug-report", "not sent: \(error.localizedDescription)")
                self.error = error.localizedDescription
                self.phase = .editing
            }
            self.notify()
        })
    }

    // MARK: Diagnostics and GitHub

    /// Show Files: the diagnostics exactly as they'd be sent (Send sends this very snapshot), written to this sheet's
    /// folder and shown in Finder.
    func showDiagnostics() {
        collectDiagnostics { [weak self] files in
            guard let self, !self.closed else { return }
            self.shownDiagnostics = files
            let directory = self.folder.appendingPathComponent("Diagnostics", isDirectory: true)
            self.fileQueue.async { [weak self, fileManager = self.fileManager] in
                let urls = try? Self.write(files, to: directory, fileManager: fileManager)
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.closed else { return }
                    guard let urls else {
                        self.error = "TCP Viewer couldn't save the diagnostics to show them."
                        return self.notify()
                    }
                    self.revealInFinder(urls.isEmpty ? [directory] : urls)
                }
            }
        }
    }

    // Writes the diagnostics as text files into `directory` (emptied first) and returns them.
    static func write(_ files: [String: String], to directory: URL, fileManager: FileManager) throws -> [URL] {
        try? fileManager.removeItem(at: directory)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return try files.sorted { $0.key < $1.key }.map { name, text in
            // The names are ours, but never let one leave the folder.
            let url = directory.appendingPathComponent((name as NSString).lastPathComponent)
            try text.write(to: url, atomically: true, encoding: .utf8)
            return url
        }
    }

    /// GitHub's New Issue page, filled in; the attachments shown in Finder to drag onto it.
    func openGitHubIssue() {
        let issue = BugReportGitHubIssue(description: description, environment: environment(),
                                         redactor: TCPViewerRedactor())
        openURL(issue.url)
        if !attachments.isEmpty { revealInFinder(attachments.map(\.url)) }
    }

    // MARK: Closing

    /// The sheet closed: stops a report on its way and removes its files, at once, or after ten minutes when Finder
    /// shows them for a GitHub issue (the next sheet removes them if the app quits meanwhile).
    func close(keepFiles: Bool) {
        guard !closed else { return }
        closed = true
        operation?.cancel()
        operation = nil
        let folder = folder, fileManager = fileManager
        guard keepFiles else {
            fileQueue.async { try? fileManager.removeItem(at: folder) }
            return
        }
        fileQueue.asyncAfter(deadline: .now() + 600) { try? fileManager.removeItem(at: folder) }
    }

    /// Folders and upload bodies earlier sheets left behind over an hour ago (a GitHub issue's files, a report on its
    /// way when the app quit).
    static func removeLeftovers(fileManager: FileManager, now: Date = Date()) {
        let temporary = fileManager.temporaryDirectory
        let hourAgo = now.addingTimeInterval(-3600)
        let entries = (try? fileManager.contentsOfDirectory(at: temporary, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for entry in entries where entry.lastPathComponent.hasPrefix(folderPrefix) {
            let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if modified < hourAgo { try? fileManager.removeItem(at: entry) }
        }
    }

    // Tells the sheet to render again.
    private func notify() {
        delegate?.bugReportViewModelDidChange(self)
    }
}
