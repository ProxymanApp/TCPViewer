//
//  SwiftNativeCore.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 28/5/26.
//

import Darwin
import Foundation

typealias PCPPNativePacketBatchHandler = ([PCPPNativePacketSummaryDescriptor]) -> Void
typealias PCPPNativeSessionPhaseHandler = (PCPPNativeLiveSessionPhase, String) -> Void
typealias PCPPNativeHealthHandler = (PCPPNativeCaptureHealthDescriptor) -> Void
typealias PCPPNativeErrorHandler = (Error) -> Void
typealias PCPPNativeLoadProgressHandler = (PCPPNativePacketLoadProgressDescriptor) -> Void
typealias PCPPNativePacketExportProgressHandler = (UInt, UInt) -> Void
typealias PCPPNativeCancellationHandler = () -> Bool

final class PCPPNativeCore {
    func discoverInterfacesAndReturnError(_ errorPointer: AutoreleasingUnsafeMutablePointer<NSError?>?) -> [PCPPNativeInterfaceDescriptor] {
        do {
            return try discoverInterfaces()
        } catch let thrownError {
            errorPointer?.pointee = NativeBridgeMapper.coreError(thrownError, defaultCode: .interfaceDiscoveryFailed) as NSError
            return []
        }
    }

    func validateCaptureFilter(_ expression: String) -> PCPPNativeFilterValidationDescriptor {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return PCPPNativeFilterValidationDescriptor(
                disposition: "invalid",
                normalizedExpression: nil,
                message: "Capture filters cannot be empty."
            )
        }

        if let validationError = Libpcap.validateFilter(trimmed) {
            return PCPPNativeFilterValidationDescriptor(
                disposition: "invalid",
                normalizedExpression: trimmed,
                message: "Invalid libpcap syntax: \(validationError)"
            )
        }

        return PCPPNativeFilterValidationDescriptor(disposition: "valid", normalizedExpression: trimmed, message: nil)
    }

    func supportedOfflineFormats() -> [String] {
        CaptureFileFormat.allCases.map(\.rawValue)
    }

    private func discoverInterfaces() throws -> [PCPPNativeInterfaceDescriptor] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else {
            throw NativeNSError(.interfaceDiscoveryFailed, "TCP Viewer could not enumerate network interfaces.")
        }
        defer { freeifaddrs(head) }

        var builders: [String: InterfaceBuilder] = [:]
        var cursor = head
        while let current = cursor {
            let entry = current.pointee
            guard let namePointer = entry.ifa_name else {
                cursor = entry.ifa_next
                continue
            }

            let name = String(cString: namePointer)
            var builder = builders[name] ?? InterfaceBuilder(name: name)
            builder.flags = entry.ifa_flags
            if let address = entry.ifa_addr {
                builder.addresses.append(interfaceAddress(from: address.pointee))
            }
            builders[name] = builder
            cursor = entry.ifa_next
        }

        return builders.values.map { builder in
            let isLoopback = (builder.flags & UInt32(IFF_LOOPBACK)) != 0 || builder.name.hasPrefix("lo")
            let isUp = (builder.flags & UInt32(IFF_UP)) != 0
            let linkType: PCPPNativeLinkType = isLoopback ? .loopback : .ethernet
            let availability: PCPPNativeInterfaceAvailability = isUp ? .available : .unavailable
            let reason = isUp ? nil : "The interface is currently down."
            return PCPPNativeInterfaceDescriptor(
                identifier: builder.name,
                technicalName: builder.name,
                displayName: builder.name,
                friendlyName: builder.name,
                interfaceDescription: builder.name,
                loopback: isLoopback,
                availability: availability,
                availabilityReason: reason,
                linkType: linkType,
                addresses: builder.addresses.filter { !$0.value.isEmpty },
                activityPreview: PCPPNativeActivityPreviewDescriptor(packetsPerSecond: nil, observedAt: nil),
                canCapture: true,
                supportsPromiscuousMode: !isLoopback,
                requiresBPFPermissionSetup: true,
                providesMacOSMetadata: true
            )
        }
    }

    private func interfaceAddress(from sockaddr: sockaddr) -> PCPPNativeAddressDescriptor {
        var address = sockaddr
        switch Int32(sockaddr.sa_family) {
        case AF_INET:
            return withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { ipv4Pointer in
                    var addr = ipv4Pointer.pointee.sin_addr
                    var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    let value = inet_ntop(AF_INET, &addr, &buffer, socklen_t(INET_ADDRSTRLEN)).map { String(cString: $0) } ?? ""
                    return PCPPNativeAddressDescriptor(family: .ipv4, value: value)
                }
            }
        case AF_INET6:
            return withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { ipv6Pointer in
                    var addr = ipv6Pointer.pointee.sin6_addr
                    var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                    let value = inet_ntop(AF_INET6, &addr, &buffer, socklen_t(INET6_ADDRSTRLEN)).map { String(cString: $0) } ?? ""
                    return PCPPNativeAddressDescriptor(family: .ipv6, value: value)
                }
            }
        default:
            return PCPPNativeAddressDescriptor(family: .unknown, value: "")
        }
    }
}

private struct InterfaceBuilder {
    let name: String
    var flags: UInt32 = 0
    var addresses: [PCPPNativeAddressDescriptor] = []
}

private struct PCPPNativeOfflineDocumentState {
    var file: NativeCaptureFile
    var recordIndexByIdentifier: [UInt64: Int]
    var partiallyLoaded = false
    var dissectionSession: WiresharkEpanSession?
    var currentURL: URL
    var currentFormat: String
    var dirty = false
}

final class PCPPNativeOfflineDocument {
    private let state: Protected<PCPPNativeOfflineDocumentState>
    private let disablesWireshark: Bool

    var currentURL: URL {
        state.read(\.currentURL)
    }

    var currentFormat: String {
        state.read(\.currentFormat)
    }

    var dirty: Bool {
        state.read(\.dirty)
    }

    var documentMetadata: PCPPNativeCaptureDocumentMetadataDescriptor {
        state.read {
            $0.file.metadata
        }
    }

    init(url: URL, error errorPointer: AutoreleasingUnsafeMutablePointer<NSError?>?) {
        self.disablesWireshark = false
        let loadedFile: NativeCaptureFile
        let loadedFormat: String
        do {
            let loaded = try NativeCaptureFile.load(from: url)
            loadedFile = loaded
            loadedFormat = loaded.format.rawValue
        } catch let thrownError {
            loadedFile = NativeCaptureFile.empty(url: url)
            loadedFormat = CaptureFileFormat.defaultExportFormat.rawValue
            errorPointer?.pointee = NativeBridgeMapper.coreError(thrownError, defaultCode: .offlineFileOpenFailed) as NSError
        }
        self.state = Protected(PCPPNativeOfflineDocumentState(
            file: loadedFile,
            recordIndexByIdentifier: Self.recordIndex(in: loadedFile),
            partiallyLoaded: loadedFile.isPartialResult,
            currentURL: url,
            currentFormat: loadedFormat
        ))
        configureDissectionSession(error: errorPointer)
    }

    init(url: URL, disablesWireshark: Bool, error errorPointer: AutoreleasingUnsafeMutablePointer<NSError?>?) {
        self.disablesWireshark = disablesWireshark
        let loadedFile: NativeCaptureFile
        let loadedFormat: String
        do {
            let loaded = try NativeCaptureFile.load(from: url)
            loadedFile = loaded
            loadedFormat = loaded.format.rawValue
        } catch let thrownError {
            loadedFile = NativeCaptureFile.empty(url: url)
            loadedFormat = CaptureFileFormat.defaultExportFormat.rawValue
            errorPointer?.pointee = NativeBridgeMapper.coreError(thrownError, defaultCode: .offlineFileOpenFailed) as NSError
        }
        self.state = Protected(PCPPNativeOfflineDocumentState(
            file: loadedFile,
            recordIndexByIdentifier: Self.recordIndex(in: loadedFile),
            partiallyLoaded: loadedFile.isPartialResult,
            currentURL: url,
            currentFormat: loadedFormat
        ))
        configureDissectionSession(error: errorPointer)
    }

    func openAndReturnError(_ errorPointer: AutoreleasingUnsafeMutablePointer<NSError?>?) -> [PCPPNativePacketSummaryDescriptor] {
        openIncrementally(withBatchSize: UInt.max, batchHandler: nil, progressHandler: nil, cancellationCheck: nil, error: errorPointer)
    }

    func reopenAndReturnError(_ errorPointer: AutoreleasingUnsafeMutablePointer<NSError?>?) -> [PCPPNativePacketSummaryDescriptor] {
        reopenIncrementally(withBatchSize: UInt.max, batchHandler: nil, progressHandler: nil, cancellationCheck: nil, error: errorPointer)
    }

    func openIncrementally(
        withBatchSize batchSize: UInt,
        batchHandler: PCPPNativePacketBatchHandler?,
        progressHandler: PCPPNativeLoadProgressHandler?,
        cancellationCheck: PCPPNativeCancellationHandler?,
        error errorPointer: AutoreleasingUnsafeMutablePointer<NSError?>?
    ) -> [PCPPNativePacketSummaryDescriptor] {
        loadIncrementally(reload: false, batchSize: Int(clamping: batchSize), batchHandler: batchHandler, progressHandler: progressHandler, cancellationCheck: cancellationCheck, error: errorPointer)
    }

