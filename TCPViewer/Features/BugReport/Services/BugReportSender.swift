//
//  BugReportSender.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 1/12/26.
//

import CryptoKit
import Foundation

enum BugReportError: Error, Equatable, LocalizedError {
    /// No connection, or the server is down or busy: try again later.
    case unavailable(String)
    /// The server refused the report: its `code` and its message for people.
    case refused(code: String, message: String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .unavailable(let message), .refused(_, let message): message
        case .cancelled: "The report was cancelled."
        }
    }
}

/// Sends a request, its body from a file when there is one, and reports the upload's progress (0…1) on any queue.
/// Returns a function that cancels it.
protocol BugReportTransport {
    func send(
        _ request: URLRequest,
        bodyFile: URL?,
        progress: @escaping (Double) -> Void,
        completion: @escaping (Data?, HTTPURLResponse?, Error?) -> Void
    ) -> () -> Void
}

/// A report on its way; `cancel()` stops it wherever it is (the proof of work included).
final class BugReportSendOperation {
    private let lock = NSLock()
    private var cancelled = false
    private var cancelTransfer: (() -> Void)?

    var isCancelled: Bool { lock.withLock { cancelled } }

    // Stops the report: the proof of work at its next check, a transfer at once.
    func cancel() {
        let cancelTransfer = lock.withLock { () -> (() -> Void)? in
            cancelled = true
            return self.cancelTransfer
        }
        cancelTransfer?()
    }

    /// The transfer now running; cancels it at once if the operation already was.
    fileprivate func setTransfer(_ cancel: @escaping () -> Void) {
        let alreadyCancelled = lock.withLock { () -> Bool in
            cancelTransfer = cancel
            return cancelled
        }
        if alreadyCancelled { cancel() }
    }
}

/// Sends the Report a Bug sheet's report to TCP Viewer's server (`POST /api/bug-reports`), which emails it to us.
///
/// The repo is open source, so anyone can build the app: three things keep scripts from spamming the endpoint.
/// - A key the official builds carry (`TCPVIEWER_BUG_REPORT_KEY`, from the git-ignored local xcconfig, never the repo):
///   every report is signed with it (HMAC-SHA256 of the challenge and its solution). Builds without it can't send and
///   offer Open GitHub Issue instead. A shipped key can be dug out of the binary, so it's a hurdle, not the defence.
/// - A fresh, single-use challenge from the server for each report, solved here: a number whose SHA-256 with it starts
///   with the challenge's number of zero bits (about a second on all cores), costly to repeat at scale.
/// - The server's own limits: reports per IP and per day, 50 MB, images and videos recognized by their bytes only.
final class BugReportSender {
    /// Reports come from the app only: the server refuses requests without it, and a browser page can't send it.
    static let clientHeader = "X-TCPViewer-Client"
    static let signatureHeader = "X-TCPViewer-Signature"
    static let keyInfoKey = "TCPViewerBugReportKey"
    /// The server refuses shorter keys, so a placeholder can't slip through.
    static let minimumKeyLength = 32

    let baseURL: URL
    private let key: String
    private let appVersion: String
    private let appBuild: String
    private let osVersion: String
    private let transport: BugReportTransport
    private let fileManager: FileManager
    private let workQueue = DispatchQueue(label: "com.proxyman.tcpviewer.BugReportSender", qos: .userInitiated)

    init(
        baseURL: URL,
        key: String,
        appVersion: String,
        appBuild: String,
        osVersion: String = BugReportSender.osVersion(),
        transport: BugReportTransport = BugReportURLSessionTransport(),
        fileManager: FileManager = .default
    ) {
        self.baseURL = baseURL
        self.key = key
        self.appVersion = appVersion
        self.appBuild = appBuild
        self.osVersion = osVersion
        self.transport = transport
        self.fileManager = fileManager
    }

    /// This build's sender: nil when it has no key (an open-source build), so the sheet offers GitHub instead.
    static func bundled(bundle: Bundle = .main) -> BugReportSender? {
        let info = bundle.infoDictionary ?? [:]
        guard let key = resolvedKey(info[keyInfoKey] as? String) else { return nil }
        let version = TCPViewerAboutInfo(bundleInfo: info)
        return BugReportSender(
            baseURL: TCPViewerServerEndpoint.baseURL(bundleInfo: info),
            key: key,
            appVersion: version.appVersion,
            appBuild: version.buildVersion
        )
    }

