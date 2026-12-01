//
//  BugReportViewModelTests.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 1/12/26.
//

import Foundation
import Testing
@testable import TCPViewer

struct BugReportViewModelTests {
    private func makeViewModel(sender: BugReportSender? = nil, opened: @escaping (URL) -> Void = { _ in },
                               revealed: @escaping ([URL]) -> Void = { _ in }) -> BugReportViewModel {
        BugReportViewModel(email: "someone@example.com", sender: sender, collectDiagnostics: { $0([:]) },
                           environment: { ["TCP Viewer 1.23.0 (123), Free"] },
                           defaults: UserDefaults(suiteName: "BugReportViewModelTests-\(UUID().uuidString)")!,
                           openURL: opened, revealInFinder: revealed)
    }

    @Test func addsImagesAndSaysWhyOtherFilesWerent() throws {
        let folder = try BugReportSubmissionTests.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let picture = folder.appendingPathComponent("a.png")
        try BugReportSubmissionTests.png.write(to: picture)
        let script = folder.appendingPathComponent("install.sh")
        try Data("#!/bin/sh\n".utf8).write(to: script)
        let viewModel = makeViewModel()

        viewModel.add([picture, script, picture])

        #expect(viewModel.attachments.map(\.name) == ["a.png"])
        #expect(viewModel.error == "Only images or videos can be attached: “install.sh”.")
        viewModel.remove(id: viewModel.attachments[0].id)
        #expect(viewModel.attachments.isEmpty)
        #expect(viewModel.error == nil)
    }

    @Test func keepsToTenFilesAndFiftyMegabytes() throws {
        let folder = try BugReportSubmissionTests.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let pictures = try (1...11).map { index -> URL in
            let url = folder.appendingPathComponent("\(index).png")
            try BugReportSubmissionTests.png.write(to: url)
            return url
        }
        let viewModel = makeViewModel()
        viewModel.add(pictures)
        #expect(viewModel.attachments.count == BugReportSubmission.maxAttachments)
        #expect(viewModel.error == "10 files at most: “11.png” not added.")
        #expect(!viewModel.canAddAttachments)

        let big = folder.appendingPathComponent("big.png")
        FileManager.default.createFile(atPath: big.path, contents: BugReportSubmissionTests.png)
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: UInt64(BugReportSubmission.maxAttachmentBytes + 1))
        try handle.close()
        let other = makeViewModel()
        other.add([big])
        #expect(other.attachments.isEmpty)
        #expect(other.error == "Over 50 MB all together: “big.png” not added.")
    }

    @Test func aBuildWithoutTheKeyOffersGitHubInstead() throws {
        let folder = try BugReportSubmissionTests.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let picture = folder.appendingPathComponent("a.png")
        try BugReportSubmissionTests.png.write(to: picture)
        var opened: URL?
        var revealed: [URL] = []
        let viewModel = makeViewModel(opened: { opened = $0 }, revealed: { revealed = $0 })
        viewModel.description = "Crash when I stop a capture"
        viewModel.add([picture])

        #expect(viewModel.sendProblem == "This build of TCP Viewer can't send reports. Use Open GitHub Issue instead.")
        viewModel.send()
        #expect(viewModel.phase == .editing)

        viewModel.openGitHubIssue()
        #expect(opened?.absoluteString.hasPrefix("https://github.com/ProxymanApp/TCPViewer/issues/new?labels=bug&title=%5BBug%5D%20Crash") == true)
        #expect(revealed == viewModel.attachments.map(\.url))
    }

    @Test func sendNeedsADescriptionAndAnEmail() {
        let sender = BugReportSender(baseURL: URL(string: "https://api.example.test")!, key: String(repeating: "k", count: 32),
                                     appVersion: "1.0", appBuild: "1")
        let viewModel = makeViewModel(sender: sender)
        #expect(viewModel.sendProblem == "Describe the bug.")
        viewModel.description = "It froze"
        #expect(viewModel.sendProblem == nil)
        viewModel.email = "nobody"
        #expect(viewModel.sendProblem == "Enter your email address.")
    }

    @Test func leftoverFoldersOlderThanAnHourAreRemoved() throws {
        let fileManager = FileManager.default
        let old = fileManager.temporaryDirectory.appendingPathComponent(BugReportViewModel.folderPrefix + "old-\(UUID().uuidString)")
        let fresh = fileManager.temporaryDirectory.appendingPathComponent(BugReportViewModel.folderPrefix + "fresh-\(UUID().uuidString)")
        try fileManager.createDirectory(at: old, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: fresh, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: fresh) }
        try fileManager.setAttributes([.modificationDate: Date().addingTimeInterval(-7200)], ofItemAtPath: old.path)

        BugReportViewModel.removeLeftovers(fileManager: fileManager)

        #expect(!fileManager.fileExists(atPath: old.path))
        #expect(fileManager.fileExists(atPath: fresh.path))
    }
}