    func reopenIncrementally(
        withBatchSize batchSize: UInt,
        batchHandler: PCPPNativePacketBatchHandler?,
        progressHandler: PCPPNativeLoadProgressHandler?,
        cancellationCheck: PCPPNativeCancellationHandler?,
        error errorPointer: AutoreleasingUnsafeMutablePointer<NSError?>?
    ) -> [PCPPNativePacketSummaryDescriptor] {
        loadIncrementally(reload: true, batchSize: Int(clamping: batchSize), batchHandler: batchHandler, progressHandler: progressHandler, cancellationCheck: cancellationCheck, error: errorPointer)
    }

    // Summarize the loaded packets again in a fresh Wireshark session, e.g. after the TLS key log changed.
    // Wireshark applies keys only while its first pass sees a handshake, so new keys need a new first pass.
    // Summaries stream to `batchHandler`. The pass fails instead of returning degraded rows when it cannot hold
    // Wireshark throughout: a live capture owns it, or another capture took it meanwhile.
    func redissectPacketSummaries(
        batchSize: Int,
        cancellationCheck: @escaping () -> Bool,
        batchHandler: @escaping ([PCPPNativePacketSummaryDescriptor]) -> Void
    ) throws {
        let session = try makeDissectionSession(for: state.read(\.file))
        guard let ownership = session.wiresharkOwnership else {
            throw NativeNSError(.unavailableFeature, "Wireshark is busy with a live capture.")
        }
        let wasPartiallyLoaded = state.read(\.partiallyLoaded)
        state.write { $0.dissectionSession = session }
        var nativeError: NSError?
        _ = loadIncrementally(
            reload: false,
            batchSize: batchSize,
            batchHandler: batchHandler,
            progressHandler: nil,
            cancellationCheck: cancellationCheck,
            keepsSummaries: false,
            error: &nativeError
        )
        let failure = nativeError ?? (session.wiresharkOwnership == ownership
            ? nil
            : NativeNSError(.unavailableFeature, "Another capture used Wireshark while this one was being decrypted."))
        if let failure {
            // An interrupted pass says nothing about the file, so keep it saveable.
            state.write { $0.partiallyLoaded = wasPartiallyLoaded }
            throw failure
        }
    }

    func inspectPacket(withIdentifier identifier: UInt64) throws -> PCPPNativePacketInspectionDescriptor {
        try state.write { state in
            guard let index = state.recordIndexByIdentifier[identifier],
                  state.file.records.indices.contains(index) else {
                throw NativeNSError(.fileReadFailed, "Packet \(identifier) is not available in the backing store.")
            }
            let record = state.file.records[index]
            return try autoreleasepool {
                try self.makePacketInspectionDescriptorSafely(record: record, state: &state)
            }
        }
    }

    func activateDisplayFilter(_ expression: String, generation: UInt64) throws -> DisplayFilterValidation {
        try state.write { state in
            let session = try prepareDisplayFilterSession(in: &state)
            return session.activateDisplayFilter(expression, generation: generation)
        }
    }

    func evaluateDisplayFilter(packetIDs: [UInt64], generation: UInt64) throws -> DisplayFilterMatchBatch {
        guard packetIDs.count <= 128 else {
            throw NativeNSError(.unavailableFeature, "Display-filter batches are limited to 128 packets.")
        }
        return try state.write { state in
            guard let session = state.dissectionSession else {
                throw NativeNSError(.unavailableFeature, "Wireshark display-filter evaluation is unavailable for this capture.")
            }
            var evaluatedPacketIDs: [UInt64] = []
            var matchingPacketIDs: [UInt64] = []
            evaluatedPacketIDs.reserveCapacity(packetIDs.count)
            matchingPacketIDs.reserveCapacity(packetIDs.count)
            for packetID in packetIDs {
                guard let index = state.recordIndexByIdentifier[packetID],
                      state.file.records.indices.contains(index) else {
                    continue
                }
                let record = state.file.records[index]
                if try session.evaluateDisplayFilter(record, generation: generation) {
                    matchingPacketIDs.append(packetID)
                }
                evaluatedPacketIDs.append(packetID)
            }
            return DisplayFilterMatchBatch(
                generation: generation,
                evaluatedPacketIDs: evaluatedPacketIDs,
                matchingPacketIDs: matchingPacketIDs
            )
        }
    }

    func clearDisplayFilter() {
        state.write { $0.dissectionSession?.clearDisplayFilter() }
    }

    // Copy the selected conversation before retapping the document's loaded Wireshark session.
    func followStream(
        containing identifier: UInt64,
        streamProtocol: FollowStreamProtocol? = nil,
        limits: FollowStreamLimits,
        progress: FollowStreamProgressHandler?,
        shouldCancel: FollowStreamCancellationCheck?
    ) throws -> WiresharkFollowStreamFields {
        let snapshot = try state.read { state -> (NativePacketRecord, [NativePacketRecord], WiresharkEpanSession, [UInt64]) in
            guard let selected = state.file.records.first(where: { $0.identifier == identifier }) else {
                throw NativeNSError(.fileReadFailed, "Packet \(identifier) is not available in the backing store.")
            }
            guard let session = state.dissectionSession else {
                throw NativeNSError(.unavailableFeature, "Wireshark Stream following is unavailable for this capture.")
            }
            let candidateIdentifiers = try session.followStreamCandidatePacketIdentifiers(
                containing: identifier,
                maximumPacketCount: limits.maximumCandidatePacketCount
            )
            let identifierSet = Set(candidateIdentifiers)
            var records: [NativePacketRecord] = []
            records.reserveCapacity(candidateIdentifiers.count)
            for record in state.file.records {
                if shouldCancel?() == true {
                    throw NativeNSError(.operationCancelled, "Stream following was cancelled.")
                }
                if identifierSet.contains(record.identifier) {
                    records.append(record)
                }
            }
            return (selected, records, session, candidateIdentifiers)
        }
        if snapshot.2.canFollowObservedPackets(withIdentifiers: snapshot.3) {
            return try snapshot.2.followObservedStream(
                containing: snapshot.0,
                streamProtocol: streamProtocol,
                records: snapshot.1,
                limits: limits,
                progress: progress,
                shouldCancel: shouldCancel
            )
        }
        return try WiresharkEpanSession.followStreamInTemporarySession(
            containing: snapshot.0,
            streamProtocol: streamProtocol,
            records: snapshot.1,
            limits: limits,
            progress: progress,
            shouldCancel: shouldCancel
        )
    }

    func save() throws {
        let snapshot = state.read { ($0.file, $0.currentURL) }
        try NativeCaptureFile.write(
            records: snapshot.0.records, to: snapshot.1, format: snapshot.0.format, decryptionSecrets: snapshot.0.decryptionSecrets
        )
        state.write {
            $0.dirty = false
        }
    }

    func save(to url: URL, format: String) throws {
        let outputFormat = CaptureFileFormat(exportRawValue: format)
        let file = state.read(\.file)
        try NativeCaptureFile.write(records: file.records, to: url, format: outputFormat, decryptionSecrets: file.decryptionSecrets)
        state.write {
            $0.currentURL = url
            $0.currentFormat = outputFormat.rawValue
            $0.file.url = url
            $0.file.format = outputFormat
            $0.file.metadata = PCPPNativeCaptureDocumentMetadataDescriptor(format: outputFormat.rawValue, operatingSystem: nil, hardware: nil, captureApplication: nil, fileComment: nil)
            $0.dirty = false
        }
    }

    func exportPackets(
        withIdentifiers identifiers: [NSNumber],
        to url: URL,
        format: String,
        textStylesByPacketID: [PacketSummary.ID: PacketTextStyle] = [:],
        commentsByPacketID: [PacketSummary.ID: String] = [:],
        progressHandler: PCPPNativePacketExportProgressHandler?,
        cancellationCheck: PCPPNativeCancellationHandler?
    ) throws {
        let idSet = Set(identifiers.map(\.uint64Value))
        let (records, secrets) = state.read {
            ($0.file.records.filter { idSet.contains($0.identifier) }, $0.file.decryptionSecrets)
        }
        try Exporter.export(
            records: records,
            to: url,
            format: CaptureFileFormat(exportRawValue: format),
            textStylesByPacketID: textStylesByPacketID,
            commentsByPacketID: commentsByPacketID,
            decryptionSecrets: secrets,
            progressHandler: progressHandler,
            cancellationCheck: cancellationCheck
        )
    }

