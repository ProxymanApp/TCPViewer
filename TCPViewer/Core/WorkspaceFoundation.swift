//
//  WorkspaceFoundation.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 23/4/26.
//

import AppKit
import Foundation
import PcapPlusPlusCore
import SystemConfiguration
import UniformTypeIdentifiers

enum PacketIngestMutation: Sendable, Equatable {
    case none
    case reset
    case replace
    case append(Range<Int>)
    case appendWithMetadataUpdates(range: Range<Int>, updatedPacketIDs: [PacketSummary.ID])
    case metadataUpdate(packetIDs: [PacketSummary.ID])
}

struct ImportedCaptureFileID: Hashable, Sendable, Codable {
    let rawValue: String
}

struct ImportedCaptureFile: Identifiable, Sendable, Equatable {
    let id: ImportedCaptureFileID
    let url: URL
    let displayName: String
    let packetIDs: [PacketSummary.ID]

    var packetCount: Int {
        packetIDs.count
    }
}

struct ImportedPacketReference: Sendable, Equatable {
    let fileID: ImportedCaptureFileID
    let originalPacketID: PacketSummary.ID
}

struct PacketIngestState: Sendable, Equatable {
    var source: CaptureSource?
    var backingIdentity: String?
    var packets: [PacketSummary]
    var packetIndexByID: [PacketSummary.ID: Int]
    var importedFiles: [ImportedCaptureFile]
    var importedPacketReferenceByID: [PacketSummary.ID: ImportedPacketReference]
    var sessionClientIconFilePathByClientID: [String: String]
    var packetRevision: UInt64
    var packetLineageRevision: UInt64
    // Bumped when the same packets were dissected again (e.g. a new TLS key log), so Wireshark filter results go stale.
    var dissectionRevision: UInt64 = 0
    var lastMutation: PacketIngestMutation
    var lastBatchCount: Int
    var truncatedPacketCount: Int
    var decodeIssueCount: Int
    var statusMessage: String

    static let empty = PacketIngestState(
        source: nil,
        backingIdentity: nil,
        packets: [],
        packetIndexByID: [:],
        importedFiles: [],
        importedPacketReferenceByID: [:],
        sessionClientIconFilePathByClientID: [:],
        packetRevision: 0,
        packetLineageRevision: 0,
        lastMutation: .none,
        lastBatchCount: 0,
        truncatedPacketCount: 0,
        decodeIssueCount: 0,
        statusMessage: "No packets loaded yet."
    )

    var totalPacketCount: Int {
        packets.count
    }

    func packet(withID identifier: PacketSummary.ID?) -> PacketSummary? {
        guard let identifier,
              let packetIndex = packetIndexByID[identifier],
              packets.indices.contains(packetIndex) else {
            return nil
        }

        return packets[packetIndex]
    }

    func importedPacketReference(for identifier: PacketSummary.ID?) -> ImportedPacketReference? {
        guard let identifier else {
            return nil
        }

        return importedPacketReferenceByID[identifier]
    }

    mutating func reset(source: CaptureSource? = nil, message: String) {
        self.source = source
        backingIdentity = source == nil ? nil : UUID().uuidString
        packets = []
        packetIndexByID = [:]
        importedFiles = []
        importedPacketReferenceByID = [:]
        sessionClientIconFilePathByClientID = [:]
        packetRevision &+= 1
        packetLineageRevision &+= 1
        lastMutation = .reset
        lastBatchCount = 0
        truncatedPacketCount = 0
        decodeIssueCount = 0
        statusMessage = message
    }

    // Replace and fold metadata back-fills into the same mutation, so consumers see one .replace
    // event instead of a .replace immediately followed by a .metadataUpdate.
    mutating func replaceAndApplyMetadataUpdates(
        with batch: [PacketSummary],
        metadataUpdates: [PacketMetadataUpdate],
        source: CaptureSource,
        message: String? = nil
    ) {
        replace(with: batch, source: source, message: message)
        _ = applyMetadataUpdatesInPlace(metadataUpdates)
    }

    mutating func replace(with batch: [PacketSummary], source: CaptureSource, message: String? = nil) {
        self.source = source
        packets = batch
        rebuildPacketIndex()
        importedFiles = []
        importedPacketReferenceByID = [:]
        sessionClientIconFilePathByClientID = [:]
        packetRevision &+= 1
        packetLineageRevision &+= 1
        lastMutation = .replace
        lastBatchCount = batch.count
        recalculateCounters()
        if let message {
            statusMessage = message
        }
    }

    mutating func replaceSession(
        with batch: [PacketSummary],
        importedFiles: [ImportedCaptureFile],
        importedPacketReferenceByID: [PacketSummary.ID: ImportedPacketReference],
        clientIconFilePathByClientID: [String: String],
        source: CaptureSource,
        message: String? = nil
    ) {
        replace(with: batch, source: source, message: message)
        self.importedFiles = importedFiles
        self.importedPacketReferenceByID = importedPacketReferenceByID
        self.sessionClientIconFilePathByClientID = clientIconFilePathByClientID
    }

    mutating func appendImportedFile(
        _ file: ImportedCaptureFile,
        packets batch: [PacketSummary],
        originalPacketIDs: [PacketSummary.ID],
        metadataUpdates: [PacketMetadataUpdate] = [],
        message: String? = nil
    ) {
        guard batch.count == originalPacketIDs.count else {
            lastMutation = .none
            return
        }

        source = .offline
        if backingIdentity == nil {
            backingIdentity = UUID().uuidString
        }

        let startIndex = packets.count
        packets.append(contentsOf: batch)
        for (offset, packet) in batch.enumerated() {
            packetIndexByID[packet.id] = startIndex + offset
            importedPacketReferenceByID[packet.id] = ImportedPacketReference(
                fileID: file.id,
                originalPacketID: originalPacketIDs[offset]
            )
        }
        importedFiles.append(file)
        let updatedPacketIDs = applyMetadataUpdatesInPlace(metadataUpdates)
        packetRevision &+= 1
        if batch.isEmpty {
            packetLineageRevision &+= 1
            lastMutation = .replace
        } else {
            lastMutation = updatedPacketIDs.isEmpty
                ? .append(startIndex..<packets.count)
                : .appendWithMetadataUpdates(range: startIndex..<packets.count, updatedPacketIDs: updatedPacketIDs)
        }
        lastBatchCount = batch.count
        addCounters(for: batch)
        if let message {
            statusMessage = message
        }
    }

    mutating func append(_ batch: [PacketSummary], source: CaptureSource, message: String? = nil) {
        self.source = source
        let startIndex = packets.count
        packets.append(contentsOf: batch)
        if !batch.isEmpty {
            for (offset, packet) in batch.enumerated() {
                packetIndexByID[packet.id] = startIndex + offset
            }
            packetRevision &+= 1
            lastMutation = .append(startIndex..<packets.count)
            addCounters(for: batch)
        } else {
            lastMutation = .none
        }
        lastBatchCount = batch.count
        if let message {
            statusMessage = message
        }
    }

    mutating func delete(packetIDs: Set<PacketSummary.ID>, message: String? = nil) {
        guard !packetIDs.isEmpty else {
            lastMutation = .none
            return
        }

        let originalCount = packets.count
        packets.removeAll { packetIDs.contains($0.id) }
        guard packets.count != originalCount else {
            lastMutation = .none
            return
        }

        rebuildPacketIndex()
        importedPacketReferenceByID = importedPacketReferenceByID.filter { packetIndexByID[$0.key] != nil }
        importedFiles = importedFiles.compactMap { file in
            let remainingPacketIDs = file.packetIDs.filter { packetIndexByID[$0] != nil }
            guard !remainingPacketIDs.isEmpty else {
                return nil
            }

            return ImportedCaptureFile(
                id: file.id,
                url: file.url,
                displayName: file.displayName,
                packetIDs: remainingPacketIDs
            )
        }
        packetRevision &+= 1
        packetLineageRevision &+= 1
        lastMutation = .replace
        lastBatchCount = 0
        recalculateCounters()
        if let message {
            statusMessage = message
        }
    }

    mutating func applyMetadataUpdates(_ updates: [PacketMetadataUpdate]) {
        let updatedIDs = applyMetadataUpdatesInPlace(updates)
        guard !updatedIDs.isEmpty else {
            return
        }

        packetRevision &+= 1
        lastMutation = .metadataUpdate(packetIDs: updatedIDs)
    }

    mutating func applySummaryUpdates(_ updates: [PacketSummaryUpdate]) {
        var updatedIDs: [PacketSummary.ID] = []
        for update in updates {
            guard let packetIndex = packetIndexByID[update.packetID] else {
                continue
            }

            let currentPacket = packets[packetIndex]
            let updatedPacket = currentPacket.tcpviewerApplying(summaryUpdate: update)
            guard updatedPacket != currentPacket else {
                continue
            }

            packets[packetIndex] = updatedPacket
            updatedIDs.append(update.packetID)
        }

        guard !updatedIDs.isEmpty else {
            return
        }

        packetRevision &+= 1
        lastMutation = .metadataUpdate(packetIDs: updatedIDs)
    }

    // Update only indexed packet IDs so styling remains bounded for large live captures.
    @discardableResult
    mutating func applyTextStyleMutation(
        _ mutation: PacketTextStyleMutation,
        packetIDs: Set<PacketSummary.ID>
    ) -> [PacketSummary.ID] {
        var updatedIDs: [PacketSummary.ID] = []
        updatedIDs.reserveCapacity(packetIDs.count)
        for packetID in packetIDs {
            guard let packetIndex = packetIndexByID[packetID] else {
                continue
            }

            let packet = packets[packetIndex]
            let updatedStyle = mutation.applying(to: packet.resolvedTextStyle)
            guard updatedStyle != packet.resolvedTextStyle else {
                continue
            }

            packets[packetIndex] = packet.applying(textStyle: updatedStyle)
            updatedIDs.append(packetID)
        }

        guard !updatedIDs.isEmpty else {
            lastMutation = .none
            return []
        }

        updatedIDs.sort()
        packetRevision &+= 1
        lastMutation = .metadataUpdate(packetIDs: updatedIDs)
        return updatedIDs
    }

    // Update indexed comments without scanning the full live-capture packet list.
    @discardableResult
    mutating func setCustomComment(
        _ comment: String,
        packetIDs: Set<PacketSummary.ID>
    ) -> [PacketSummary.ID] {
        let sanitizedComment = PacketComment.sanitized(comment)
        guard !sanitizedComment.isEmpty else {
            return []
        }

        var updatedIDs: [PacketSummary.ID] = []
        updatedIDs.reserveCapacity(packetIDs.count)
        for packetID in packetIDs {
            guard let packetIndex = packetIndexByID[packetID] else {
                continue
            }
            let packet = packets[packetIndex]
            guard packet.customComment != sanitizedComment else {
                continue
            }
            packets[packetIndex] = packet.applying(customComment: sanitizedComment)
            updatedIDs.append(packetID)
        }

        guard !updatedIDs.isEmpty else {
            lastMutation = .none
            return []
        }

        updatedIDs.sort()
        packetRevision &+= 1
        lastMutation = .metadataUpdate(packetIDs: updatedIDs)
        return updatedIDs
    }

    // Append a batch and fold metadata updates that target older packets into a single mutation,
    // so consumers can take their cheap append paths without a redundant didSet fire.
    mutating func appendAndApplyMetadataUpdates(
        _ batch: [PacketSummary],
        metadataUpdates: [PacketMetadataUpdate],
        source: CaptureSource,
        message: String? = nil
    ) {
        guard !batch.isEmpty || !metadataUpdates.isEmpty else {
            lastMutation = .none
            return
        }

        let appendStart = packets.count
        let appendedIDs: Set<PacketSummary.ID>
        let appendedRange: Range<Int>?
        if !batch.isEmpty {
            self.source = source
            packets.append(contentsOf: batch)
            for (offset, packet) in batch.enumerated() {
                packetIndexByID[packet.id] = appendStart + offset
            }
            addCounters(for: batch)
            appendedIDs = Set(batch.map(\.id))
            appendedRange = appendStart..<packets.count
            lastBatchCount = batch.count
        } else {
            appendedIDs = []
            appendedRange = nil
        }

        let allUpdatedIDs = applyMetadataUpdatesInPlace(metadataUpdates)
        // Updates that target packets just appended don't need to be reported as a separate
        // metadata update — those packets are already in their correct buckets/rows.
        let priorUpdatedIDs = allUpdatedIDs.filter { !appendedIDs.contains($0) }

        if let appendedRange {
            if priorUpdatedIDs.isEmpty {
                lastMutation = .append(appendedRange)
            } else {
                lastMutation = .appendWithMetadataUpdates(range: appendedRange, updatedPacketIDs: priorUpdatedIDs)
            }
        } else if !priorUpdatedIDs.isEmpty {
            lastMutation = .metadataUpdate(packetIDs: priorUpdatedIDs)
        } else {
            lastMutation = .none
        }

        if appendedRange != nil || !priorUpdatedIDs.isEmpty {
            packetRevision &+= 1
        }

        if let message {
            statusMessage = message
        }
    }

    @discardableResult
    private mutating func applyMetadataUpdatesInPlace(_ updates: [PacketMetadataUpdate]) -> [PacketSummary.ID] {
        var updatedIDs: [PacketSummary.ID] = []
        for update in updates {
            for packetID in update.packetIDs {
                guard let packetIndex = packetIndexByID[packetID] else {
                    continue
                }

                let currentPacket = packets[packetIndex]
                let updatedPacket = currentPacket.tcpviewerApplying(
                    sniDomainName: update.sniDomainName,
                    dnsDomainName: update.dnsDomainName,
                    client: update.client,
                    direction: update.direction
                )
                guard updatedPacket != currentPacket else {
                    continue
                }

                packets[packetIndex] = updatedPacket
                updatedIDs.append(packetID)
            }
        }
        return updatedIDs
    }

    static func == (lhs: PacketIngestState, rhs: PacketIngestState) -> Bool {
        lhs.source == rhs.source &&
            lhs.packetRevision == rhs.packetRevision &&
            lhs.packetLineageRevision == rhs.packetLineageRevision &&
            lhs.lastMutation == rhs.lastMutation &&
            lhs.lastBatchCount == rhs.lastBatchCount &&
            lhs.truncatedPacketCount == rhs.truncatedPacketCount &&
            lhs.decodeIssueCount == rhs.decodeIssueCount &&
            lhs.statusMessage == rhs.statusMessage &&
            lhs.importedFiles == rhs.importedFiles &&
            lhs.packets.count == rhs.packets.count
    }

    private mutating func addCounters(for batch: [PacketSummary]) {
        for packet in batch {
            if packet.captureMetadata.isTruncated {
                truncatedPacketCount += 1
            }

            if packet.decodeStatus.kind != .complete {
                decodeIssueCount += 1
            }
        }
    }

    private mutating func recalculateCounters() {
        truncatedPacketCount = packets.reduce(into: 0) { partialResult, packet in
            if packet.captureMetadata.isTruncated {
                partialResult += 1
            }
        }
        decodeIssueCount = packets.reduce(into: 0) { partialResult, packet in
            if packet.decodeStatus.kind != .complete {
                partialResult += 1
            }
        }
    }

    private mutating func rebuildPacketIndex() {
        packetIndexByID = Dictionary(uniqueKeysWithValues: packets.enumerated().map { index, packet in
            (packet.id, index)
        })
    }
}

struct FollowStreamNavigation: Equatable {
    struct Entry: Equatable {
        let streamID: UInt32
        let packetID: PacketSummary.ID
    }

    let streamProtocol: FollowStreamProtocol
    let entries: [Entry]
    let selectedIndex: Int

    var selectedEntry: Entry {
        entries[selectedIndex]
    }

    // Build a sorted stream list without crossing imported capture-file boundaries.
    init?(ingestState: PacketIngestState, selectedPacketID: PacketSummary.ID) {
        guard let selectedPacket = ingestState.packet(withID: selectedPacketID),
              let selectedIdentity = selectedPacket.followStreamID else {
            return nil
        }

        let selectedStreamID = selectedIdentity.streamID
        self.streamProtocol = selectedIdentity.streamProtocol
        let selectedReference = ingestState.importedPacketReference(for: selectedPacketID)
        var packetIDByStreamID: [UInt32: PacketSummary.ID] = [:]
        for packet in ingestState.packets {
            guard let identity = packet.followStreamID, identity.streamProtocol == streamProtocol else {
                continue
            }
            let streamID = identity.streamID
            let candidateReference = ingestState.importedPacketReference(for: packet.id)
            let belongsToSelectedCapture = selectedReference.map { selected in
                candidateReference?.fileID == selected.fileID
            } ?? (candidateReference == nil)
            guard belongsToSelectedCapture, packetIDByStreamID[streamID] == nil else {
                continue
            }
            packetIDByStreamID[streamID] = packet.id
        }
        packetIDByStreamID[selectedStreamID] = selectedPacketID

        let entries = packetIDByStreamID.keys.sorted().compactMap { streamID in
            packetIDByStreamID[streamID].map { Entry(streamID: streamID, packetID: $0) }
        }
        guard let selectedIndex = entries.firstIndex(where: { $0.streamID == selectedStreamID }) else {
            return nil
        }
        self.entries = entries
        self.selectedIndex = selectedIndex
    }

    private init(streamProtocol: FollowStreamProtocol, entries: [Entry], selectedIndex: Int) {
        self.streamProtocol = streamProtocol
        self.entries = entries
        self.selectedIndex = selectedIndex
    }

    // Return the same capture-scoped list focused on another available stream.
    func selecting(index: Int) -> FollowStreamNavigation? {
        guard entries.indices.contains(index) else {
            return nil
        }
        return FollowStreamNavigation(streamProtocol: streamProtocol, entries: entries, selectedIndex: index)
    }
}

struct FollowStreamCaptureIdentity: Sendable, Equatable {
    let backingIdentity: String?
    let packetLineageRevision: UInt64

    init(ingestState: PacketIngestState) {
        backingIdentity = ingestState.backingIdentity
        packetLineageRevision = ingestState.packetLineageRevision
    }

    // Reveal only when the packet still belongs to the capture that produced the follow result.
    func canReveal(packetID: PacketSummary.ID, in ingestState: PacketIngestState) -> Bool {
        backingIdentity == ingestState.backingIdentity &&
            packetLineageRevision == ingestState.packetLineageRevision &&
            ingestState.packet(withID: packetID) != nil
    }
}

struct CaptureDocumentState: Sendable, Equatable {
    enum Phase: String, Sendable {
        case idle
        case opening
        case loaded
        case saving
        case saved
        case reopening
        case failed
    }

    var phase: Phase
    var fileURL: URL?
    var format: CaptureFileFormat?
    var metadata: CaptureDocumentMetadata?
    var packetCount: Int
    var isDirty: Bool
    var isPartialResult: Bool
    var statusMessage: String
    var lastError: TCPViewerCoreError?

    static let idle = CaptureDocumentState(
        phase: .idle,
        fileURL: nil,
        format: nil,
        metadata: nil,
        packetCount: 0,
        isDirty: false,
        isPartialResult: false,
        statusMessage: "Open a capture file to inspect packets offline.",
        lastError: nil
    )

    var canReopen: Bool {
        fileURL != nil && phase != .opening && phase != .reopening && phase != .saving
    }

    var canSave: Bool {
        fileURL != nil && packetCount > 0 && phase != .opening && phase != .reopening && phase != .saving && !isPartialResult
    }

    var canSaveAs: Bool {
        packetCount > 0 && phase != .opening && phase != .reopening && phase != .saving && !isPartialResult
    }
}

struct CaptureSessionState: Sendable, Equatable {
    enum Phase: String, Sendable {
        case idle
        case ready
        case starting
        case running
        case paused
        case stopping
        case stopped
        case failed
    }

    var phase: Phase
    var interfaceInventory: [CaptureInterfaceSummary]
    var selectedInterfaceID: String?
    var lastUsedInterfaceIDs: [String]
    var activeInterfaceID: String?
    var options: CaptureOptions
    var health: CaptureHealthSnapshot
    var capturedPacketCount: Int
    var statusMessage: String
    var lastError: TCPViewerCoreError?

    static let idle = CaptureSessionState(
        phase: .idle,
        interfaceInventory: [],
        selectedInterfaceID: nil,
        lastUsedInterfaceIDs: [],
        activeInterfaceID: nil,
        options: CaptureOptions.defaults(),
        health: .empty,
        capturedPacketCount: 0,
        statusMessage: "Refresh interfaces to prepare a live capture session.",
        lastError: nil
    )

    var selectedInterface: CaptureInterfaceSummary? {
        interfaceInventory.first(where: { $0.id == selectedInterfaceID })
    }

    var canStart: Bool {
        selectedInterface?.isSelectable == true && [.ready, .stopped, .failed].contains(phase)
    }

    var canPause: Bool {
        phase == .running
    }

    var canResume: Bool {
        phase == .paused
    }

    var canStop: Bool {
        [.starting, .running, .paused, .stopping].contains(phase)
    }

