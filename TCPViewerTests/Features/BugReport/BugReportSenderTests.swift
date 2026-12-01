//
//  BugReportSenderTests.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 1/12/26.
//

import CryptoKit
import Foundation
import Testing
@testable import TCPViewer

/// Answers the sender's requests from a script, recording what it sent (body files are read as they're sent).
private final class ScriptedTransport: BugReportTransport {
    struct Sent {
        let request: URLRequest
        let body: Data?
    }

    private let lock = NSLock()
    private var responses: [(status: Int, json: String)]
    private(set) var sent: [Sent] = []

    init(_ responses: [(Int, String)]) {
        self.responses = responses
    }

    var requests: [Sent] { lock.withLock { sent } }

    func send(_ request: URLRequest, bodyFile: URL?, progress: @escaping (Double) -> Void,
              completion: @escaping (Data?, HTTPURLResponse?, Error?) -> Void) -> () -> Void {
        let body = bodyFile.flatMap { try? Data(contentsOf: $0) }
        let next = lock.withLock { () -> (Int, String) in
            sent.append(Sent(request: request, body: body))
            return responses.isEmpty ? (500, "{}") : responses.removeFirst()
        }
        if bodyFile != nil { progress(1) }
        let response = HTTPURLResponse(url: request.url!, statusCode: next.0, httpVersion: nil, headerFields: nil)
        DispatchQueue.global().async { completion(Data(next.1.utf8), response, nil) }
        return {}
    }
}

struct BugReportSenderTests {
    static let key = String(repeating: "k", count: 40)
    static let challenge = #"{"challenge":"abc.123","difficulty":8}"#

    private func makeSender(_ transport: ScriptedTransport) -> BugReportSender {
        BugReportSender(baseURL: URL(string: "https://api.example.test")!, key: Self.key, appVersion: "1.23.0", appBuild: "123",
                        osVersion: "27.2 (26B123)", transport: transport)
    }

    private func send(_ sender: BugReportSender, _ report: BugReportSubmission) async -> Result<String, BugReportError> {
        await withCheckedContinuation { continuation in
            sender.send(report) { continuation.resume(returning: $0) }
        }
    }

    private func report(attachments: [BugReportSubmission.Attachment] = []) -> BugReportSubmission {
        BugReportSubmission(email: " someone@example.com ", description: "It crashed", attachments: attachments,
                            diagnostics: ["app.txt": "TCP Viewer 1.23.0"])
    }