    private func loadIncrementally(
        reload: Bool,
        batchSize: Int,
        batchHandler: PCPPNativePacketBatchHandler?,
        progressHandler: PCPPNativeLoadProgressHandler?,
        cancellationCheck: PCPPNativeCancellationHandler?,
        keepsSummaries: Bool = true,
        error errorPointer: AutoreleasingUnsafeMutablePointer<NSError?>?
    ) -> [PCPPNativePacketSummaryDescriptor] {
        do {
            let sourceURL = state.read(\.currentURL)
            if reload {
                let loaded = try NativeCaptureFile.load(from: sourceURL)
                try state.write {
                    $0.file = loaded
                    $0.recordIndexByIdentifier = Self.recordIndex(in: loaded)
                    $0.currentFormat = loaded.format.rawValue
                    $0.partiallyLoaded = loaded.isPartialResult
                    $0.dissectionSession = try makeDissectionSession(for: loaded)
                }
            }

            let records = state.read { $0.file.records }
            let initialPartialResult = state.read(\.partiallyLoaded)
            let totalBytes = UInt64((try? FileManager.default.attributesOfItem(atPath: sourceURL.path)[.size] as? NSNumber)?.uint64Value ?? 0)
            var summaries: [PCPPNativePacketSummaryDescriptor] = []
            var summarizedCount = 0
            var pendingBatch: [PCPPNativePacketSummaryDescriptor] = []
            var dnsTCPStreamParser = DNSTCPStreamParser()
            // Both passes report on one file-byte scale, the first pass filling the first half, so progress never resets.
            let progressBytes = { (completedSteps: Int) -> NSNumber in
                let steps = Double(max(records.count, 1) * 2)
                return NSNumber(value: totalBytes == 0 ? UInt64(completedSteps) : UInt64(Double(totalBytes) * Double(completedSteps) / steps))
            }
            let cancelLoad = { (processedCount: Int, loadedCount: Int) -> NSError in
                let progress = PCPPNativePacketLoadProgressDescriptor(
                    phase: "cancelled",
                    loadedPacketCount: UInt64(loadedCount),
                    processedBytes: NSNumber(value: min(UInt64(processedCount), UInt64(records.count))),
                    totalBytes: NSNumber(value: UInt64(records.count)),
                    partialResult: true,
                    message: "Loading \(sourceURL.lastPathComponent) was cancelled."
                )
                progressHandler?(progress)
                self.state.write {
                    $0.partiallyLoaded = true
                }
                return NativeNSError(.operationCancelled, progress.message)
            }

            // Wireshark summaries can name later packets ("reply in 8", "[TCP PDU reassembled in 82]"),
            // so run its first pass over the whole file before summarizing, as Wireshark's two passes do.
            // This only reorders work: each packet is still dissected once per pass.
            for (index, record) in records.enumerated() {
                if cancellationCheck?() == true {
                    throw cancelLoad(index + 1, 0)
                }
                try state.write {
                    do {
                        try requireDissectionSession(in: $0).observe(record)
                    } catch where !NativeErrorIsCriticalWiresharkException(error) {
                        // The summary pass falls back to the built-in dissector for this packet.
                    }
                }
                if (index + 1) % max(batchSize, 1) == 0 {
                    progressHandler?(PCPPNativePacketLoadProgressDescriptor(
                        phase: "loading",
                        loadedPacketCount: 0,
                        processedBytes: progressBytes(index + 1),
                        totalBytes: NSNumber(value: totalBytes),
                        partialResult: initialPartialResult,
                        message: "Analyzing \(index + 1) of \(records.count) packets…"
                    ))
                }
            }
            state.write {
                try? requireDissectionSession(in: $0).finishFirstPass()
            }

            for (index, record) in records.enumerated() {
                if cancellationCheck?() == true {
                    throw cancelLoad(index + 1, summarizedCount)
                }

                let summary = try autoreleasepool {
                    try state.write {
                        try self.makePacketSummaryDescriptorSafely(
                            record: record,
                            state: &$0,
                            dnsTCPStreamParser: &dnsTCPStreamParser
                        )
                    }
                }
                // Dissecting again streams batches only, so a long capture is not held in memory a second time.
                if keepsSummaries {
                    summaries.append(summary)
                }
                summarizedCount += 1
                pendingBatch.append(summary)

                if pendingBatch.count >= max(batchSize, 1) {
                    batchHandler?(pendingBatch)
                    pendingBatch.removeAll(keepingCapacity: true)
                    progressHandler?(PCPPNativePacketLoadProgressDescriptor(
                        phase: "loading",
                        loadedPacketCount: UInt64(summarizedCount),
                        processedBytes: progressBytes(records.count + summarizedCount),
                        totalBytes: NSNumber(value: totalBytes),
                        partialResult: initialPartialResult,
                        message: self.loadProgressMessage(prefix: "Loaded", packetCount: summarizedCount)
                    ))
                }
            }

            if !pendingBatch.isEmpty {
                batchHandler?(pendingBatch)
            }
            let partialResult = state.read(\.partiallyLoaded)
            progressHandler?(PCPPNativePacketLoadProgressDescriptor(
                phase: "completed",
                loadedPacketCount: UInt64(summarizedCount),
                processedBytes: NSNumber(value: totalBytes),
                totalBytes: NSNumber(value: totalBytes),
                partialResult: partialResult,
                message: self.loadProgressMessage(prefix: "Loaded", packetCount: summarizedCount)
            ))
            return summaries
        } catch let thrownError {
            assign(thrownError, to: errorPointer)
            return []
        }
    }

    private func assign(_ thrownError: Error, to errorPointer: AutoreleasingUnsafeMutablePointer<NSError?>?) {
        errorPointer?.pointee = NativeBridgeMapper.coreError(thrownError, defaultCode: .offlineFileOpenFailed) as NSError
    }

    // Every Wireshark session starts without keys, so hand it the capture file's decryption secrets.
    private func makeDissectionSession(for file: NativeCaptureFile) throws -> WiresharkEpanSession {
        let session = try WiresharkEpanSession(disabled: disablesWireshark)
        for secret in file.decryptionSecrets {
            session.addDecryptionSecret(secret)
        }
        return session
    }

    private func configureDissectionSession(error errorPointer: AutoreleasingUnsafeMutablePointer<NSError?>?) {
        do {
            let session = try makeDissectionSession(for: state.read(\.file))
            state.write {
                $0.dissectionSession = session
            }
        } catch let thrownError {
            if errorPointer?.pointee == nil {
                errorPointer?.pointee = NativeBridgeMapper.coreError(thrownError, defaultCode: .unavailableFeature) as NSError
            }
        }
    }

    private func requireDissectionSession(in state: PCPPNativeOfflineDocumentState) throws -> WiresharkEpanSession {
        guard let dissectionSession = state.dissectionSession else {
            throw NativeNSError(.unavailableFeature, "Wireshark libwireshark backend is unavailable.")
        }
        return dissectionSession
    }

    // Rebuild a complete first pass when another document previously owned process-global EPAN state.
    private func prepareDisplayFilterSession(
        in state: inout PCPPNativeOfflineDocumentState
    ) throws -> WiresharkEpanSession {
        let identifiers = state.file.records.map(\.identifier)
        if let session = state.dissectionSession,
           identifiers.isEmpty || session.canFollowObservedPackets(withIdentifiers: identifiers) {
            return session
        }
        return try replayFirstPass(in: &state)
    }

    // Replay every record in capture order so reassembly and conversation state match the original load.
    private func replayFirstPass(in state: inout PCPPNativeOfflineDocumentState) throws -> WiresharkEpanSession {
        let session = try makeDissectionSession(for: state.file)
        for record in state.file.records {
            try session.observe(record)
        }
        try session.finishFirstPass()
        state.dissectionSession = session
        return session
    }

    private static func recordIndex(in file: NativeCaptureFile) -> [UInt64: Int] {
        Dictionary(uniqueKeysWithValues: file.records.enumerated().map { ($0.element.identifier, $0.offset) })
    }

    private func makePacketSummaryDescriptorSafely(
        record: NativePacketRecord,
        state: inout PCPPNativeOfflineDocumentState,
        dnsTCPStreamParser: inout DNSTCPStreamParser
    ) throws -> PCPPNativePacketSummaryDescriptor {
        var analyzed = PacketAnalyzer(record: record).analyze()
        mergeDNSResolutions(
            dnsTCPStreamParser.resolutions(for: analyzed, at: record.timestamp),
            into: &analyzed
        )
        do {
            let session = try requireDissectionSession(in: state)
            try session.observe(record)
            let wiresharkSummary = try session.summarize(record)
            return makePacketSummaryDescriptor(
                record: record,
                analyzed: analyzed,
                wireshark: wiresharkSummary,
                followStreamID: session.streamIdentifier(for: record.identifier)
            )
        } catch {
            if NativeErrorIsCriticalWiresharkException(error) {
                throw error
            }
            // A single packet can be malformed enough for epan to reject it; keep the file open.
            state.partiallyLoaded = true
            return SwiftPacketDissector.dissect(
                record: record,
                disablesWireshark: true,
                analyzedPacket: analyzed
            ).summary
        }
    }

    private func makePacketInspectionDescriptorSafely(
        record: NativePacketRecord,
        state: inout PCPPNativeOfflineDocumentState
    ) throws -> PCPPNativePacketInspectionDescriptor {
        do {
            let analyzer = PacketAnalyzer(record: record).analyze()
            var session = try requireDissectionSession(in: state)
            // Another capture may have taken EPAN; dissecting this packet alone would lose earlier TCP segments.
            if !session.canFollowObservedPacket(withIdentifier: record.identifier) {
                session = try replayFirstPass(in: &state)
            }
            let inspection = try session.inspect(record)
            return makePacketInspectionDescriptor(record: record, analyzed: analyzer, wireshark: inspection)
        } catch {
            if NativeErrorIsCriticalWiresharkException(error) {
                throw error
            }
            return SwiftPacketDissector.dissect(record: record, disablesWireshark: true).inspection
        }
    }