    var optionsSummary: String {
        let stopSummary: String
        switch options.stopCondition {
        case .manual:
            stopSummary = "manual stop"
        case .packetCount(let count):
            stopSummary = "stop after \(count) packets"
        case .durationMilliseconds(let duration):
            stopSummary = "stop after \(duration) ms"
        @unknown default:
            stopSummary = "custom stop rule"
        }

        let writerSummary: String
        switch options.fileWriting.mode {
        case .disabled:
            writerSummary = "no file writing"
        case .single:
            writerSummary = "single \(options.fileWriting.format?.rawValue ?? "capture")"
        case .rotating:
            writerSummary = "rotating \(options.fileWriting.format?.rawValue ?? "pcapng")"
        case .ring:
            writerSummary = "ring \(options.fileWriting.format?.rawValue ?? "pcapng")"
        @unknown default:
            writerSummary = "custom writer"
        }

        return "snaplen \(options.snapshotLength), timeout \(options.readTimeoutMilliseconds) ms, \(stopSummary), \(writerSummary)"
    }
}

struct TCPViewerWindowSnapshot: Sendable, Equatable {
    var accessState: CaptureAccessState
    var documentState: CaptureDocumentState
    var sessionState: CaptureSessionState
    var packetIngestState: PacketIngestState
    var filterState: PacketFilterState
    var inspectionState: PacketInspectionState
    var navigationState: PacketNavigationState
    var loadState: PacketLoadState
    var sessionImportState: TCPViewSessionImportState

    static let foundation = TCPViewerWindowSnapshot(
        accessState: .unknown,
        documentState: .idle,
        sessionState: .idle,
        packetIngestState: .empty,
        filterState: .empty,
        inspectionState: .empty,
        navigationState: .empty,
        loadState: .idle,
        sessionImportState: .idle
    )

    var selectedPacketID: PacketSummary.ID? {
        get { inspectionState.selectedPacketID }
        set { inspectionState.selectedPacketID = newValue }
    }
}

struct PacketFilterState: Sendable, Equatable {
    var captureFilterText: String
    var validation: CaptureFilterValidation
    var recentCaptureFilters: [String]
    var isValidating: Bool
    var statusMessage: String

    static let empty = PacketFilterState(
        captureFilterText: "",
        validation: CaptureFilterValidation(disposition: .unavailable, normalizedExpression: nil, message: nil),
        recentCaptureFilters: [],
        isValidating: false,
        statusMessage: "Capture filter is optional."
    )

    var normalizedCaptureFilter: String? {
        let trimmed = captureFilterText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let normalizedExpression = validation.normalizedExpression, !normalizedExpression.isEmpty {
            return normalizedExpression
        }
        return trimmed.isEmpty ? nil : trimmed
    }

    var hasValidationError: Bool {
        validation.disposition == .invalid
    }
}

struct PacketInspectionState: Sendable, Equatable {
    var selectedPacketID: PacketSummary.ID?
    var inspection: PacketInspection?
    var selectedDetailNodeID: String?
    var highlightedByteRange: PacketByteRange?
    var isLoading: Bool
    var statusMessage: String

    static let empty = PacketInspectionState(
        selectedPacketID: nil,
        inspection: nil,
        selectedDetailNodeID: nil,
        highlightedByteRange: nil,
        isLoading: false,
        statusMessage: "Select a packet to inspect its decode tree and bytes."
    )
}

struct PacketNavigationState: Sendable, Equatable {
    var visiblePacketIDs: [PacketSummary.ID]
    var jumpText: String
    var jumpErrorMessage: String?
    var statusMessage: String

    static let empty = PacketNavigationState(
        visiblePacketIDs: [],
        jumpText: "",
        jumpErrorMessage: nil,
        statusMessage: "No packets available."
    )

    static func == (lhs: PacketNavigationState, rhs: PacketNavigationState) -> Bool {
        lhs.visiblePacketIDs.count == rhs.visiblePacketIDs.count &&
            lhs.visiblePacketIDs.first == rhs.visiblePacketIDs.first &&
            lhs.visiblePacketIDs.last == rhs.visiblePacketIDs.last &&
            lhs.jumpText == rhs.jumpText &&
            lhs.jumpErrorMessage == rhs.jumpErrorMessage &&
            lhs.statusMessage == rhs.statusMessage
    }
}

struct PacketLoadState: Sendable, Equatable {
    var progress: PacketLoadProgress

    static let idle = PacketLoadState(progress: .idle)

    var canCancel: Bool {
        progress.phase == .loading
    }
}

struct TCPViewSessionImportState: Sendable, Equatable {
    enum Phase: String, Sendable {
        case idle
        case loading
        case cancelling
        case failed
    }

    var phase: Phase
    var fileURL: URL?
    var loadedPacketCount: Int
    var message: String
    var lastError: TCPViewerCoreError?

    static let idle = TCPViewSessionImportState(
        phase: .idle,
        fileURL: nil,
        loadedPacketCount: 0,
        message: "",
        lastError: nil
    )

    var isPresented: Bool {
        phase != .idle
    }

    var canCancel: Bool {
        phase == .loading
    }
}

final class TCPViewerBackgroundCoordinator {
    private var activeOperations: Set<String> = []

    func replaceOperation(_ identifier: String) {
        activeOperations.insert(identifier)
    }

    func endOperation(_ identifier: String) {
        activeOperations.remove(identifier)
    }

    func cancelAll() {
        activeOperations.removeAll()
    }

    func activeOperationCount() -> Int {
        activeOperations.count
    }
}

struct TCPViewerServiceRegistry {
    let core: any TCPViewerCoreProviding
    let networkHelperTool: any TCPViewerNetworkHelperToolManaging
    let packetMetadataEnricher: any PacketMetadataEnriching

    init(
        core: any TCPViewerCoreProviding,
        networkHelperTool: any TCPViewerNetworkHelperToolManaging,
        packetMetadataEnricher: any PacketMetadataEnriching = PacketMetadataEnrichmentService()
    ) {
        self.core = core
        self.networkHelperTool = networkHelperTool
        self.packetMetadataEnricher = packetMetadataEnricher
    }

    init(
        core: any TCPViewerCoreProviding,
        packetMetadataEnricher: any PacketMetadataEnriching = PacketMetadataEnrichmentService()
    ) {
        self.init(
            core: core,
            networkHelperTool: ReadyTCPViewerNetworkHelperToolManager(),
            packetMetadataEnricher: packetMetadataEnricher
        )
    }

    static let foundation = TCPViewerServiceRegistry(
        core: NativeTCPViewerCore(),
        networkHelperTool: TCPViewerNetworkHelperToolManager(),
        packetMetadataEnricher: PacketMetadataEnrichmentService()
    )
}

enum TCPViewerCaptureFileImportPolicy {
    static let captureFilenameExtensions: Set<String> = ["pcap", "pcapng"]
    static let sessionFilenameExtension = TCPViewSessionFormat.fileExtension
    static let allowedFilenameExtensions: Set<String> = captureFilenameExtensions.union([sessionFilenameExtension])

    static var allowedContentTypes: [UTType] {
        allowedFilenameExtensions.compactMap { UTType(filenameExtension: $0) }
    }

    // Keeps every capture open panel aligned on supported types and multi-select behavior.
    static func configureOpenPanel(_ panel: NSOpenPanel) {
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.title = "Open Capture File"
        panel.message = "Choose a pcap, pcapng, or TCPViewer session file to inspect."
        panel.allowedContentTypes = allowedContentTypes
    }

    static func isSupportedCaptureFileURL(_ url: URL) -> Bool {
        allowedFilenameExtensions.contains(url.pathExtension.lowercased())
    }

    static func isSessionFileURL(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == sessionFilenameExtension
    }

    static func standardizedFileURL(_ url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath()
    }
}

struct TCPViewerCaptureImportResult {
    let importedURLs: [URL]
    let error: Error?
    var packetCount: Int? = nil
}

private extension PacketInspection {
    func tcpviewerRemapping(packetID: PacketSummary.ID) -> PacketInspection {
        PacketInspection(
            packetID: packetID,
            packetNumber: packetNumber,
            rawBytes: rawBytes,
            byteViews: byteViews,
            detailNodes: detailNodes,
            decodeStatus: decodeStatus
        )
    }
}

private struct TCPViewerPreferences {
    private enum Key {
        static let captureFilterText = "TCPViewer.captureFilterText"
        static let recentCaptureFilters = "TCPViewer.recentCaptureFilters"
    }

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var captureFilterText: String {
        defaults.string(forKey: Key.captureFilterText) ?? ""
    }

    var recentCaptureFilters: [String] {
        defaults.stringArray(forKey: Key.recentCaptureFilters) ?? []
    }

    func persistCaptureFilter(_ value: String?) {
        defaults.set(value ?? "", forKey: Key.captureFilterText)
    }

    func persistRecentCaptureFilters(_ values: [String]) {
        defaults.set(values, forKey: Key.recentCaptureFilters)
    }
}

private final class TCPViewerWorkspaceControllerRegistry {
    static let shared = TCPViewerWorkspaceControllerRegistry()

    private var controllers: [WeakTCPViewerWorkspaceController] = []

    func register(_ controller: TCPViewerWorkspaceController) {
        pruneReleasedControllers()
        guard !controllers.contains(where: { $0.controller === controller }) else {
            return
        }

        controllers.append(WeakTCPViewerWorkspaceController(controller))
    }

    func prepareForApplicationTermination(completion: @escaping (Bool) -> Void) {
        pruneReleasedControllers()
        let activeControllers = controllers.compactMap(\.controller)
        prepare(activeControllers, index: 0, shouldTerminate: true, completion: completion)
    }

    private func prepare(
        _ controllers: [TCPViewerWorkspaceController],
        index: Int,
        shouldTerminate: Bool,
        completion: @escaping (Bool) -> Void
    ) {
        guard index < controllers.count else {
            pruneReleasedControllers()
            completion(shouldTerminate)
            return
        }

        controllers[index].prepareForApplicationTermination { didPrepare in
            self.prepare(
                controllers,
                index: index + 1,
                shouldTerminate: shouldTerminate && didPrepare,
                completion: completion
            )
        }
    }

    private func pruneReleasedControllers() {
        controllers.removeAll { $0.controller == nil }
    }

    private var isRunningTLSRedissect = false
    private var tlsRedissectRequestedWhileRunning = false

    // Mark every open capture for a new TLS key log, then dissect them again.
    func redissectAllForTLSKeyLog() {
        pruneReleasedControllers()
        controllers.compactMap(\.controller).forEach { $0.needsTLSRedissect = true }
        redissectPendingForTLSKeyLog()
    }

    // Captures share Wireshark's single session, so they are dissected one at a time. Each marked capture is tried once
    // per run and keeps its mark when it cannot run yet (loading, capturing, or Wireshark busy with a live capture);
    // a later key log change, capture stop or finished load runs the marked ones again.
    func redissectPendingForTLSKeyLog() {
        guard !isRunningTLSRedissect else {
            tlsRedissectRequestedWhileRunning = true
            return
        }
        pruneReleasedControllers()
        // While a live capture owns Wireshark, offline captures fail to start a session and stay marked.
        let pending = controllers.compactMap(\.controller).filter(\.needsTLSRedissect)
        guard !pending.isEmpty else {
            return
        }
        isRunningTLSRedissect = true
        redissect(pending[...])
    }

    private func redissect(_ pending: ArraySlice<TCPViewerWorkspaceController>) {
        guard let controller = pending.first else {
            isRunningTLSRedissect = false
            if tlsRedissectRequestedWhileRunning {
                tlsRedissectRequestedWhileRunning = false
                redissectPendingForTLSKeyLog()
            }
            return
        }
        controller.redissectForTLSKeyLog { [weak self] in
            self?.redissect(pending.dropFirst())
        }
    }
}

private final class WeakTCPViewerWorkspaceController {
    weak var controller: TCPViewerWorkspaceController?

    init(_ controller: TCPViewerWorkspaceController) {
        self.controller = controller
    }
}

protocol TCPViewerWorkspaceControllerDelegate: AnyObject {
    func tcpViewerWorkspaceControllerDidChange(_ controller: TCPViewerWorkspaceController)
}

private enum CurrentNetworkInterfaceResolver {
    private static let dynamicStoreKeys = [
        "State:/Network/Global/IPv4",
        "State:/Network/Global/IPv6",
    ]

    static func primaryInterfaceID() -> String? {
        // Read macOS routing state so startup selection follows the active network service.
        guard let store = SCDynamicStoreCreate(nil, "TCP Viewer" as CFString, nil, nil) else {
            return nil
        }

        for key in dynamicStoreKeys {
            if let interfaceID = primaryInterfaceID(in: store, key: key) {
                return interfaceID
            }
        }

        return nil
    }

    private static func primaryInterfaceID(in store: SCDynamicStore, key: String) -> String? {
        // Return a trimmed BSD interface name such as en0 from the dynamic store.
        guard let state = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
              let rawInterfaceID = state["PrimaryInterface"] as? String else {
            return nil
        }

        let interfaceID = rawInterfaceID.trimmingCharacters(in: .whitespacesAndNewlines)
        return interfaceID.isEmpty ? nil : interfaceID
    }
}

#if DEBUG
struct TCPViewerWorkspaceMemoryDebugSnapshot: Equatable {
    let ingestPacketCount: Int
    let packetIndexCount: Int
    let navigationVisibleIDCount: Int
    let metadata: PacketMetadataEnrichmentDebugSnapshot
    let liveSession: LiveCaptureSessionDebugSnapshot?
}
#endif

final class DisplayFilterEvaluationCancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    func isCancelled() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

final class TCPViewerWorkspaceController {
    private struct DisplayFilterRoute {
        let evaluator: any DisplayFilterEvaluating
        let packetIDPairs: [(workspace: PacketSummary.ID, backing: PacketSummary.ID)]
    }

    private final class DisplayFilterAccumulator {
        var evaluatedPacketIDs: [PacketSummary.ID] = []
        var matchingPacketIDs: [PacketSummary.ID] = []
    }

    private struct ImportedSessionCaptureExportGroup {
        let fileID: ImportedCaptureFileID
        var originalPacketIDs: [PacketSummary.ID]
        var textStylesByOriginalPacketID: [PacketSummary.ID: PacketTextStyle]
        var commentsByOriginalPacketID: [PacketSummary.ID: String]
    }

    weak var delegate: TCPViewerWorkspaceControllerDelegate?

    private(set) var snapshot: TCPViewerWindowSnapshot {
        didSet {
            guard snapshotUpdateDepth == 0 else {
                snapshotNeedsNotification = true
                return
            }

            logStateChangeIfNeeded()
            delegate?.tcpViewerWorkspaceControllerDidChange(self)
        }
    }
    /// What the app log last heard of this workspace's capture and file. didSet must not read `oldValue`: keeping the
    /// old snapshot alive would copy the packet arrays on every append.
    private var loggedState = LoggedState()

    let services: TCPViewerServiceRegistry
    private let backgroundCoordinator: TCPViewerBackgroundCoordinator
    private let sessionPackageQueue = DispatchQueue(label: "com.proxyman.tcpviewer.session-package", qos: .userInitiated)
    private let preferences: TCPViewerPreferences
    private let interfaceHistoryStore: InterfaceSelectionHistoryStore
    private let activeInterfaceIDProvider: () -> String?
    private let tlsKeyLogVersion: () -> String?
    private var tlsKeyLogVersionAtCaptureStart: String?
    private let appLog: TCPViewerAppLog

    private var hasPerformedInitialLoad = false
    private var liveSession: (any LiveCaptureSessionProviding)?
    private var liveSessionConfiguration: LiveSessionConfiguration?
    private var liveEventGeneration = 0
    private var document: (any OfflineCaptureDocumentProviding)?
    private var pendingSessionImportDocument: (any OfflineCaptureDocumentProviding)?
    private var captureImportGeneration = 0
    private var pendingCaptureImportDocument: (any OfflineCaptureDocumentProviding)?
    private var importedDocumentsByFileID: [ImportedCaptureFileID: any OfflineCaptureDocumentProviding] = [:]
    private(set) var currentDocumentSessionState: TCPViewSessionState?
    private(set) var currentDocumentSessionImportReport: TCPViewSessionImportReport?
    private(set) var lastSessionImportSucceeded = false
    private var documentEventGeneration = 0
    private var sessionImportGeneration = 0
    private var pendingSessionImportCompletion: (() -> Void)?
    private var inspectionGeneration = 0
    private var filterValidationGeneration = 0
    private var nextDisplayFilterGeneration: UInt64 = 0
    private var pendingDisplayFilterRequests: [() -> Void] = []
    private var isEvaluatingDisplayFilter = false

    private var snapshotUpdateDepth = 0
    private var snapshotNeedsNotification = false

    init(
        services: TCPViewerServiceRegistry? = nil,
        backgroundCoordinator: TCPViewerBackgroundCoordinator? = nil,
        snapshot: TCPViewerWindowSnapshot? = nil,
        userDefaults: UserDefaults = .standard,
        interfaceHistoryStore: InterfaceSelectionHistoryStore? = nil,
        activeInterfaceIDProvider: @escaping () -> String? = CurrentNetworkInterfaceResolver.primaryInterfaceID,
        tlsKeyLogVersion: @escaping () -> String? = { TLSDecryptionStore.shared.activeKeyLogVersion },
        appLog: TCPViewerAppLog = .shared
    ) {
        self.services = services ?? .foundation
        self.tlsKeyLogVersion = tlsKeyLogVersion
        self.appLog = appLog
        self.backgroundCoordinator = backgroundCoordinator ?? TCPViewerBackgroundCoordinator()
        self.preferences = TCPViewerPreferences(defaults: userDefaults)
        self.interfaceHistoryStore = interfaceHistoryStore ?? InterfaceSelectionHistoryStore(defaults: userDefaults)
        self.activeInterfaceIDProvider = activeInterfaceIDProvider
        var resolvedSnapshot = snapshot ?? .foundation
        resolvedSnapshot.filterState.captureFilterText = preferences.captureFilterText
        resolvedSnapshot.filterState.recentCaptureFilters = preferences.recentCaptureFilters
        resolvedSnapshot.sessionState.lastUsedInterfaceIDs = self.interfaceHistoryStore.lastUsedInterfaceIDs
        self.snapshot = resolvedSnapshot
        TCPViewerWorkspaceControllerRegistry.shared.register(self)
    }

    deinit {
        cancelControllerTasks()
    }

    // Coalesce related snapshot writes so AppKit renders one coherent state.
    private func batchSnapshotUpdates(_ updates: () -> Void) {
        snapshotUpdateDepth += 1
        updates()
        snapshotUpdateDepth -= 1

        guard snapshotUpdateDepth == 0, snapshotNeedsNotification else {
            return
        }

        snapshotNeedsNotification = false
        logStateChangeIfNeeded()
        delegate?.tcpViewerWorkspaceControllerDidChange(self)
    }

    private struct LoggedState: Equatable {
        var capturePhase = CaptureSessionState.Phase.idle
        var captureError: TCPViewerCoreError?
        var documentPhase = CaptureDocumentState.Phase.idle
        var documentError: TCPViewerCoreError?
        var importError: TCPViewerCoreError?
    }

    // One app-log line when the capture or the file changes phase or fails. A few comparisons, so it's cheap on
    // every snapshot write, live capture's appends included. Interface IDs and counts only: no file names or packets.
    private func logStateChangeIfNeeded() {
        let session = snapshot.sessionState, document = snapshot.documentState
        let state = LoggedState(capturePhase: session.phase, captureError: session.lastError, documentPhase: document.phase,
                                documentError: document.lastError, importError: snapshot.sessionImportState.lastError)
        guard state != loggedState else { return }
        let logged = loggedState
        loggedState = state
        let log = appLog
        if state.capturePhase != logged.capturePhase {
            let attached = session.health.attachedInterfaceIDs
            log.info("capture", "\(state.capturePhase.rawValue) on \(session.selectedInterfaceID ?? "no interface")"
                     + (attached.isEmpty ? "" : " + \(attached.joined(separator: " "))")
                     + ", \(session.capturedPacketCount) packets, \(session.health.packetsDropped + session.health.packetsDroppedByInterface) dropped")
        }
        if let error = state.captureError, error != logged.captureError { log.error("capture", error.description) }
        if state.documentPhase != logged.documentPhase {
            log.info("file", "\(state.documentPhase.rawValue)\(document.format.map { " \($0.rawValue)" } ?? ""), \(document.packetCount) packets")
        }
        // Codes only: file errors quote the file's name, which can say whose network it is.
        if let error = state.documentError, error != logged.documentError { log.error("file", error.code.rawValue) }
        if let error = state.importError, error != logged.importError { log.error("session-import", error.code.rawValue) }
    }

    static func prepareAllForApplicationTermination(completion: @escaping (Bool) -> Void) {
        TCPViewerWorkspaceControllerRegistry.shared.prepareForApplicationTermination(completion: completion)
    }

    func performInitialLoadIfNeeded(completion: (() -> Void)? = nil) {
        guard !hasPerformedInitialLoad else {
            completion?()
            return
        }

        hasPerformedInitialLoad = true
        refreshInterfaces(completion: completion)
    }