    @Test func sendsASignedReportWithASolvedChallengeFieldsBeforeFiles() async throws {
        let folder = try BugReportSubmissionTests.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let picture = folder.appendingPathComponent("shot \"1\".png")
        try BugReportSubmissionTests.png.write(to: picture)
        let attachment = try #require(BugReportSubmission.Attachment.file(at: picture))
        let transport = ScriptedTransport([(200, Self.challenge), (201, #"{"id":"report-1"}"#)])

        let result = await send(makeSender(transport), report(attachments: [attachment]))

        #expect(result == .success("report-1"))
        let requests = transport.requests
        #expect(requests.count == 2)
        #expect(requests[0].request.url?.path == "/api/bug-reports/challenge")
        #expect(requests[0].request.value(forHTTPHeaderField: BugReportSender.clientHeader) == "1.23.0")
        #expect(requests[0].request.value(forHTTPHeaderField: BugReportSender.signatureHeader) == nil)

        let upload = requests[1]
        #expect(upload.request.url?.path == "/api/bug-reports")
        #expect(upload.request.value(forHTTPHeaderField: BugReportSender.clientHeader) == "1.23.0")
        let body = String(decoding: try #require(upload.body), as: UTF8.self)
        let solution = try #require(Self.field("solution", in: body))
        // The solution's hash has the challenge's zero bits, and the signature covers both.
        #expect(BugReportSender.leadingZeroBits(SHA256.hash(data: Data("abc.123.\(solution)".utf8))) >= 8)
        #expect(upload.request.value(forHTTPHeaderField: BugReportSender.signatureHeader)
                == BugReportSender.signature(challenge: "abc.123", solution: solution, key: Self.key))
        #expect(Self.field("email", in: body) == "someone@example.com")
        #expect(Self.field("appBuild", in: body) == "123")
        #expect(Self.field("osVersion", in: body) == "27.2 (26B123)")
        #expect(Self.field("diagnostics", in: body) == #"{"app.txt":"TCP Viewer 1.23.0"}"#)
        // Fields come before the file, whose name can't break out of its header.
        let fileHeader = try #require(body.range(of: #"name="attachments"; filename="shot _1_.png""#))
        #expect(try #require(body.range(of: "name=\"diagnostics\"")).lowerBound < fileHeader.lowerBound)
        #expect(body.contains("Content-Type: image/png"))
    }

    @Test func asksForANewChallengeOnceWhenTheFirstFailed() async {
        let failed = #"{"code":"challenge_failed","message":"expired"}"#
        let transport = ScriptedTransport([(200, Self.challenge), (400, failed), (200, Self.challenge), (201, #"{"id":"r2"}"#)])
        #expect(await send(makeSender(transport), report()) == .success("r2"))
        #expect(transport.requests.count == 4)

        let twice = ScriptedTransport([(200, Self.challenge), (400, failed), (200, Self.challenge), (400, failed)])
        #expect(await send(makeSender(twice), report()) == .failure(.refused(code: "challenge_failed", message: "expired")))
    }

    @Test func explainsTheServersRefusals() async {
        let limited = ScriptedTransport([(200, Self.challenge), (429, #"{"code":"rate_limited","message":"slow down"}"#)])
        #expect(await send(makeSender(limited), report())
                == .failure(.unavailable("You've sent several reports in a short time. Try again in an hour.")))

        let unsigned = ScriptedTransport([(200, Self.challenge), (403, #"{"code":"invalid_signature","message":"no"}"#)])
        #expect(await send(makeSender(unsigned), report()) == .failure(.refused(
            code: "invalid_signature", message: "This build of TCP Viewer can't send reports. Use Open GitHub Issue instead.")))

        let type = ScriptedTransport([(200, Self.challenge), (415, #"{"code":"unsupported_attachment","message":"Only images or videos."}"#)])
        #expect(await send(makeSender(type), report()) == .failure(.refused(code: "unsupported_attachment", message: "Only images or videos.")))

        // A challenge the app shouldn't spend minutes on.
        let hard = ScriptedTransport([(200, #"{"challenge":"x","difficulty":40}"#)])
        #expect(await send(makeSender(hard), report()) == .failure(.unavailable("TCP Viewer couldn't send the report. Try again later.")))
    }

    @Test func solvingStopsWhenCancelled() {
        // 64 zero bits would take ages: only cancelling ends it.
        let started = Date()
        let solution = BugReportSender.solve("x", difficulty: 64, workers: 2, isCancelled: { Date().timeIntervalSince(started) > 0.2 })
        #expect(solution == nil)
    }

    @Test func buildsWithoutARealKeyCantSend() {
        #expect(BugReportSender.resolvedKey(nil) == nil)
        #expect(BugReportSender.resolvedKey("") == nil)
        #expect(BugReportSender.resolvedKey("$(TCPVIEWER_BUG_REPORT_KEY)") == nil)
        #expect(BugReportSender.resolvedKey("too-short") == nil)
        #expect(BugReportSender.resolvedKey("  \(Self.key)\n") == Self.key)
    }

    @Test func osVersionIsNumbersAndBuildOnly() {
        let version = OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 0)
        #expect(BugReportSender.osVersion(version, build: "26B123") == "27.2 (26B123)")
        #expect(BugReportSender.osVersion(OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 1), build: nil) == "27.0.1")
        #expect(BugReportSender.osVersion(version, build: "26B123 (a)") == "27.2")
    }

    /// A multipart field's value.
    static func field(_ name: String, in body: String) -> String? {
        guard let start = body.range(of: "name=\"\(name)\"\r\n\r\n") else { return nil }
        let rest = body[start.upperBound...]
        return rest.range(of: "\r\n--").map { String(rest[..<$0.lowerBound]) }
    }
}