    private func loadProgressMessage(prefix: String, packetCount: Int) -> String {
        state.read {
            $0.file.loadSummaryMessage(prefix: prefix).replacingOccurrences(
                of: "\(prefix) \($0.file.records.count) packets",
                with: "\(prefix) \(packetCount) packets"
            )
        }
    }
}

protocol PCPPNativeLiveCaptureBackend {
    func open(interfaceName: String, options: PCPPNativeCaptureOptionsDescriptor) throws -> OpaquePointer
    func read(from handle: OpaquePointer) -> LibpcapPacketReadResult
    func statistics(for handle: OpaquePointer) -> pcap_stat?
    func dataLink(for handle: OpaquePointer) -> Int32
    func breakLoop(_ handle: OpaquePointer)
    func close(_ handle: OpaquePointer)
}

private struct LibpcapLiveCaptureBackend: PCPPNativeLiveCaptureBackend {
    func open(interfaceName: String, options: PCPPNativeCaptureOptionsDescriptor) throws -> OpaquePointer {
        try Libpcap.openLive(interfaceName: interfaceName, options: options)
    }

    func read(from handle: OpaquePointer) -> LibpcapPacketReadResult {
        Libpcap.nextPacket(from: handle)
    }

    func statistics(for handle: OpaquePointer) -> pcap_stat? {
        Libpcap.stats(for: handle)
    }

    func dataLink(for handle: OpaquePointer) -> Int32 {
        Libpcap.dataLink(for: handle)
    }

    func breakLoop(_ handle: OpaquePointer) {
        Libpcap.breakLoop(handle)
    }

    func close(_ handle: OpaquePointer) {
        Libpcap.close(handle)
    }
}

/// Where a capture loop reads packets: a libpcap handle (this Mac's interface, an iPhone's rvi0) or another
/// program's pcap output (an Android device's tcpdump through adb).
protocol PCPPNativeLivePacketSource: AnyObject {
    /// The link type of the packets `read` returns; a pcap stream learns it from its file header.
    var linkLayerType: Int32 { get }
    /// The capture filter already ran in the kernel; otherwise the loop applies it to each frame.
    var isKernelFiltered: Bool { get }
    func read() -> LibpcapPacketReadResult
    /// Asks a blocked `read` to return soon; safe from any thread.
    func interrupt()
    /// Called once, after the loop reading the source has returned.
    func close()
}

/// A libpcap handle, read through the session's backend.
private final class LibpcapPacketSource: PCPPNativeLivePacketSource {
    let handle: OpaquePointer
    let linkLayerType: Int32
    private let backend: any PCPPNativeLiveCaptureBackend

    init(handle: OpaquePointer, backend: any PCPPNativeLiveCaptureBackend) {
        self.handle = handle
        self.linkLayerType = backend.dataLink(for: handle)
        self.backend = backend
    }

    // Apple's libpcap can't put a filter on a PKTAP handle (an iPhone's rvi interface).
    var isKernelFiltered: Bool { !Libpcap.isPKTAP(linkLayerType) }

    func read() -> LibpcapPacketReadResult { backend.read(from: handle) }
    func interrupt() { backend.breakLoop(handle) }
    func close() { backend.close(handle) }
}

/// An interface captured alongside the session's own, such as an iPhone's rvi0; its loop runs on `queue`.
private struct PCPPNativeAttachedCapture {
    let source: any PCPPNativeLivePacketSource
    let queue: DispatchQueue
    /// What its packets carry as their interface identifier, e.g. one per device so a reused rvi0 stays apart.
    let identifier: String
}

private struct PCPPNativeLiveSessionState {
    var handle: OpaquePointer?
    var attachedCaptures: [String: PCPPNativeAttachedCapture] = [:]
    var phase: PCPPNativeLiveSessionPhase = .ready
    var running = false
    var paused = false
    var packetNumber: UInt64 = 1
    var packetStore = NativeLivePacketDiskStore()
    var packetsReceived: UInt64 = 0
    var packetsDropped: UInt64 = 0
    var packetsDroppedByInterface: UInt64 = 0
    var liveLinkLayerType = Libpcap.dltEthernet
    var dissectionSession: WiresharkEpanSession?
    var hadWorkingDissectionSession = false
    var dnsTCPStreamParser = DNSTCPStreamParser()
    var statusMessage: String?
}

final class PCPPNativeLiveSession {
    var packetHandler: PCPPNativePacketBatchHandler?
    var phaseHandler: PCPPNativeSessionPhaseHandler?
    var healthHandler: PCPPNativeHealthHandler?
    var errorHandler: PCPPNativeErrorHandler?

    private let interfaceIdentifier: String
    private let options: PCPPNativeCaptureOptionsDescriptor
    private let disablesWireshark: Bool
    private let captureBackend: any PCPPNativeLiveCaptureBackend
    private let dissectionSessionFactory: () throws -> WiresharkEpanSession?
    private let state: Protected<PCPPNativeLiveSessionState>
    private let captureQueue = DispatchQueue(label: "com.proxyman.tcpviewer.PcapPlusPlusCore.PCPPNativeLiveSession.capture", qos: .userInitiated)
    private let captureQueueKey = DispatchSpecificKey<UInt8>()
    /// Set on each attached interface's queue to its name, so a callback never joins its own loop.
    private let attachedQueueKey = DispatchSpecificKey<String>()

    var healthSnapshot: PCPPNativeCaptureHealthDescriptor {
        state.read {
            healthDescriptor(status: nil, state: $0)
        }
    }

    init(interfaceIdentifier: String, options: PCPPNativeCaptureOptionsDescriptor, error: AutoreleasingUnsafeMutablePointer<NSError?>?) {
        self.interfaceIdentifier = interfaceIdentifier
        self.options = options
        self.disablesWireshark = false
        self.captureBackend = LibpcapLiveCaptureBackend()
        self.dissectionSessionFactory = { try WiresharkEpanSession(purpose: .live) }
        self.state = Protected(PCPPNativeLiveSessionState())
        self.captureQueue.setSpecific(key: captureQueueKey, value: 1)
    }

    init(interfaceIdentifier: String, options: PCPPNativeCaptureOptionsDescriptor, disablesWireshark: Bool, error: AutoreleasingUnsafeMutablePointer<NSError?>?) {
        self.interfaceIdentifier = interfaceIdentifier
        self.options = options
        self.disablesWireshark = disablesWireshark
        self.captureBackend = LibpcapLiveCaptureBackend()
        self.dissectionSessionFactory = disablesWireshark ? { nil } : { try WiresharkEpanSession(purpose: .live) }
        self.state = Protected(PCPPNativeLiveSessionState())
        self.captureQueue.setSpecific(key: captureQueueKey, value: 1)
    }

    init(
        interfaceIdentifier: String,
        options: PCPPNativeCaptureOptionsDescriptor,
        captureBackend: any PCPPNativeLiveCaptureBackend,
        dissectionSessionFactory: @escaping () throws -> WiresharkEpanSession? = { nil }
    ) {
        self.interfaceIdentifier = interfaceIdentifier
        self.options = options
        self.disablesWireshark = true
        self.captureBackend = captureBackend
        self.dissectionSessionFactory = dissectionSessionFactory
        self.state = Protected(PCPPNativeLiveSessionState())
        self.captureQueue.setSpecific(key: captureQueueKey, value: 1)
    }

    func start() throws {
        let shouldOpen = state.write {
            if $0.phase == .running || $0.phase == .starting {
                return false
            }
            $0.phase = .starting
            return true
        }
        guard shouldOpen else {
            return
        }

        phaseHandler?(.starting, "Starting capture on \(interfaceIdentifier)...")
        let openedHandle: OpaquePointer
        do {
            openedHandle = try captureBackend.open(interfaceName: interfaceIdentifier, options: options)
        } catch {
            state.write {
                $0.handle = nil
                $0.running = false
                $0.paused = false
                $0.phase = .failed
                $0.dissectionSession = nil
                $0.statusMessage = nil
            }
            throw error
        }

        // Acquire process-global EPAN ownership only after libpcap can start successfully.
        let nextDissectionSession: WiresharkEpanSession?
        let dissectionStatus: String?
        do {
            nextDissectionSession = try dissectionSessionFactory()
            dissectionStatus = disablesWireshark ? "Wireshark details are disabled; capture continues with the Swift dissector." : nil
        } catch {
            nextDissectionSession = nil
            dissectionStatus = "Wireshark details are unavailable; capture continues with the Swift dissector."
        }

        let linkLayerType = captureBackend.dataLink(for: openedHandle)
        state.write {
            $0.handle = openedHandle
            $0.dissectionSession = nextDissectionSession
            $0.hadWorkingDissectionSession = nextDissectionSession != nil
            $0.running = true
            $0.paused = false
            $0.phase = .running
            $0.packetNumber = 1
            $0.liveLinkLayerType = linkLayerType
            $0.packetStore.reset()
            $0.dnsTCPStreamParser.reset()
            $0.packetsReceived = 0
            $0.packetsDropped = 0
            $0.packetsDroppedByInterface = 0
            $0.statusMessage = dissectionStatus
        }
        phaseHandler?(.running, "Capture running on \(interfaceIdentifier).")
        let interfaceName = interfaceIdentifier
        let source = LibpcapPacketSource(handle: openedHandle, backend: captureBackend)
        captureQueue.async { [weak self] in
            self?.captureLoop(source: source, interfaceName: interfaceName, recordedAs: interfaceName, sessionHandle: openedHandle)
        }
    }