    /// The key, unless it's empty, an unresolved `$(…)` build setting or too short to be a real one.
    static func resolvedKey(_ value: String?) -> String? {
        guard let key = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              key.count >= minimumKeyLength, !key.contains("$(") else { return nil }
        return key
    }

    /// Sends the report and calls `completion` on the main queue with the server's ID for it. `progress` (0…1) runs on
    /// the main queue too. A challenge that expired meanwhile is asked for again, once.
    @discardableResult
    func send(
        _ report: BugReportSubmission,
        progress: @escaping (Double) -> Void = { _ in },
        completion: @escaping (Result<String, BugReportError>) -> Void
    ) -> BugReportSendOperation {
        let operation = BugReportSendOperation()
        let body = fileManager.temporaryDirectory.appendingPathComponent(BugReportSubmission.temporaryPrefix + "upload-\(UUID().uuidString).multipart")
        let finish: (Result<String, BugReportError>) -> Void = { [fileManager] result in
            try? fileManager.removeItem(at: body)
            DispatchQueue.main.async { completion(operation.isCancelled ? .failure(.cancelled) : result) }
        }
        let mainProgress: (Double) -> Void = { fraction in DispatchQueue.main.async { progress(fraction) } }
        workQueue.async {
            self.attempt(1, report, body: body, operation: operation, progress: mainProgress, completion: finish)
        }
        return operation
    }

    // One try: a challenge, its solution, the body, the signed upload; a second try on a stale challenge.
    private func attempt(
        _ attempt: Int,
        _ report: BugReportSubmission,
        body: URL,
        operation: BugReportSendOperation,
        progress: @escaping (Double) -> Void,
        completion: @escaping (Result<String, BugReportError>) -> Void
    ) {
        requestChallenge(operation: operation) { result in
            self.workQueue.async {
                guard !operation.isCancelled else { return completion(.failure(.cancelled)) }
                let challenge: Challenge
                switch result {
                case .failure(let error): return completion(.failure(error))
                case .success(let value): challenge = value
                }
                guard let solution = Self.solve(challenge.challenge, difficulty: challenge.difficulty, isCancelled: { operation.isCancelled }) else {
                    return completion(.failure(.cancelled))
                }
                let boundary = "TCPViewer-\(UUID().uuidString)"
                do {
                    try self.writeBody(report, challenge: challenge.challenge, solution: solution, boundary: boundary, to: body)
                } catch {
                    return completion(.failure(.unavailable("TCP Viewer couldn't prepare the report: \(error.localizedDescription)")))
                }
                var request = self.request("api/bug-reports", timeout: 180)
                request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
                request.setValue(Self.signature(challenge: challenge.challenge, solution: solution, key: self.key),
                                 forHTTPHeaderField: Self.signatureHeader)
                self.perform(request, bodyFile: body, operation: operation, progress: progress) { (result: Result<Accepted, BugReportError>) in
                    switch result {
                    case .success(let accepted):
                        completion(.success(accepted.id))
                    case .failure(.refused(let code, _)) where code == "challenge_failed" && attempt == 1:
                        self.workQueue.async {
                            self.attempt(2, report, body: body, operation: operation, progress: progress, completion: completion)
                        }
                    case .failure(let error):
                        completion(.failure(error))
                    }
                }
            }
        }
    }

    struct Challenge: Decodable, Equatable {
        let challenge: String
        let difficulty: Int
    }

    private struct Accepted: Decodable {
        let id: String
    }

    // Asks the server for a fresh challenge and refuses one too hard to solve here.
    private func requestChallenge(operation: BugReportSendOperation, completion: @escaping (Result<Challenge, BugReportError>) -> Void) {
        let request = request("api/bug-reports/challenge", timeout: 30)
        perform(request, bodyFile: nil, operation: operation, progress: { _ in }) { (result: Result<Challenge, BugReportError>) in
            // A difficulty this high would take minutes: not a challenge the app should try.
            if case .success(let challenge) = result, !(1...28).contains(challenge.difficulty) || challenge.challenge.isEmpty {
                return completion(.failure(Self.unavailable))
            }
            completion(result)
        }
    }

    // A POST to the server with the client header every bug-report request needs.
    private func request(_ path: String, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent(path), cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(appVersion.isEmpty ? "0" : String(appVersion.prefix(32)), forHTTPHeaderField: Self.clientHeader)
        return request
    }