    func refreshInterfaces(completion: (() -> Void)? = nil) {
        snapshot.accessState = .checking
        snapshot.sessionState.lastError = nil
        snapshot.sessionState.statusMessage = "Refreshing interface inventory..."

        let previousSelectionID = snapshot.sessionState.selectedInterfaceID
        services.networkHelperTool.refreshStatus { [weak self] helperSnapshot in
            guard let self else {
                completion?()
                return
            }

            guard helperSnapshot.status.allowsLiveCapture else {
                self.applyNetworkHelperBlocker(helperSnapshot)
                completion?()
                return
            }

            self.services.core.listInterfaces { [weak self] result in
                DispatchQueue.main.async {
                    guard let self else {
                        completion?()
                        return
                    }

                    switch result {
                    case .success(let interfaces):
                        self.applyInterfaceInventory(
                            interfaces,
                            previousSelectionID: previousSelectionID
                        )
                    case .failure(let error):
                        let tcpviewerError = self.tcpviewerError(from: error, defaultCode: .interfaceDiscoveryFailed)
                        self.snapshot.accessState = tcpviewerError.code == .capturePermissionDenied ? .blocked(.accessDenied) : .recovering
                        self.snapshot.sessionState.interfaceInventory = []
                        self.snapshot.sessionState.selectedInterfaceID = nil
                        self.snapshot.sessionState.activeInterfaceID = nil
                        self.snapshot.sessionState.phase = .idle
                        self.snapshot.sessionState.lastError = tcpviewerError
                        self.snapshot.sessionState.statusMessage = tcpviewerError.message
                    }

                    completion?()
                }
            }
        }
    }

    func refreshNetworkHelperToolStatus(completion: (() -> Void)? = nil) {
        services.networkHelperTool.refreshStatus { [weak self] helperSnapshot in
            guard let self else {
                completion?()
                return
            }

            if helperSnapshot.status.allowsLiveCapture {
                self.refreshInterfaces(completion: completion)
            } else {
                self.applyNetworkHelperBlocker(helperSnapshot)
                completion?()
            }
        }
    }

    func installNetworkHelperTool(completion: (() -> Void)? = nil) {
        services.networkHelperTool.install { [weak self] helperSnapshot in
            guard let self else {
                completion?()
                return
            }

            if helperSnapshot.status.allowsLiveCapture {
                self.refreshInterfaces(completion: completion)
            } else {
                self.applyNetworkHelperBlocker(helperSnapshot)
                completion?()
            }
        }
    }

    func repairNetworkHelperTool(completion: (() -> Void)? = nil) {
        services.networkHelperTool.repair { [weak self] helperSnapshot in
            guard let self else {
                completion?()
                return
            }

            if helperSnapshot.status.allowsLiveCapture {
                self.refreshInterfaces(completion: completion)
            } else {
                self.applyNetworkHelperBlocker(helperSnapshot)
                completion?()
            }
        }
    }

    func openNetworkHelperSystemSettings() {
        services.networkHelperTool.openSystemSettings()
    }

    var networkHelperToolSnapshot: TCPViewerNetworkHelperToolSnapshot {
        services.networkHelperTool.snapshot
    }

    func selectInterface(_ identifier: String?) {
        guard let identifier else {
            snapshot.sessionState.selectedInterfaceID = nil
            snapshot.sessionState.options = options(for: nil)
            snapshot.sessionState.statusMessage = "Cleared interface selection."
            snapshot.sessionState.lastError = nil
            return
        }

        guard let interface = snapshot.sessionState.interfaceInventory.first(where: { $0.id == identifier }) else {
            snapshot.sessionState.selectedInterfaceID = nil
            snapshot.sessionState.options = options(for: nil)
            snapshot.sessionState.statusMessage = "The selected interface is no longer present."
            snapshot.sessionState.lastError = TCPViewerCoreError(
                code: .unsupportedInterface,
                message: "The selected interface is no longer present."
            )
            return
        }

        guard interface.isSelectable else {
            snapshot.sessionState.selectedInterfaceID = nil
            snapshot.sessionState.options = options(for: nil)
            snapshot.sessionState.statusMessage = interface.availabilityReason ?? "This interface is not currently available for capture."
            snapshot.sessionState.lastError = TCPViewerCoreError(
                code: .unsupportedInterface,
                message: snapshot.sessionState.statusMessage
            )
            return
        }

        snapshot.sessionState.selectedInterfaceID = interface.id
        snapshot.sessionState.options = options(for: interface)
        snapshot.sessionState.lastError = nil

        if snapshot.sessionState.phase == .idle || snapshot.sessionState.phase == .failed || snapshot.sessionState.phase == .stopped {
            snapshot.sessionState.phase = .ready
        }

        snapshot.sessionState.statusMessage = "Selected \(displayName(for: interface))."
    }

    func updateCaptureFilterText(_ text: String) {
        snapshot.filterState.captureFilterText = text
        snapshot.filterState.statusMessage = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Capture filter is optional."
            : "Capture filter will be validated before live capture starts."
        snapshot.filterState.validation = CaptureFilterValidation(
            disposition: .unavailable,
            normalizedExpression: text.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            message: nil
        )
        preferences.persistCaptureFilter(text.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty)
    }

    func applyRecentCaptureFilter(_ value: String) {
        updateCaptureFilterText(value)
    }

    func validateCaptureFilter(completion: (() -> Void)? = nil) {
        let trimmedFilter = snapshot.filterState.captureFilterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedFilter.isEmpty else {
            snapshot.filterState.validation = CaptureFilterValidation(
                disposition: .unavailable,
                normalizedExpression: nil,
                message: nil
            )
            snapshot.filterState.isValidating = false
            snapshot.filterState.statusMessage = "Capture filter is optional."
            completion?()
            return
        }

        filterValidationGeneration += 1
        let generation = filterValidationGeneration
        snapshot.filterState.isValidating = true
        services.core.validateCaptureFilter(trimmedFilter) { [weak self] validation in
            DispatchQueue.main.async {
                guard let self, self.filterValidationGeneration == generation else {
                    completion?()
                    return
                }

                self.snapshot.filterState.isValidating = false
                self.snapshot.filterState.validation = validation
                self.snapshot.filterState.statusMessage = validation.message ?? "Capture filter is ready."
                if validation.disposition == .valid {
                    let normalizedExpression = validation.normalizedExpression ?? trimmedFilter
                    self.snapshot.filterState.captureFilterText = normalizedExpression
                    self.persistCaptureFilter(normalizedExpression)
                }
                completion?()
            }
        }
    }

    func validateDisplayFilter(
        _ expression: String,
        completion: @escaping (DisplayFilterValidation) -> Void
    ) {
        services.core.validateDisplayFilter(expression, completion: completion)
    }

    // Evaluate one backing capture at a time because Wireshark owns process-global dissection state.
    func evaluateDisplayFilter(
        _ expression: String,
        generation: UInt64,
        packetIDs: [PacketSummary.ID],
        cancellationToken: DisplayFilterEvaluationCancellationToken,
        progress: ((DisplayFilterMatchBatch) -> Void)? = nil,
        completion: @escaping TCPViewerCompletion<DisplayFilterMatchBatch>
    ) {
        nextDisplayFilterGeneration &+= 1
        let nativeGeneration = nextDisplayFilterGeneration
        pendingDisplayFilterRequests.append { [weak self] in
            guard let self else {
                completion(.failure(TCPViewerCoreError(code: .operationCancelled, message: "Capture closed.")))
                return
            }
            self.performDisplayFilterEvaluation(expression, generation: nativeGeneration, packetIDs: packetIDs,
                                                cancellationToken: cancellationToken,
                                                progress: { batch in
                progress?(DisplayFilterMatchBatch(generation: generation, evaluatedPacketIDs: batch.evaluatedPacketIDs,
                                                 matchingPacketIDs: batch.matchingPacketIDs))
            }) { [weak self] result in
                DispatchQueue.main.async {
                    completion(result.map { batch in
                        DisplayFilterMatchBatch(generation: generation, evaluatedPacketIDs: batch.evaluatedPacketIDs,
                                                matchingPacketIDs: batch.matchingPacketIDs)
                    })
                    self?.isEvaluatingDisplayFilter = false
                    self?.startNextDisplayFilterRequest()
                }
            }
        }
        startNextDisplayFilterRequest()
    }

    // Serialize complete activation/evaluation operations, not just individual native calls.
    private func startNextDisplayFilterRequest() {
        guard !isEvaluatingDisplayFilter, !pendingDisplayFilterRequests.isEmpty else { return }
        isEvaluatingDisplayFilter = true
        pendingDisplayFilterRequests.removeFirst()()
    }

    private func performDisplayFilterEvaluation(
        _ expression: String,
        generation: UInt64,
        packetIDs: [PacketSummary.ID],
        cancellationToken: DisplayFilterEvaluationCancellationToken,
        progress: ((DisplayFilterMatchBatch) -> Void)?,
        completion: @escaping TCPViewerCompletion<DisplayFilterMatchBatch>
    ) {
        guard !cancellationToken.isCancelled() else {
            completion(.failure(TCPViewerCoreError(
                code: .operationCancelled,
                message: "Display-filter evaluation was cancelled."
            )))
            return
        }
        do {
            let routes = try displayFilterRoutes(for: packetIDs)
            let accumulator = DisplayFilterAccumulator()
            accumulator.evaluatedPacketIDs.reserveCapacity(packetIDs.count)
            accumulator.matchingPacketIDs.reserveCapacity(packetIDs.count)

            evaluateDisplayFilterRoutes(
                routes,
                routeIndex: 0,
                expression: expression,
                generation: generation,
                accumulator: accumulator,
                cancellationToken: cancellationToken,
                progress: progress,
                completion: completion
            )
        } catch {
            completion(.failure(error))
        }
    }

    func clearDisplayFilters() {
        var evaluators: [any DisplayFilterEvaluating] = []
        if let liveSession {
            evaluators.append(liveSession)
        }
        if let document {
            evaluators.append(document)
        }
        for importedDocument in importedDocumentsByFileID.values {
            evaluators.append(importedDocument)
        }
        for evaluator in evaluators {
            evaluator.clearDisplayFilter { _ in }
        }
    }

    func updateJumpText(_ text: String) {
        snapshot.navigationState.jumpText = text
        snapshot.navigationState.jumpErrorMessage = nil
    }

    func jumpToPacketNumber() {
        let trimmedValue = snapshot.navigationState.jumpText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let packetNumber = UInt64(trimmedValue) else {
            snapshot.navigationState.jumpErrorMessage = "Enter a valid packet number."
            return
        }

        guard let packet = snapshot.packetIngestState.packets.first(where: { $0.packetNumber == packetNumber }) else {
            snapshot.navigationState.jumpErrorMessage = "Packet \(packetNumber) is not visible right now."
            return
        }

        snapshot.navigationState.jumpErrorMessage = nil
        selectPacket(packet.id)
    }

    func selectPreviousPacket() {
        guard let currentIndex = selectedVisiblePacketIndex(), currentIndex > 0 else {
            return
        }

        selectPacket(snapshot.navigationState.visiblePacketIDs[currentIndex - 1])
    }

    func selectNextPacket() {
        guard let currentIndex = selectedVisiblePacketIndex(),
              currentIndex < snapshot.navigationState.visiblePacketIDs.count - 1 else {
            return
        }

        selectPacket(snapshot.navigationState.visiblePacketIDs[currentIndex + 1])
    }

    func selectDetailNode(_ identifier: String?) {
        snapshot.inspectionState.selectedDetailNodeID = identifier
        snapshot.inspectionState.highlightedByteRange = detailNode(with: identifier)?.byteRange
    }

    func startLiveCapture(completion: (() -> Void)? = nil) {
        tlsKeyLogVersionAtCaptureStart = tlsKeyLogVersion()
        guard let interface = snapshot.sessionState.selectedInterface else {
            snapshot.sessionState.phase = .failed
            snapshot.sessionState.lastError = TCPViewerCoreError(
                code: .unsupportedInterface,
                message: "Select an interface before starting live capture."
            )
            snapshot.sessionState.statusMessage = snapshot.sessionState.lastError?.message ?? "No interface selected."
            completion?()
            return
        }

        validateCaptureFilter { [weak self] in
            guard let self else {
                completion?()
                return
            }

            if snapshot.filterState.hasValidationError {
                let message = snapshot.filterState.validation.message ?? "TCP Viewer could not compile this capture filter."
                snapshot.sessionState.lastError = TCPViewerCoreError(code: .invalidCaptureFilter, message: message)
                snapshot.sessionState.statusMessage = message
                snapshot.sessionState.phase = .ready
                completion?()
                return
            }

            do {
                let configuredOptions = self.options(for: interface)
                let validatedOptions = try self.services.core.validateCaptureOptions(configuredOptions, for: interface)
                self.snapshot.sessionState.options = validatedOptions
                self.persistCaptureFilter(validatedOptions.captureFilterExpression)

                let configuration = LiveSessionConfiguration(interfaceID: interface.id, options: validatedOptions)
                // A new capture run must not inherit delayed packet callbacks from the stopped session.
                let needsFreshSession = self.liveSession == nil ||
                    self.liveSessionConfiguration != configuration ||
                    self.snapshot.sessionState.phase == .stopped ||
                    self.snapshot.sessionState.phase == .failed
                if needsFreshSession {
                    self.resetLiveSession { [weak self] result in
                        DispatchQueue.main.async {
                            guard let self else {
                                completion?()
                                return
                            }

                            switch result {
                            case .success:
                                self.makeAndStartLiveSession(interface: interface, options: validatedOptions, configuration: configuration, completion: completion)
                            case .failure(let error):
                                let tcpviewerError = self.tcpviewerError(from: error, defaultCode: .liveSessionControlFailed)
                                self.snapshot.sessionState.phase = .failed
                                self.snapshot.sessionState.lastError = tcpviewerError
                                self.snapshot.sessionState.statusMessage = tcpviewerError.message
                                completion?()
                            }
                        }
                    }
                } else {
                    self.prepareAndStartLiveSession(interface: interface, completion: completion)
                }
            } catch {
                let tcpviewerError = self.tcpviewerError(from: error, defaultCode: .liveSessionStartFailed)
                self.snapshot.sessionState.phase = .failed
                self.snapshot.sessionState.lastError = tcpviewerError
                self.snapshot.sessionState.statusMessage = tcpviewerError.message
                completion?()
            }
        }
    }

    func pauseLiveCapture(completion: (() -> Void)? = nil) {
        guard let liveSession else {
            completion?()
            return
        }

        snapshot.sessionState.statusMessage = "Pausing live capture..."
        liveSession.pause { [weak self] result in
            DispatchQueue.main.async {
                guard let self else {
                    completion?()
                    return
                }

                if case .failure(let error) = result {
                    let tcpviewerError = self.tcpviewerError(from: error, defaultCode: .liveSessionControlFailed)
                    self.snapshot.sessionState.phase = .failed
                    self.snapshot.sessionState.lastError = tcpviewerError
                    self.snapshot.sessionState.statusMessage = tcpviewerError.message
                }
                completion?()
            }
        }
    }

    func resumeLiveCapture(completion: (() -> Void)? = nil) {
        guard let liveSession else {
            completion?()
            return
        }

        snapshot.sessionState.statusMessage = "Resuming live capture..."
        liveSession.resume { [weak self] result in
            DispatchQueue.main.async {
                guard let self else {
                    completion?()
                    return
                }

                if case .failure(let error) = result {
                    let tcpviewerError = self.tcpviewerError(from: error, defaultCode: .liveSessionControlFailed)
                    self.snapshot.sessionState.phase = .failed
                    self.snapshot.sessionState.lastError = tcpviewerError
                    self.snapshot.sessionState.statusMessage = tcpviewerError.message
                }
                completion?()
            }
        }
    }

    /// Adds an interface (a USB iPhone's rviN) to the running capture, its packets identified as `identifier`;
    /// completes on the main queue.
    func attachLiveInterface(_ interfaceID: String, recordedAs identifier: String, completion: @escaping (TCPViewerCoreError?) -> Void) {
        attachToLiveSession(interfaceID, completion: completion) { session, done in
            session.attachInterface(interfaceID, recordedAs: identifier, completion: done)
        }
    }

    /// Adds another program's pcap output (an Android device's tcpdump through adb) to the running capture as
    /// `interfaceID`; the capture owns `fileHandle` and closes it. Completes on the main queue.
    func attachLivePacketStream(_ interfaceID: String, fileHandle: FileHandle, completion: @escaping (TCPViewerCoreError?) -> Void) {
        attachToLiveSession(interfaceID, completion: { error in
            if error != nil { try? fileHandle.close() }
            completion(error)
        }) { session, done in
            session.attachPacketStream(interfaceID, fileHandle: fileHandle, completion: done)
        }
    }