    /// Captures another interface into this running session, such as a USB iPhone's rvi0 next to Wi-Fi.
    /// Its packets join the same store and numbering, identified as `identifier` (the interface name by default);
    /// a failure on it drops only that interface.
    func attachInterface(_ interfaceName: String, recordedAs identifier: String? = nil) throws {
        guard try canAttach(interfaceName) else { return }
        let handle = try captureBackend.open(interfaceName: interfaceName, options: options)
        attach(LibpcapPacketSource(handle: handle, backend: captureBackend), as: interfaceName, recordedAs: identifier ?? interfaceName)
    }

    /// Captures another program's pcap output into this running session as if it were an interface, such as an
    /// Android device's `tcpdump -w -` read through adb; its packets carry `interfaceName`. The session owns
    /// `fileHandle` from here on, even when this throws, and closes it; the stream ending detaches it.
    func attachPacketStream(_ interfaceName: String, fileHandle: FileHandle) throws {
        let canAttach: Bool
        do {
            canAttach = try self.canAttach(interfaceName)
        } catch {
            try? fileHandle.close()
            throw error
        }
        guard canAttach else {
            try? fileHandle.close()
            return
        }
        attach(PcapStreamPacketSource(fileHandle: fileHandle, timeoutMilliseconds: options.readTimeoutMilliseconds),
               as: interfaceName, recordedAs: interfaceName)
    }

    // Throws without a running capture; false when the name is already captured.
    private func canAttach(_ interfaceName: String) throws -> Bool {
        let canAttach = state.read { state in
            state.running && interfaceName != interfaceIdentifier && state.attachedCaptures[interfaceName] == nil
        }
        if !canAttach, state.read({ !$0.running }) {
            throw NativeNSError(.captureStartFailed, "Start a capture before adding \(interfaceName).")
        }
        return canAttach
    }

    // Starts the source's own loop; a capture that stopped or took the name meanwhile closes it instead.
    private func attach(_ source: any PCPPNativeLivePacketSource, as interfaceName: String, recordedAs identifier: String) {
        let queue = DispatchQueue(label: "com.proxyman.tcpviewer.PcapPlusPlusCore.PCPPNativeLiveSession.capture.\(interfaceName)", qos: .userInitiated)
        queue.setSpecific(key: attachedQueueKey, value: interfaceName)
        let accepted = state.write { state -> Bool in
            guard state.running, state.attachedCaptures[interfaceName] == nil else { return false }
            state.attachedCaptures[interfaceName] = PCPPNativeAttachedCapture(source: source, queue: queue, identifier: identifier)
            return true
        }
        guard accepted else {
            source.close()
            return
        }
        queue.async { [weak self] in
            self?.captureLoop(source: source, interfaceName: interfaceName, recordedAs: identifier, sessionHandle: nil)
        }
        healthHandler?(healthSnapshot)
    }

    /// Stops capturing an attached interface; the session and its packets carry on.
    func detachInterface(_ interfaceName: String) {
        guard let attached = state.write({ $0.attachedCaptures.removeValue(forKey: interfaceName) }) else {
            return
        }
        closeAttachedCaptures([(interfaceName, attached)])
        healthHandler?(healthSnapshot)
    }

    func pause() throws {
        state.write {
            guard $0.phase == .running else { return }
            $0.paused = true
            $0.phase = .paused
        }
        phaseHandler?(.paused, "Capture paused.")
        healthHandler?(healthSnapshot)
    }

    func resume() throws {
        state.write {
            guard $0.phase == .paused else { return }
            $0.paused = false
            $0.phase = .running
        }
        phaseHandler?(.running, "Capture resumed.")
    }

    func stop() throws {
        let handleToStop = state.write { state -> OpaquePointer? in
            if state.phase == .stopped {
                return nil
            }
            state.running = false
            state.paused = false
            state.phase = state.handle == nil ? .stopped : .stopping
            return state.handle
        }

        if let handleToStop {
            phaseHandler?(.stopping, "Stopping capture...")
            captureBackend.breakLoop(handleToStop)
            waitForCaptureLoopIfNeeded()
        }
        closeAttachedCaptures(takeAttachedCaptures())
        state.write {
            try? $0.dissectionSession?.finishFirstPass()
            $0.dissectionSession = nil
        }
        if let handleToStop {
            closeCaptureHandleIfOwned(handleToStop)
        }
        state.write { $0.phase = .stopped }
        healthHandler?(healthSnapshot)
        phaseHandler?(.stopped, "Capture stopped.")
    }

    // Release the native handle even when the public session is discarded without stop().
    func shutdown() {
        let handle = state.write { state -> OpaquePointer? in
            state.running = false
            state.paused = false
            return state.handle
        }
        closeAttachedCaptures(takeAttachedCaptures())
        guard let handle else {
            return
        }

        captureBackend.breakLoop(handle)
        waitForCaptureLoopIfNeeded()
        closeCaptureHandleIfOwned(handle)
        state.write {
            $0.phase = .stopped
            $0.dissectionSession = nil
        }
    }

    func clearCapturedPackets() {
        let nextDissectionSession = try? dissectionSessionFactory()
        state.write {
            $0.packetNumber = 1
            $0.packetStore.reset()
            $0.packetsReceived = 0
            $0.packetsDropped = 0
            $0.packetsDroppedByInterface = 0
            $0.dissectionSession = nextDissectionSession
            $0.hadWorkingDissectionSession = nextDissectionSession != nil
            $0.dnsTCPStreamParser.reset()
            if nextDissectionSession != nil {
                $0.statusMessage = nil
            }
        }
    }

    func inspectPacket(withIdentifier identifier: UInt64) throws -> PCPPNativePacketInspectionDescriptor {
        try state.write { state in
            let record = try state.packetStore.record(withIdentifier: identifier)
            return autoreleasepool {
                let session: WiresharkEpanSession
                if let activeSession = state.dissectionSession,
                   state.phase != .stopped || activeSession.canFollowObservedPacket(withIdentifier: identifier) {
                    session = activeSession
                } else if state.phase == .stopped && state.hadWorkingDissectionSession {
                    // Stop releases live EPAN ownership; replay retained packets so reassembly sees earlier segments.
                    do {
                        session = try replayRetainedPackets(in: &state)
                    } catch {
                        disableWiresharkAfterFailure(error, state: &state)
                        return SwiftPacketDissector.dissect(record: record, disablesWireshark: true).inspection
                    }
                } else {
                    return SwiftPacketDissector.dissect(record: record, disablesWireshark: true).inspection
                }

                do {
                    let analyzer = PacketAnalyzer(record: record).analyze()
                    let inspection = try session.inspect(record)
                    return makePacketInspectionDescriptor(record: record, analyzed: analyzer, wireshark: inspection)
                } catch {
                    disableWiresharkAfterFailure(error, state: &state)
                    return SwiftPacketDissector.dissect(record: record, disablesWireshark: true).inspection
                }
            }
        }
    }

    func activateDisplayFilter(_ expression: String, generation: UInt64) throws -> DisplayFilterValidation {
        try state.write { state in
            let session = try prepareDisplayFilterSession(in: &state)
            return session.activateDisplayFilter(expression, generation: generation)
        }
    }

    func evaluateDisplayFilter(packetIDs: [UInt64], generation: UInt64) throws -> DisplayFilterMatchBatch {
        guard packetIDs.count <= 128 else {
            throw NativeNSError(.unavailableFeature, "Display-filter batches are limited to 128 packets.")
        }
        return try state.write { state in
            guard let session = state.dissectionSession else {
                throw NativeNSError(.unavailableFeature, "Wireshark display-filter evaluation is unavailable for this capture.")
            }
            let records = try state.packetStore.records(withIdentifiers: packetIDs)
            var evaluatedPacketIDs: [UInt64] = []
            var matchingPacketIDs: [UInt64] = []
            evaluatedPacketIDs.reserveCapacity(records.count)
            matchingPacketIDs.reserveCapacity(records.count)
            for record in records {
                if try session.evaluateDisplayFilter(record, generation: generation) {
                    matchingPacketIDs.append(record.identifier)
                }
                evaluatedPacketIDs.append(record.identifier)
            }
            return DisplayFilterMatchBatch(
                generation: generation,
                evaluatedPacketIDs: evaluatedPacketIDs,
                matchingPacketIDs: matchingPacketIDs
            )
        }
    }

    func clearDisplayFilter() {
        state.write { $0.dissectionSession?.clearDisplayFilter() }
    }