    private static let unavailable = BugReportError.unavailable("TCP Viewer couldn't send the report. Try again later.")

    // MARK: Signature and proof of work

    /// Lowercase hex HMAC-SHA256 of "<challenge>.<solution>" with the build's key.
    static func signature(challenge: String, solution: String, key: String) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data("\(challenge).\(solution)".utf8), using: SymmetricKey(data: Data(key.utf8)))
        return mac.map { String(format: "%02x", $0) }.joined()
    }

    /// A number whose SHA-256 with the challenge, `"<challenge>.<number>"`, starts with `difficulty` zero bits, searched
    /// by all cores but one at once (each tries its own numbers). Blocks the calling queue; nil once `isCancelled`.
    static func solve(_ challenge: String, difficulty: Int, workers: Int = max(1, ProcessInfo.processInfo.activeProcessorCount - 1),
                      isCancelled: @escaping () -> Bool = { false }) -> String? {
        let lock = NSLock()
        var found: UInt64?
        let stop = { lock.withLock { found != nil } || isCancelled() }
        DispatchQueue.concurrentPerform(iterations: workers) { worker in
            guard let number = search(challenge, difficulty: difficulty, start: UInt64(worker), stride: UInt64(workers), stopped: stop) else {
                return
            }
            lock.withLock { if found == nil { found = number } }
        }
        return lock.withLock { found }.map(String.init)
    }

    // One worker's share of the numbers, until a hit or `stopped`.
    private static func search(_ challenge: String, difficulty: Int, start: UInt64, stride: UInt64, stopped: () -> Bool) -> UInt64? {
        let prefix = Array("\(challenge).".utf8)
        var input = prefix
        var counter = start
        while true {
            input.removeSubrange(prefix.count...)
            input.append(contentsOf: String(counter).utf8)
            if leadingZeroBits(SHA256.hash(data: input)) >= difficulty { return counter }
            counter &+= stride
            // Checking every 4096 tries keeps the lock out of the hot loop.
            if counter % 4096 < stride, stopped() { return nil }
        }
    }

    // How many zero bits a digest starts with.
    static func leadingZeroBits<D: Sequence>(_ digest: D) -> Int where D.Element == UInt8 {
        var bits = 0
        for byte in digest {
            if byte == 0 { bits += 8; continue }
            return bits + byte.leadingZeroBitCount
        }
        return bits
    }

    // MARK: Body

    /// "27.2 (26B123)": the version's numbers and the build, the only shape the server takes. Not
    /// `operatingSystemVersionString`, whose wording changes (e.g. "(a)" after a security update).
    static func osVersion(_ version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
                          build: String? = osBuild()) -> String {
        let numbers = "\(version.majorVersion).\(version.minorVersion)" + (version.patchVersion > 0 ? ".\(version.patchVersion)" : "")
        guard let build, build.range(of: #"^[0-9A-Za-z]{1,12}$"#, options: .regularExpression) != nil else { return numbers }
        return "\(numbers) (\(build))"
    }

    /// This Mac's macOS build, "26B123" (`kern.osversion`).
    static func osBuild() -> String? {
        var size = 0
        guard sysctlbyname("kern.osversion", nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var value = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.osversion", &value, &size, nil, 0) == 0 else { return nil }
        let build = String(decoding: value.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return build.isEmpty ? nil : build
    }

    /// multipart/form-data, owner-only on disk: the fields first (the server checks them before it takes any file),
    /// then the files, copied a megabyte at a time.
    func writeBody(_ report: BugReportSubmission, challenge: String, solution: String, boundary: String, to url: URL) throws {
        try? fileManager.removeItem(at: url)
        guard fileManager.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let out = try FileHandle(forWritingTo: url)
        defer { try? out.close() }
        func write(_ text: String) throws { try out.write(contentsOf: Data(text.utf8)) }

        var fields: [(String, String)] = [
            ("challenge", challenge), ("solution", solution),
            ("email", report.trimmedEmail), ("description", report.description),
        ]
        if !appVersion.isEmpty, appVersion != "Unknown" { fields.append(("appVersion", appVersion)) }
        if appBuild.range(of: #"^\d{1,9}$"#, options: .regularExpression) != nil { fields.append(("appBuild", appBuild)) }
        fields.append(("osVersion", osVersion))
        if let diagnostics = report.diagnostics, let json = BugReportSubmission.diagnosticsJSON(diagnostics) {
            fields.append(("diagnostics", json))
        }
        for (name, value) in fields {
            try write("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n")
        }
        for attachment in report.attachments {
            // The server picks its own names; quotes and line breaks here would end the header early.
            let name = attachment.name.replacingOccurrences(of: #"["\\\r\n]"#, with: "_", options: .regularExpression)
            try write("--\(boundary)\r\nContent-Disposition: form-data; name=\"attachments\"; filename=\"\(name)\"\r\n"
                      + "Content-Type: \(attachment.media.mimeType)\r\n\r\n")
            let input = try FileHandle(forReadingFrom: attachment.url)
            defer { try? input.close() }
            while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
                try out.write(contentsOf: chunk)
            }
            try write("\r\n")
        }
        try write("--\(boundary)--\r\n")
    }

    // MARK: Transport

    // Sends a request and decodes its JSON answer, turning failures into what the sheet says.
    private func perform<Response: Decodable>(
        _ request: URLRequest,
        bodyFile: URL?,
        operation: BugReportSendOperation,
        progress: @escaping (Double) -> Void,
        completion: @escaping (Result<Response, BugReportError>) -> Void
    ) {
        guard !operation.isCancelled else { return completion(.failure(.cancelled)) }
        let cancel = transport.send(request, bodyFile: bodyFile, progress: progress) { data, response, error in
            if let error = error as? URLError {
                if error.code == .cancelled { return completion(.failure(.cancelled)) }
                return completion(.failure(.unavailable(error.code == .notConnectedToInternet
                    ? "You're offline. Connect to the internet and try again."
                    : "TCP Viewer couldn't reach its server. Try again later.")))
            }
            guard error == nil, let response else { return completion(.failure(Self.unavailable)) }
            guard (200..<300).contains(response.statusCode) else {
                return completion(.failure(Self.error(status: response.statusCode, body: data ?? Data())))
            }
            guard let data, let decoded = try? JSONDecoder().decode(Response.self, from: data) else {
                return completion(.failure(Self.unavailable))
            }
            completion(.success(decoded))
        }
        operation.setTransfer(cancel)
    }

    /// The server's `{ code, message }` refusal → what the sheet says.
    static func error(status: Int, body: Data) -> BugReportError {
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        let code = json["code"] as? String
        let message = json["message"] as? String
        if code == "rate_limited" || status == 429 {
            return .unavailable("You've sent several reports in a short time. Try again in an hour.")
        }
        if status >= 500 || code == "temporarily_unavailable" {
            return .unavailable("TCP Viewer couldn't send the report right now. Try again later.")
        }
        if code == "invalid_signature" || code == "client_required" {
            return .refused(code: code ?? "http_\(status)",
                            message: "This build of TCP Viewer can't send reports. Use Open GitHub Issue instead.")
        }
        return .refused(code: code ?? "http_\(status)", message: message ?? "The server refused the report (\(status)).")
    }
}

/// URLSession, reporting how much of the body went out. Each request gets its own ephemeral session (no cookies or
/// cache on disk), released when the request ends.
final class BugReportURLSessionTransport: BugReportTransport {
    func send(
        _ request: URLRequest,
        bodyFile: URL?,
        progress: @escaping (Double) -> Void,
        completion: @escaping (Data?, HTTPURLResponse?, Error?) -> Void
    ) -> () -> Void {
        let session = URLSession(configuration: .ephemeral, delegate: UploadProgress(progress), delegateQueue: nil)
        let handler: (Data?, URLResponse?, Error?) -> Void = { data, response, error in
            session.finishTasksAndInvalidate()
            completion(data, response as? HTTPURLResponse, error)
        }
        let task = bodyFile.map { session.uploadTask(with: request, fromFile: $0, completionHandler: handler) }
            ?? session.dataTask(with: request, completionHandler: handler)
        task.resume()
        return { task.cancel() }
    }

    private final class UploadProgress: NSObject, URLSessionTaskDelegate {
        let report: (Double) -> Void

        init(_ report: @escaping (Double) -> Void) { self.report = report }

        func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
                        totalBytesExpectedToSend: Int64) {
            guard totalBytesExpectedToSend > 0 else { return }
            report(Double(totalBytesSent) / Double(totalBytesExpectedToSend))
        }
    }
}