    // Both attaches need a running capture and report the core's error the same way.
    private func attachToLiveSession(
        _ interfaceID: String,
        completion: @escaping (TCPViewerCoreError?) -> Void,
        attach: (any LiveCaptureSessionProviding, @escaping TCPViewerVoidCompletion) -> Void
    ) {
        guard let liveSession, snapshot.sessionState.canStop else {
            completion(TCPViewerCoreError(code: .liveSessionControlFailed, message: "Start a capture before adding \(interfaceID)."))
            return
        }
        attach(liveSession) { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .success:
                    completion(nil)
                case .failure(let error):
                    completion(self.tcpviewerError(from: error, defaultCode: .liveSessionControlFailed))
                }
            }
        }
    }

    func detachLiveInterface(_ interfaceID: String, completion: @escaping (TCPViewerCoreError?) -> Void) {
        guard let liveSession else {
            completion(nil)
            return
        }
        liveSession.detachInterface(interfaceID) { result in
            DispatchQueue.main.async {
                if case .failure(let error) = result {
                    completion(TCPViewerCoreError(code: .liveSessionControlFailed, message: error.localizedDescription))
                } else {
                    completion(nil)
                }
            }
        }
    }

    func stopLiveCapture(completion: (() -> Void)? = nil) {
        guard let liveSession else {
            completion?()
            return
        }

        snapshot.sessionState.phase = .stopping
        snapshot.sessionState.statusMessage = "Stopping live capture..."
        liveSession.stop { [weak self] result in
            DispatchQueue.main.async {
                guard let self else {
                    completion?()
                    return
                }

                if case .failure(let error) = result {
                    let tcpviewerError = self.tcpviewerError(from: error, defaultCode: .liveSessionControlFailed)
                    self.snapshot.sessionState.phase = .failed
                    self.snapshot.sessionState.lastError = tcpviewerError
                    self.snapshot.sessionState.statusMessage = tcpviewerError.message
                }
                completion?()
            }
        }
    }

    func openDocument(at fileURL: URL, completion: (() -> Void)? = nil) {
        let standardizedURL = TCPViewerCaptureFileImportPolicy.standardizedFileURL(fileURL)
        guard !TCPViewerCaptureFileImportPolicy.isSessionFileURL(standardizedURL) else {
            openSessionDocument(at: standardizedURL, completion: completion)
            return
        }

        stopLiveCaptureIfNeeded { [weak self] stopResult in
            DispatchQueue.main.async {
                guard let self else {
                    completion?()
                    return
                }

                if case .failure(let error) = stopResult {
                    let tcpviewerError = self.tcpviewerError(from: error, defaultCode: .liveSessionControlFailed)
                    self.snapshot.sessionState.phase = .failed
                    self.snapshot.sessionState.lastError = tcpviewerError
                    self.snapshot.sessionState.statusMessage = tcpviewerError.message
                    completion?()
                    return
                }

                self.releaseDocumentContext()
                self.currentDocumentSessionState = nil
                self.currentDocumentSessionImportReport = nil
                self.lastSessionImportSucceeded = false
                self.importedDocumentsByFileID.removeAll(keepingCapacity: false)
                self.resetInspectionState()
                self.snapshot.selectedPacketID = nil
                self.snapshot.documentState = CaptureDocumentState(
                    phase: .opening,
                    fileURL: standardizedURL,
                    format: nil,
                    metadata: nil,
                    packetCount: 0,
                    isDirty: false,
                    isPartialResult: false,
                    statusMessage: "Opening \(standardizedURL.lastPathComponent)...",
                    lastError: nil
                )
                self.services.packetMetadataEnricher.reset()
                self.snapshot.packetIngestState.reset(source: .offline, message: "Opening \(standardizedURL.lastPathComponent)...")
                self.synchronizeVisiblePackets(message: "Opening \(standardizedURL.lastPathComponent)...")
                self.snapshot.loadState.progress = PacketLoadProgress(
                    phase: .loading,
                    loadedPacketCount: 0,
                    message: "Opening \(standardizedURL.lastPathComponent)..."
                )

                self.services.core.openOfflineCaptureDocument(at: standardizedURL) { [weak self] result in
                    DispatchQueue.main.async {
                        guard let self else {
                            completion?()
                            return
                        }

                        switch result {
                        case .success(let document):
                            self.document = document
                            self.observeDocumentEvents(document)
                            document.open { [weak self] result in
                                DispatchQueue.main.async {
                                    guard let self else {
                                        completion?()
                                        return
                                    }

                                    switch result {
                                    case .success:
                                        self.refreshDocumentSnapshotFromHandle(
                                            document,
                                            phase: .loaded,
                                            message: "Loaded \(self.snapshot.packetIngestState.totalPacketCount) packets from \(standardizedURL.lastPathComponent)."
                                        )
                                    case .failure(let error):
                                        self.handleDocumentLoadFailure(error, document: document)
                                    }
                                    completion?()
                                }
                            }
                        case .failure(let error):
                            self.handleDocumentLoadFailure(error, document: nil)
                            completion?()
                        }
                    }
                }
            }
        }
    }

    private func openSessionDocument(at fileURL: URL, completion: (() -> Void)? = nil) {
        openSessionDocumentWithResult(at: fileURL) { _ in
            completion?()
        }
    }

    private func openSessionDocumentWithResult(
        at fileURL: URL,
        completion: @escaping (TCPViewerCaptureImportResult) -> Void
    ) {
        stopLiveCaptureIfNeeded { [weak self] stopResult in
            DispatchQueue.main.async {
                guard let self else {
                    completion(TCPViewerCaptureImportResult(
                        importedURLs: [],
                        error: TCPViewerCoreError(
                            code: .offlineFileOpenFailed,
                            message: "TCP Viewer closed before the session import completed."
                        )
                    ))
                    return
                }

                if case .failure(let error) = stopResult {
                    let tcpviewerError = self.tcpviewerError(from: error, defaultCode: .liveSessionControlFailed)
                    self.snapshot.sessionState.phase = .failed
                    self.snapshot.sessionState.lastError = tcpviewerError
                    self.snapshot.sessionState.statusMessage = tcpviewerError.message
                    completion(TCPViewerCaptureImportResult(importedURLs: [], error: tcpviewerError))
                    return
                }

                self.beginSessionImport(at: fileURL) { [weak self] in
                    guard let self else {
                        completion(TCPViewerCaptureImportResult(
                            importedURLs: [],
                            error: TCPViewerCoreError(
                                code: .offlineFileOpenFailed,
                                message: "TCP Viewer closed before the session import completed."
                            )
                        ))
                        return
                    }
                    let error = self.lastSessionImportSucceeded
                        ? nil
                        : self.snapshot.sessionImportState.lastError
                            ?? TCPViewerCoreError(
                                code: .offlineFileOpenFailed,
                                message: "TCP Viewer could not import \(fileURL.lastPathComponent)."
                            )
                    completion(TCPViewerCaptureImportResult(
                        importedURLs: self.lastSessionImportSucceeded ? [fileURL] : [],
                        error: error
                    ))
                }
            }
        }
    }

    private func beginSessionImport(at fileURL: URL, completion: (() -> Void)? = nil) {
        // Keep session-file import in sheet state until the backing document is fully open.
        sessionImportGeneration += 1
        pendingSessionImportDocument?.cancelLoading(completion: nil)
        pendingSessionImportDocument = nil
        finishPendingSessionImportCompletion()
        let generation = sessionImportGeneration
        pendingSessionImportCompletion = completion
        lastSessionImportSucceeded = false
        snapshot.sessionImportState = TCPViewSessionImportState(
            phase: .loading,
            fileURL: fileURL,
            loadedPacketCount: 0,
            message: "Importing \(fileURL.lastPathComponent)...",
            lastError: nil
        )

        let importService = TCPViewSessionImportService()
        sessionPackageQueue.async { [weak self] in
            let loadResult = Result {
                try importService.loadPackage(at: fileURL)
            }
            DispatchQueue.main.async {
                self?.completeSessionPackageLoad(loadResult, fileURL: fileURL, generation: generation)
            }
        }
    }

    private func completeSessionPackageLoad(
        _ result: Result<TCPViewSessionPackageContents, Error>,
        fileURL: URL,
        generation: Int
    ) {
        // Drop stale package results after cancellation or a newer session import.
        guard isCurrentSessionImport(generation) else {
            if case .success(let contents) = result {
                try? FileManager.default.removeItem(at: contents.extractionDirectoryURL)
            }
            return
        }

        switch result {
        case .success(let contents):
            openLoadedSessionPackage(contents, fileURL: fileURL, generation: generation)
        case .failure(let error):
            failSessionImport(error, fileURL: fileURL, generation: generation)
        }
    }

    private func openLoadedSessionPackage(
        _ contents: TCPViewSessionPackageContents,
        fileURL: URL,
        generation: Int
    ) {
        guard isCurrentSessionImport(generation) else {
            try? FileManager.default.removeItem(at: contents.extractionDirectoryURL)
            return
        }

        let document = TCPViewSessionOfflineDocument(contents: contents, core: services.core)
        pendingSessionImportDocument = document
        snapshot.sessionImportState.message = "Reading \(fileURL.lastPathComponent)..."
        document.eventHandler = { [weak self] result in
            DispatchQueue.main.async {
                self?.applyPendingSessionImportEvent(result, generation: generation)
            }
        }
        document.open { [weak self, weak document] result in
            DispatchQueue.main.async {
                guard let self, let document else {
                    return
                }
                self.finishSessionImportOpen(result, document: document, fileURL: fileURL, generation: generation)
            }
        }
    }

    private func applyPendingSessionImportEvent(_ result: Result<PacketIngestEvent, Error>, generation: Int) {
        guard isCurrentSessionImport(generation) else {
            return
        }

        switch result {
        case .success(.loadProgressChanged(let progress)):
            snapshot.sessionImportState.loadedPacketCount = progress.loadedPacketCount
            if !progress.message.isEmpty {
                snapshot.sessionImportState.message = progress.message
            }
        case .failure(let error):
            failSessionImport(error, fileURL: snapshot.sessionImportState.fileURL, generation: generation)
        default:
            break
        }
    }

    private func finishSessionImportOpen(
        _ result: Result<[PacketSummary], Error>,
        document: TCPViewSessionOfflineDocument,
        fileURL: URL,
        generation: Int
    ) {
        // Commit the imported session atomically so the existing workspace stays visible while loading.
        guard isCurrentSessionImport(generation) else {
            return
        }

        pendingSessionImportDocument = nil
        switch result {
        case .success:
            batchSnapshotUpdates {
                self.releaseDocumentContext()
                self.services.packetMetadataEnricher.reset()
                self.resetInspectionState()
                self.snapshot.selectedPacketID = nil
                self.document = document
                self.currentDocumentSessionState = document.state
                self.currentDocumentSessionImportReport = document.importReport
                self.lastSessionImportSucceeded = true
                self.observeDocumentEvents(document)
                self.refreshDocumentSnapshotFromHandle(
                    document,
                    phase: .loaded,
                    message: "Loaded \(document.packetSummaries().count) packets from \(fileURL.lastPathComponent)."
                )
                self.snapshot.sessionImportState = .idle
            }
            finishPendingSessionImportCompletion()
        case .failure(let error):
            failSessionImport(error, fileURL: fileURL, generation: generation)
        }
    }

    private func isCurrentSessionImport(_ generation: Int) -> Bool {
        generation == sessionImportGeneration && snapshot.sessionImportState.isPresented
    }

    private func failSessionImport(_ error: Error, fileURL: URL?, generation: Int) {
        guard isCurrentSessionImport(generation) else {
            return
        }

        let tcpviewerError = tcpviewerError(from: error, defaultCode: .offlineFileOpenFailed)
        if tcpviewerError.code == .operationCancelled {
            finishSessionImportCancellation(generation: generation, completion: nil)
            return
        }

        pendingSessionImportDocument = nil
        lastSessionImportSucceeded = false
        snapshot.sessionImportState = TCPViewSessionImportState(
            phase: .failed,
            fileURL: fileURL,
            loadedPacketCount: snapshot.sessionImportState.loadedPacketCount,
            message: tcpviewerError.message,
            lastError: tcpviewerError
        )
        finishPendingSessionImportCompletion()
    }

    func importDocuments(at fileURLs: [URL], completion: (() -> Void)? = nil) {
        openDocuments(at: fileURLs, replacingCurrent: false, completion: completion)
    }

    func openDocuments(at fileURLs: [URL], replacingCurrent: Bool, completion: (() -> Void)? = nil) {
        openDocumentsWithResult(at: fileURLs, replacingCurrent: replacingCurrent) { _ in
            completion?()
        }
    }

    func importDocumentsWithResult(
        at fileURLs: [URL],
        completion: @escaping (TCPViewerCaptureImportResult) -> Void
    ) {
        openDocumentsWithResult(at: fileURLs, replacingCurrent: false, completion: completion)
    }

    // Report the files that actually opened because batch imports may partially fail or skip duplicates.
    private func openDocumentsWithResult(
        at fileURLs: [URL],
        replacingCurrent: Bool,
        completion: @escaping (TCPViewerCaptureImportResult) -> Void
    ) {
        let requestedURLs = uniqueSupportedCaptureURLs(fileURLs)
        guard !requestedURLs.isEmpty else {
            completion(TCPViewerCaptureImportResult(importedURLs: [], error: nil))
            return
        }

        let sessionURLs = requestedURLs.filter(TCPViewerCaptureFileImportPolicy.isSessionFileURL)
        if !sessionURLs.isEmpty {
            guard requestedURLs.count == 1, let sessionURL = sessionURLs.first else {
                let error = TCPViewerCoreError(
                    code: .offlineFileOpenFailed,
                    message: "Open one TCPViewer session at a time. Sessions cannot be merged with other capture files."
                )
                snapshot.documentState.lastError = error
                snapshot.documentState.statusMessage = error.message
                completion(TCPViewerCaptureImportResult(importedURLs: [], error: error))
                return
            }

            openSessionDocumentWithResult(at: sessionURL, completion: completion)
            return
        }

        lastSessionImportSucceeded = false
        captureImportGeneration += 1
        let generation = captureImportGeneration
        stopLiveCaptureIfNeeded { [weak self] stopResult in
            DispatchQueue.main.async {
                guard let self else {
                    completion(TCPViewerCaptureImportResult(
                        importedURLs: [],
                        error: TCPViewerCoreError(
                            code: .offlineFileOpenFailed,
                            message: "TCP Viewer closed before the capture import completed."
                        )
                    ))
                    return
                }

                guard self.captureImportGeneration == generation else {
                    completion(.init(importedURLs: [], error: TCPViewerCoreError(code: .operationCancelled, message: "Capture import was cancelled.")))
                    return
                }
                if case .failure(let error) = stopResult {
                    let tcpviewerError = self.tcpviewerError(from: error, defaultCode: .liveSessionControlFailed)
                    self.snapshot.sessionState.phase = .failed
                    self.snapshot.sessionState.lastError = tcpviewerError
                    self.snapshot.sessionState.statusMessage = tcpviewerError.message
                    completion(TCPViewerCaptureImportResult(importedURLs: [], error: tcpviewerError))
                    return
                }

                if replacingCurrent || self.snapshot.packetIngestState.source != .offline {
                    self.releaseDocumentContext()
                    self.currentDocumentSessionState = nil
                    self.currentDocumentSessionImportReport = nil
                    self.lastSessionImportSucceeded = false
                    self.importedDocumentsByFileID.removeAll(keepingCapacity: false)
                    self.services.packetMetadataEnricher.reset()
                    self.snapshot.packetIngestState.reset(source: .offline, message: "Opening \(requestedURLs.first?.lastPathComponent ?? "capture")...")
                }

                self.resetInspectionState()
                self.snapshot.selectedPacketID = nil
                self.snapshot.documentState = CaptureDocumentState(
                    phase: .opening,
                    fileURL: replacingCurrent && requestedURLs.count == 1 ? requestedURLs[0] : nil,
                    format: nil,
                    metadata: nil,
                    packetCount: self.snapshot.packetIngestState.totalPacketCount,
                    isDirty: false,
                    isPartialResult: false,
                    statusMessage: "Opening \(requestedURLs.count) capture file\(requestedURLs.count == 1 ? "" : "s")...",
                    lastError: nil
                )
                self.synchronizeVisiblePackets(message: self.snapshot.documentState.statusMessage)
                self.snapshot.loadState.progress = PacketLoadProgress(
                    phase: .loading,
                    loadedPacketCount: 0,
                    message: self.snapshot.documentState.statusMessage
                )

                let urlsToImport = self.urlsToImport(requestedURLs, replacingCurrent: replacingCurrent)
                guard !urlsToImport.isEmpty else {
                    self.finishDocumentImports(importedCount: 0, skippedDuplicateCount: requestedURLs.count)
                    completion(TCPViewerCaptureImportResult(importedURLs: [], error: nil))
                    return
                }

                self.importDocumentsSequentially(
                    urlsToImport,
                    index: 0,
                    importedURLs: [],
                    skippedDuplicateCount: requestedURLs.count - urlsToImport.count,
                    completion: completion
                )
            }
        }
    }

    func reopenDocument(completion: (() -> Void)? = nil) {
        guard let document else {
            completion?()
            return
        }

        let fileName = snapshot.documentState.fileURL?.lastPathComponent ?? "capture"
        snapshot.documentState.phase = .reopening
        snapshot.documentState.statusMessage = "Reopening \(fileName)..."
        snapshot.documentState.isPartialResult = false
        services.packetMetadataEnricher.reset()
        snapshot.packetIngestState.reset(source: .offline, message: "Reopening \(fileName)...")
        synchronizeVisiblePackets(message: "Reopening \(fileName)...")
        resetInspectionState()
        snapshot.loadState.progress = PacketLoadProgress(
            phase: .loading,
            loadedPacketCount: 0,
            message: "Reopening \(fileName)..."
        )

        document.reopen { [weak self] result in
            DispatchQueue.main.async {
                guard let self else {
                    completion?()
                    return
                }

                switch result {
                case .success:
                    self.refreshDocumentSnapshotFromHandle(
                        document,
                        phase: .loaded,
                        message: "Reloaded \(self.snapshot.packetIngestState.totalPacketCount) packets from \(fileName)."
                    )
                case .failure(let error):
                    self.handleDocumentLoadFailure(error, document: document)
                }
                completion?()
            }
        }
    }

    func saveDocument(completion: (() -> Void)? = nil) {
        guard let document else {
            completion?()
            return
        }

        snapshot.documentState.phase = .saving
        snapshot.documentState.statusMessage = "Saving \(snapshot.documentState.fileURL?.lastPathComponent ?? "capture")..."

        document.save { [weak self] result in
            DispatchQueue.main.async {
                guard let self else {
                    completion?()
                    return
                }

                switch result {
                case .success:
                    self.refreshDocumentSnapshotFromHandle(
                        document,
                        phase: .saved,
                        message: "Saved \(self.snapshot.documentState.fileURL?.lastPathComponent ?? "capture")."
                    )
                case .failure(let error):
                    let tcpviewerError = self.tcpviewerError(from: error, defaultCode: .offlineFileSaveFailed)
                    self.snapshot.documentState.phase = .failed
                    self.snapshot.documentState.lastError = tcpviewerError
                    self.snapshot.documentState.statusMessage = tcpviewerError.message
                }
                completion?()
            }
        }
    }

    func saveDocument(to url: URL, format: CaptureFileFormat, completion: (() -> Void)? = nil) {
        guard let document else {
            completion?()
            return
        }

        snapshot.documentState.phase = .saving
        snapshot.documentState.statusMessage = "Saving as \(url.lastPathComponent)..."

        document.save(to: url, format: format) { [weak self] result in
            DispatchQueue.main.async {
                guard let self else {
                    completion?()
                    return
                }

                switch result {
                case .success:
                    self.refreshDocumentSnapshotFromHandle(
                        document,
                        phase: .saved,
                        message: "Saved as \(url.lastPathComponent)."
                    )
                case .failure(let error):
                    let tcpviewerError = self.tcpviewerError(from: error, defaultCode: .offlineFileSaveFailed)
                    self.snapshot.documentState.phase = .failed
                    self.snapshot.documentState.lastError = tcpviewerError
                    self.snapshot.documentState.statusMessage = tcpviewerError.message
                }
                completion?()
            }
        }
    }

    func exportTCPViewSession(
        snapshot exportSnapshot: TCPViewSessionExportSnapshot,
        to url: URL,
        exportService: any TCPViewSessionExportWriting,
        progress: PacketExportProgressHandler? = nil,
        shouldCancel: PacketExportCancellationCheck? = nil,
        completion: @escaping TCPViewerVoidCompletion
    ) {
        let identifiers = exportSnapshot.packets.map(\.id)
        guard !identifiers.isEmpty else {
            completion(.failure(TCPViewerCoreError(code: .offlineFileSaveFailed, message: "There are no packets to export.")))
            return
        }

        let cancellationCheck = shouldCancel ?? { false }
        guard !cancellationCheck() else {
            completion(.failure(Self.exportCancelledError()))
            return
        }

        let liveSessionToResume = exportSnapshot.source == .live ? liveSession : nil
        let shouldResumeCapture = exportSnapshot.source == .live && snapshot.sessionState.phase == .running
        let beginExport = { [weak self] in
            self?.beginTCPViewSessionExport(
                snapshot: exportSnapshot,
                to: url,
                exportService: exportService,
                progress: progress,
                cancellationCheck: cancellationCheck,
                liveSessionToResume: liveSessionToResume,
                shouldResumeCapture: shouldResumeCapture,
                completion: completion
            )
        }

        guard shouldResumeCapture else {
            beginExport()
            return
        }

        guard let liveSessionToResume else {
            completion(.failure(TCPViewerCoreError(code: .offlineFileSaveFailed, message: "The live capture backing store is not available for export.")))
            return
        }

        snapshot.sessionState.statusMessage = "Pausing capture for export..."
        liveSessionToResume.pause { [weak self] result in
            DispatchQueue.main.async {
                guard let self else {
                    completion(result)
                    return
                }

                switch result {
                case .success:
                    beginExport()
                case .failure(let error):
                    let tcpviewerError = self.tcpviewerError(from: error, defaultCode: .liveSessionControlFailed)
                    self.snapshot.sessionState.lastError = tcpviewerError
                    self.snapshot.sessionState.statusMessage = tcpviewerError.message
                    completion(.failure(tcpviewerError))
                }
            }
        }
    }

    private func beginTCPViewSessionExport(
        snapshot exportSnapshot: TCPViewSessionExportSnapshot,
        to url: URL,
        exportService: any TCPViewSessionExportWriting,
        progress: PacketExportProgressHandler?,
        cancellationCheck: @escaping PacketExportCancellationCheck,
        liveSessionToResume: (any LiveCaptureSessionProviding)?,
        shouldResumeCapture: Bool,
        completion: @escaping TCPViewerVoidCompletion
    ) {
        let temporaryDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("TCPViewSessionCapture-\(UUID().uuidString)", isDirectory: true)
        let captureURL = temporaryDirectoryURL.appendingPathComponent(TCPViewSessionFormat.capturePath)
        do {
            try FileManager.default.createDirectory(at: temporaryDirectoryURL, withIntermediateDirectories: true)
        } catch {
            completion(.failure(error))
            return
        }

        let packageUnitCount = exportSnapshot.packets.count + 6
        let combinedUnitCount = max(exportSnapshot.packets.count + packageUnitCount, 1)
        let captureProgress: PacketExportProgressHandler = { packetProgress in
            progress?(PacketExportProgress(
                exportedPacketCount: min(packetProgress.exportedPacketCount, exportSnapshot.packets.count),
                totalPacketCount: combinedUnitCount
            ))
        }
        let packageProgress: PacketExportProgressHandler = { packetProgress in
            progress?(PacketExportProgress(
                exportedPacketCount: min(combinedUnitCount, exportSnapshot.packets.count + packetProgress.exportedPacketCount),
                totalPacketCount: combinedUnitCount
            ))
        }

        exportSessionCaptureFile(
            snapshot: exportSnapshot,
            to: captureURL,
            progress: captureProgress,
            shouldCancel: cancellationCheck
        ) { [weak self] result in
            guard let self else {
                try? FileManager.default.removeItem(at: temporaryDirectoryURL)
                completion(result)
                return
            }

            switch result {
            case .success:
                self.sessionPackageQueue.async { [weak self] in
                    let packageResult = Result {
                        try exportService.writePackage(
                            snapshot: exportSnapshot,
                            captureFileURL: captureURL,
                            to: url,
                            progress: packageProgress,
                            shouldCancel: cancellationCheck
                        )
                    }
                    try? FileManager.default.removeItem(at: temporaryDirectoryURL)

                    DispatchQueue.main.async {
                        guard let self else {
                            completion(packageResult)
                            return
                        }
                        if let liveSessionToResume {
                            self.resumeLiveSessionAfterSessionExportIfNeeded(
                                liveSessionToResume,
                                shouldResumeCapture: shouldResumeCapture,
                                exportResult: packageResult,
                                url: url,
                                source: exportSnapshot.source,
                                completion: completion
                            )
                        } else {
                            self.completeSessionExport(packageResult, url: url, source: exportSnapshot.source, completion: completion)
                        }
                    }
                }
            case .failure:
                try? FileManager.default.removeItem(at: temporaryDirectoryURL)
                if let liveSessionToResume {
                    self.resumeLiveSessionAfterSessionExportIfNeeded(
                        liveSessionToResume,
                        shouldResumeCapture: shouldResumeCapture,
                        exportResult: result,
                        url: url,
                        source: exportSnapshot.source,
                        completion: completion
                    )
                } else {
                    completion(result)
                }
            }
        }
    }

    // Export the raw packet backing for a session, flattening multi-file imports into one pcapng.
    private func exportSessionCaptureFile(
        snapshot exportSnapshot: TCPViewSessionExportSnapshot,
        to captureURL: URL,
        progress: PacketExportProgressHandler?,
        shouldCancel: @escaping PacketExportCancellationCheck,
        completion: @escaping TCPViewerVoidCompletion
    ) {
        if exportSnapshot.source == .live {
            guard let liveSession else {
                completion(.failure(TCPViewerCoreError(code: .offlineFileSaveFailed, message: "The live capture backing store is not available for export.")))
                return
            }

            snapshot.sessionState.statusMessage = "Exporting \(captureURL.lastPathComponent)..."
            liveSession.exportPackets(
                withIDs: exportSnapshot.packets.map(\.id),
                to: captureURL,
                format: .pcapng,
                metadata: PacketExportMetadata(
                    textStylesByPacketID: Dictionary(
                        uniqueKeysWithValues: exportSnapshot.packets.map { ($0.id, $0.resolvedTextStyle) }
                    ),
                    commentsByPacketID: Dictionary(
                        uniqueKeysWithValues: exportSnapshot.packets.compactMap { packet in
                            packet.resolvedComment.map { (packet.id, $0) }
                        }
                    )
                ),
                progress: progress,
                shouldCancel: shouldCancel
            ) { result in
                DispatchQueue.main.async {
                    completion(result)
                }
            }
            return
        }

        if !(document is TCPViewSessionOfflineDocument),
           let groups = importedSessionCaptureExportGroups(for: exportSnapshot),
           groups.count > 1 {
            exportImportedSessionCaptureFile(
                groups: groups,
                to: captureURL,
                totalPacketCount: exportSnapshot.packets.count,
                progress: progress,
                shouldCancel: shouldCancel,
                completion: completion
            )
            return
        }

        exportPackets(
            withIDs: exportSnapshot.packets.map(\.id),
            to: captureURL,
            format: .pcapng,
            metadata: PacketExportMetadata(
                textStylesByPacketID: Dictionary(
                    uniqueKeysWithValues: exportSnapshot.packets.map { ($0.id, $0.resolvedTextStyle) }
                ),
                commentsByPacketID: Dictionary(
                    uniqueKeysWithValues: exportSnapshot.packets.compactMap { packet in
                        packet.resolvedComment.map { (packet.id, $0) }
                    }
                )
            ),
            progress: progress,
            shouldCancel: shouldCancel,
            completion: completion
        )
    }

    // Preserve session order while grouping adjacent imported packets by their original file.
    private func importedSessionCaptureExportGroups(
        for exportSnapshot: TCPViewSessionExportSnapshot
    ) -> [ImportedSessionCaptureExportGroup]? {
        guard !exportSnapshot.importedPacketReferenceByID.isEmpty else {
            return nil
        }

        var groups: [ImportedSessionCaptureExportGroup] = []
        for packet in exportSnapshot.packets {
            guard let reference = exportSnapshot.importedPacketReferenceByID[packet.id] else {
                return nil
            }

            if groups.last?.fileID == reference.fileID {
                groups[groups.count - 1].originalPacketIDs.append(reference.originalPacketID)
                groups[groups.count - 1].textStylesByOriginalPacketID[reference.originalPacketID] = packet.resolvedTextStyle
                groups[groups.count - 1].commentsByOriginalPacketID[reference.originalPacketID] = packet.resolvedComment
            } else {
                groups.append(ImportedSessionCaptureExportGroup(
                    fileID: reference.fileID,
                    originalPacketIDs: [reference.originalPacketID],
                    textStylesByOriginalPacketID: [reference.originalPacketID: packet.resolvedTextStyle],
                    commentsByOriginalPacketID: packet.resolvedComment.map {
                        [reference.originalPacketID: $0]
                    } ?? [:]
                ))
            }
        }

        return groups
    }

    // Concatenate pcapng section files; each part remains a valid section in the final pcapng.
    private func exportImportedSessionCaptureFile(
        groups: [ImportedSessionCaptureExportGroup],
        to captureURL: URL,
        totalPacketCount: Int,
        progress: PacketExportProgressHandler?,
        shouldCancel: @escaping PacketExportCancellationCheck,
        completion: @escaping TCPViewerVoidCompletion
    ) {
        guard !shouldCancel() else {
            completion(.failure(Self.exportCancelledError()))
            return
        }
        guard FileManager.default.createFile(atPath: captureURL.path, contents: nil) else {
            completion(.failure(TCPViewerCoreError(
                code: .offlineFileSaveFailed,
                message: "Could not create the temporary session pcapng file."
            )))
            return
        }

        let partsDirectoryURL = captureURL.deletingLastPathComponent()
            .appendingPathComponent("SessionCaptureParts-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: partsDirectoryURL, withIntermediateDirectories: true)
        } catch {
            completion(.failure(error))
            return
        }

        exportImportedSessionCaptureGroup(
            groups,
            index: 0,
            completedPacketCount: 0,
            partsDirectoryURL: partsDirectoryURL,
            captureURL: captureURL,
            totalPacketCount: totalPacketCount,
            progress: progress,
            shouldCancel: shouldCancel,
            completion: completion
        )
    }

    private func exportImportedSessionCaptureGroup(
        _ groups: [ImportedSessionCaptureExportGroup],
        index: Int,
        completedPacketCount: Int,
        partsDirectoryURL: URL,
        captureURL: URL,
        totalPacketCount: Int,
        progress: PacketExportProgressHandler?,
        shouldCancel: @escaping PacketExportCancellationCheck,
        completion: @escaping TCPViewerVoidCompletion
    ) {
        guard index < groups.count else {
            try? FileManager.default.removeItem(at: partsDirectoryURL)
            progress?(PacketExportProgress(exportedPacketCount: totalPacketCount, totalPacketCount: totalPacketCount))
            completion(.success(()))
            return
        }
        guard !shouldCancel() else {
            try? FileManager.default.removeItem(at: partsDirectoryURL)
            completion(.failure(Self.exportCancelledError()))
            return
        }

        let group = groups[index]
        guard let document = importedDocumentsByFileID[group.fileID] else {
            try? FileManager.default.removeItem(at: partsDirectoryURL)
            completion(.failure(TCPViewerCoreError(
                code: .offlineFileSaveFailed,
                message: "The imported capture backing for the TCPViewer session export is not available."
            )))
            return
        }

        let partURL = partsDirectoryURL.appendingPathComponent("part-\(index).pcapng")
        let groupProgress: PacketExportProgressHandler = { packetProgress in
            progress?(PacketExportProgress(
                exportedPacketCount: min(totalPacketCount, completedPacketCount + packetProgress.exportedPacketCount),
                totalPacketCount: totalPacketCount
            ))
        }
        document.exportPackets(
            withIDs: group.originalPacketIDs,
            to: partURL,
            format: .pcapng,
            metadata: PacketExportMetadata(
                textStylesByPacketID: group.textStylesByOriginalPacketID,
                commentsByPacketID: group.commentsByOriginalPacketID
            ),
            progress: groupProgress,
            shouldCancel: shouldCancel
        ) { [weak self] result in
            guard let self else {
                completion(result)
                return
            }

            switch result {
            case .success:
                do {
                    try self.appendFile(at: partURL, to: captureURL)
                    try? FileManager.default.removeItem(at: partURL)
                    self.exportImportedSessionCaptureGroup(
                        groups,
                        index: index + 1,
                        completedPacketCount: completedPacketCount + group.originalPacketIDs.count,
                        partsDirectoryURL: partsDirectoryURL,
                        captureURL: captureURL,
                        totalPacketCount: totalPacketCount,
                        progress: progress,
                        shouldCancel: shouldCancel,
                        completion: completion
                    )
                } catch {
                    try? FileManager.default.removeItem(at: partsDirectoryURL)
                    completion(.failure(error))
                }
            case .failure:
                try? FileManager.default.removeItem(at: partsDirectoryURL)
                completion(result)
            }
        }
    }

    private func appendFile(at sourceURL: URL, to destinationURL: URL) throws {
        let sourceHandle = try FileHandle(forReadingFrom: sourceURL)
        defer { try? sourceHandle.close() }
        let destinationHandle = try FileHandle(forWritingTo: destinationURL)
        defer { try? destinationHandle.close() }

        try destinationHandle.seekToEnd()
        while true {
            let data = try sourceHandle.read(upToCount: 1024 * 1024) ?? Data()
            guard !data.isEmpty else {
                break
            }
            try destinationHandle.write(contentsOf: data)
        }
    }

    func exportPackets(
        withIDs identifiers: [PacketSummary.ID],
        to url: URL,
        format: CaptureFileFormat,
        metadata: PacketExportMetadata = .empty,
        progress: PacketExportProgressHandler? = nil,
        shouldCancel: PacketExportCancellationCheck? = nil,
        completion: @escaping TCPViewerVoidCompletion
    ) {
        guard !identifiers.isEmpty else {
            completion(.failure(TCPViewerCoreError(code: .offlineFileSaveFailed, message: "There are no packets to export.")))
            return
        }

        let cancellationCheck = shouldCancel ?? { false }
        guard !cancellationCheck() else {
            completion(.failure(Self.exportCancelledError()))
            return
        }

        switch snapshot.packetIngestState.source {
        case .live:
            guard let liveSession else {
                completion(.failure(TCPViewerCoreError(code: .offlineFileSaveFailed, message: "The live capture backing store is not available for export.")))
                return
            }

            let shouldResumeCapture = snapshot.sessionState.phase == .running
            let beginLiveExport = { [weak self] in
                guard let self else {
                    completion(.failure(Self.exportCancelledError()))
                    return
                }

                guard !cancellationCheck() else {
                    self.resumeLiveSessionAfterExportIfNeeded(liveSession, shouldResumeCapture: shouldResumeCapture, exportResult: .failure(Self.exportCancelledError()), url: url, completion: completion)
                    return
                }

                self.snapshot.sessionState.statusMessage = "Exporting \(url.lastPathComponent)..."
                liveSession.exportPackets(withIDs: identifiers, to: url, format: format, metadata: metadata, progress: progress, shouldCancel: cancellationCheck) { [weak self] result in
                    DispatchQueue.main.async {
                        self?.resumeLiveSessionAfterExportIfNeeded(liveSession, shouldResumeCapture: shouldResumeCapture, exportResult: result, url: url, completion: completion)
                    }
                }
            }

            guard shouldResumeCapture else {
                beginLiveExport()
                return
            }

            snapshot.sessionState.statusMessage = "Pausing capture for export..."
            liveSession.pause { [weak self] result in
                DispatchQueue.main.async {
                    guard let self else {
                        completion(result)
                        return
                    }

                    switch result {
                    case .success:
                        beginLiveExport()
                    case .failure(let error):
                        let tcpviewerError = self.tcpviewerError(from: error, defaultCode: .liveSessionControlFailed)
                        self.snapshot.sessionState.lastError = tcpviewerError
                        self.snapshot.sessionState.statusMessage = tcpviewerError.message
                        completion(.failure(tcpviewerError))
                    }
                }
            }
        case .offline:
            if let sessionDocument = document as? TCPViewSessionOfflineDocument {
                snapshot.documentState.statusMessage = "Exporting \(url.lastPathComponent)..."
                sessionDocument.exportPackets(withIDs: identifiers, to: url, format: format, metadata: metadata, progress: progress, shouldCancel: cancellationCheck) { [weak self] result in
                    DispatchQueue.main.async {
                        self?.completeOfflineExport(result, url: url, completion: completion)
                    }
                }
                return
            }

            let importedReferences = identifiers.compactMap { snapshot.packetIngestState.importedPacketReference(for: $0) }
            if importedReferences.count == identifiers.count, let fileID = importedReferences.first?.fileID {
                guard importedReferences.allSatisfy({ $0.fileID == fileID }) else {
                    let error = TCPViewerCoreError(
                        code: .offlineFileSaveFailed,
                        message: "Exporting packets from multiple imported files is not supported yet."
                    )
                    snapshot.documentState.lastError = error
                    snapshot.documentState.statusMessage = error.message
                    completion(.failure(error))
                    return
                }

                guard let importedDocument = importedDocumentsByFileID[fileID] else {
                    completion(.failure(TCPViewerCoreError(code: .offlineFileSaveFailed, message: "The imported capture backing store is not available for export.")))
                    return
                }

                snapshot.documentState.statusMessage = "Exporting \(url.lastPathComponent)..."
                let originalPacketIDs = importedReferences.map(\.originalPacketID)
                var remappedStyles: [PacketSummary.ID: PacketTextStyle] = [:]
                var remappedComments: [PacketSummary.ID: String] = [:]
                for (identifier, reference) in zip(identifiers, importedReferences) {
                    if let style = metadata.textStylesByPacketID[identifier] {
                        remappedStyles[reference.originalPacketID] = style
                    }
                    if let comment = metadata.commentsByPacketID[identifier] {
                        remappedComments[reference.originalPacketID] = comment
                    }
                }
                importedDocument.exportPackets(
                    withIDs: originalPacketIDs,
                    to: url,
                    format: format,
                    metadata: PacketExportMetadata(
                        textStylesByPacketID: remappedStyles,
                        commentsByPacketID: remappedComments
                    ),
                    progress: progress,
                    shouldCancel: cancellationCheck
                ) { [weak self] result in
                    DispatchQueue.main.async {
                        self?.completeOfflineExport(result, url: url, completion: completion)
                    }
                }
                return
            }

            guard let document else {
                completion(.failure(TCPViewerCoreError(code: .offlineFileSaveFailed, message: "The capture document is not available for export.")))
                return
            }

            snapshot.documentState.statusMessage = "Exporting \(url.lastPathComponent)..."
            document.exportPackets(withIDs: identifiers, to: url, format: format, metadata: metadata, progress: progress, shouldCancel: cancellationCheck) { [weak self] result in
                DispatchQueue.main.async {
                    self?.completeOfflineExport(result, url: url, completion: completion)
                }
            }
        case nil:
            completion(.failure(TCPViewerCoreError(code: .offlineFileSaveFailed, message: "There is no active capture to export.")))
        @unknown default:
            completion(.failure(TCPViewerCoreError(code: .offlineFileSaveFailed, message: "TCP Viewer cannot export packets from this capture source.")))
        }
    }

    private static func exportCancelledError() -> TCPViewerCoreError {
        TCPViewerCoreError(code: .operationCancelled, message: "Packet export was cancelled.")
    }

    private func resumeLiveSessionAfterExportIfNeeded(
        _ liveSession: any LiveCaptureSessionProviding,
        shouldResumeCapture: Bool,
        exportResult: Result<Void, Error>,
        url: URL,
        completion: @escaping TCPViewerVoidCompletion
    ) {
        guard shouldResumeCapture else {
            completeLiveExport(exportResult, url: url, completion: completion)
            return
        }

        snapshot.sessionState.statusMessage = "Resuming capture..."
        liveSession.resume { [weak self] resumeResult in
            DispatchQueue.main.async {
                guard let self else {
                    completion(exportResult)
                    return
                }

                switch (exportResult, resumeResult) {
                case (.success, .success):
                    self.completeLiveExport(.success(()), url: url, completion: completion)
                case (.failure, .success):
                    self.completeLiveExport(exportResult, url: url, completion: completion)
                case (.success, .failure(let resumeError)):
                    let tcpviewerError = self.tcpviewerError(from: resumeError, defaultCode: .liveSessionControlFailed)
                    self.completeLiveExport(.failure(tcpviewerError), url: url, completion: completion)
                case (.failure(let exportError), .failure):
                    self.completeLiveExport(.failure(exportError), url: url, completion: completion)
                }
            }
        }
    }

    private func completeLiveExport(_ result: Result<Void, Error>, url: URL, completion: @escaping TCPViewerVoidCompletion) {
        switch result {
        case .success:
            snapshot.sessionState.lastError = nil
            snapshot.sessionState.statusMessage = "Exported \(url.lastPathComponent)."
            completion(.success(()))
        case .failure(let error):
            let tcpviewerError = tcpviewerError(from: error, defaultCode: .offlineFileSaveFailed)
            snapshot.sessionState.lastError = tcpviewerError
            snapshot.sessionState.statusMessage = tcpviewerError.code == .operationCancelled ? "Export cancelled." : tcpviewerError.message
            completion(.failure(tcpviewerError))
        }
    }

    private func completeOfflineExport(_ result: Result<Void, Error>, url: URL, completion: @escaping TCPViewerVoidCompletion) {
        switch result {
        case .success:
            snapshot.documentState.lastError = nil
            snapshot.documentState.statusMessage = "Exported \(url.lastPathComponent)."
            completion(.success(()))
        case .failure(let error):
            let tcpviewerError = tcpviewerError(from: error, defaultCode: .offlineFileSaveFailed)
            snapshot.documentState.lastError = tcpviewerError
            snapshot.documentState.statusMessage = tcpviewerError.message
            completion(.failure(tcpviewerError))
        }
    }

    private func resumeLiveSessionAfterSessionExportIfNeeded(
        _ liveSession: any LiveCaptureSessionProviding,
        shouldResumeCapture: Bool,
        exportResult: Result<Void, Error>,
        url: URL,
        source: CaptureSource?,
        completion: @escaping TCPViewerVoidCompletion
    ) {
        guard shouldResumeCapture else {
            completeSessionExport(exportResult, url: url, source: source, completion: completion)
            return
        }

        snapshot.sessionState.statusMessage = "Resuming capture..."
        liveSession.resume { [weak self] resumeResult in
            DispatchQueue.main.async {
                guard let self else {
                    completion(exportResult)
                    return
                }

                switch (exportResult, resumeResult) {
                case (.success, .success):
                    self.completeSessionExport(.success(()), url: url, source: source, completion: completion)
                case (.failure, .success):
                    self.completeSessionExport(exportResult, url: url, source: source, completion: completion)
                case (.success, .failure(let resumeError)):
                    let tcpviewerError = self.tcpviewerError(from: resumeError, defaultCode: .liveSessionControlFailed)
                    self.completeSessionExport(.failure(tcpviewerError), url: url, source: source, completion: completion)
                case (.failure(let exportError), .failure):
                    self.completeSessionExport(.failure(exportError), url: url, source: source, completion: completion)
                }
            }
        }
    }

    private func completeSessionExport(
        _ result: Result<Void, Error>,
        url: URL,
        source: CaptureSource?,
        completion: @escaping TCPViewerVoidCompletion
    ) {
        switch result {
        case .success:
            switch source {
            case .live:
                snapshot.sessionState.lastError = nil
                snapshot.sessionState.statusMessage = "Exported \(url.lastPathComponent)."
            case .offline, nil:
                snapshot.documentState.lastError = nil
                snapshot.documentState.statusMessage = "Exported \(url.lastPathComponent)."
            @unknown default:
                break
            }
            completion(.success(()))
        case .failure(let error):
            let tcpviewerError = tcpviewerError(from: error, defaultCode: .offlineFileSaveFailed)
            switch source {
            case .live:
                snapshot.sessionState.lastError = tcpviewerError
                snapshot.sessionState.statusMessage = tcpviewerError.code == .operationCancelled ? "Export cancelled." : tcpviewerError.message
            case .offline, nil:
                snapshot.documentState.lastError = tcpviewerError
                snapshot.documentState.statusMessage = tcpviewerError.message
            @unknown default:
                break
            }
            completion(.failure(tcpviewerError))
        }
    }

    func cancelDocumentLoading(completion: (() -> Void)? = nil) {
        captureImportGeneration += 1
        pendingCaptureImportDocument?.cancelLoading(completion: nil)
        pendingCaptureImportDocument = nil
        let documents = Array(importedDocumentsByFileID.values)
        guard !documents.isEmpty else {
            guard let document else {
                completion?()
                return
            }
            document.cancelLoading(completion: completion)
            return
        }

        var remainingCount = documents.count
        for document in documents {
            document.cancelLoading {
                remainingCount -= 1
                if remainingCount == 0 {
                    completion?()
                }
            }
        }
    }

    func cancelSessionImport(completion: (() -> Void)? = nil) {
        // Cancel sheet-owned import work without touching the current document state.
        guard snapshot.sessionImportState.isPresented else {
            completion?()
            return
        }

        guard snapshot.sessionImportState.canCancel else {
            dismissSessionImport()
            completion?()
            return
        }

        let generation = sessionImportGeneration
        snapshot.sessionImportState.phase = .cancelling
        snapshot.sessionImportState.message = "Cancelling \(snapshot.sessionImportState.fileURL?.lastPathComponent ?? "session import")..."

        guard let pendingSessionImportDocument else {
            finishSessionImportCancellation(generation: generation, completion: completion)
            return
        }

        pendingSessionImportDocument.cancelLoading { [weak self] in
            DispatchQueue.main.async {
                self?.finishSessionImportCancellation(generation: generation, completion: completion)
            }
        }
    }

    func dismissSessionImport() {
        guard snapshot.sessionImportState.phase == .failed else {
            return
        }

        snapshot.sessionImportState = .idle
    }

    private func finishSessionImportCancellation(generation: Int, completion: (() -> Void)?) {
        guard generation == sessionImportGeneration else {
            completion?()
            return
        }

        sessionImportGeneration += 1
        pendingSessionImportDocument = nil
        lastSessionImportSucceeded = false
        snapshot.sessionImportState = .idle
        let pendingCompletion = pendingSessionImportCompletion
        pendingSessionImportCompletion = nil
        completion?()
        pendingCompletion?()
    }

    private func finishPendingSessionImportCompletion() {
        let completion = pendingSessionImportCompletion
        pendingSessionImportCompletion = nil
        completion?()
    }

    // Complete after native cleanup so callers can sample memory once capture storage is released.
    func clearPackets(completion: @escaping () -> Void = {}) {
        let source = snapshot.packetIngestState.source
        let shouldReleaseStoppedLiveSession = snapshot.sessionState.phase == .stopped ||
            snapshot.sessionState.phase == .failed
        let shouldClearRunningLiveSession = source == .some(.live) && !shouldReleaseStoppedLiveSession
        snapshot.packetIngestState.reset(source: source, message: "Cleared.")
        snapshot.navigationState = PacketNavigationState(
            visiblePacketIDs: [],
            jumpText: "",
            jumpErrorMessage: nil,
            statusMessage: "Cleared."
        )
        resetInspectionState()
        snapshot.documentState.packetCount = 0
        snapshot.sessionState.capturedPacketCount = 0
        services.packetMetadataEnricher.reset()
        if shouldReleaseStoppedLiveSession {
            releaseLiveSession()
        } else if shouldClearRunningLiveSession, let liveSession {
            liveSession.clearCapturedPackets { [weak self] result in
                DispatchQueue.main.async {
                    if let self, case .failure(let error) = result {
                        let tcpviewerError = self.tcpviewerError(from: error, defaultCode: .liveSessionControlFailed)
                        self.snapshot.sessionState.lastError = tcpviewerError
                        self.snapshot.sessionState.statusMessage = tcpviewerError.message
                    }
                    completion()
                }
            }
            return
        }
        completion()
    }

    func deletePackets(_ packetIDs: Set<PacketSummary.ID>) {
        guard !packetIDs.isEmpty else {
            return
        }

        batchSnapshotUpdates {
            let source = snapshot.packetIngestState.source
            snapshot.packetIngestState.delete(packetIDs: packetIDs, message: "Deleted \(packetIDs.count) packet(s).")
            synchronizeVisiblePackets(message: snapshot.packetIngestState.statusMessage)

            switch source {
            case .some(.live):
                snapshot.sessionState.capturedPacketCount = snapshot.packetIngestState.totalPacketCount
            case .some(.offline):
                snapshot.documentState.packetCount = snapshot.packetIngestState.totalPacketCount
            case nil:
                break
            case .some:
                break
            }
        }
    }

    // Apply a packet presentation mutation on main; background exports receive immutable snapshots.
    func applyTextStyleMutation(
        _ mutation: PacketTextStyleMutation,
        packetIDs: Set<PacketSummary.ID>
    ) {
        guard !packetIDs.isEmpty else {
            return
        }

        _ = snapshot.packetIngestState.applyTextStyleMutation(mutation, packetIDs: packetIDs)
    }

    // Apply a packet comment mutation on main so render snapshots stay consistent.
    func setCustomComment(_ comment: String, packetIDs: Set<PacketSummary.ID>) {
        guard !packetIDs.isEmpty else {
            return
        }
        _ = snapshot.packetIngestState.setCustomComment(comment, packetIDs: packetIDs)
    }

    #if DEBUG
    func debugMemorySnapshot() -> TCPViewerWorkspaceMemoryDebugSnapshot {
        TCPViewerWorkspaceMemoryDebugSnapshot(
            ingestPacketCount: snapshot.packetIngestState.packets.count,
            packetIndexCount: snapshot.packetIngestState.packetIndexByID.count,
            navigationVisibleIDCount: snapshot.navigationState.visiblePacketIDs.count,
            metadata: services.packetMetadataEnricher.debugMemorySnapshot(),
            liveSession: liveSession?.debugMemorySnapshot()
        )
    }
    #endif

    func presentOpenCapturePanel(completion: (([URL]) -> Void)? = nil) {
        let panel = NSOpenPanel()
        TCPViewerCaptureFileImportPolicy.configureOpenPanel(panel)

        guard panel.runModal() == .OK else {
            return
        }

        let urls = panel.urls
        importDocuments(at: urls) {
            completion?(urls)
        }
    }

    func presentSaveCapturePanel(format: CaptureFileFormat) {
        guard snapshot.documentState.canSaveAs else {
            return
        }

        let panel = NSSavePanel()
        let currentURL = snapshot.documentState.fileURL
        let suggestedBaseName = currentURL?.deletingPathExtension().lastPathComponent ?? "capture"
        panel.title = "Save Capture As"
        panel.nameFieldStringValue = "\(suggestedBaseName).\(format.rawValue)"
        panel.directoryURL = currentURL?.deletingLastPathComponent()
        panel.allowedContentTypes = [UTType(filenameExtension: format.rawValue)].compactMap { $0 }

        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }

        saveDocument(to: url, format: format)
    }

    func selectPacket(_ identifier: PacketSummary.ID?) {
        scheduleInspection(for: identifier)
    }

    var followStreamCaptureIdentity: FollowStreamCaptureIdentity {
        FollowStreamCaptureIdentity(ingestState: snapshot.packetIngestState)
    }

    // List streams with the same protocol and capture source as the selected packet.
    func followStreamNavigation(containing identifier: PacketSummary.ID) -> FollowStreamNavigation? {
        FollowStreamNavigation(
            ingestState: snapshot.packetIngestState,
            selectedPacketID: identifier
        )
    }

    // Check both lineage and membership before navigating from a detached follow window.
    func canRevealFollowStreamPacket(_ identifier: PacketSummary.ID, from identity: FollowStreamCaptureIdentity) -> Bool {
        identity.canReveal(packetID: identifier, in: snapshot.packetIngestState)
    }

    private func displayFilterRoutes(for packetIDs: [PacketSummary.ID]) throws -> [DisplayFilterRoute] {
        var livePairs: [(workspace: PacketSummary.ID, backing: PacketSummary.ID)] = []
        var documentPairs: [(workspace: PacketSummary.ID, backing: PacketSummary.ID)] = []
        var importedPairsByFileID: [ImportedCaptureFileID: [(workspace: PacketSummary.ID, backing: PacketSummary.ID)]] = [:]
        var importedFileOrder: [ImportedCaptureFileID] = []

        for packetID in packetIDs {
            guard let packet = snapshot.packetIngestState.packet(withID: packetID) else {
                throw TCPViewerCoreError(
                    code: .unavailableFeature,
                    message: "Packet \(packetID) is no longer available for display-filter evaluation."
                )
            }

            switch packet.source {
            case .live:
                livePairs.append((workspace: packetID, backing: packetID))
            case .offline:
                if let reference = snapshot.packetIngestState.importedPacketReference(for: packetID) {
                    if importedPairsByFileID[reference.fileID] == nil {
                        importedFileOrder.append(reference.fileID)
                    }
                    importedPairsByFileID[reference.fileID, default: []].append((
                        workspace: packetID,
                        backing: reference.originalPacketID
                    ))
                } else {
                    documentPairs.append((workspace: packetID, backing: packetID))
                }
            @unknown default:
                throw TCPViewerCoreError(
                    code: .unavailableFeature,
                    message: "Packet \(packetID) cannot be evaluated by Wireshark."
                )
            }
        }

        var routes: [DisplayFilterRoute] = []
        if !livePairs.isEmpty {
            guard let liveSession else {
                throw TCPViewerCoreError(
                    code: .unavailableFeature,
                    message: "The live capture is no longer available for display-filter evaluation."
                )
            }
            routes.append(DisplayFilterRoute(evaluator: liveSession, packetIDPairs: livePairs))
        }
        if !documentPairs.isEmpty {
            guard let document else {
                throw TCPViewerCoreError(
                    code: .unavailableFeature,
                    message: "The capture document is no longer available for display-filter evaluation."
                )
            }
            routes.append(DisplayFilterRoute(evaluator: document, packetIDPairs: documentPairs))
        }
        for fileID in importedFileOrder {
            guard let importedDocument = importedDocumentsByFileID[fileID],
                  let pairs = importedPairsByFileID[fileID] else {
                throw TCPViewerCoreError(
                    code: .unavailableFeature,
                    message: "An imported capture is no longer available for display-filter evaluation."
                )
            }
            routes.append(DisplayFilterRoute(evaluator: importedDocument, packetIDPairs: pairs))
        }
        return routes
    }

    private func evaluateDisplayFilterRoutes(
        _ routes: [DisplayFilterRoute],
        routeIndex: Int,
        expression: String,
        generation: UInt64,
        accumulator: DisplayFilterAccumulator,
        cancellationToken: DisplayFilterEvaluationCancellationToken,
        progress: ((DisplayFilterMatchBatch) -> Void)?,
        completion: @escaping TCPViewerCompletion<DisplayFilterMatchBatch>
    ) {
        guard !cancellationToken.isCancelled() else {
            completion(.failure(TCPViewerCoreError(
                code: .operationCancelled,
                message: "Display-filter evaluation was cancelled."
            )))
            return
        }
        guard routes.indices.contains(routeIndex) else {
            completion(.success(DisplayFilterMatchBatch(
                generation: generation,
                evaluatedPacketIDs: accumulator.evaluatedPacketIDs,
                matchingPacketIDs: accumulator.matchingPacketIDs
            )))
            return
        }

        let route = routes[routeIndex]
        route.evaluator.activateDisplayFilter(expression, generation: generation) { [weak self] validation in
            guard let self, !cancellationToken.isCancelled() else {
                completion(.failure(TCPViewerCoreError(
                    code: .operationCancelled,
                    message: "Display-filter evaluation was cancelled."
                )))
                return
            }
            guard validation.isApplicable else {
                completion(.failure(TCPViewerCoreError(
                    code: .invalidCaptureFilter,
                    message: validation.diagnostics.first?.message ?? "Wireshark could not compile this display filter."
                )))
                return
            }

            self.evaluateDisplayFilterBatches(
                route,
                nextIndex: 0,
                generation: generation,
                accumulator: accumulator,
                cancellationToken: cancellationToken,
                progress: progress
            ) { result in
                switch result {
                case .success:
                    self.evaluateDisplayFilterRoutes(
                        routes,
                        routeIndex: routeIndex + 1,
                        expression: expression,
                        generation: generation,
                        accumulator: accumulator,
                        cancellationToken: cancellationToken,
                        progress: progress,
                        completion: completion
                    )
                case .failure(let error):
                    completion(.failure(error))
                }
            }
        }
    }

    private func evaluateDisplayFilterBatches(
        _ route: DisplayFilterRoute,
        nextIndex: Int,
        generation: UInt64,
        accumulator: DisplayFilterAccumulator,
        cancellationToken: DisplayFilterEvaluationCancellationToken,
        progress: ((DisplayFilterMatchBatch) -> Void)?,
        completion: @escaping TCPViewerVoidCompletion
    ) {
        guard !cancellationToken.isCancelled() else {
            completion(.failure(TCPViewerCoreError(
                code: .operationCancelled,
                message: "Display-filter evaluation was cancelled."
            )))
            return
        }
        guard nextIndex < route.packetIDPairs.count else {
            completion(.success(()))
            return
        }

        let endIndex = min(nextIndex + 128, route.packetIDPairs.count)
        let pairs = Array(route.packetIDPairs[nextIndex..<endIndex])
        route.evaluator.evaluateDisplayFilter(
            packetIDs: pairs.map(\.backing),
            generation: generation
        ) { [weak self] result in
            guard let self, !cancellationToken.isCancelled() else {
                completion(.failure(TCPViewerCoreError(
                    code: .operationCancelled,
                    message: "Display-filter evaluation was cancelled."
                )))
                return
            }

            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let backingBatch):
                let workspaceIDByBackingID = Dictionary(uniqueKeysWithValues: pairs.map { ($0.backing, $0.workspace) })
                let mappedBatch = DisplayFilterMatchBatch(
                    generation: generation,
                    evaluatedPacketIDs: backingBatch.evaluatedPacketIDs.compactMap { workspaceIDByBackingID[$0] },
                    matchingPacketIDs: backingBatch.matchingPacketIDs.compactMap { workspaceIDByBackingID[$0] }
                )
                accumulator.evaluatedPacketIDs.append(contentsOf: mappedBatch.evaluatedPacketIDs)
                accumulator.matchingPacketIDs.append(contentsOf: mappedBatch.matchingPacketIDs)
                progress?(mappedBatch)
                self.evaluateDisplayFilterBatches(
                    route,
                    nextIndex: endIndex,
                    generation: generation,
                    accumulator: accumulator,
                    cancellationToken: cancellationToken,
                    progress: progress,
                    completion: completion
                )
            }
        }
    }

    // MARK: TLS key log re-dissection

    private struct TLSRedissectRoute {
        let redissector: any PacketRedissecting
        // Backing packet ID -> workspace packet ID for imported files; nil when the IDs are the same.
        let workspaceIDByBackingID: [PacketSummary.ID: PacketSummary.ID]?
    }

    // Set when the TLS key log changed and this capture has not been dissected again yet.
    fileprivate(set) var needsTLSRedissect = false
    private var isRedissectingTLS = false

    private var isLiveCaptureActive: Bool {
        guard liveSession != nil else { return false }
        return [.starting, .running, .paused, .stopping].contains(snapshot.sessionState.phase)
    }

    // Dissect every open capture again after the TLS key log changed.
    static func redissectAllForTLSKeyLog() {
        TCPViewerWorkspaceControllerRegistry.shared.redissectAllForTLSKeyLog()
    }

    // Dissect only this capture again; the registry uses the same path for every open capture.
    func requestTLSRedissect(completion: @escaping () -> Void = {}) {
        needsTLSRedissect = true
        redissectForTLSKeyLog(completion: completion)
    }

    // Dissect the loaded packets again in place so a changed TLS key log applies; selection, comments,
    // styles and deleted rows stay because only Protocol and Info change. Loading or capturing keeps the mark.
    fileprivate func redissectForTLSKeyLog(completion: @escaping () -> Void) {
        let isLoading = snapshot.documentState.phase == .opening || snapshot.documentState.phase == .reopening
            || [.loading, .cancelling].contains(snapshot.sessionImportState.phase)
            || pendingCaptureImportDocument != nil
        guard needsTLSRedissect, !isRedissectingTLS, !isLoading, !isLiveCaptureActive else {
            completion()
            return
        }
        needsTLSRedissect = false
        let routes = tlsRedissectRoutes()
        guard !routes.isEmpty else {
            completion()
            return
        }

        isRedissectingTLS = true
        snapshot.navigationState.statusMessage = "Decrypting TLS with the key log…"
        let backingIdentity = snapshot.packetIngestState.backingIdentity
        runTLSRedissectRoutes(routes[...], changedUpdates: [], failure: nil) { [weak self] updates, failure in
            guard let self else {
                completion()
                return
            }
            self.isRedissectingTLS = false
            // Opening or capturing replaced these packets meanwhile, with the current key log; deleted rows
            // only change the lineage, so updates still apply by packet ID.
            if backingIdentity == self.snapshot.packetIngestState.backingIdentity {
                self.finishTLSRedissect(updates: updates, failure: failure)
            }
            completion()
        }
    }

    private func tlsRedissectRoutes() -> [TLSRedissectRoute] {        if snapshot.packetIngestState.source == .live {
            return liveSession.map { [TLSRedissectRoute(redissector: $0, workspaceIDByBackingID: nil)] } ?? []
        }
        guard !importedDocumentsByFileID.isEmpty else {
            return document.map { [TLSRedissectRoute(redissector: $0, workspaceIDByBackingID: nil)] } ?? []
        }
        var workspaceIDsByFileID: [ImportedCaptureFileID: [PacketSummary.ID: PacketSummary.ID]] = [:]
        for (workspaceID, reference) in snapshot.packetIngestState.importedPacketReferenceByID {
            workspaceIDsByFileID[reference.fileID, default: [:]][reference.originalPacketID] = workspaceID
        }
        return importedDocumentsByFileID.map { fileID, document in
            TLSRedissectRoute(redissector: document, workspaceIDByBackingID: workspaceIDsByFileID[fileID] ?? [:])
        }
    }

    // Run one backing capture after another and keep only rows whose text or protocol changed. A failed route
    // contributes nothing (its rows may come from an interrupted pass); the others keep their results, because
    // an offline document stores what it reported and would not report it again.
    private func runTLSRedissectRoutes(
        _ routes: ArraySlice<TLSRedissectRoute>,
        changedUpdates: [PacketSummaryUpdate],
        failure: Error?,
        completion: @escaping ([PacketSummaryUpdate], Error?) -> Void
    ) {
        guard let route = routes.first else {
            completion(changedUpdates, failure)
            return
        }
        var routeUpdates: [PacketSummaryUpdate] = []
        route.redissector.redissectPackets(updateHandler: { [weak self] batch in
            DispatchQueue.main.async {
                guard let self else { return }
                routeUpdates.append(contentsOf: self.changedSummaryUpdates(batch, workspaceIDByBackingID: route.workspaceIDByBackingID))
            }
        }, completion: { [weak self] result in
            // Batches were queued to main before this completion, so `routeUpdates` is complete here.
            DispatchQueue.main.async {
                guard let self else {
                    completion([], nil)
                    return
                }
                switch result {
                case .success:
                    self.runTLSRedissectRoutes(routes.dropFirst(), changedUpdates: changedUpdates + routeUpdates, failure: failure, completion: completion)
                case .failure(let error):
                    self.runTLSRedissectRoutes(routes.dropFirst(), changedUpdates: changedUpdates, failure: error, completion: completion)
                }
            }
        })
    }

    private func changedSummaryUpdates(
        _ updates: [PacketSummaryUpdate],
        workspaceIDByBackingID: [PacketSummary.ID: PacketSummary.ID]?
    ) -> [PacketSummaryUpdate] {
        updates.compactMap { update in
            guard let workspaceID = workspaceIDByBackingID.map({ $0[update.packetID] }) ?? update.packetID,
                  let packet = snapshot.packetIngestState.packet(withID: workspaceID),
                  packet.protocolSummary != update.protocolSummary
                    || packet.infoSummary != update.infoSummary
                    || (update.transportHint != nil && packet.transportHint != update.transportHint) else {
                return nil
            }
            return update.tcpviewerRemapping(packetID: workspaceID)
        }
    }

    private func finishTLSRedissect(updates: [PacketSummaryUpdate], failure: Error?) {
        if let failure {
            // Usually Wireshark was busy with another capture; a later key log change, stop or load tries again.
            needsTLSRedissect = true
            snapshot.navigationState.statusMessage = "TLS decryption is waiting: \(tcpviewerError(from: failure, defaultCode: .unavailableFeature).message)"
        }
        guard failure == nil || !updates.isEmpty else {
            return
        }
        batchSnapshotUpdates {
            snapshot.packetIngestState.applySummaryUpdates(updates)
            // Only a pass that changed the dissection invalidates Wireshark filter results.
            snapshot.packetIngestState.dissectionRevision &+= 1
            if failure == nil {
                synchronizeVisiblePackets(message: "Decrypted TLS with the key log; updated \(updates.count) packets.")
            } else {
                synchronizeVisiblePackets(message: snapshot.navigationState.statusMessage)
            }
            // Detail trees change even when a row's text does not (e.g. decrypted handshake messages).
            if let selectedPacketID = snapshot.selectedPacketID {
                scheduleInspection(for: selectedPacketID)
            }
        }
    }

    // Keys that reached the key log after their handshake was dissected help only once the capture is replayed.
    // That replay costs the whole capture, so it runs only when the key log changed during the capture and
    // encrypted TLS is left, not on every stop.
    private func redissectStoppedLiveCaptureForTLSKeyLogIfNeeded() {
        if !needsTLSRedissect, let version = tlsKeyLogVersion(), version != tlsKeyLogVersionAtCaptureStart,
           snapshot.packetIngestState.packets.contains(where: \.tcpviewerIsEncryptedTLSApplicationData) {
            needsTLSRedissect = true
        }
        TCPViewerWorkspaceControllerRegistry.shared.redissectPendingForTLSKeyLog()
    }

    func inspectPacket(id identifier: PacketSummary.ID, completion: @escaping TCPViewerCompletion<PacketInspection>) {
        guard let packet = snapshot.packetIngestState.packet(withID: identifier) else {
            completion(.failure(TCPViewerCoreError(
                code: .offlineFileOpenFailed,
                message: "Packet \(identifier) is no longer available for inspection."
            )))
            return
        }

        inspectPacket(packet, identifier: identifier, completion: completion)
    }

    func followStream(
        containing identifier: PacketSummary.ID,
        streamProtocol: FollowStreamProtocol? = nil,
        limits: FollowStreamLimits = .default,
        progress: FollowStreamProgressHandler? = nil,
        shouldCancel: FollowStreamCancellationCheck? = nil,
        completion: @escaping TCPViewerCompletion<FollowStream>
    ) {
        guard let packet = snapshot.packetIngestState.packet(withID: identifier) else {
            completion(.failure(TCPViewerCoreError(
                code: .offlineFileOpenFailed,
                message: "Packet \(identifier) is no longer available."
            )))
            return
        }
        followStream(
            packet,
            identifier: identifier,
            streamProtocol: streamProtocol,
            limits: limits,
            progress: progress,
            shouldCancel: shouldCancel,
            completion: completion
        )
    }

    func cancelBackgroundWork() {
        cancelControllerTasks()

        let currentDocument = document
        backgroundCoordinator.cancelAll()
        currentDocument?.cancelLoading(completion: nil)

        snapshot.sessionState.statusMessage = "Cancelled background work."
        snapshot.documentState.statusMessage = "Cancelled background work."
    }

    func prepareForApplicationTermination(completion: @escaping (Bool) -> Void) {
        stopRetainedLiveSessionIfNeeded { [weak self] result in
            DispatchQueue.main.async {
                guard let self else {
                    completion(true)
                    return
                }

                if case .failure(let error) = result {
                    let tcpviewerError = self.tcpviewerError(from: error, defaultCode: .liveSessionControlFailed)
                    self.snapshot.sessionState.phase = .failed
                    self.snapshot.sessionState.lastError = tcpviewerError
                    self.snapshot.sessionState.statusMessage = tcpviewerError.message
                    completion(false)
                    return
                }

                self.releaseLiveSession()
                self.cancelBackgroundWorkForTermination(completion: {
                    completion(true)
                })
            }
        }
    }

    // Drop the final source snapshots after native handles have acknowledged shutdown.
    func releaseWorkspaceStorage() {
        snapshot = .foundation
        services.packetMetadataEnricher.reset()
    }

    private func applyInterfaceInventory(_ interfaces: [CaptureInterfaceSummary], previousSelectionID: String?) {
        // Prefer a valid current selection, then a proven capture interface, then the active route.
        snapshot.sessionState.interfaceInventory = interfaces
        let activeInterfaceID = normalizedActiveInterfaceID()
        snapshot.sessionState.activeInterfaceID = activeInterfaceID
        snapshot.sessionState.lastError = nil

        let selectableInterfaces = interfaces.filter(\.isSelectable)
        let isActiveCapture = snapshot.sessionState.canStop || snapshot.sessionState.canResume

        if let previousSelectionID,
           let previousInterface = interfaces.first(where: { $0.id == previousSelectionID }),
           previousInterface.isSelectable || isActiveCapture {
            snapshot.sessionState.selectedInterfaceID = previousSelectionID
            snapshot.sessionState.options = options(for: previousInterface)
            snapshot.sessionState.statusMessage = "Refreshed \(interfaces.count) interfaces. Keeping \(displayName(for: previousInterface))."
        } else if previousSelectionID != nil {
            snapshot.sessionState.selectedInterfaceID = nil
            snapshot.sessionState.options = options(for: nil)
            snapshot.sessionState.statusMessage = "The previously selected interface is no longer available. Choose another interface before starting capture."
        } else if snapshot.sessionState.selectedInterfaceID == nil,
                  let preferredInterface = preferredInterface(from: selectableInterfaces, activeInterfaceID: activeInterfaceID) {
            snapshot.sessionState.selectedInterfaceID = preferredInterface.id
            snapshot.sessionState.options = options(for: preferredInterface)
            snapshot.sessionState.statusMessage = "Discovered \(interfaces.count) interfaces. Selected \(displayName(for: preferredInterface))."
        } else if let selectedInterface = snapshot.sessionState.selectedInterface {
            snapshot.sessionState.options = options(for: selectedInterface)
            snapshot.sessionState.statusMessage = "Refreshed \(interfaces.count) interfaces."
        } else {
            snapshot.sessionState.statusMessage = selectableInterfaces.isEmpty
                ? "No currently eligible capture interfaces were found."
                : "Discovered \(interfaces.count) interfaces."
        }

        if selectableInterfaces.isEmpty {
            snapshot.accessState = .blocked(.noEligibleInterfaces)
            if !isActiveCapture {
                snapshot.sessionState.phase = .idle
            }
        } else {
            snapshot.accessState = .ready
            if !isActiveCapture {
                snapshot.sessionState.phase = .ready
            }
        }
    }

    private func preferredInterface(from selectableInterfaces: [CaptureInterfaceSummary], activeInterfaceID: String?) -> CaptureInterfaceSummary? {
        // Honor the most recent capture-start interface before choosing the active route.
        let inventory = snapshot.sessionState.interfaceInventory
        for interfaceID in snapshot.sessionState.lastUsedInterfaceIDs {
            if let interface = inventory.first(where: { $0.id == interfaceID }) {
                return interface
            }
        }

        if let activeInterface = activeInterface(from: selectableInterfaces, activeInterfaceID: activeInterfaceID) {
            return activeInterface
        }

        return selectableInterfaces.first
    }

    private func normalizedActiveInterfaceID() -> String? {
        // Normalize the route interface once per refresh so selection and UI stay in sync.
        guard let activeInterfaceID = activeInterfaceIDProvider()?.trimmingCharacters(in: .whitespacesAndNewlines),
              !activeInterfaceID.isEmpty else {
            return nil
        }

        return activeInterfaceID
    }

    private func activeInterface(from selectableInterfaces: [CaptureInterfaceSummary], activeInterfaceID: String?) -> CaptureInterfaceSummary? {
        // Match both capture ID and BSD name because native inventories currently use BSD names.
        guard let activeInterfaceID else {
            return nil
        }

        return selectableInterfaces.first {
            $0.id.caseInsensitiveCompare(activeInterfaceID) == .orderedSame ||
                $0.technicalName.caseInsensitiveCompare(activeInterfaceID) == .orderedSame
        }
    }

    private func validatedOptions(_ options: CaptureOptions, for interface: CaptureInterfaceSummary?) -> CaptureOptions {
        (try? services.core.validateCaptureOptions(options, for: interface)) ?? CaptureOptions.defaults(for: interface)
    }

    private func options(for interface: CaptureInterfaceSummary?) -> CaptureOptions {
        let baseOptions = validatedOptions(
            CaptureOptions.defaults(for: interface),
            for: interface
        )
        let configuredOptions = CaptureOptions(
            promiscuousMode: baseOptions.promiscuousMode,
            snapshotLength: baseOptions.snapshotLength,
            kernelBufferSizeBytes: baseOptions.kernelBufferSizeBytes,
            readTimeoutMilliseconds: baseOptions.readTimeoutMilliseconds,
            captureFilterExpression: snapshot.filterState.normalizedCaptureFilter,
            stopCondition: baseOptions.stopCondition,
            fileWriting: baseOptions.fileWriting
        )
        return validatedOptions(configuredOptions, for: interface)
    }

    private func persistCaptureFilter(_ value: String?) {
        let normalizedValue = value?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        preferences.persistCaptureFilter(normalizedValue)

        guard let normalizedValue else {
            snapshot.filterState.recentCaptureFilters = preferences.recentCaptureFilters
            return
        }

        let updatedRecents = ([normalizedValue] + snapshot.filterState.recentCaptureFilters)
            .removingDuplicates()
            .prefix(8)
        let recents = Array(updatedRecents)
        snapshot.filterState.recentCaptureFilters = recents
        preferences.persistRecentCaptureFilters(recents)
    }

    private func persistLastUsedInterface(_ interfaceID: String) {
        // Promote the started interface while preserving a short, unique MRU list.
        let normalizedID = interfaceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedID.isEmpty else {
            return
        }

        snapshot.sessionState.lastUsedInterfaceIDs = interfaceHistoryStore.recordInterfaceUsage(normalizedID)
    }

    private func makeAndStartLiveSession(
        interface: CaptureInterfaceSummary,
        options: CaptureOptions,
        configuration: LiveSessionConfiguration,
        completion: (() -> Void)?
    ) {
        services.core.makeLiveCaptureSession(interfaceID: interface.id, options: options) { [weak self] result in
            DispatchQueue.main.async {
                guard let self else {
                    completion?()
                    return
                }

                switch result {
                case .success(let session):
                    self.liveSession = session
                    self.liveSessionConfiguration = configuration
                    self.observeLiveSessionEvents(session)
                    self.prepareAndStartLiveSession(interface: interface, completion: completion)
                case .failure(let error):
                    let tcpviewerError = self.tcpviewerError(from: error, defaultCode: .liveSessionStartFailed)
                    self.snapshot.sessionState.phase = .failed
                    self.snapshot.sessionState.lastError = tcpviewerError
                    self.snapshot.sessionState.statusMessage = tcpviewerError.message
                    completion?()
                }
            }
        }
    }

    private func prepareAndStartLiveSession(interface: CaptureInterfaceSummary, completion: (() -> Void)?) {
        releaseDocumentContext(resetState: true)
        resetInspectionState()
        snapshot.loadState = .idle

        snapshot.selectedPacketID = nil
        services.packetMetadataEnricher.reset()
        snapshot.packetIngestState.reset(
            source: .live,
            message: "Starting live capture on \(displayName(for: interface))..."
        )
        synchronizeVisiblePackets(message: "Waiting for live packets…")
        snapshot.sessionState.phase = .starting
        snapshot.sessionState.health = .empty
        snapshot.sessionState.capturedPacketCount = 0
        snapshot.sessionState.lastError = nil
        snapshot.sessionState.statusMessage = "Starting live capture on \(displayName(for: interface))..."

        guard let liveSession else {
            snapshot.sessionState.phase = .failed
            snapshot.sessionState.lastError = TCPViewerCoreError(code: .liveSessionStartFailed, message: "TCP Viewer could not create a live capture session.")
            snapshot.sessionState.statusMessage = snapshot.sessionState.lastError?.message ?? "TCP Viewer could not create a live capture session."
            completion?()
            return
        }

        liveSession.start { [weak self] result in
            DispatchQueue.main.async {
                guard let self else {
                    completion?()
                    return
                }

                if case .success = result {
                    self.persistLastUsedInterface(interface.id)
                } else if case .failure(let error) = result {
                    let tcpviewerError = self.tcpviewerError(from: error, defaultCode: .liveSessionStartFailed)
                    self.snapshot.sessionState.phase = .failed
                    self.snapshot.sessionState.lastError = tcpviewerError
                    self.snapshot.sessionState.statusMessage = tcpviewerError.message
                }
                completion?()
            }
        }
    }

    private func observeLiveSessionEvents(_ session: any LiveCaptureSessionProviding) {
        liveEventGeneration += 1
        let generation = liveEventGeneration
        backgroundCoordinator.replaceOperation("live-events")

        session.eventHandler = { [weak self] result in
            DispatchQueue.main.async {
                guard let self, self.liveEventGeneration == generation else {
                    return
                }

                switch result {
                case .success(let event):
                    self.applyPacketIngestEvent(event)
                case .failure(let error):
                    self.handleStreamFailure(error, context: .live)
                }
            }
        }
    }

    private func observeDocumentEvents(_ document: any OfflineCaptureDocumentProviding) {
        documentEventGeneration += 1
        let generation = documentEventGeneration
        backgroundCoordinator.replaceOperation("document-events")

        document.eventHandler = { [weak self] result in
            DispatchQueue.main.async {
                guard let self, self.documentEventGeneration == generation else {
                    return
                }

                switch result {
                case .success(let event):
                    self.applyPacketIngestEvent(event)
                case .failure(let error):
                    self.handleStreamFailure(error, context: .document)
                }
            }
        }
    }

    private func applyPacketIngestEvent(_ event: PacketIngestEvent) {
        switch event {
        case .liveStateChanged(let phase, let message):
            snapshot.sessionState.phase = mappedPhase(phase)
            snapshot.sessionState.statusMessage = message
            if mappedPhase(phase) != .failed {
                snapshot.sessionState.lastError = nil
            }
            if mappedPhase(phase) == .stopped {
                redissectStoppedLiveCaptureForTLSKeyLogIfNeeded()
            }
        case .documentStateChanged(let phase, let message):
            snapshot.documentState.phase = mappedPhase(phase)
            snapshot.documentState.statusMessage = message
            if mappedPhase(phase) != .failed {
                snapshot.documentState.lastError = nil
            }
        case .packetBatch(let packets, let disposition):
            let source = packets.first?.source ?? snapshot.packetIngestState.source
            let isOfflineStreaming = snapshot.documentState.phase == .opening || snapshot.documentState.phase == .reopening

            if source == .offline && !isOfflineStreaming {
                return
            }

            switch disposition {
            case .replace:
                services.packetMetadataEnricher.reset()
                snapshot.packetIngestState.reset(
                    source: source,
                    message: source == .live ? "Waiting for live packets…" : "Loading packets from disk…"
                )
                if let source, !packets.isEmpty {
                    let enrichmentResult = services.packetMetadataEnricher.enrich(packets, source: source)
                    snapshot.packetIngestState.replaceAndApplyMetadataUpdates(
                        with: enrichmentResult.packets,
                        metadataUpdates: enrichmentResult.updates,
                        source: source,
                        message: source == .live
                            ? "Captured \(packets.count) packets."
                            : "Loaded \(packets.count) packets from disk."
                    )
                }
            case .append:
                if let source {
                    let enrichmentResult = services.packetMetadataEnricher.enrich(packets, source: source)
                    snapshot.packetIngestState.appendAndApplyMetadataUpdates(
                        enrichmentResult.packets,
                        metadataUpdates: enrichmentResult.updates,
                        source: source,
                        message: source == .live
                            ? "Captured \(snapshot.packetIngestState.totalPacketCount + packets.count) packets."
                            : "Loaded \(snapshot.packetIngestState.totalPacketCount + packets.count) packets from disk."
                    )
                }
            @unknown default:
                if let source {
                    let enrichmentResult = services.packetMetadataEnricher.enrich(packets, source: source)
                    snapshot.packetIngestState.appendAndApplyMetadataUpdates(
                        enrichmentResult.packets,
                        metadataUpdates: enrichmentResult.updates,
                        source: source
                    )
                }
            }

            if let source {
                switch source {
                case .live:
                    snapshot.sessionState.capturedPacketCount = snapshot.packetIngestState.totalPacketCount
                    synchronizeVisiblePackets(message: "Showing \(snapshot.packetIngestState.totalPacketCount) captured packets.")
                case .offline:
                    snapshot.documentState.packetCount = snapshot.packetIngestState.totalPacketCount
                    synchronizeVisiblePackets(message: "Showing \(snapshot.packetIngestState.totalPacketCount) packets from disk.")
                @unknown default:
                    synchronizeVisiblePackets(message: "Showing \(snapshot.packetIngestState.totalPacketCount) packets.")
                }
            } else {
                synchronizeVisiblePackets(message: "No packets available.")
            }
        case .packetSummaryUpdates(let updates):
            let beforeRevision = snapshot.packetIngestState.packetRevision
            snapshot.packetIngestState.applySummaryUpdates(updates)
            guard snapshot.packetIngestState.packetRevision != beforeRevision else {
                return
            }

            synchronizeVisiblePackets(message: "Updated \(updates.count) packet summaries.")
            if let selectedPacketID = snapshot.selectedPacketID,
               updates.contains(where: { $0.packetID == selectedPacketID }) {
                scheduleInspection(for: selectedPacketID)
            }
        case .loadProgressChanged(let progress):
            guard snapshot.documentState.phase == .opening || snapshot.documentState.phase == .reopening else {
                return
            }
            snapshot.loadState.progress = progress
            snapshot.documentState.isPartialResult = progress.isPartialResult
            snapshot.documentState.packetCount = max(snapshot.documentState.packetCount, progress.loadedPacketCount)
            if progress.phase == .loading || progress.phase == .cancelled {
                snapshot.documentState.statusMessage = progress.message
            }
        case .healthChanged(let health):
            snapshot.sessionState.health = health
        case .documentMetadataChanged(let metadata):
            snapshot.documentState.metadata = metadata
            snapshot.documentState.format = metadata.format
        @unknown default:
            break
        }
    }

    private func handleStreamFailure(_ error: Error, context: StreamContext) {
        let defaultCode: TCPViewerCoreError.Code = context == .live ? .liveSessionControlFailed : .offlineFileOpenFailed
        let tcpviewerError = tcpviewerError(from: error, defaultCode: defaultCode)

        switch context {
        case .live:
            snapshot.sessionState.phase = .failed
            snapshot.sessionState.lastError = tcpviewerError
            snapshot.sessionState.statusMessage = tcpviewerError.message
        case .document:
            if tcpviewerError.code == .operationCancelled {
                snapshot.documentState.phase = .loaded
                snapshot.documentState.isPartialResult = true
                snapshot.documentState.statusMessage = snapshot.loadState.progress.message
                snapshot.documentState.lastError = nil
            } else {
                snapshot.documentState.phase = .failed
                snapshot.documentState.lastError = tcpviewerError
                snapshot.documentState.statusMessage = tcpviewerError.message
            }
        }
    }

    private func handleDocumentLoadFailure(_ error: Error, document: (any OfflineCaptureDocumentProviding)?) {
        let tcpviewerError = tcpviewerError(from: error, defaultCode: .offlineFileOpenFailed)
        if tcpviewerError.code == .operationCancelled {
            if let document {
                refreshDocumentSnapshotFromHandle(
                    document,
                    phase: .loaded,
                    message: tcpviewerError.message
                )
            } else {
                snapshot.documentState.phase = .loaded
                snapshot.documentState.isPartialResult = true
                snapshot.documentState.statusMessage = snapshot.loadState.progress.message
                snapshot.documentState.lastError = nil
            }
        } else {
            snapshot.documentState.phase = .failed
            snapshot.documentState.lastError = tcpviewerError
            snapshot.documentState.statusMessage = tcpviewerError.message
        }
    }

    private func refreshDocumentSnapshotFromHandle(
        _ document: any OfflineCaptureDocumentProviding,
        phase: CaptureDocumentState.Phase,
        message: String
    ) {
        let url = document.currentURL()
        let metadata = document.currentMetadata()
        let packets = document.packetSummaries()
        let progress = document.loadProgress()
        let resolvedMessage = progress.message.isEmpty ? message : progress.message

        snapshot.loadState.progress = progress
        if packets.isEmpty {
            snapshot.packetIngestState.reset(source: .offline, message: resolvedMessage)
        } else if let sessionDocument = document as? TCPViewSessionOfflineDocument {
            currentDocumentSessionState = sessionDocument.state
            currentDocumentSessionImportReport = sessionDocument.importReport
            snapshot.packetIngestState.replaceSession(
                with: packets,
                importedFiles: sessionDocument.importedFiles,
                importedPacketReferenceByID: sessionDocument.importedPacketReferenceByID,
                clientIconFilePathByClientID: sessionDocument.clientIconFilePathByClientID,
                source: .offline,
                message: resolvedMessage
            )
        } else {
            currentDocumentSessionImportReport = nil
            lastSessionImportSucceeded = false
            snapshot.packetIngestState.replace(with: packets, source: .offline, message: resolvedMessage)
        }

        snapshot.documentState.phase = phase
        snapshot.documentState.fileURL = url
        snapshot.documentState.metadata = metadata
        snapshot.documentState.format = metadata.format
        snapshot.documentState.packetCount = packets.count
        snapshot.documentState.isDirty = false
        snapshot.documentState.isPartialResult = progress.isPartialResult
        snapshot.documentState.lastError = nil
        snapshot.documentState.statusMessage = resolvedMessage
        synchronizeVisiblePackets(message: "Showing \(packets.count) packets.")
        if needsTLSRedissect {
            // The TLS key log changed while this capture was loading. Run on the next turn, once the caller
            // has finished its load bookkeeping (a session import is still marked as loading here).
            DispatchQueue.main.async {
                TCPViewerWorkspaceControllerRegistry.shared.redissectPendingForTLSKeyLog()
            }
        }
    }

    private func uniqueSupportedCaptureURLs(_ fileURLs: [URL]) -> [URL] {
        var seenPaths = Set<String>()
        return fileURLs.compactMap { url in
            let standardizedURL = TCPViewerCaptureFileImportPolicy.standardizedFileURL(url)
            guard TCPViewerCaptureFileImportPolicy.isSupportedCaptureFileURL(standardizedURL),
                  seenPaths.insert(standardizedURL.path).inserted else {
                return nil
            }

            return standardizedURL
        }
    }

    private func urlsToImport(_ urls: [URL], replacingCurrent: Bool) -> [URL] {
        guard !replacingCurrent else {
            return urls
        }

        let importedPaths = Set(snapshot.packetIngestState.importedFiles.map { $0.url.path })
        return urls.filter { !importedPaths.contains($0.path) }
    }

    private func importDocumentsSequentially(
        _ urls: [URL],
        index: Int,
        importedURLs: [URL],
        skippedDuplicateCount: Int,
        failureCount: Int = 0,
        firstError: TCPViewerCoreError? = nil,
        completion: @escaping (TCPViewerCaptureImportResult) -> Void
    ) {
        guard index < urls.count else {
            finishDocumentImports(
                importedCount: importedURLs.count,
                skippedDuplicateCount: skippedDuplicateCount,
                failureCount: failureCount,
                firstError: firstError
            )
            completion(TCPViewerCaptureImportResult(importedURLs: importedURLs, error: firstError))
            return
        }

        let generation = captureImportGeneration
        let url = urls[index]
        snapshot.documentState.statusMessage = "Opening \(url.lastPathComponent)..."
        snapshot.loadState.progress = PacketLoadProgress(
            phase: .loading,
            loadedPacketCount: snapshot.packetIngestState.totalPacketCount,
            isPartialResult: snapshot.documentState.isPartialResult,
            message: snapshot.documentState.statusMessage
        )

        services.core.openOfflineCaptureDocument(at: url) { [weak self] result in
            DispatchQueue.main.async {
                guard let self else {
                    completion(TCPViewerCaptureImportResult(
                        importedURLs: importedURLs,
                        error: firstError ?? TCPViewerCoreError(
                            code: .offlineFileOpenFailed,
                            message: "TCP Viewer closed before the capture import completed."
                        )
                    ))
                    return
                }

                guard self.captureImportGeneration == generation else {
                    if case .success(let document) = result { document.cancelLoading(completion: nil) }
                    completion(.init(importedURLs: importedURLs, error: TCPViewerCoreError(code: .operationCancelled, message: "Capture import was cancelled.")))
                    return
                }
                switch result {
                case .success(let document):
                    self.pendingCaptureImportDocument = document
                    document.open { [weak self] openResult in
                        DispatchQueue.main.async {
                            guard let self else {
                                completion(TCPViewerCaptureImportResult(
                                    importedURLs: importedURLs,
                                    error: firstError ?? TCPViewerCoreError(
                                        code: .offlineFileOpenFailed,
                                        message: "TCP Viewer closed before the capture import completed."
                                    )
                                ))
                                return
                            }

                            guard self.captureImportGeneration == generation else {
                                document.cancelLoading(completion: nil)
                                completion(.init(importedURLs: importedURLs, error: TCPViewerCoreError(code: .operationCancelled, message: "Capture import was cancelled.")))
                                return
                            }
                            self.pendingCaptureImportDocument = nil
                            switch openResult {
                            case .success(let packets):
                                self.appendImportedDocument(document, packets: packets)
                                self.importDocumentsSequentially(
                                    urls,
                                    index: index + 1,
                                    importedURLs: importedURLs + [url],
                                    skippedDuplicateCount: skippedDuplicateCount,
                                    failureCount: failureCount,
                                    firstError: firstError,
                                    completion: completion
                                )
                            case .failure(let error):
                                let tcpviewerError = self.tcpviewerError(from: error, defaultCode: .offlineFileOpenFailed)
                                self.importDocumentsSequentially(
                                    urls,
                                    index: index + 1,
                                    importedURLs: importedURLs,
                                    skippedDuplicateCount: skippedDuplicateCount,
                                    failureCount: failureCount + 1,
                                    firstError: firstError ?? tcpviewerError,
                                    completion: completion
                                )
                            }
                        }
                    }
                case .failure(let error):
                    let tcpviewerError = self.tcpviewerError(from: error, defaultCode: .offlineFileOpenFailed)
                    self.importDocumentsSequentially(
                        urls,
                        index: index + 1,
                        importedURLs: importedURLs,
                        skippedDuplicateCount: skippedDuplicateCount,
                        failureCount: failureCount + 1,
                        firstError: firstError ?? tcpviewerError,
                        completion: completion
                    )
                }
            }
        }
    }

    private func appendImportedDocument(_ document: any OfflineCaptureDocumentProviding, packets: [PacketSummary]) {
        let url = TCPViewerCaptureFileImportPolicy.standardizedFileURL(document.currentURL())
        let fileID = ImportedCaptureFileID(rawValue: url.path)
        let originalPacketIDs = packets.map(\.id)
        let nextPacketID = (snapshot.packetIngestState.packets.map(\.id).max() ?? 0) + 1
        let remappedPackets = packets.enumerated().map { offset, packet in
            packet.tcpviewerRemapping(identifier: nextPacketID + UInt64(offset), source: .offline)
        }
        let importedFile = ImportedCaptureFile(
            id: fileID,
            url: url,
            displayName: url.lastPathComponent,
            packetIDs: remappedPackets.map(\.id)
        )

        services.packetMetadataEnricher.reset()
        let enrichmentResult = services.packetMetadataEnricher.enrich(remappedPackets, source: .offline)
        importedDocumentsByFileID[fileID] = document
        document.eventHandler = nil
        snapshot.packetIngestState.appendImportedFile(
            importedFile,
            packets: enrichmentResult.packets,
            originalPacketIDs: originalPacketIDs,
            metadataUpdates: enrichmentResult.updates,
            message: "Imported \(url.lastPathComponent)."
        )

        if importedDocumentsByFileID.count == 1 {
            self.document = document
        } else {
            self.document = nil
        }

        let progress = document.loadProgress()
        snapshot.documentState.isPartialResult = snapshot.documentState.isPartialResult || progress.isPartialResult
    }

    private func finishDocumentImports(
        importedCount: Int,
        skippedDuplicateCount: Int,
        failureCount: Int = 0,
        firstError: TCPViewerCoreError? = nil
    ) {
        let importedFiles = snapshot.packetIngestState.importedFiles
        let packetCount = snapshot.packetIngestState.totalPacketCount
        let hasImportedFiles = !importedFiles.isEmpty

        snapshot.documentState.packetCount = packetCount
        snapshot.documentState.fileURL = importedFiles.count == 1 ? importedFiles[0].url : nil
        if let onlyFile = importedFiles.first, importedFiles.count == 1, let document = importedDocumentsByFileID[onlyFile.id] {
            let metadata = document.currentMetadata()
            snapshot.documentState.metadata = metadata
            snapshot.documentState.format = metadata.format
        } else {
            snapshot.documentState.metadata = nil
            snapshot.documentState.format = nil
        }

        if hasImportedFiles {
            snapshot.documentState.phase = .loaded
            snapshot.documentState.lastError = nil
        } else if let firstError {
            snapshot.documentState.phase = .failed
            snapshot.documentState.lastError = firstError
        } else {
            snapshot.documentState.phase = .loaded
            snapshot.documentState.lastError = nil
        }

        let message = importCompletionMessage(
            importedCount: importedCount,
            skippedDuplicateCount: skippedDuplicateCount,
            failureCount: failureCount,
            packetCount: packetCount,
            fallbackError: firstError
        )
        snapshot.documentState.statusMessage = message
        snapshot.loadState.progress = PacketLoadProgress(
            phase: hasImportedFiles || firstError == nil ? .completed : .failed,
            loadedPacketCount: packetCount,
            isPartialResult: snapshot.documentState.isPartialResult || failureCount > 0,
            message: message
        )
        synchronizeVisiblePackets(message: packetCount == 0 ? message : "Showing \(packetCount) imported packets.")
        if needsTLSRedissect {
            // The TLS key log changed while these files were importing.
            DispatchQueue.main.async {
                TCPViewerWorkspaceControllerRegistry.shared.redissectPendingForTLSKeyLog()
            }
        }
    }

    private func importCompletionMessage(
        importedCount: Int,
        skippedDuplicateCount: Int,
        failureCount: Int,
        packetCount: Int,
        fallbackError: TCPViewerCoreError?
    ) -> String {
        if importedCount == 0, failureCount == 0, skippedDuplicateCount > 0 {
            return "All selected capture files are already imported."
        }

        if importedCount == 0, let fallbackError {
            return fallbackError.message
        }

        var parts = ["Imported \(importedCount) file\(importedCount == 1 ? "" : "s") with \(packetCount) packet\(packetCount == 1 ? "" : "s")."]
        if skippedDuplicateCount > 0 {
            parts.append("Skipped \(skippedDuplicateCount) duplicate file\(skippedDuplicateCount == 1 ? "" : "s").")
        }
        if failureCount > 0 {
            parts.append("Failed to import \(failureCount) file\(failureCount == 1 ? "" : "s").")
        }
        return parts.joined(separator: " ")
    }

    private func stopLiveCaptureIfNeeded(completion: @escaping TCPViewerVoidCompletion) {
        stopRetainedLiveSessionIfNeeded { [weak self] result in
            DispatchQueue.main.async {
                guard let self else {
                    completion(result)
                    return
                }

                if case .success = result {
                    self.releaseLiveSession()
                    self.snapshot.sessionState.phase = self.snapshot.accessState.isCaptureReady ? .ready : .idle
                    self.snapshot.sessionState.health = .empty
                    self.snapshot.loadState = .idle
                }
                completion(result)
            }
        }
    }

    private func resetLiveSession(completion: @escaping TCPViewerVoidCompletion) {
        stopRetainedLiveSessionIfNeeded { [weak self] result in
            DispatchQueue.main.async {
                guard let self else {
                    completion(result)
                    return
                }

                if case .success = result {
                    self.releaseLiveSession()
                }
                completion(result)
            }
        }
    }

    private func stopRetainedLiveSessionIfNeeded(completion: @escaping TCPViewerVoidCompletion) {
        guard let liveSession, snapshot.sessionState.phase != .stopped else {
            completion(.success(()))
            return
        }

        liveSession.stop { [weak self] result in
            switch result {
            case .success:
                completion(.success(()))
            case .failure(let error):
                let tcpviewerError = self?.tcpviewerError(from: error, defaultCode: .liveSessionControlFailed) ?? TCPViewerCoreError(code: .liveSessionControlFailed, message: error.localizedDescription)
                completion(.failure(tcpviewerError))
            }
        }
    }

    private func releaseLiveSession() {
        liveEventGeneration += 1
        liveSession?.eventHandler = nil
        inspectionGeneration += 1
        liveSession = nil
        liveSessionConfiguration = nil

        backgroundCoordinator.endOperation("live-events")
    }

    private func cancelControllerTasks() {
        captureImportGeneration += 1
        pendingCaptureImportDocument?.cancelLoading(completion: nil)
        pendingCaptureImportDocument = nil
        let pendingImportDocument = pendingSessionImportDocument
        liveEventGeneration += 1
        documentEventGeneration += 1
        sessionImportGeneration += 1
        inspectionGeneration += 1
        filterValidationGeneration += 1
        liveSession?.eventHandler = nil
        document?.eventHandler = nil
        pendingSessionImportDocument?.eventHandler = nil
        pendingSessionImportDocument = nil
        pendingSessionImportCompletion = nil
        lastSessionImportSucceeded = false
        pendingImportDocument?.cancelLoading(completion: nil)
    }

    private func cancelBackgroundWorkForTermination(completion: @escaping () -> Void) {
        cancelControllerTasks()
        let currentDocument = document
        let importedDocuments = importedDocumentsExcluding(currentDocument)
        document = nil
        pendingSessionImportDocument = nil
        snapshot.sessionImportState = .idle
        currentDocumentSessionImportReport = nil
        lastSessionImportSucceeded = false
        importedDocumentsByFileID.removeAll(keepingCapacity: false)
        backgroundCoordinator.cancelAll()
        currentDocument?.cancelLoading(completion: nil)
        for importedDocument in importedDocuments {
            importedDocument.cancelLoading(completion: nil)
        }
        completion()
    }

    private func releaseDocumentContext(resetState: Bool = false) {
        let currentDocument = document
        let importedDocuments = importedDocumentsExcluding(currentDocument)
        documentEventGeneration += 1
        document?.eventHandler = nil
        inspectionGeneration += 1
        document = nil
        currentDocumentSessionState = nil
        currentDocumentSessionImportReport = nil
        lastSessionImportSucceeded = false
        importedDocumentsByFileID.removeAll(keepingCapacity: false)
        backgroundCoordinator.endOperation("document-events")
        currentDocument?.cancelLoading(completion: nil)
        for importedDocument in importedDocuments {
            importedDocument.eventHandler = nil
            importedDocument.cancelLoading(completion: nil)
        }

        if resetState {
            snapshot.documentState = .idle
            snapshot.loadState = .idle
        }
    }

    private func importedDocumentsExcluding(_ excludedDocument: (any OfflineCaptureDocumentProviding)?) -> [any OfflineCaptureDocumentProviding] {
        importedDocumentsByFileID.values.filter { document in
            guard let excludedDocument else {
                return true
            }
            return (document as AnyObject) !== (excludedDocument as AnyObject)
        }
    }

    private func synchronizeVisiblePackets(message: String) {
        let mutation = snapshot.packetIngestState.lastMutation
        var shouldValidateSelection = true

        let appendRange: Range<Int>?
        switch mutation {
        case .append(let range):
            appendRange = range
        case .appendWithMetadataUpdates(let range, _):
            appendRange = range
        default:
            appendRange = nil
        }

        if let range = appendRange,
           snapshot.navigationState.visiblePacketIDs.count == range.lowerBound,
           range.upperBound <= snapshot.packetIngestState.packets.count {
            snapshot.navigationState.visiblePacketIDs.append(
                contentsOf: snapshot.packetIngestState.packets[range].map(\.id)
            )
            shouldValidateSelection = false
        } else {
            snapshot.navigationState.visiblePacketIDs = snapshot.packetIngestState.packets.map(\.id)
        }
        snapshot.navigationState.statusMessage = message

        if shouldValidateSelection,
           let selectedPacketID = snapshot.selectedPacketID,
           !snapshot.navigationState.visiblePacketIDs.contains(selectedPacketID) {
            resetInspectionState()
        }
    }

    private func resetInspectionState() {
        inspectionGeneration += 1
        snapshot.inspectionState = .empty
    }

    private func selectedVisiblePacketIndex() -> Int? {
        guard let selectedPacketID = snapshot.selectedPacketID else {
            return nil
        }

        return snapshot.navigationState.visiblePacketIDs.firstIndex(of: selectedPacketID)
    }

    private func scheduleInspection(for identifier: PacketSummary.ID?) {
        inspectionGeneration += 1
        let generation = inspectionGeneration
        var packetForInspection: PacketSummary?

        batchSnapshotUpdates {
            snapshot.navigationState.jumpErrorMessage = nil
            guard let identifier,
                  let packet = snapshot.packetIngestState.packet(withID: identifier),
                  snapshot.navigationState.visiblePacketIDs.contains(identifier) else {
                snapshot.inspectionState = .empty
                return
            }

            packetForInspection = packet
            snapshot.inspectionState = PacketInspectionState(
                selectedPacketID: identifier,
                inspection: nil,
                selectedDetailNodeID: nil,
                highlightedByteRange: nil,
                isLoading: true,
                statusMessage: "Inspecting packet \(identifier)..."
            )
        }

        guard let packet = packetForInspection,
              let identifier = snapshot.selectedPacketID else {
            return
        }

        let completion: TCPViewerCompletion<PacketInspection> = { [weak self] result in
            DispatchQueue.main.async {
                guard let self,
                      self.inspectionGeneration == generation,
                      self.snapshot.selectedPacketID == identifier else {
                    return
                }

                switch result {
                case .success(let inspection):
                    self.batchSnapshotUpdates {
                        self.snapshot.inspectionState.selectedPacketID = identifier
                        self.snapshot.inspectionState.inspection = inspection
                        self.snapshot.inspectionState.isLoading = false
                        self.snapshot.inspectionState.statusMessage = "Inspecting packet \(inspection.packetNumber)."
                    }
                case .failure(let error):
                    let tcpviewerError = self.tcpviewerError(from: error, defaultCode: .offlineFileOpenFailed)
                    self.batchSnapshotUpdates {
                        self.snapshot.inspectionState.inspection = nil
                        self.snapshot.inspectionState.isLoading = false
                        self.snapshot.inspectionState.statusMessage = tcpviewerError.message
                    }
                }
            }
        }

        inspectPacket(packet, identifier: identifier, completion: completion)
    }

    // Inspect a packet without mutating selection so table custom-column lookups can reuse decode data.
    private func inspectPacket(
        _ packet: PacketSummary,
        identifier: PacketSummary.ID,
        completion: @escaping TCPViewerCompletion<PacketInspection>
    ) {
        switch packet.source {
        case .live:
            guard let liveSession else {
                completion(.failure(TCPViewerCoreError(
                    code: .offlineFileOpenFailed,
                    message: "Live packet \(identifier) is no longer available for inspection."
                )))
                return
            }

            liveSession.inspectPacket(id: identifier, completion: completion)
        case .offline:
            if let reference = snapshot.packetIngestState.importedPacketReference(for: identifier),
               let importedDocument = importedDocumentsByFileID[reference.fileID] {
                importedDocument.inspectPacket(id: reference.originalPacketID) { result in
                    completion(result.map { $0.tcpviewerRemapping(packetID: identifier) })
                }
            } else {
                guard let document else {
                    completion(.failure(TCPViewerCoreError(
                        code: .offlineFileOpenFailed,
                        message: "Packet \(identifier) is no longer available for inspection."
                    )))
                    return
                }

                document.inspectPacket(id: identifier, completion: completion)
            }
        @unknown default:
            completion(.failure(TCPViewerCoreError(
                code: .offlineFileOpenFailed,
                message: "Packet \(identifier) cannot be inspected."
            )))
        }
    }

    // Route follow requests to the packet's backing source and preserve workspace packet IDs.
    private func followStream(
        _ packet: PacketSummary,
        identifier: PacketSummary.ID,
        streamProtocol: FollowStreamProtocol?,
        limits: FollowStreamLimits,
        progress: FollowStreamProgressHandler?,
        shouldCancel: FollowStreamCancellationCheck?,
        completion: @escaping TCPViewerCompletion<FollowStream>
    ) {
        switch packet.source {
        case .live:
            guard let liveSession else {
                completion(.failure(TCPViewerCoreError(
                    code: .offlineFileOpenFailed,
                    message: "Live packet \(identifier) is no longer available."
                )))
                return
            }
            liveSession.followStream(
                containing: identifier,
                streamProtocol: streamProtocol,
                limits: limits,
                progress: progress,
                shouldCancel: shouldCancel,
                completion: completion
            )
        case .offline:
            if let reference = snapshot.packetIngestState.importedPacketReference(for: identifier),
               let importedDocument = importedDocumentsByFileID[reference.fileID] {
                let importedReferences = snapshot.packetIngestState.importedPacketReferenceByID
                importedDocument.followStream(
                    containing: reference.originalPacketID,
                    streamProtocol: streamProtocol,
                    limits: limits,
                    progress: progress,
                    shouldCancel: shouldCancel
                ) { result in
                    completion(result.map { stream in
                        let relevantOriginalIDs = Set(stream.records.map(\.packetID) + [stream.capturedThroughPacketID])
                        let workspaceIDByOriginalID = Dictionary(
                            uniqueKeysWithValues: importedReferences.compactMap { workspaceID, candidate in
                                candidate.fileID == reference.fileID && relevantOriginalIDs.contains(candidate.originalPacketID)
                                    ? (candidate.originalPacketID, workspaceID)
                                    : nil
                            }
                        )
                        return stream.tcpviewerRemapping(
                            packetIDByOriginalID: workspaceIDByOriginalID,
                            fallbackPacketID: identifier
                        )
                    })
                }
            } else {
                guard let document else {
                    completion(.failure(TCPViewerCoreError(
                        code: .offlineFileOpenFailed,
                        message: "Packet \(identifier) is no longer available."
                    )))
                    return
                }
                document.followStream(
                    containing: identifier,
                    streamProtocol: streamProtocol,
                    limits: limits,
                    progress: progress,
                    shouldCancel: shouldCancel,
                    completion: completion
                )
            }
        @unknown default:
            completion(.failure(TCPViewerCoreError(
                code: .unavailableFeature,
                message: "Packet \(identifier) cannot be followed."
            )))
        }
    }

    private func detailNode(with identifier: String?) -> PacketDetailNode? {
        guard let identifier,
              let inspection = snapshot.inspectionState.inspection else {
            return nil
        }

        return detailNode(in: inspection.detailNodes, matching: identifier)
    }

    private func detailNode(in nodes: [PacketDetailNode], matching identifier: String) -> PacketDetailNode? {
        for node in nodes {
            if node.id == identifier {
                return node
            }

            if let match = detailNode(in: node.children, matching: identifier) {
                return match
            }
        }

        return nil
    }

    private func mappedPhase(_ phase: LiveCaptureSessionPhase) -> CaptureSessionState.Phase {
        switch phase {
        case .ready:
            .ready
        case .starting:
            .starting
        case .running:
            .running
        case .paused:
            .paused
        case .stopping:
            .stopping
        case .stopped:
            .stopped
        case .failed:
            .failed
        @unknown default:
            .failed
        }
    }

    private func mappedPhase(_ phase: OfflineCaptureDocumentPhase) -> CaptureDocumentState.Phase {
        switch phase {
        case .opening:
            .opening
        case .loaded:
            .loaded
        case .saving:
            .saving
        case .saved:
            .saved
        case .reopening:
            .reopening
        case .failed:
            .failed
        @unknown default:
            .failed
        }
    }

    private func tcpviewerError(from error: Error, defaultCode: TCPViewerCoreError.Code) -> TCPViewerCoreError {
        if let tcpviewerError = error as? TCPViewerCoreError {
            return tcpviewerError
        }

        return TCPViewerCoreError(code: defaultCode, message: error.localizedDescription)
    }

    private func applyNetworkHelperBlocker(_ helperSnapshot: TCPViewerNetworkHelperToolSnapshot) {
        snapshot.accessState = .blocked(captureAccessBlocker(for: helperSnapshot.status))
        snapshot.sessionState.interfaceInventory = []
        snapshot.sessionState.selectedInterfaceID = nil
        snapshot.sessionState.activeInterfaceID = nil
        snapshot.sessionState.phase = .idle
        snapshot.sessionState.lastError = TCPViewerCoreError(
            code: .capturePermissionDenied,
            message: helperSnapshot.message
        )
        snapshot.sessionState.statusMessage = helperSnapshot.message
    }

    private func captureAccessBlocker(for status: TCPViewerNetworkHelperToolStatus) -> CaptureAccessBlocker {
        switch status {
        case .notInstalled, .waitingForApproval, .installing:
            .helperMissing
        case .installedNeedsRelaunch:
            .helperNeedsRelaunch
        case .broken:
            .helperBroken
        case .unsupported:
            .accessDenied
        case .ready:
            .upgradeRevalidation
        }
    }

    private func displayName(for interface: CaptureInterfaceSummary) -> String {
        interface.friendlyName ?? interface.displayName
    }
}

extension FollowStream {
    func tcpviewerRemapping(
        packetIDByOriginalID: [PacketSummary.ID: PacketSummary.ID],
        fallbackPacketID: PacketSummary.ID
    ) -> FollowStream {
        FollowStream(
            streamProtocol: streamProtocol,
            client: client,
            server: server,
            records: records.map { record in
                FollowStreamRecord(
                    direction: record.direction,
                    packetID: packetIDByOriginalID[record.packetID] ?? fallbackPacketID,
                    timestamp: record.timestamp,
                    sequenceNumber: record.sequenceNumber,
                    data: record.data
                )
            },
            clientByteCount: clientByteCount,
            serverByteCount: serverByteCount,
            capturedThroughPacketID: packetIDByOriginalID[capturedThroughPacketID] ?? fallbackPacketID,
            capturedAt: capturedAt,
            isTruncated: isTruncated
        )
    }
}

private struct LiveSessionConfiguration: Equatable {
    let interfaceID: String
    let options: CaptureOptions
}

private enum StreamContext {
    case live
    case document
}

private extension Array where Element: Hashable {
    func removingDuplicates() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