    // Follow a duplicated disk snapshot without blocking live packet storage during the retap.
    func followStream(
        containing identifier: UInt64,
        streamProtocol: FollowStreamProtocol? = nil,
        limits: FollowStreamLimits,
        progress: FollowStreamProgressHandler?,
        shouldCancel: FollowStreamCancellationCheck?
    ) throws -> FollowStream {
        let resources = try state.read { state -> (snapshot: NativeLivePacketDiskSnapshot, session: WiresharkEpanSession?) in
            guard state.dissectionSession != nil
                    || (state.phase == .stopped && state.hadWorkingDissectionSession) else {
                throw NativeNSError(.unavailableFeature, "Wireshark Stream following is unavailable for this capture.")
            }
            let snapshot = try state.packetStore.snapshotForStream(
                containing: identifier,
                maximumPacketCount: limits.maximumCandidatePacketCount,
                shouldCancel: shouldCancel
            )
            return (snapshot, state.dissectionSession)
        }
        let maximumInputBytes = limits.maximumPayloadBytes > 128 * 1_024 * 1_024
            ? 256 * 1_024 * 1_024
            : max(limits.maximumPayloadBytes * 2, 16 * 1_024 * 1_024)
        let records = try resources.snapshot.records(
            maximumBytes: maximumInputBytes,
            shouldCancel: shouldCancel
        )
        guard let selected = records.first(where: { $0.identifier == identifier }) else {
            throw NativeNSError(.fileReadFailed, "The selected packet is no longer in the live snapshot.")
        }
        // Stop releases live EPAN ownership, so rebuild a bounded session from the retained disk snapshot.
        let fields: WiresharkFollowStreamFields
        if let session = resources.session {
            fields = try session.followObservedStream(
                containing: selected,
                streamProtocol: streamProtocol,
                records: records,
                limits: limits,
                progress: progress,
                shouldCancel: shouldCancel
            )
        } else {
            fields = try WiresharkEpanSession.followStreamInTemporarySession(
                containing: selected,
                streamProtocol: streamProtocol,
                records: records,
                limits: limits,
                progress: progress,
                shouldCancel: shouldCancel
            )
        }
        return FollowStream(
            streamProtocol: fields.streamProtocol,
            client: fields.client,
            server: fields.server,
            records: fields.records,
            clientByteCount: fields.clientByteCount,
            serverByteCount: fields.serverByteCount,
            capturedThroughPacketID: resources.snapshot.capturedThroughPacketID,
            capturedAt: Date(),
            isTruncated: fields.isTruncated
        )
    }

    func reanalyzePacketSummaries() throws -> [PCPPNativePacketSummaryDescriptor] {
        try reanalyzePacketSummaries(withIdentifiers: nil)
    }

    func reanalyzePacketSummaryUpdates() throws -> [PCPPNativePacketSummaryUpdateDescriptor] {
        try reanalyzePacketSummaries().map {
            PCPPNativePacketSummaryUpdateDescriptor(
                packetIdentifier: $0.identifier,
                protocolSummary: $0.protocolSummary,
                infoSummary: $0.infoSummary
            )
        }
    }

    func reanalyzePacketSummaryUpdates(withIdentifiers identifiers: [UInt64]) throws -> [PCPPNativePacketSummaryUpdateDescriptor] {
        try reanalyzePacketSummaries(withIdentifiers: identifiers).map {
            PCPPNativePacketSummaryUpdateDescriptor(
                packetIdentifier: $0.identifier,
                protocolSummary: $0.protocolSummary,
                infoSummary: $0.infoSummary
            )
        }
    }

    // Rebuild a stopped capture's first pass so a changed TLS key log reaches packets already captured.
    // Summaries stream to `batchHandler` because a long capture should not be held in memory twice.
    // Returns false without work while capturing: new handshakes already use the current key log.
    // Throws, after possibly reporting some batches, when cancelled or when Wireshark was not held throughout.
    func redissectPacketSummaries(
        batchSize: Int,
        shouldCancel: () -> Bool = { false },
        batchHandler: ([PCPPNativePacketSummaryDescriptor]) -> Void
    ) throws -> Bool {
        try state.write { state in
            guard state.phase == .stopped, state.hadWorkingDissectionSession else {
                return false
            }
            let session = try replayRetainedPackets(in: &state, shouldCancel: shouldCancel)
            guard let ownership = session.wiresharkOwnership else {
                throw NativeNSError(.unavailableFeature, "Wireshark is busy with a live capture.")
            }
            var batch: [PCPPNativePacketSummaryDescriptor] = []
            batch.reserveCapacity(batchSize)
            try state.packetStore.forEachRecord { record in
                if shouldCancel() {
                    throw NativeNSError(.operationCancelled, "Decrypting the capture was cancelled.")
                }
                let summary = try autoreleasepool {
                    makePacketSummaryDescriptor(
                        record: record,
                        analyzed: PacketAnalyzer(record: record).analyze(),
                        wireshark: try session.summarize(record),
                        followStreamID: session.streamIdentifier(for: record.identifier)
                    )
                }
                batch.append(summary)
                if batch.count >= batchSize {
                    batchHandler(batch)
                    batch.removeAll(keepingCapacity: true)
                }
            }
            if !batch.isEmpty {
                batchHandler(batch)
            }
            guard session.wiresharkOwnership == ownership else {
                throw NativeNSError(.unavailableFeature, "Another capture used Wireshark while this one was being decrypted.")
            }
            return true
        }
    }

    private func reanalyzePacketSummaries(withIdentifiers identifiers: [UInt64]?) throws -> [PCPPNativePacketSummaryDescriptor] {
        try state.write { state in
            let selectedRecords = try state.packetStore.records(withIdentifiers: identifiers)
            return selectedRecords.map { record in
                autoreleasepool {
                    guard let session = state.dissectionSession else {
                        return SwiftPacketDissector.dissect(record: record, disablesWireshark: true).summary
                    }

                    do {
                        let wiresharkSummary = try session.summarize(record)
                        let analyzer = PacketAnalyzer(record: record).analyze()
                        return makePacketSummaryDescriptor(
                            record: record,
                            analyzed: analyzer,
                            wireshark: wiresharkSummary,
                            followStreamID: session.streamIdentifier(for: record.identifier)
                        )
                    } catch {
                        disableWiresharkAfterFailure(error, state: &state)
                        return SwiftPacketDissector.dissect(record: record, disablesWireshark: true).summary
                    }
                }
            }
        }
    }

    func exportPackets(
        withIdentifiers identifiers: [NSNumber],
        to url: URL,
        format: String,
        textStylesByPacketID: [PacketSummary.ID: PacketTextStyle] = [:],
        commentsByPacketID: [PacketSummary.ID: String] = [:],
        progressHandler: PCPPNativePacketExportProgressHandler?,
        cancellationCheck: PCPPNativeCancellationHandler?
    ) throws {
        let idSet = Set(identifiers.map(\.uint64Value))
        let selected = try state.read {
            try $0.packetStore.records(matching: idSet)
        }
        try Exporter.export(
            records: selected,
            to: url,
            format: CaptureFileFormat(exportRawValue: format),
            textStylesByPacketID: textStylesByPacketID,
            commentsByPacketID: commentsByPacketID,
            progressHandler: progressHandler,
            cancellationCheck: cancellationCheck
        )
    }

    // One loop per interface: the session's own (`sessionHandle` set) and each attached one (nil) store into the
    // same packet store, their packets identified as `identifier`. The session's own failing fails the capture;
    // an attached one ending drops only itself.
    private func captureLoop(source: any PCPPNativeLivePacketSource, interfaceName: String, recordedAs identifier: String,
                             sessionHandle: OpaquePointer?) {
        let isAttached = sessionHandle == nil
        // PKTAP handles and pcap streams (an Android device's tcpdump) can't take a kernel filter: filter frames here.
        let userFilter = source.isKernelFiltered
            ? nil
            : LibpcapUserFilter(expression: options.captureFilterExpression, snapshotLength: options.snapshotLength)
        var remoteMetadata = NativeRemoteCaptureMetadataCache()
        while true {
            let shouldContinue = state.read { state in
                state.running && (!isAttached || state.attachedCaptures[interfaceName]?.source === source)
            }
            guard shouldContinue else {
                if isAttached { finishAttachedCapture(interfaceName, source: source, message: nil) }
                break
            }
            if state.read(\.paused) {
                Thread.sleep(forTimeInterval: 0.05)
                continue
            }

            let next: (header: pcap_pkthdr, bytes: Data)
            switch source.read() {
            case .packet(let header, let bytes):
                next = (header, bytes)
            case .timeout:
                continue
            case .stopped:
                if isAttached {
                    finishAttachedCapture(interfaceName, source: source, message: "\(interfaceName) stopped capturing.")
                } else if state.read(\.running) {
                    handleCaptureReadFailure("libpcap ended capture unexpectedly.", handle: sessionHandle)
                }
                return
            case .failure(let message):
                // An attached device that leaves (unplugged, locked) ends its own loop, not the capture.
                if isAttached {
                    finishAttachedCapture(interfaceName, source: source, message: "\(interfaceName) stopped capturing: \(message)")
                } else {
                    handleCaptureReadFailure("libpcap stopped reading packets: \(message)", handle: sessionHandle)
                }
                return
            }
            let packetTimestamp = Date(timeIntervalSince1970: TimeInterval(next.header.ts.tv_sec) + TimeInterval(next.header.ts.tv_usec) / 1_000_000)
            // An iPhone's rvi interface wraps each frame in PKTAP: store the frame, keep the header's facts.
            let frame = LiveCaptureFrame.make(bytes: next.bytes, originalLength: Int(next.header.len), linkLayerType: source.linkLayerType)
            if let userFilter, !userFilter.matches(frame.bytes, originalLength: frame.originalLength, linkLayerType: frame.linkLayerType) {
                continue
            }
            let remoteCapture = frame.header.map { remoteMetadata.metadata(for: $0) }
            let captured: (record: NativePacketRecord, analyzed: AnalyzedPacket)
            do {
                captured = try state.write {
                    let record = NativePacketRecord(
                        identifier: $0.packetNumber,
                        packetNumber: $0.packetNumber,
                        timestamp: packetTimestamp,
                        rawBytes: frame.bytes,
                        originalLength: frame.originalLength,
                        linkLayerType: frame.linkLayerType,
                        interfaceIdentifier: identifier,
                        interfaceName: interfaceName,
                        packetComment: nil,
                        interfaceDescription: frame.header?.deviceInterfaceName.map { "iOS device \($0)" },
                        packetFlags: frame.header?.pcapNGFlags,
                        remoteCapture: remoteCapture
                    )
                    let analyzed = PacketAnalyzer(record: record).analyze()
                    try $0.packetStore.append(record)
                    $0.packetNumber += 1
                    $0.packetsReceived += 1
                    return (record, analyzed)
                }
            } catch {
                handleCaptureReadFailure("Live packet storage failed: \(error.localizedDescription)", handle: sessionHandle)
                return
            }
            let record = captured.record

            let result: (summary: PCPPNativePacketSummaryDescriptor, degraded: Bool) = autoreleasepool {
                state.write {
                    var analyzed = captured.analyzed
                    mergeDNSResolutions(
                        $0.dnsTCPStreamParser.resolutions(for: analyzed, at: record.timestamp),
                        into: &analyzed
                    )
                    guard let session = $0.dissectionSession else {
                        return (SwiftPacketDissector.dissect(
                            record: record,
                            disablesWireshark: true,
                            analyzedPacket: analyzed
                        ).summary, false)
                    }

                    do {
                        let streamIndexUpdates = try session.observe(record)
                        $0.packetStore.markStreamsReady(streamIndexUpdates)
                        let wiresharkSummary = try session.summarize(record)
                        return (makePacketSummaryDescriptor(
                            record: record,
                            analyzed: analyzed,
                            wireshark: wiresharkSummary,
                            followStreamID: session.streamIdentifier(for: record.identifier)
                        ), false)
                    } catch {
                        disableWiresharkAfterFailure(error, state: &$0)
                        return (SwiftPacketDissector.dissect(
                            record: record,
                            disablesWireshark: true,
                            analyzedPacket: analyzed
                        ).summary, true)
                    }
                }
            }
            if result.degraded {
                healthHandler?(healthSnapshot)
            }
            packetHandler?([result.summary])
            if record.packetNumber % 128 == 0 {
                healthHandler?(healthSnapshot)
            }
        }
    }

    // `handle` is the session's own; an attached loop's storage failure passes nil and leaves stop() to close it.
    private func handleCaptureReadFailure(_ message: String, handle: OpaquePointer?) {
        let error = NativeNSError(.captureStopFailed, message)
        state.write { state in
            state.running = false
            state.paused = false
            state.phase = .failed
            state.statusMessage = message
            state.dissectionSession = nil
        }
        if let handle { closeCaptureHandleIfOwned(handle) }
        errorHandler?(error)
        phaseHandler?(.failed, message)
    }

    private func closeCaptureHandleIfOwned(_ handle: OpaquePointer) {
        let statistics = captureBackend.statistics(for: handle)
        let shouldClose = state.write { state -> Bool in
            guard state.handle == handle else {
                return false
            }
            if let statistics {
                // Attached interfaces count into packetsReceived too; libpcap only knows this handle's share.
                state.packetsReceived = max(state.packetsReceived, UInt64(statistics.ps_recv))
                state.packetsDropped = UInt64(statistics.ps_drop)
                state.packetsDroppedByInterface = UInt64(statistics.ps_ifdrop)
            }
            state.handle = nil
            return true
        }
        if shouldClose {
            captureBackend.close(handle)
        }
    }

    private func takeAttachedCaptures() -> [(String, PCPPNativeAttachedCapture)] {
        state.write { state in
            let attached = state.attachedCaptures.map { ($0.key, $0.value) }
            state.attachedCaptures = [:]
            return attached
        }
    }

    // Whoever removes an attached capture from the state closes its source, after its loop has returned.
    private func closeAttachedCaptures(_ captures: [(String, PCPPNativeAttachedCapture)]) {
        for (_, capture) in captures {
            capture.source.interrupt()
        }
        for (name, capture) in captures {
            if DispatchQueue.getSpecific(key: attachedQueueKey) != name {
                capture.queue.sync {}
            }
            capture.source.close()
        }
    }

    // An attached loop that ended on its own (read failure, session stopping) closes its source if it still owns it.
    private func finishAttachedCapture(_ interfaceName: String, source: any PCPPNativeLivePacketSource, message: String?) {
        let owned = state.write { state -> Bool in
            guard state.attachedCaptures[interfaceName]?.source === source else { return false }
            state.attachedCaptures[interfaceName] = nil
            if let message { state.statusMessage = message }
            return true
        }
        guard owned else { return }
        source.close()
        healthHandler?(healthSnapshot)
    }

    private func waitForCaptureLoopIfNeeded() {
        // A callback may release the public session on this queue; never synchronously join it from itself.
        guard DispatchQueue.getSpecific(key: captureQueueKey) == nil else {
            return
        }
        captureQueue.sync {}
    }

    private func disableWiresharkAfterFailure(_ error: Error, state: inout PCPPNativeLiveSessionState) {
        let message = NativeBridgeMapper.coreError(error, defaultCode: .unavailableFeature).message
        state.dissectionSession = nil
        state.hadWorkingDissectionSession = false
        state.statusMessage = "Wireshark details are unavailable; capture continues with the Swift dissector. \(message)"
    }

    // Rehydrate stopped live captures once, while active captures keep their incremental first pass.
    private func prepareDisplayFilterSession(
        in state: inout PCPPNativeLiveSessionState
    ) throws -> WiresharkEpanSession {
        if let session = state.dissectionSession {
            return session
        }
        return try replayRetainedPackets(in: &state)
    }

    // Rebuild a stopped capture's first pass from the retained packets, in capture order.
    private func replayRetainedPackets(
        in state: inout PCPPNativeLiveSessionState,
        shouldCancel: () -> Bool = { false }
    ) throws -> WiresharkEpanSession {
        let session = try WiresharkEpanSession()
        try state.packetStore.forEachRecord { record in
            if shouldCancel() {
                throw NativeNSError(.operationCancelled, "Decrypting the capture was cancelled.")
            }
            try session.observe(record)
        }
        try session.finishFirstPass()
        state.dissectionSession = session
        state.hadWorkingDissectionSession = true
        return session
    }

    private func healthDescriptor(status: String?, state: PCPPNativeLiveSessionState) -> PCPPNativeCaptureHealthDescriptor {
        PCPPNativeCaptureHealthDescriptor(
            packetsReceived: state.packetsReceived,
            packetsDropped: state.packetsDropped,
            packetsDroppedByInterface: state.packetsDroppedByInterface,
            packetsObserved: state.packetsReceived + state.packetsDropped,
            lastUpdated: Date(),
            statusMessage: status ?? state.statusMessage,
            attachedInterfaces: state.attachedCaptures.values.map(\.identifier).sorted()
        )
    }
}

// Merge stream observations with packet-local parsing while preserving stable order.
private func mergeDNSResolutions(_ resolutions: [DNSResolutionObservation], into packet: inout AnalyzedPacket) {
    guard !resolutions.isEmpty else {
        return
    }
    var seen = Set(packet.dnsResolutions)
    packet.dnsResolutions.append(contentsOf: resolutions.filter { seen.insert($0).inserted })
}

private func makePacketSummaryDescriptor(
    record: NativePacketRecord,
    analyzed: AnalyzedPacket,
    wireshark: WiresharkPacketSummaryFields,
    followStreamID: FollowStreamID? = nil
) -> PCPPNativePacketSummaryDescriptor {
    PCPPNativePacketSummaryDescriptor(
        identifier: record.identifier,
        packetNumber: record.packetNumber,
        timestamp: record.timestamp,
        interfaceIdentifier: record.interfaceIdentifier,
        transportHint: transportHint(analyzed: analyzed, wireshark: wireshark),
        protocolSummary: wireshark.protocolSummary,
        sourceEndpoint: PCPPNativePacketEndpointDescriptor(
            address: analyzed.sourceAddress,
            port: analyzed.sourcePort.map { NSNumber(value: $0) }
        ),
        destinationEndpoint: PCPPNativePacketEndpointDescriptor(
            address: analyzed.destinationAddress,
            port: analyzed.destinationPort.map { NSNumber(value: $0) }
        ),
        originalLength: record.originalLength,
        capturedLength: record.rawBytes.count,
        streamIdentifier: analyzed.streamID.map { NSNumber(value: $0) },
        followStreamIdentifier: followStreamID,
        tcpFlags: analyzed.tcpFlags,
        tcpPayloadLength: analyzed.tcpPayloadLength.map { NSNumber(value: $0) },
        infoSummary: wireshark.infoSummary,
        layers: analyzed.layers.map { PCPPNativePacketLayerDescriptor(name: $0.name, detailSummary: $0.detailSummary) },
        decodeStatus: decodeStatusDescriptor(analyzed.decodeStatus),
        captureMetadata: captureMetadataDescriptor(record),
        sniDomainName: wireshark.sniDomainName,
        dnsResolutions: analyzed.dnsResolutions,
        textStyle: record.textStyle
    )
}

private func transportHint(analyzed: AnalyzedPacket, wireshark: WiresharkPacketSummaryFields) -> PCPPNativeTransportHint {
    let protocolSummary = wireshark.protocolSummary?.lowercased() ?? ""
    let infoSummary = wireshark.infoSummary.lowercased()

    // Wireshark has conversation/reassembly state that the metadata analyzer intentionally does not keep.
    // Let epan's decoded protocol win for app-level hints when it has stronger evidence.
    if wireshark.sniDomainName?.isEmpty == false
        || protocolSummary.contains("tls")
        || infoSummary.contains("client hello")
        || infoSummary.contains("server hello") {
        return .tls
    }
    if protocolSummary.contains("dns") {
        return .dns
    }
    if protocolSummary.contains("websocket") {
        return .websocket
    }
    if protocolSummary.contains("http") {
        return .http1
    }

    return analyzed.transportHint.nativeHint
}

private func makePacketInspectionDescriptor(
    record: NativePacketRecord,
    analyzed: AnalyzedPacket,
    wireshark: WiresharkPacketInspectionFields
) -> PCPPNativePacketInspectionDescriptor {
    PCPPNativePacketInspectionDescriptor(
        packetIdentifier: record.identifier,
        packetNumber: record.packetNumber,
        rawBytes: record.rawBytes,
        byteViews: wireshark.byteViews.isEmpty ? [PCPPNativePacketByteViewDescriptor(identifier: "frame", label: "Frame", bytes: record.rawBytes)] : wireshark.byteViews,
        detailNodes: wireshark.detailNodes,
        decodeStatus: decodeStatusDescriptor(analyzed.decodeStatus)
    )
}

private func decodeStatusDescriptor(_ status: PacketDecodeStatus) -> PCPPNativeDecodeStatusDescriptor {
    PCPPNativeDecodeStatusDescriptor(kind: status.kind.nativeKind, reason: status.reason)
}

private func captureMetadataDescriptor(_ record: NativePacketRecord) -> PCPPNativePacketCaptureMetadataDescriptor {
    PCPPNativePacketCaptureMetadataDescriptor(
        linkType: nativeLinkType(record.linkLayerType),
        truncated: record.rawBytes.count < record.originalLength,
        packetComment: record.packetComment,
        interfaceName: record.interfaceName,
        remoteCapture: record.remoteCapture
    )
}

private func nativeLinkType(_ linkLayerType: Int32) -> PCPPNativeLinkType {
    switch linkLayerType {
    case Libpcap.dltEthernet:
        return .ethernet
    case Libpcap.dltNull:
        return .loopback
    case _ where Libpcap.isRawIP(linkLayerType):
        return .raw
    default:
        return .unknown
    }
}

#if DEBUG
private struct PCPPNativeLivePacketStoreTestProbeState {
    var packetStore = NativeLivePacketDiskStore()
    var dissectionSession: WiresharkEpanSession?
}

final class PCPPNativeLivePacketStoreTestProbe {
    private let state: Protected<PCPPNativeLivePacketStoreTestProbeState>
    var packetCount: UInt {
        state.read { UInt($0.packetStore.count) }
    }

    var backingFileSize: UInt64 {
        state.read { $0.packetStore.backingFileSize }
    }

    var backingFileExists: Bool {
        state.read { $0.packetStore.fileExists }
    }

    var backingFilePath: String {
        state.read { $0.packetStore.filePath }
    }

    init() {
        self.state = Protected(PCPPNativeLivePacketStoreTestProbeState(dissectionSession: try? WiresharkEpanSession()))
    }

    func appendPacket(identifier: UInt64, rawBytes: Data, timestamp: Date, linkLayerType: Int, originalLength: Int) throws {
        try state.write {
            let packetNumber = UInt64($0.packetStore.count + 1)
            let record = NativePacketRecord(
                identifier: identifier,
                packetNumber: packetNumber,
                timestamp: timestamp,
                rawBytes: rawBytes,
                originalLength: originalLength,
                linkLayerType: Int32(linkLayerType),
                interfaceIdentifier: nil,
                interfaceName: nil,
                packetComment: nil
            )
            try $0.packetStore.append(record)
            try requireDissectionSession(in: $0).observe(record)
        }
    }

    func inspectPacket(identifier: UInt64) throws -> PCPPNativePacketInspectionDescriptor {
        try state.write { state in
            let record = try state.packetStore.record(withIdentifier: identifier)
            return try autoreleasepool {
                let analyzer = PacketAnalyzer(record: record).analyze()
                let inspection = try requireDissectionSession(in: state).inspect(record)
                return makePacketInspectionDescriptor(record: record, analyzed: analyzer, wireshark: inspection)
            }
        }
    }

    func reanalyzePacketSummaries(upTo identifier: UInt64) throws -> [PCPPNativePacketSummaryDescriptor] {
        try state.write { state in
            let selectedRecords = try state.packetStore.records(upTo: identifier)
            let session = try requireDissectionSession(in: state)
            return try selectedRecords.map { record in
                try autoreleasepool {
                    try session.observe(record)
                    let wiresharkSummary = try session.summarize(record)
                    let analyzer = PacketAnalyzer(record: record).analyze()
                    return makePacketSummaryDescriptor(
                        record: record,
                        analyzed: analyzer,
                        wireshark: wiresharkSummary,
                        followStreamID: session.streamIdentifier(for: record.identifier)
                    )
                }
            }
        }
    }

    func reanalyzePacketSummaryUpdates(upTo identifier: UInt64) throws -> [PCPPNativePacketSummaryUpdateDescriptor] {
        try reanalyzePacketSummaries(upTo: identifier).map {
            PCPPNativePacketSummaryUpdateDescriptor(packetIdentifier: $0.identifier, protocolSummary: $0.protocolSummary, infoSummary: $0.infoSummary)
        }
    }

    func offset(identifier: UInt64) throws -> NSNumber {
        try state.read {
            NSNumber(value: try $0.packetStore.offset(for: identifier))
        }
    }

    func cleanup() {
        state.write {
            $0.packetStore.reset()
            $0.dissectionSession = nil
        }
    }

    private func requireDissectionSession(in state: PCPPNativeLivePacketStoreTestProbeState) throws -> WiresharkEpanSession {
        guard let dissectionSession = state.dissectionSession else {
            throw NativeNSError(.unavailableFeature, "Wireshark libwireshark backend is unavailable.")
        }
        return dissectionSession
    }
}
#endif

enum Exporter {
    static func export(
        records: [NativePacketRecord],
        to url: URL,
        format: CaptureFileFormat,
        textStylesByPacketID: [PacketSummary.ID: PacketTextStyle] = [:],
        commentsByPacketID: [PacketSummary.ID: String] = [:],
        decryptionSecrets: [NativeDecryptionSecret] = [],
        progressHandler: PCPPNativePacketExportProgressHandler?,
        cancellationCheck: PCPPNativeCancellationHandler?
    ) throws {
        guard !records.isEmpty else {
            throw NativeNSError(.fileWriteFailed, "There are no packets to export.")
        }
        for index in records.indices {
            if cancellationCheck?() == true {
                throw NativeNSError(.operationCancelled, "Packet export was cancelled.")
            }
            progressHandler?(UInt(index), UInt(records.count))
        }
        try NativeCaptureFile.write(
            records: records,
            to: url,
            format: format,
            textStylesByPacketID: textStylesByPacketID,
            commentsByPacketID: commentsByPacketID,
            decryptionSecrets: decryptionSecrets
        )
        progressHandler?(UInt(records.count), UInt(records.count))
    }
}

private extension NativeCaptureFile {
    static func empty(url: URL) -> NativeCaptureFile {
        NativeCaptureFile(
            url: url,
            format: .pcapng,
            records: [],
            metadata: PCPPNativeCaptureDocumentMetadataDescriptor(
                format: CaptureFileFormat.pcapng.rawValue,
                operatingSystem: nil,
                hardware: nil,
                captureApplication: nil,
                fileComment: nil
            )
        )
    }
}
