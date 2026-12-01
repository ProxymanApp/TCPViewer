//
//  NetworkInspectorViewModel.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 23/4/26.
//

import AppKit
import Foundation
import PcapPlusPlusCore
import UniformTypeIdentifiers

enum NetworkInspectorLayoutMetrics {
    static let minimumSidebarThickness: CGFloat = 220
    static let defaultSidebarThickness: CGFloat = 280
    static let minimumInspectorThickness: CGFloat = 100
    static let defaultInspectorThickness: CGFloat = 360
}

private struct NetworkInspectorPreferences {
    private enum Key {
        static let displayFilterText = "TCPViewer.displayFilterText"
        static let inspectorBottomThickness = "TCPViewer.inspectorBottomThickness"
        static let inspectorPlacement = "TCPViewer.inspectorPlacement"
        static let inspectorTrailingThickness = "TCPViewer.inspectorTrailingThickness"
        static let inspectorVisible = "TCPViewer.inspectorVisible"
        static let sidebarLeadingThickness = "TCPViewer.sidebarLeadingThickness"
        static let sidebarVisible = "TCPViewer.sidebarVisible"
        static let structuredFilterVisible = "TCPViewer.structuredFilterVisible"
        static let filterMode = "TCPViewer.filterMode"
        static let wiresharkFilterDraft = "TCPViewer.wiresharkFilterDraft"
    }

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var displayFilterText: String {
        defaults.string(forKey: Key.displayFilterText) ?? ""
    }

    var inspectorPlacement: NetworkInspectorPlacement {
        guard let rawValue = defaults.string(forKey: Key.inspectorPlacement) else {
            return .bottom
        }

        return NetworkInspectorPlacement(rawValue: rawValue) ?? .bottom
    }

    var isInspectorVisible: Bool {
        guard defaults.object(forKey: Key.inspectorVisible) != nil else {
            return true
        }

        return defaults.bool(forKey: Key.inspectorVisible)
    }

    var isSidebarVisible: Bool {
        guard defaults.object(forKey: Key.sidebarVisible) != nil else {
            return true
        }

        return defaults.bool(forKey: Key.sidebarVisible)
    }

    var isStructuredFilterVisible: Bool {
        guard defaults.object(forKey: Key.structuredFilterVisible) != nil else {
            return false
        }

        return defaults.bool(forKey: Key.structuredFilterVisible)
    }

    var filterMode: PacketFilterMode {
        guard let value = defaults.string(forKey: Key.filterMode) else {
            return .builder
        }
        return PacketFilterMode(rawValue: value) ?? .builder
    }

    var wiresharkFilterDraft: String {
        defaults.string(forKey: Key.wiresharkFilterDraft) ?? ""
    }

    func inspectorThickness(for placement: NetworkInspectorPlacement) -> CGFloat? {
        let key = inspectorThicknessKey(for: placement)
        guard defaults.object(forKey: key) != nil else {
            return nil
        }

        return CGFloat(defaults.double(forKey: key))
    }

    var sidebarThickness: CGFloat? {
        guard defaults.object(forKey: Key.sidebarLeadingThickness) != nil else {
            return nil
        }

        return CGFloat(defaults.double(forKey: Key.sidebarLeadingThickness))
    }

    func persistDisplayFilter(_ text: String) {
        defaults.set(text, forKey: Key.displayFilterText)
    }

    func persistInspectorPlacement(_ placement: NetworkInspectorPlacement) {
        defaults.set(placement.rawValue, forKey: Key.inspectorPlacement)
    }

    func persistInspectorVisible(_ isVisible: Bool) {
        defaults.set(isVisible, forKey: Key.inspectorVisible)
    }

    func persistInspectorThickness(_ thickness: CGFloat, placement: NetworkInspectorPlacement) {
        defaults.set(Double(thickness), forKey: inspectorThicknessKey(for: placement))
    }

    func persistSidebarThickness(_ thickness: CGFloat) {
        defaults.set(Double(thickness), forKey: Key.sidebarLeadingThickness)
    }

    func persistSidebarVisible(_ isVisible: Bool) {
        defaults.set(isVisible, forKey: Key.sidebarVisible)
    }

    func persistStructuredFilterVisible(_ isVisible: Bool) {
        defaults.set(isVisible, forKey: Key.structuredFilterVisible)
    }

    func persistFilterMode(_ mode: PacketFilterMode) {
        defaults.set(mode.rawValue, forKey: Key.filterMode)
    }

    func persistWiresharkFilterDraft(_ expression: String) {
        defaults.set(expression, forKey: Key.wiresharkFilterDraft)
    }

    private func inspectorThicknessKey(for placement: NetworkInspectorPlacement) -> String {
        switch placement {
        case .trailing:
            return Key.inspectorTrailingThickness
        case .bottom:
            return Key.inspectorBottomThickness
        }
    }
}

private extension PacketSummary {
    func backsSavedPacket(_ savedPacket: PacketSummary) -> Bool {
        packetNumber == savedPacket.packetNumber &&
            source == savedPacket.source &&
            transportHint == savedPacket.transportHint &&
            endpoints == savedPacket.endpoints &&
            originalLength == savedPacket.originalLength &&
            capturedLength == savedPacket.capturedLength
    }
}

enum NetworkInspectorDebugLog {
    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    static func timestamp() -> String {
        timestampFormatter.string(from: Date())
    }
}

private final class PacketTableFilterCancellationToken: @unchecked Sendable {
    @Protected private var cancelled = false

    func cancel() {
        cancelled = true
    }

    func isCancelled() -> Bool {
        cancelled
    }
}

private struct PacketTableFilterSignature: Equatable, Sendable {
    let displayFilterText: String
    let quickFilterSelection: PacketQuickFilterSelection
    let structuredFilterGroup: PacketStructuredFilterGroup
    let endpointStatisticsFilter: EndpointStatisticsRow.ID?
    let sourceListSelection: PacketSourceListSelection
    let pinnedItems: [PacketPin]
    let savedRecords: [SavedPacketRecord]
    let wiresharkFilterMembership: PacketWiresharkFilterMembership?
}

private struct PacketTableBuildInput: Sendable {
    let ingestState: PacketIngestState
    let signature: PacketTableFilterSignature

    var sourcePacketCount: Int {
        switch signature.sourceListSelection {
        case .saved:
            return signature.savedRecords.count
        default:
            return ingestState.packets.count
        }
    }
}

private struct PacketTableBuildOutput: Sendable {
    let displayFilter: PacketDisplayFilter
    let store: PacketTableRowStore
    let malformedPacketCount: Int
    let rowTimingState: PacketTableRowTimingState
}

private enum PacketTableContentResolution {
    case ready(PacketTableContent)
    case deferred(PacketTableContent, PacketTableBuildInput)
}

private enum WiresharkFilterApplication {
    case activeEditor
    case inspector(nativeFallback: PacketStructuredFilter?, generation: UInt64)
}

private enum PacketTableContentBuilder {
    static func rebuildContent(
        input: PacketTableBuildInput,
        shouldCancel: (() -> Bool)? = nil
    ) -> PacketTableBuildOutput? {
        let displayFilter = PacketDisplayFilter(input.signature.displayFilterText)
        let quickFilterService = PacketQuickFilterService(selection: input.signature.quickFilterSelection)
        let structuredFilterService = PacketStructuredFilterService()
        let structuredFilterContext = structuredFilterService.evaluationContext(for: input.signature.structuredFilterGroup)
        let store = PacketTableRowStore()
        let sourcePackets = packets(from: input)

        store.rows.reserveCapacity(sourcePackets.count)
        store.rowIDs.reserveCapacity(sourcePackets.count)
        store.visiblePacketRowIndexByID.reserveCapacity(sourcePackets.count)

        var malformedPacketCount = 0
        var rowTimingState = PacketTableRowTimingState()

        for (index, packet) in sourcePackets.enumerated() {
            if index.isMultiple(of: 512), shouldCancel?() == true {
                return nil
            }

            if NetworkInspectorFormatters.severity(for: packet) == .malformed {
                malformedPacketCount += 1
            }

            guard matches(packet, selection: input.signature.sourceListSelection, pinnedItems: input.signature.pinnedItems, ingestState: input.ingestState),
                  displayFilter.isEmpty || displayFilter.matches(packet),
                  quickFilterService.matches(packet, selection: input.signature.quickFilterSelection),
                  structuredFilterService.matches(packet, context: structuredFilterContext),
                  input.signature.endpointStatisticsFilter?.matches(packet) != false,
                  input.signature.wiresharkFilterMembership?.matches(packet, in: input.ingestState) != false else {
                continue
            }

            let rowIndex = store.rows.count
            store.rows.append(rowTimingState.row(
                for: packet,
                clientIconFilePath: clientIconFilePath(for: packet, in: input.ingestState)
            ))
            store.rowIDs.append(packet.id)
            store.visiblePacketRowIndexByID[packet.id] = rowIndex
        }

        return PacketTableBuildOutput(
            displayFilter: displayFilter,
            store: store,
            malformedPacketCount: malformedPacketCount,
            rowTimingState: rowTimingState
        )
    }

    private static func clientIconFilePath(for packet: PacketSummary, in ingestState: PacketIngestState) -> String? {
        ingestState.tcpviewSessionClientIconFilePath(for: packet.client)
    }

    private static func packets(from input: PacketTableBuildInput) -> [PacketSummary] {
        switch input.signature.sourceListSelection {
        case .saved:
            return input.signature.savedRecords.map(\.packet)
        case .pinned, .pinnedItem, .pinnedItemDomain, .pinnedItemIPAddress:
            return input.ingestState.packets.filter {
                matches($0, selection: input.signature.sourceListSelection, pinnedItems: input.signature.pinnedItems, ingestState: input.ingestState)
            }
        default:
            return input.ingestState.packets
        }
    }

    static func matches(
        _ packet: PacketSummary,
        selection: PacketSourceListSelection,
        pinnedItems: [PacketPin],
        ingestState: PacketIngestState
    ) -> Bool {
        PacketSourceListPacketMatcher.matches(packet, selection: selection, pinnedItems: pinnedItems, ingestState: ingestState)
    }
}

private extension PacketIngestMutation {
    func isAppendOnly(after packetCount: Int) -> Bool {
        switch self {
        case .append(let range):
            return range.lowerBound >= packetCount
        case .appendWithMetadataUpdates(let range, _):
            return range.lowerBound >= packetCount
        default:
            return false
        }
    }
}

private struct PacketTableFilterJob {
    let generation: Int
    let input: PacketTableBuildInput
    let cancellationToken: PacketTableFilterCancellationToken
}

private struct PacketTableContentCache {
    private var packetRevision: UInt64?
    private var packetLineageRevision: UInt64?
    private var sourcePacketCount = 0
    private var displayFilterText: String?
    private var quickFilterSelection: PacketQuickFilterSelection?
    private var structuredFilterGroup: PacketStructuredFilterGroup?
    private var endpointStatisticsFilter: EndpointStatisticsRow.ID?
    private var sourceListSelection: PacketSourceListSelection?
    private var pinnedItems: [PacketPin] = []
    private var savedRecords: [SavedPacketRecord] = []
    private var wiresharkFilterMembership: PacketWiresharkFilterMembership?
    private var generation: UInt64 = 0
    private var cachedContent = PacketTableContent.empty
    private var cachedRowTimingState = PacketTableRowTimingState()
    private var requiresReloadForAsyncBaseline = false

    mutating func reset() {
        packetRevision = nil
        packetLineageRevision = nil
        sourcePacketCount = 0
        displayFilterText = nil
        quickFilterSelection = nil
        structuredFilterGroup = nil
        endpointStatisticsFilter = nil
        sourceListSelection = nil
        pinnedItems = []
        savedRecords = []
        wiresharkFilterMembership = nil
        generation &+= 1
        cachedContent = .empty
        cachedRowTimingState = PacketTableRowTimingState()
        requiresReloadForAsyncBaseline = false
    }

    #if DEBUG
    var debugMemorySnapshot: PacketTableContentCacheDebugSnapshot {
        PacketTableContentCacheDebugSnapshot(
            rowCount: cachedContent.rows.count,
            visiblePacketIndexCount: cachedContent.visiblePacketRowIndexByID.count
        )
    }
    #endif

    mutating func content(
        for ingestState: PacketIngestState,
        displayFilterText: String,
        quickFilterSelection: PacketQuickFilterSelection,
        quickFilterService: PacketQuickFilterService,
        structuredFilterGroup: PacketStructuredFilterGroup,
        structuredFilterService: PacketStructuredFilterService,
        endpointStatisticsFilter: EndpointStatisticsRow.ID?,
        sourceListSelection: PacketSourceListSelection,
        pinnedItems: [PacketPin],
        savedRecords: [SavedPacketRecord],
        wiresharkFilterMembership: PacketWiresharkFilterMembership?,
        allowsAsyncRebuild: Bool,
        asyncRebuildThreshold: Int
    ) -> PacketTableContentResolution {
        guard shouldRebuildContent(
            ingestState: ingestState,
            displayFilterText: displayFilterText,
            quickFilterSelection: quickFilterSelection,
            structuredFilterGroup: structuredFilterGroup,
            endpointStatisticsFilter: endpointStatisticsFilter,
            sourceListSelection: sourceListSelection,
            pinnedItems: pinnedItems,
            savedRecords: savedRecords,
            wiresharkFilterMembership: wiresharkFilterMembership
        ) else {
            requiresReloadForAsyncBaseline = false
            return .ready(cachedContent)
        }

        let displayFilter = PacketDisplayFilter(displayFilterText)
        let isStateStable = sourceListSelection != .saved &&
            self.displayFilterText == displayFilterText &&
            self.quickFilterSelection == quickFilterSelection &&
            self.structuredFilterGroup == structuredFilterGroup &&
            self.endpointStatisticsFilter == endpointStatisticsFilter &&
            self.sourceListSelection == sourceListSelection &&
            self.pinnedItems == pinnedItems &&
            self.savedRecords == savedRecords &&
            hasSameWiresharkFilterIdentity(as: wiresharkFilterMembership) &&
            packetLineageRevision == ingestState.packetLineageRevision &&
            sourcePacketCount <= ingestState.packets.count

        if isStateStable {
            let forceReload = requiresReloadForAsyncBaseline
            requiresReloadForAsyncBaseline = false
            if let previousMembership = self.wiresharkFilterMembership,
               let wiresharkFilterMembership,
               wiresharkFilterMembership.evaluatedPacketCount > previousMembership.evaluatedPacketCount {
                let upperBound = min(wiresharkFilterMembership.evaluatedPacketCount, ingestState.packets.count)
                let lowerBound = min(previousMembership.evaluatedPacketCount, upperBound)
                return .ready(appendContent(
                    from: ingestState.packets[lowerBound..<upperBound],
                    ingestState: ingestState,
                    displayFilter: displayFilter,
                    displayFilterText: displayFilterText,
                    quickFilterSelection: quickFilterSelection,
                    quickFilterService: quickFilterService,
                    structuredFilterGroup: structuredFilterGroup,
                    structuredFilterService: structuredFilterService,
                    endpointStatisticsFilter: endpointStatisticsFilter,
                    sourceListSelection: sourceListSelection,
                    pinnedItems: pinnedItems,
                    savedRecords: savedRecords,
                    wiresharkFilterMembership: wiresharkFilterMembership,
                    forceReload: forceReload
                ))
            }
            switch ingestState.lastMutation {
            case .append:
                return .ready(appendContent(
                    from: ingestState.packets[sourcePacketCount...],
                    ingestState: ingestState,
                    displayFilter: displayFilter,
                    displayFilterText: displayFilterText,
                    quickFilterSelection: quickFilterSelection,
                    quickFilterService: quickFilterService,
                    structuredFilterGroup: structuredFilterGroup,
                    structuredFilterService: structuredFilterService,
                    endpointStatisticsFilter: endpointStatisticsFilter,
                    sourceListSelection: sourceListSelection,
                    pinnedItems: pinnedItems,
                    savedRecords: savedRecords,
                    wiresharkFilterMembership: wiresharkFilterMembership,
                    forceReload: forceReload
                ))
            case .appendWithMetadataUpdates(_, let updatedIDs):
                if let content = appendAndUpdateContent(
                    from: ingestState.packets[sourcePacketCount...],
                    updatedPacketIDs: updatedIDs,
                    ingestState: ingestState,
                    displayFilter: displayFilter,
                    displayFilterText: displayFilterText,
                    quickFilterSelection: quickFilterSelection,
                    quickFilterService: quickFilterService,
                    structuredFilterGroup: structuredFilterGroup,
                    structuredFilterService: structuredFilterService,
                    endpointStatisticsFilter: endpointStatisticsFilter,
                    sourceListSelection: sourceListSelection,
                    pinnedItems: pinnedItems,
                    savedRecords: savedRecords,
                    wiresharkFilterMembership: wiresharkFilterMembership,
                    forceReload: forceReload
                ) {
                    return .ready(content)
                }
            case .metadataUpdate(let updatedIDs):
                if let content = updateContent(
                    updatedPacketIDs: updatedIDs,
                    ingestState: ingestState,
                    displayFilter: displayFilter,
                    displayFilterText: displayFilterText,
                    quickFilterSelection: quickFilterSelection,
                    quickFilterService: quickFilterService,
                    structuredFilterGroup: structuredFilterGroup,
                    structuredFilterService: structuredFilterService,
                    endpointStatisticsFilter: endpointStatisticsFilter,
                    sourceListSelection: sourceListSelection,
                    pinnedItems: pinnedItems,
                    savedRecords: savedRecords,
                    wiresharkFilterMembership: wiresharkFilterMembership
                ) {
                    return .ready(content)
                }
            default:
                break
            }
        }

        let signature = PacketTableFilterSignature(
            displayFilterText: displayFilterText,
            quickFilterSelection: quickFilterSelection,
            structuredFilterGroup: structuredFilterGroup,
            endpointStatisticsFilter: endpointStatisticsFilter,
            sourceListSelection: sourceListSelection,
            pinnedItems: pinnedItems,
            savedRecords: savedRecords,
            wiresharkFilterMembership: wiresharkFilterMembership
        )
        let input = PacketTableBuildInput(ingestState: ingestState, signature: signature)
        if allowsAsyncRebuild, input.sourcePacketCount >= asyncRebuildThreshold {
            return .deferred(loadingContent(displayFilter: displayFilter), input)
        }

        return .ready(rebuildContent(input: input))
    }

    func loadingContent(displayFilterText: String) -> PacketTableContent {
        loadingContent(displayFilter: PacketDisplayFilter(displayFilterText))
    }

    private func shouldRebuildContent(
        ingestState: PacketIngestState,
        displayFilterText: String,
        quickFilterSelection: PacketQuickFilterSelection,
        structuredFilterGroup: PacketStructuredFilterGroup,
        endpointStatisticsFilter: EndpointStatisticsRow.ID?,
        sourceListSelection: PacketSourceListSelection,
        pinnedItems: [PacketPin],
        savedRecords: [SavedPacketRecord],
        wiresharkFilterMembership: PacketWiresharkFilterMembership?
    ) -> Bool {
        let dependsOnIngestPackets = sourceListSelection != .saved
        return (dependsOnIngestPackets && packetRevision != ingestState.packetRevision) ||
            self.displayFilterText != displayFilterText ||
            self.quickFilterSelection != quickFilterSelection ||
            self.structuredFilterGroup != structuredFilterGroup ||
            self.endpointStatisticsFilter != endpointStatisticsFilter ||
            self.sourceListSelection != sourceListSelection ||
            self.pinnedItems != pinnedItems ||
            self.savedRecords != savedRecords ||
            self.wiresharkFilterMembership != wiresharkFilterMembership
    }

    mutating func storeAsyncRebuild(_ output: PacketTableBuildOutput, input: PacketTableBuildInput) -> PacketTableContent {
        let content = storeRebuildOutput(output, input: input)
        requiresReloadForAsyncBaseline = true
        return content
    }

    private mutating func rebuildContent(input: PacketTableBuildInput) -> PacketTableContent {
        guard let output = PacketTableContentBuilder.rebuildContent(input: input) else {
            return loadingContent(displayFilterText: input.signature.displayFilterText)
        }

        return storeRebuildOutput(output, input: input)
    }

    private mutating func storeRebuildOutput(_ output: PacketTableBuildOutput, input: PacketTableBuildInput) -> PacketTableContent {
        generation &+= 1
        let updatePlan: PacketTableUpdatePlan = output.store.rows.isEmpty ? .none : .reload
        let content = PacketTableContent(
            displayFilter: output.displayFilter,
            displayFilterChips: output.displayFilter.chips,
            store: output.store,
            generation: generation,
            updatePlan: updatePlan,
            malformedPacketCount: output.malformedPacketCount
        )
        return store(
            content,
            input: input,
            rowTimingState: output.rowTimingState
        )
    }

    private func loadingContent(displayFilter: PacketDisplayFilter) -> PacketTableContent {
        PacketTableContent(
            displayFilter: displayFilter,
            displayFilterChips: displayFilter.chips,
            store: cachedContent.store,
            generation: cachedContent.generation,
            updatePlan: .none,
            malformedPacketCount: cachedContent.malformedPacketCount
        )
    }

    private mutating func appendContent(
        from newPackets: ArraySlice<PacketSummary>,
        ingestState: PacketIngestState,
        displayFilter: PacketDisplayFilter,
        displayFilterText: String,
        quickFilterSelection: PacketQuickFilterSelection,
        quickFilterService: PacketQuickFilterService,
        structuredFilterGroup: PacketStructuredFilterGroup,
        structuredFilterService: PacketStructuredFilterService,
        endpointStatisticsFilter: EndpointStatisticsRow.ID?,
        sourceListSelection: PacketSourceListSelection,
        pinnedItems: [PacketPin],
        savedRecords: [SavedPacketRecord],
        wiresharkFilterMembership: PacketWiresharkFilterMembership?,
        forceReload: Bool = false
    ) -> PacketTableContent {
        guard !newPackets.isEmpty else {
            return store(
                cachedContent,
                ingestState: ingestState,
                displayFilterText: displayFilterText,
                quickFilterSelection: quickFilterSelection,
                structuredFilterGroup: structuredFilterGroup,
                endpointStatisticsFilter: endpointStatisticsFilter,
                sourceListSelection: sourceListSelection,
                pinnedItems: pinnedItems,
                savedRecords: savedRecords,
                wiresharkFilterMembership: wiresharkFilterMembership
            )
        }

        // Mutate the store in place. The store class is the only owner of its rows array, so
        // append doesn't trigger Swift's Array CoW even though many `PacketTableContent` values
        // (and the published snapshot) reference the same store.
        let store = cachedContent.store
        var malformedPacketCount = cachedContent.malformedPacketCount
        var rowTimingState = cachedRowTimingState
        let appendStartIndex = store.rows.count

        store.rows.reserveCapacity(store.rows.count + newPackets.count)
        store.rowIDs.reserveCapacity(store.rowIDs.count + newPackets.count)
        store.visiblePacketRowIndexByID.reserveCapacity(store.visiblePacketRowIndexByID.count + newPackets.count)
        let structuredFilterContext = structuredFilterService.evaluationContext(for: structuredFilterGroup)

        for packet in newPackets {
            if NetworkInspectorFormatters.severity(for: packet) == .malformed {
                malformedPacketCount += 1
            }

            guard matches(packet, selection: sourceListSelection, pinnedItems: pinnedItems, ingestState: ingestState),
                  displayFilter.isEmpty || displayFilter.matches(packet),
                  quickFilterService.matches(packet, selection: quickFilterSelection),
                  structuredFilterService.matches(packet, context: structuredFilterContext),
                  endpointStatisticsFilter?.matches(packet) != false,
                  wiresharkFilterMembership?.matches(packet, in: ingestState) != false else {
                continue
            }

            let rowIndex = store.rows.count
            store.rows.append(rowTimingState.row(
                for: packet,
                clientIconFilePath: clientIconFilePath(for: packet, in: ingestState)
            ))
            store.rowIDs.append(packet.id)
            store.visiblePacketRowIndexByID[packet.id] = rowIndex
        }

        let didAppendVisibleRows = store.rows.count > appendStartIndex
        if didAppendVisibleRows {
            generation &+= 1
        }
        let updatePlan: PacketTableUpdatePlan = forceReload
            ? .reload
            : (didAppendVisibleRows ? .append(appendStartIndex..<store.rows.count) : .none)

        let content = PacketTableContent(
            displayFilter: displayFilter,
            displayFilterChips: displayFilter.chips,
            store: store,
            generation: generation,
            updatePlan: updatePlan,
            malformedPacketCount: malformedPacketCount
        )
        return self.store(
            content,
            ingestState: ingestState,
            displayFilterText: displayFilterText,
            quickFilterSelection: quickFilterSelection,
            structuredFilterGroup: structuredFilterGroup,
            endpointStatisticsFilter: endpointStatisticsFilter,
            sourceListSelection: sourceListSelection,
            pinnedItems: pinnedItems,
            savedRecords: savedRecords,
            wiresharkFilterMembership: wiresharkFilterMembership,
            rowTimingState: rowTimingState
        )
    }

    // Apply in-place row updates for a metadata back-fill batch. Returns nil if visibility flipped
    // for any affected packet (caller must fall back to rebuildContent).
    private mutating func updateContent(
        updatedPacketIDs: [PacketSummary.ID],
        ingestState: PacketIngestState,
        displayFilter: PacketDisplayFilter,
        displayFilterText: String,
        quickFilterSelection: PacketQuickFilterSelection,
        quickFilterService: PacketQuickFilterService,
        structuredFilterGroup: PacketStructuredFilterGroup,
        structuredFilterService: PacketStructuredFilterService,
        endpointStatisticsFilter: EndpointStatisticsRow.ID?,
        sourceListSelection: PacketSourceListSelection,
        pinnedItems: [PacketPin],
        savedRecords: [SavedPacketRecord],
        wiresharkFilterMembership: PacketWiresharkFilterMembership?
    ) -> PacketTableContent? {
        guard let result = computeRowUpdates(
            updatedPacketIDs: updatedPacketIDs,
            ingestState: ingestState,
            displayFilter: displayFilter,
            quickFilterSelection: quickFilterSelection,
            quickFilterService: quickFilterService,
            structuredFilterGroup: structuredFilterGroup,
            structuredFilterService: structuredFilterService,
            endpointStatisticsFilter: endpointStatisticsFilter,
            sourceListSelection: sourceListSelection,
            pinnedItems: pinnedItems,
            wiresharkFilterMembership: wiresharkFilterMembership,
            store: cachedContent.store,
            existingTimingState: cachedRowTimingState
        ) else {
            return nil
        }

        let didChange = !result.reloadIndexes.isEmpty
        if didChange {
            generation &+= 1
        }

        let content = PacketTableContent(
            displayFilter: displayFilter,
            displayFilterChips: displayFilter.chips,
            store: cachedContent.store,
            generation: generation,
            updatePlan: didChange ? .reloadRows(result.reloadIndexes) : .none,
            malformedPacketCount: cachedContent.malformedPacketCount
        )
        return store(
            content,
            ingestState: ingestState,
            displayFilterText: displayFilterText,
            quickFilterSelection: quickFilterSelection,
            structuredFilterGroup: structuredFilterGroup,
            endpointStatisticsFilter: endpointStatisticsFilter,
            sourceListSelection: sourceListSelection,
            pinnedItems: pinnedItems,
            savedRecords: savedRecords,
            wiresharkFilterMembership: wiresharkFilterMembership,
            rowTimingState: result.rowTimingState
        )
    }

    private mutating func appendAndUpdateContent(
        from newPackets: ArraySlice<PacketSummary>,
        updatedPacketIDs: [PacketSummary.ID],
        ingestState: PacketIngestState,
        displayFilter: PacketDisplayFilter,
        displayFilterText: String,
        quickFilterSelection: PacketQuickFilterSelection,
        quickFilterService: PacketQuickFilterService,
        structuredFilterGroup: PacketStructuredFilterGroup,
        structuredFilterService: PacketStructuredFilterService,
        endpointStatisticsFilter: EndpointStatisticsRow.ID?,
        sourceListSelection: PacketSourceListSelection,
        pinnedItems: [PacketPin],
        savedRecords: [SavedPacketRecord],
        wiresharkFilterMembership: PacketWiresharkFilterMembership?,
        forceReload: Bool = false
    ) -> PacketTableContent? {
        // Run the existing append path first so older-row updates apply on top of the new rows.
        let appendedContent = appendContent(
            from: newPackets,
            ingestState: ingestState,
            displayFilter: displayFilter,
            displayFilterText: displayFilterText,
            quickFilterSelection: quickFilterSelection,
            quickFilterService: quickFilterService,
            structuredFilterGroup: structuredFilterGroup,
            structuredFilterService: structuredFilterService,
            endpointStatisticsFilter: endpointStatisticsFilter,
            sourceListSelection: sourceListSelection,
            pinnedItems: pinnedItems,
            savedRecords: savedRecords,
            wiresharkFilterMembership: wiresharkFilterMembership,
            forceReload: forceReload
        )

        guard !updatedPacketIDs.isEmpty else {
            return appendedContent
        }

        guard let result = computeRowUpdates(
            updatedPacketIDs: updatedPacketIDs,
            ingestState: ingestState,
            displayFilter: displayFilter,
            quickFilterSelection: quickFilterSelection,
            quickFilterService: quickFilterService,
            structuredFilterGroup: structuredFilterGroup,
            structuredFilterService: structuredFilterService,
            endpointStatisticsFilter: endpointStatisticsFilter,
            sourceListSelection: sourceListSelection,
            pinnedItems: pinnedItems,
            wiresharkFilterMembership: wiresharkFilterMembership,
            store: appendedContent.store,
            existingTimingState: cachedRowTimingState
        ) else {
            return nil
        }

        let appendRange: Range<Int>?
        if case .append(let range) = appendedContent.updatePlan {
            appendRange = range
        } else {
            appendRange = nil
        }

        let didReloadAny = !result.reloadIndexes.isEmpty
        if didReloadAny {
            generation &+= 1
        }

        let plan: PacketTableUpdatePlan
        switch (appendRange, didReloadAny) {
        case (nil, false):
            plan = forceReload ? .reload : .none
        case (let range?, false):
            plan = forceReload ? .reload : .append(range)
        case (nil, true):
            plan = forceReload ? .reload : .reloadRows(result.reloadIndexes)
        case (let range?, true):
            plan = forceReload ? .reload : .appendAndReloadRows(append: range, reload: result.reloadIndexes)
        }

        let content = PacketTableContent(
            displayFilter: displayFilter,
            displayFilterChips: displayFilter.chips,
            store: appendedContent.store,
            generation: generation,
            updatePlan: plan,
            malformedPacketCount: appendedContent.malformedPacketCount
        )
        return store(
            content,
            ingestState: ingestState,
            displayFilterText: displayFilterText,
            quickFilterSelection: quickFilterSelection,
            structuredFilterGroup: structuredFilterGroup,
            endpointStatisticsFilter: endpointStatisticsFilter,
            sourceListSelection: sourceListSelection,
            pinnedItems: pinnedItems,
            savedRecords: savedRecords,
            wiresharkFilterMembership: wiresharkFilterMembership,
            rowTimingState: result.rowTimingState
        )
    }

    private struct RowUpdateResult {
        var reloadIndexes: IndexSet
        var rowTimingState: PacketTableRowTimingState
    }

    // Walk the affected packet IDs once and update the store's rows in place. Returns nil if any
    // update would flip visibility under the current selection/filter (caller falls back to
    // rebuild). The store may be partially mutated when nil is returned; the caller is expected
    // to discard it via rebuildContent, which allocates a fresh store from scratch.
    private func computeRowUpdates(
        updatedPacketIDs: [PacketSummary.ID],
        ingestState: PacketIngestState,
        displayFilter: PacketDisplayFilter,
        quickFilterSelection: PacketQuickFilterSelection,
        quickFilterService: PacketQuickFilterService,
        structuredFilterGroup: PacketStructuredFilterGroup,
        structuredFilterService: PacketStructuredFilterService,
        endpointStatisticsFilter: EndpointStatisticsRow.ID?,
        sourceListSelection: PacketSourceListSelection,
        pinnedItems: [PacketPin],
        wiresharkFilterMembership: PacketWiresharkFilterMembership?,
        store: PacketTableRowStore,
        existingTimingState: PacketTableRowTimingState
    ) -> RowUpdateResult? {
        var reloadIndexes = IndexSet()
        var rowTimingState = existingTimingState
        let structuredFilterContext = structuredFilterService.evaluationContext(for: structuredFilterGroup)

        for packetID in updatedPacketIDs {
            guard let packet = ingestState.packet(withID: packetID) else {
                continue
            }
            let isVisibleNow = matches(packet, selection: sourceListSelection, pinnedItems: pinnedItems, ingestState: ingestState) &&
                (displayFilter.isEmpty || displayFilter.matches(packet)) &&
                quickFilterService.matches(packet, selection: quickFilterSelection) &&
                structuredFilterService.matches(packet, context: structuredFilterContext) &&
                endpointStatisticsFilter?.matches(packet) != false &&
                wiresharkFilterMembership?.matches(packet, in: ingestState) != false
            let wasVisible = store.visiblePacketRowIndexByID[packetID] != nil
            guard wasVisible == isVisibleNow else {
                return nil  // visibility flipped — caller falls back to rebuild
            }
            guard isVisibleNow, let rowIndex = store.visiblePacketRowIndexByID[packetID] else {
                continue
            }
            store.rows[rowIndex] = rowTimingState.row(
                for: packet,
                clientIconFilePath: clientIconFilePath(for: packet, in: ingestState)
            )
            reloadIndexes.insert(rowIndex)
        }

        return RowUpdateResult(
            reloadIndexes: reloadIndexes,
            rowTimingState: rowTimingState
        )
    }

    private mutating func store(
        _ content: PacketTableContent,
        input: PacketTableBuildInput,
        rowTimingState: PacketTableRowTimingState
    ) -> PacketTableContent {
        packetRevision = input.ingestState.packetRevision
        packetLineageRevision = input.ingestState.packetLineageRevision
        sourcePacketCount = input.sourcePacketCount
        displayFilterText = input.signature.displayFilterText
        quickFilterSelection = input.signature.quickFilterSelection
        structuredFilterGroup = input.signature.structuredFilterGroup
        endpointStatisticsFilter = input.signature.endpointStatisticsFilter
        sourceListSelection = input.signature.sourceListSelection
        pinnedItems = input.signature.pinnedItems
        savedRecords = input.signature.savedRecords
        wiresharkFilterMembership = input.signature.wiresharkFilterMembership
        cachedContent = content
        cachedRowTimingState = rowTimingState
        return content
    }

    private mutating func store(
        _ content: PacketTableContent,
        ingestState: PacketIngestState,
        displayFilterText: String,
        quickFilterSelection: PacketQuickFilterSelection,
        structuredFilterGroup: PacketStructuredFilterGroup,
        endpointStatisticsFilter: EndpointStatisticsRow.ID?,
        sourceListSelection: PacketSourceListSelection,
        pinnedItems: [PacketPin],
        savedRecords: [SavedPacketRecord],
        wiresharkFilterMembership: PacketWiresharkFilterMembership?,
        rowTimingState: PacketTableRowTimingState? = nil
    ) -> PacketTableContent {
        packetRevision = ingestState.packetRevision
        packetLineageRevision = ingestState.packetLineageRevision
        sourcePacketCount = ingestState.packets.count
        self.displayFilterText = displayFilterText
        self.quickFilterSelection = quickFilterSelection
        self.structuredFilterGroup = structuredFilterGroup
        self.endpointStatisticsFilter = endpointStatisticsFilter
        self.sourceListSelection = sourceListSelection
        self.pinnedItems = pinnedItems
        self.savedRecords = savedRecords
        self.wiresharkFilterMembership = wiresharkFilterMembership
        cachedContent = content
        if let rowTimingState {
            cachedRowTimingState = rowTimingState
        }
        return content
    }

    private func hasSameWiresharkFilterIdentity(
        as membership: PacketWiresharkFilterMembership?
    ) -> Bool {
        switch (wiresharkFilterMembership, membership) {
        case (nil, nil):
            return true
        case (let current?, let next?):
            return current.expression == next.expression
        default:
            return false
        }
    }

    private func packets(
        from ingestState: PacketIngestState,
        sourceListSelection: PacketSourceListSelection,
        pinnedItems: [PacketPin],
        savedRecords: [SavedPacketRecord]
    ) -> [PacketSummary] {
        switch sourceListSelection {
        case .saved:
            return savedRecords.map(\.packet)
        case .pinned, .pinnedItem, .pinnedItemDomain, .pinnedItemIPAddress:
            return ingestState.packets.filter { matches($0, selection: sourceListSelection, pinnedItems: pinnedItems, ingestState: ingestState) }
        default:
            return ingestState.packets
        }
    }

    private func clientIconFilePath(for packet: PacketSummary, in ingestState: PacketIngestState) -> String? {
        ingestState.tcpviewSessionClientIconFilePath(for: packet.client)
    }

    private func matches(
        _ packet: PacketSummary,
        selection: PacketSourceListSelection,
        pinnedItems: [PacketPin],
        ingestState: PacketIngestState
    ) -> Bool {
        PacketSourceListPacketMatcher.matches(packet, selection: selection, pinnedItems: pinnedItems, ingestState: ingestState)
    }
}

#if DEBUG
struct PacketTableContentCacheDebugSnapshot: Equatable {
    let rowCount: Int
    let visiblePacketIndexCount: Int
}

struct NetworkInspectorMemoryDebugSnapshot: Equatable {
    let ingestPacketCount: Int
    let packetIndexCount: Int
    let navigationVisibleIDCount: Int
    let tableRowCount: Int
    let tableVisiblePacketIndexCount: Int
    let sourceListAppBucketCount: Int
    let sourceListDomainBucketCount: Int
    let metadata: PacketMetadataEnrichmentDebugSnapshot
    let liveSession: LiveCaptureSessionDebugSnapshot?

    var logDescription: String {
        [
            "ingestPackets=\(ingestPacketCount)",
            "packetIndex=\(packetIndexCount)",
            "navIDs=\(navigationVisibleIDCount)",
            "tableRows=\(tableRowCount)",
            "tableVisibleIndex=\(tableVisiblePacketIndexCount)",
            "sourceApps=\(sourceListAppBucketCount)",
            "sourceDomains=\(sourceListDomainBucketCount)",
            "metadataFlows=\(metadata.flowCount)",
            "metadataPendingIDs=\(metadata.pendingPacketIDCount)",
            "resolverPIDClients=\(metadata.clientResolver.pidClientCount)",
            "resolverProcessIdentities=\(metadata.clientResolver.processIdentityCacheCount)",
            "resolverBundleIdentities=\(metadata.clientResolver.bundleIdentityCacheCount)",
            "livePendingBatch=\(liveSession?.pendingBatchCount.description ?? "nil")",
            "liveActiveRunPackets=\(liveSession?.activeRunPacketCount.description ?? "nil")",
        ].joined(separator: ", ")
    }
}
#endif

protocol NetworkInspectorViewModelDelegate: AnyObject {
    func networkInspectorViewModelDidChange(_ viewModel: NetworkInspectorViewModel)
    func networkInspectorViewModelDidUpdateStatusMetrics(_ viewModel: NetworkInspectorViewModel)
}

extension NetworkInspectorViewModelDelegate {
    func networkInspectorViewModelDidUpdateStatusMetrics(_ viewModel: NetworkInspectorViewModel) {}
}

/// Captures only pane-local presentation state when creating the optional second pane.
struct NetworkInspectorPaneState {
    let selectedSidebar: NetworkInspectorSidebarSelection
    let selectedSourceListSelection: PacketSourceListSelection
    let selectedPacketID: PacketSummary.ID?
    let selectedDetailNodeID: String?
    let sourceListFilterText: String
    let quickFilterSelection: PacketQuickFilterSelection
    let workspaceMode: NetworkInspectorWorkspaceMode
    let inspectorTab: PacketInspectorTab
    var inspectorPlacement: NetworkInspectorPlacement
    var isInspectorVisible: Bool
    let inspectorThicknessByPlacement: [NetworkInspectorPlacement: CGFloat]
    let isStructuredFilterVisible: Bool
    let filterMode: PacketFilterMode
    let wiresharkFilterState: PacketWiresharkFilterState
    let displayFilterText: String
    let structuredFilterGroup: PacketStructuredFilterGroup
    let endpointStatisticsFilter: EndpointStatisticsRow.ID?
    let selectedCustomFilterID: PacketCustomFilter.ID?
}

final class NetworkInspectorViewModel {
    weak var delegate: NetworkInspectorViewModelDelegate?
    var endpointStatisticsIngestHandler: ((PacketIngestState) -> Void)?

    private(set) var snapshot: NetworkInspectorSnapshot {
        didSet {
            if isActive { delegate?.networkInspectorViewModelDidChange(self) }
        }
    }
    private(set) var statusMetricsSnapshot: TCPViewerStatusMetricsSnapshot = .empty

    let captureWorkspace: TCPViewerCaptureWorkspace
    private let controller: TCPViewerWorkspaceController
    private let paneSelection: TCPViewerPaneSelection
    private let lifetimeCancellation = PacketExportCancellationToken()
    private(set) var isActive = true
    private var automationUseCount = 0
    var automationMutationIsRunning = false
    private(set) var isClosed = false
    /// The device this tab's Start captures, chosen in the interface menu; choosing an interface clears it.
    private(set) var selectedCaptureDeviceID: String?
    private var inspectorThicknessByPlacement: [NetworkInspectorPlacement: CGFloat] = [:]

    var isOffline: Bool { captureWorkspace.kind == .offline }
    var captureSnapshotForCommands: TCPViewerWindowSnapshot { isClosed ? .foundation : controller.snapshot }

    private func paneSnapshot(visibleIDs: [PacketSummary.ID]) -> TCPViewerWindowSnapshot {
        var base = controller.snapshot
        if isOffline { base.packetIngestState.source = .offline }
        base.inspectionState = paneSelection.state
        base.navigationState = .empty
        base.navigationState.visiblePacketIDs = visibleIDs
        return base
    }
    private let preferences: NetworkInspectorPreferences
    private let sourceListService: PacketSourceListService
    private let pinService: PacketPinService
    private var deviceMonitorObservers: [NSObjectProtocol] = []
    private let savedPacketService: SavedPacketService
    private let quickFilterService: PacketQuickFilterService
    private let customFilterService: PacketCustomFilterService
    private let structuredFilterService: PacketStructuredFilterService
    private let structuredFilterStore: PacketStructuredFilterStore
    private let packetExportService: PacketExportService
    private let tcpViewSessionExportService: any TCPViewSessionExportWriting
    private let packetTableColumnLayoutStore: PacketTableColumnLayoutStore
    private let statusMetricsService: TCPViewerStatusMetricsService
    private let packetTableFilterQueue = DispatchQueue(label: "com.proxyman.TCPViewer.packet-table-filter")
    private let packetTableAsyncRebuildThreshold: Int
    private let packetTableFilterBuildHook: (@Sendable () -> Void)?
    private var packetTableContentCache = PacketTableContentCache()
    private var hasPerformedInitialLoad = false
    private var pendingRebuildWorkItem: DispatchWorkItem?
    private var rebuildGeneration = 0
    private var activePacketTableFilterJob: PacketTableFilterJob?
    private var packetTableFilterGeneration = 0
    private var isPacketTableFiltering = false
    private var shouldSelectFirstVisiblePacketWhenFilteringCompletes = false
    private var pendingSessionImportReport: TCPViewSessionImportReport?
    private var pendingDisplayFilterValidationWorkItem: DispatchWorkItem?
    private var displayFilterValidationGeneration: UInt64 = 0
    private var displayFilterEvaluationGeneration: UInt64 = 0
    private var displayFilterEvaluationCancellationToken: DisplayFilterEvaluationCancellationToken?
    private var displayFilterEvaluationBackingIdentity: String?
    private var displayFilterEvaluationPacketLineageRevision: UInt64?
    private var inspectorFilterApplicationGeneration: UInt64 = 0
    private var pendingInspectorFilterApplicationGeneration: UInt64?
    private var pendingInspectorFilterBackingIdentity: String?
    private var pendingInspectorFilterPacketLineageRevision: UInt64?
    private var displayFilterResultCache = PacketDisplayFilterResultCache()

    // Trailing-edge debounce for delegate-driven rebuilds. Live ingest fires the controller delegate
    // up to ~10 Hz; coalescing to ~12 Hz keeps the UI feeling live without burning CPU on redundant
    // rebuilds. User-driven actions bypass this and rebuild synchronously.
    private static let rebuildCoalesceInterval: TimeInterval = 0.08

    private var selectedSidebar: NetworkInspectorSidebarSelection = .liveCapture
    private var selectedSourceListSelection: PacketSourceListSelection = .allPackets
    private var pendingSourceListSelection: PacketSourceListSelection?
    private var sourceListFilterText = ""
    private var workspaceMode: NetworkInspectorWorkspaceMode = .packets
    private var inspectorTab: PacketInspectorTab = .summary
    private var inspectorPlacement: NetworkInspectorPlacement
    private var isInspectorVisible: Bool
    private var isStructuredFilterVisible: Bool
    private var filterMode: PacketFilterMode
    private var wiresharkFilterState: PacketWiresharkFilterState
    private var wiresharkFilterMembership: PacketWiresharkFilterMembership?
    private var wiresharkFilterMembershipLineageRevision: UInt64?
    private var observedDissectionRevision: UInt64 = 0
    private var displayFilterText: String
    private var structuredFilterGroup: PacketStructuredFilterGroup
    private var endpointStatisticsFilter: EndpointStatisticsRow.ID?
    private var selectedCustomFilterID: PacketCustomFilter.ID?
    private var helperOnboardingDismissed = false
    private var isUsingSessionDocumentState = false

    private var endpointStatisticsFilterLabel: String? {
        guard let endpointStatisticsFilter else {
            return nil
        }

        let displayKey: String
        if endpointStatisticsFilter.group == .apps,
           let separator = endpointStatisticsFilter.key.firstIndex(of: ":") {
            displayKey = String(endpointStatisticsFilter.key[endpointStatisticsFilter.key.index(after: separator)...])
        } else {
            displayKey = endpointStatisticsFilter.key
        }
        return "\(endpointStatisticsFilter.group.title): \(displayKey)"
    }

    convenience init(userDefaults: UserDefaults = .standard) {
        self.init(services: .foundation, userDefaults: userDefaults)
    }

    init(
        services: TCPViewerServiceRegistry,
        captureWorkspace: TCPViewerCaptureWorkspace? = nil,
        freshPane: Bool = false,
        userDefaults: UserDefaults = .standard,
        interfaceHistoryStore: InterfaceSelectionHistoryStore? = nil,
        pinService: PacketPinService? = nil,
        savedPacketService: SavedPacketService? = nil,
        quickFilterService: PacketQuickFilterService = PacketQuickFilterService(),
        customFilterService: PacketCustomFilterService? = nil,
        structuredFilterService: PacketStructuredFilterService = PacketStructuredFilterService(),
        packetExportService: PacketExportService? = nil,
        tcpViewSessionExportService: (any TCPViewSessionExportWriting)? = nil,
        statusMetricsService: TCPViewerStatusMetricsService? = nil,
        packetTableAsyncRebuildThreshold: Int = 5_000,
        packetTableFilterBuildHook: (@Sendable () -> Void)? = nil,
        paneState: NetworkInspectorPaneState? = nil
    ) {
        let workspace = captureWorkspace ?? TCPViewerCaptureWorkspace(
            services: services, userDefaults: userDefaults, interfaceHistoryStore: interfaceHistoryStore,
            pinService: pinService ?? PacketPinService(), savedPacketService: savedPacketService ?? SavedPacketService(),
            customFilterService: customFilterService ?? PacketCustomFilterService(), statusMetricsService: statusMetricsService ?? TCPViewerStatusMetricsService()
        )
        self.captureWorkspace = workspace
        self.controller = workspace.controller
        self.paneSelection = TCPViewerPaneSelection(controller: workspace.controller)
        self.sourceListService = workspace.sourceListService
        self.preferences = NetworkInspectorPreferences(defaults: userDefaults)
        self.pinService = workspace.pinService
        self.savedPacketService = workspace.savedPacketService
        self.quickFilterService = quickFilterService
        self.customFilterService = workspace.customFilterService
        self.structuredFilterService = structuredFilterService
        self.structuredFilterStore = PacketStructuredFilterStore(defaults: userDefaults)
        self.packetExportService = packetExportService ?? PacketExportService(defaults: userDefaults)
        self.tcpViewSessionExportService = tcpViewSessionExportService ?? TCPViewSessionExportService()
        self.packetTableColumnLayoutStore = PacketTableColumnLayoutStore(defaults: userDefaults)
        self.statusMetricsService = workspace.statusMetricsService
        self.packetTableAsyncRebuildThreshold = max(1, packetTableAsyncRebuildThreshold)
        self.packetTableFilterBuildHook = packetTableFilterBuildHook
        self.inspectorPlacement = preferences.inspectorPlacement
        self.isInspectorVisible = preferences.isInspectorVisible
        self.isStructuredFilterVisible = preferences.isStructuredFilterVisible
        self.filterMode = preferences.filterMode
        self.wiresharkFilterState = PacketWiresharkFilterState(draftExpression: preferences.wiresharkFilterDraft)
        self.wiresharkFilterMembership = nil
        self.wiresharkFilterMembershipLineageRevision = nil
        self.displayFilterText = preferences.displayFilterText
        self.structuredFilterGroup = preferences.filterMode == .wireshark
            ? .wireshark(expression: preferences.wiresharkFilterDraft)
            : structuredFilterStore.load()
        self.endpointStatisticsFilter = nil
        let sourceListSnapshot = sourceListService.snapshot(
            for: controller.snapshot.packetIngestState,
            pinnedItems: self.pinService.pins(),
            savedPacketCount: self.savedPacketService.records().count
        )
        // The first normal rebuild can filter a large shared source off the main queue.
        let packetTableContent = PacketTableContent.empty
        let initialCustomFilterItems = self.customFilterService.filters().map { filter in
            PacketCustomFilterItem(id: filter.id, title: filter.name, mode: filter.mode, isSelected: false)
        }
        self.snapshot = NetworkInspectorSnapshot.make(
            base: controller.snapshot,
            selectedSidebar: selectedSidebar,
            selectedSourceListSelection: selectedSourceListSelection,
            sourceListSnapshot: sourceListSnapshot,
            sourceListFilterText: sourceListFilterText,
            quickFilterItems: quickFilterService.items(),
            customFilterItems: initialCustomFilterItems,
            quickFilterSelection: quickFilterService.selection,
            workspaceMode: workspaceMode,
            inspectorTab: inspectorTab,
            inspectorPlacement: inspectorPlacement,
            isInspectorVisible: isInspectorVisible,
            isStructuredFilterVisible: isStructuredFilterVisible,
            filterMode: filterMode,
            wiresharkFilterState: wiresharkFilterState,
            displayFilterText: displayFilterText,
            structuredFilterGroup: structuredFilterGroup,
            endpointStatisticsFilterLabel: nil,
            isPacketTableFiltering: isPacketTableFiltering,
            packetTableContent: packetTableContent
        )

        workspace.subscribe(self)
        self.statusMetricsSnapshot = workspace.statusMetricsService.snapshot
        paneSelection.didChange = { [weak self] in self?.rebuildSnapshot() }
        // iPhones and Android devices appear under Devices as soon as they're plugged in.
        deviceMonitorObservers = [
            NotificationCenter.default.addObserver(
                forName: IOSDeviceMonitor.didChangeNotification, object: IOSDeviceMonitor.shared, queue: .main
            ) { [weak self] _ in self?.applyPluggedDevices() },
            NotificationCenter.default.addObserver(
                forName: AndroidDeviceMonitor.didChangeNotification, object: AndroidDeviceMonitor.shared, queue: .main
            ) { [weak self] _ in self?.applyPluggedDevices() },
        ]
        applyPluggedDevices()
        if freshPane {
            filterMode = .builder
            displayFilterText = ""
            structuredFilterGroup = .default
            quickFilterService.apply(.all)
            wiresharkFilterState = PacketWiresharkFilterState(draftExpression: "")
        }
        isUsingSessionDocumentState = workspace.kind == .offline
        if workspace.kind == .offline, let state = controller.currentDocumentSessionState {
            applySessionDocumentState(state)
            pendingSessionImportReport = workspace.suppressesImportPresentation ? nil : controller.currentDocumentSessionImportReport
        }
        if let paneState {
            applyPaneState(paneState)
        }
        rebuildSnapshot()
    }

    func makeSplitPaneState() -> NetworkInspectorPaneState {
        NetworkInspectorPaneState(
            selectedSidebar: selectedSidebar,
            selectedSourceListSelection: selectedSourceListSelection,
            selectedPacketID: paneSelection.state.selectedPacketID,
            selectedDetailNodeID: paneSelection.state.selectedDetailNodeID,
            sourceListFilterText: sourceListFilterText,
            quickFilterSelection: quickFilterService.selection,
            workspaceMode: workspaceMode,
            inspectorTab: inspectorTab,
            inspectorPlacement: inspectorPlacement,
            isInspectorVisible: isInspectorVisible,
            inspectorThicknessByPlacement: inspectorThicknessByPlacement,
            isStructuredFilterVisible: isStructuredFilterVisible,
            filterMode: filterMode,
            wiresharkFilterState: wiresharkFilterState,
            displayFilterText: displayFilterText,
            structuredFilterGroup: structuredFilterGroup,
            endpointStatisticsFilter: endpointStatisticsFilter,
            selectedCustomFilterID: selectedCustomFilterID
        )
    }

    // Split View uses bottom inspectors without changing the user's normal inspector preference.
    func showInspectorForSplitView() {
        guard inspectorPlacement != .bottom || !isInspectorVisible else { return }
        inspectorPlacement = .bottom
        isInspectorVisible = true
        rebuildSnapshot()
    }

    private func applyPaneState(_ state: NetworkInspectorPaneState) {
        selectedSidebar = state.selectedSidebar
        selectedSourceListSelection = state.selectedSourceListSelection
        sourceListFilterText = state.sourceListFilterText
        quickFilterService.apply(state.quickFilterSelection)
        workspaceMode = state.workspaceMode
        inspectorTab = state.inspectorTab
        inspectorPlacement = state.inspectorPlacement
        isInspectorVisible = state.isInspectorVisible
        inspectorThicknessByPlacement = state.inspectorThicknessByPlacement
        isStructuredFilterVisible = state.isStructuredFilterVisible
        filterMode = state.filterMode
        wiresharkFilterState = state.wiresharkFilterState
        wiresharkFilterState.isValidating = false
        wiresharkFilterState.isApplying = false
        wiresharkFilterMembership = nil
        wiresharkFilterMembershipLineageRevision = nil
        displayFilterText = state.displayFilterText
        structuredFilterGroup = state.structuredFilterGroup
        endpointStatisticsFilter = state.endpointStatisticsFilter
        selectedCustomFilterID = state.selectedCustomFilterID
        displayFilterResultCache.removeAll()
        packetTableContentCache.reset()
        paneSelection.select(state.selectedPacketID, selectedDetailNodeID: state.selectedDetailNodeID)

        if isStructuredFilterVisible, filterMode == .wireshark {
            DispatchQueue.main.async { [weak self] in
                self?.reapplyWiresharkFilterIfNeeded()
            }
        }
    }

    private var pendingRequests: [UUID: () -> Void] = [:]

    // Cancel the caller immediately on close without retaining this pane in native callbacks.
    private func trackRequest<Value>(_ completion: @escaping TCPViewerCompletion<Value>) -> TCPViewerCompletion<Value>? {
        let request = TCPViewerPaneRequest(completion: completion)
        guard !isClosed else { request.cancel(); return nil }
        let id = UUID()
        pendingRequests[id] = { request.cancel() }
        return { [weak self] result in
            DispatchQueue.main.async {
                self?.pendingRequests.removeValue(forKey: id)
                request.finish(result)
            }
        }
    }

    // Resume only this pane's presentation; capture ownership never follows tab selection.
    func activate() {
        guard !isClosed else { return }
        if isActive { rebuildSnapshot(); return }
        isActive = true
        captureWorkspace.subscribe(self)
        paneSelection.refreshSource()
        if let selectedID = paneSelection.state.selectedPacketID { paneSelection.select(selectedID) }
        reapplyWiresharkFilterIfNeeded()
        rebuildSnapshot()
    }

    // Drop packet-bearing snapshots and queued work while keeping small navigation preferences.
    func deactivate() {
        guard isActive else { return }
        isActive = false
        captureWorkspace.unsubscribe(self)
        if automationUseCount > 0, !isClosed { return }
        cancelPendingRebuild()
        cancelActivePacketTableFilterJob()
        cancelWiresharkFilterEvaluation(clearMembership: false)
        paneSelection.suspend()
        packetTableContentCache.reset()
        displayFilterResultCache.removeAll()
        wiresharkFilterMembership = nil
        var empty = snapshot
        empty.base = .foundation
        empty.sourceListSnapshot = .empty
        empty.packetTableRowStore = .empty
        empty.selectedPacket = nil
        empty.selectedPacketRowIndex = nil
        snapshot = empty
    }

    // Close once before removing the pane from its owner so late callbacks cannot restart work.
    func close() {
        guard !isClosed else { return }
        isClosed = true
        deactivate()
        lifetimeCancellation.cancel()
        let requests = pendingRequests.values
        pendingRequests.removeAll()
        requests.forEach { $0() }
        paneSelection.close()
        delegate = nil
        endpointStatisticsIngestHandler = nil
        captureWorkspace.unsubscribe(self)
        deviceMonitorObservers.forEach(NotificationCenter.default.removeObserver)
        deviceMonitorObservers = []
    }

    // Command leases evaluate an inactive pane without subscribing it to live presentation updates.
    func beginAutomation() throws {
        guard !isClosed else { throw TCPViewerMCPDataSourceError.invalidState("The pane is closed.") }
        automationUseCount += 1
        paneSelection.refreshSource()
        rebuildSnapshot()
    }

    // Drop temporary packet caches once the last command releases an inactive pane.
    func endAutomation() {
        automationUseCount = max(0, automationUseCount - 1)
        if automationUseCount == 0, !isActive {
            isActive = true
            deactivate()
        }
    }

    // Restore a dormant pane's Wireshark membership before a displayed-scope read.
    func prepareAutomationScope(completion: @escaping (Result<Void, Error>) -> Void) {
        if isStructuredFilterVisible, filterMode == .wireshark,
           !wiresharkFilterState.draftExpression.isEmpty, wiresharkFilterMembership == nil {
            applyWiresharkFilter { [weak self] succeeded in
                guard let self else { return }
                if succeeded { self.waitForAutomation(completion: completion) }
                else { completion(.failure(TCPViewerMCPDataSourceError.invalidState("The Wireshark filter could not be applied."))) }
            }
        } else { waitForAutomation(completion: completion) }
    }

    // Wait only for this explicit command; no new presentation timer is installed.
    func waitForAutomation(deadline: DispatchTime = .now() + 100,
                           completion: @escaping (Result<Void, Error>) -> Void) {
        guard !isClosed else {
            completion(.failure(TCPViewerMCPDataSourceError.invalidState("The pane is closed."))); return
        }
        if !snapshot.isPacketTableFiltering, !wiresharkFilterState.isApplying, !wiresharkFilterState.isValidating {
            completion(.success(())); return
        }
        guard DispatchTime.now() < deadline else {
            completion(.failure(TCPViewerMCPDataSourceError.invalidState("The pane operation timed out."))); return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
            self.waitForAutomation(deadline: deadline, completion: completion)
        }
    }

    // Apply the existing filter models without toggling individual quick-filter buttons.
    func setAutomationFilters(group: PacketStructuredFilterGroup?, quick: PacketQuickFilterSelection?,
                              wireshark: String?, completion: @escaping (Result<Void, Error>) -> Void) {
        if let quick { quickFilterService.apply(quick) }
        if let group { updateStructuredFilterGroup(group); setStructuredFilterVisible(true) }
        if let wireshark {
            setFilterMode(.wireshark)
            updateWiresharkFilterDraft(wireshark)
        }
        // Structured groups already own their draft, row ID, and enabled state.
        if wireshark != nil || group?.usesWiresharkFilter == true {
            pendingDisplayFilterValidationWorkItem?.cancel()
            pendingDisplayFilterValidationWorkItem = nil
            applyWiresharkFilter { [weak self] succeeded in
                guard let self else { return }
                if succeeded { self.waitForAutomation(completion: completion) }
                else { completion(.failure(TCPViewerMCPDataSourceError.invalidState("The Wireshark filter is invalid or was cancelled."))) }
            }
        } else {
            rebuildSnapshot()
            prepareAutomationScope(completion: completion)
        }
    }

    func performInitialLoadIfNeeded(completion: (() -> Void)? = nil) {
        guard !hasPerformedInitialLoad else {
            completion?()
            return
        }

        hasPerformedInitialLoad = true
        guard !isOffline else { rebuildSnapshot(); completion?(); return }
        controller.performInitialLoadIfNeeded { [weak self] in
            self?.rebuildSnapshot()
            completion?()
        }
    }

    func refreshInterfaces(completion: (() -> Void)? = nil) {
        controller.refreshInterfaces { [weak self] in
            self?.helperOnboardingDismissed = false
            self?.rebuildSnapshot()
            completion?()
        }
    }

    var shouldPresentNetworkHelperOnboarding: Bool {
        snapshot.base.accessState.requiresGuidance &&
            !snapshot.base.accessState.isCaptureReady &&
            snapshot.base.sessionState.lastError?.code == .capturePermissionDenied &&
            !helperOnboardingDismissed
    }

    var networkHelperToolSnapshot: TCPViewerNetworkHelperToolSnapshot {
        controller.networkHelperToolSnapshot
    }

    func consumeSessionImportReportWithFailures() -> TCPViewSessionImportReport? {
        guard let report = pendingSessionImportReport,
              report.hasFailedFlows else {
            pendingSessionImportReport = nil
            return nil
        }

        pendingSessionImportReport = nil
        return report
    }

    func dismissNetworkHelperOnboarding() {
        helperOnboardingDismissed = true
        rebuildSnapshot()
    }

    func installNetworkHelperTool(completion: (() -> Void)? = nil) {
        controller.installNetworkHelperTool { [weak self] in
            self?.helperOnboardingDismissed = false
            self?.rebuildSnapshot()
            completion?()
        }
    }

    func repairNetworkHelperTool(completion: (() -> Void)? = nil) {
        controller.repairNetworkHelperTool { [weak self] in
            self?.helperOnboardingDismissed = false
            self?.rebuildSnapshot()
            completion?()
        }
    }

    func retryNetworkHelperToolStatus(completion: (() -> Void)? = nil) {
        controller.refreshNetworkHelperToolStatus { [weak self] in
            self?.helperOnboardingDismissed = false
            self?.rebuildSnapshot()
            completion?()
        }
    }

    func openNetworkHelperSystemSettings() {
        controller.openNetworkHelperSystemSettings()
    }

    func selectSidebar(_ selection: NetworkInspectorSidebarSelection?) {
        guard let selection else {
            return
        }

        cancelPendingInspectorFilterApplication()
        selectedSidebar = selection

        switch selection {
        case .liveCapture:
            workspaceMode = .packets
        case .recentCaptures, .savedSessions:
            workspaceMode = .packets
        case .interface(let identifier):
            controller.selectInterface(identifier)
        case .view(let mode):
            workspaceMode = mode
        }

        rebuildSnapshot()
    }

    func selectSourceList(_ selection: PacketSourceListSelection?) {
        cancelPendingInspectorFilterApplication()
        pendingSourceListSelection = nil
        selectedSourceListSelection = selection ?? .allPackets
        workspaceMode = .packets
        rebuildSnapshot()
    }

    // A new pane may render once before the shared source snapshot reaches it.
    func selectSourceListWhenAvailable(_ selection: PacketSourceListSelection) {
        cancelPendingInspectorFilterApplication()
        pendingSourceListSelection = selection
        workspaceMode = .packets
        rebuildSnapshot()
    }

    func deleteSourceListItem(_ action: PacketSourceListDeletionAction) {
        switch action {
        case .none:
            return
        case .deletePin(let pinID):
            deletePin(pinID)
        case .deletePackets(let selection):
            let removedEmptyApp = sourceListService.removeRetainedEmptyApp(for: selection)
            let identifiers = packetIDs(matching: selection)
            if identifiers.isEmpty, removedEmptyApp {
                rebuildSnapshot()
            } else {
                deletePackets(identifiers)
            }
        }
    }

    func updateSourceListFilterText(_ text: String) {
        sourceListFilterText = text
        rebuildSnapshot()
    }

    func selectWorkspaceMode(_ mode: NetworkInspectorWorkspaceMode) {
        cancelPendingInspectorFilterApplication()
        workspaceMode = mode
        selectedSidebar = .view(mode)
        rebuildSnapshot()
    }

    // Leave Overview without discarding the user's packet filters.
    func showPacketsFromOverview() {
        cancelPendingInspectorFilterApplication()
        endpointStatisticsFilter = nil
        selectedSourceListSelection = .allPackets
        workspaceMode = .packets
        selectedSidebar = .liveCapture
        rebuildSnapshot()
    }

    // Use the sidebar's exact identity so an Overview row opens the same packet scope as a normal click.
    func showSourceListSelectionFromOverview(_ selection: PacketSourceListSelection) {
        cancelPendingInspectorFilterApplication()
        sourceListFilterText = ""
        endpointStatisticsFilter = nil
        selectedSourceListSelection = selection
        workspaceMode = .packets
        selectedSidebar = .liveCapture
        rebuildSnapshot()
    }

    func selectInterface(_ identifier: String) {
        cancelPendingInspectorFilterApplication()
        selectedCaptureDeviceID = nil
        selectedSidebar = .interface(identifier)
        controller.selectInterface(identifier)
        rebuildSnapshot()
    }

    // Choose the device Start captures; nothing starts until Start is pressed.
    func selectCaptureDevice(_ device: PacketSourceDevice) {
        selectedCaptureDeviceID = device.id
        rebuildSnapshot()
    }

    func updateDisplayFilterText(_ text: String) {
        cancelPendingInspectorFilterApplication()
        displayFilterText = text
        if !isUsingSessionDocumentState {
            preferences.persistDisplayFilter(text)
        }
        rebuildSnapshot()
    }

    func clearDisplayFilter() {
        updateDisplayFilterText("")
    }

    func updateStructuredFilterGroup(_ group: PacketStructuredFilterGroup) {
        cancelPendingInspectorFilterApplication()
        structuredFilterGroup = PacketStructuredFilterGroup(filters: group.filters, operator: group.operator)
        selectedCustomFilterID = nil

        pendingDisplayFilterValidationWorkItem?.cancel()
        displayFilterValidationGeneration &+= 1
        if structuredFilterGroup.usesWiresharkFilter {
            filterMode = .wireshark
            let filter = structuredFilterGroup.filters[0]
            wiresharkFilterState.draftExpression = filter.normalizedText
            if filter.isEnabled, !filter.normalizedText.isEmpty {
                cancelWiresharkFilterEvaluation(clearMembership: false)
                wiresharkFilterState.isValidating = true
                let generation = displayFilterValidationGeneration
                let expression = filter.normalizedText
                let workItem = DispatchWorkItem { [weak self] in
                    self?.validateWiresharkFilterDraft(
                        expression,
                        generation: generation,
                        appliesAutomatically: true
                    )
                }
                pendingDisplayFilterValidationWorkItem = workItem
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: workItem)
            } else {
                cancelWiresharkFilterEvaluation(clearMembership: true)
                wiresharkFilterState = PacketWiresharkFilterState(draftExpression: filter.normalizedText)
            }
        } else {
            cancelWiresharkFilterEvaluation(clearMembership: true)
            filterMode = .builder
            wiresharkFilterState = PacketWiresharkFilterState()
        }

        if !isUsingSessionDocumentState {
            structuredFilterStore.save(structuredFilterGroup)
            preferences.persistFilterMode(filterMode)
            preferences.persistWiresharkFilterDraft(wiresharkFilterState.draftExpression)
        }
        rebuildSnapshot()
    }

    func setStructuredFilterVisible(_ isVisible: Bool) {
        guard isStructuredFilterVisible != isVisible else {
            return
        }

        cancelPendingInspectorFilterApplication()
        isStructuredFilterVisible = isVisible
        if !isVisible {
            cancelWiresharkFilterEvaluation(clearMembership: true)
        }
        if !isUsingSessionDocumentState {
            preferences.persistStructuredFilterVisible(isVisible)
        }
        rebuildSnapshot()
        if isVisible, filterMode == .wireshark {
            reapplyWiresharkFilterIfNeeded()
        }
    }

    func setFilterMode(_ mode: PacketFilterMode) {
        guard filterMode != mode else {
            if !isStructuredFilterVisible {
                setStructuredFilterVisible(true)
            }
            return
        }

        cancelWiresharkFilterEvaluation(clearMembership: true)
        filterMode = mode
        isStructuredFilterVisible = true
        if !isUsingSessionDocumentState {
            preferences.persistFilterMode(mode)
            preferences.persistStructuredFilterVisible(true)
        }
        rebuildSnapshot()
        if mode == .wireshark {
            reapplyWiresharkFilterIfNeeded()
        }
    }

    func updateWiresharkFilterDraft(_ expression: String) {
        cancelPendingInspectorFilterApplication()
        structuredFilterGroup = .wireshark(expression: expression)
        filterMode = .wireshark
        wiresharkFilterState.draftExpression = expression
        wiresharkFilterState.isValidating = true
        if !isUsingSessionDocumentState {
            structuredFilterStore.save(structuredFilterGroup)
            preferences.persistFilterMode(.wireshark)
            preferences.persistWiresharkFilterDraft(expression)
        }
        pendingDisplayFilterValidationWorkItem?.cancel()
        displayFilterValidationGeneration &+= 1
        let generation = displayFilterValidationGeneration
        let workItem = DispatchWorkItem { [weak self] in
            self?.validateWiresharkFilterDraft(
                expression,
                generation: generation,
                appliesAutomatically: false
            )
        }
        pendingDisplayFilterValidationWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: workItem)
        rebuildSnapshot()
    }

    func applyWiresharkFilter(completion: ((Bool) -> Void)? = nil) {
        guard let finish = trackRequest({ (result: Result<Bool, Error>) in completion?((try? result.get()) ?? false) }) else { return }
        let completion: ((Bool) -> Void)? = { finish(.success($0)) }
        cancelWiresharkFilterEvaluation(clearMembership: false)
        let generation = displayFilterValidationGeneration
        // Disabled rows retain their draft while applying an empty filter.
        let expression = structuredFilterGroup.wiresharkExpression ?? wiresharkFilterState.draftExpression
        wiresharkFilterState.isValidating = true
        rebuildSnapshot()
        controller.validateDisplayFilter(expression) { [weak self] validation in
            DispatchQueue.main.async {
                guard let self, self.displayFilterValidationGeneration == generation else {
                    completion?(false)
                    return
                }
                self.wiresharkFilterState.isValidating = false
                self.wiresharkFilterState.validation = validation
                guard validation.isApplicable else {
                    self.rebuildSnapshot()
                    completion?(false)
                    return
                }
                self.evaluateWiresharkFilter(
                    validation.normalizedExpression,
                    validation: validation,
                    completion: { didApply, _ in completion?(didApply) }
                )
            }
        }
    }

    // Validate an inspector-row expression before replacing every active table-filter scope.
    func applyInspectorFilter(
        _ request: PacketInspectorFilterRequest,
        completion: ((Bool, String?) -> Void)? = nil
    ) {
        guard let finish = trackRequest({ (result: Result<(Bool, String?), Error>) in
            switch result {
            case .success(let value): completion?(value.0, value.1)
            case .failure: completion?(false, nil)
            }
        }) else { return }
        let completion: ((Bool, String?) -> Void)? = { finish(.success(($0, $1))) }
        cancelWiresharkFilterEvaluation(clearMembership: false)

        guard let expression = request.displayFilterExpression else {
            guard let nativeFilter = request.nativeFilter else {
                completion?(false, "The selected packet detail cannot be represented as a filter.")
                return
            }
            commitInspectorNativeFilter(nativeFilter)
            completion?(true, nil)
            return
        }

        let validationGeneration = displayFilterValidationGeneration
        let applicationGeneration = inspectorFilterApplicationGeneration
        let ingestState = controller.snapshot.packetIngestState
        pendingInspectorFilterApplicationGeneration = applicationGeneration
        pendingInspectorFilterBackingIdentity = ingestState.backingIdentity
        pendingInspectorFilterPacketLineageRevision = ingestState.packetLineageRevision
        wiresharkFilterState.draftExpression = expression
        wiresharkFilterState.isValidating = true
        rebuildSnapshot()
        controller.validateDisplayFilter(expression) { [weak self] validation in
            DispatchQueue.main.async {
                guard let self,
                      self.displayFilterValidationGeneration == validationGeneration,
                      self.isCurrentInspectorFilterApplication(applicationGeneration) else {
                    completion?(false, nil)
                    return
                }

                self.wiresharkFilterState.isValidating = false
                self.wiresharkFilterState.validation = validation
                guard validation.isApplicable else {
                    self.pendingInspectorFilterApplicationGeneration = nil
                    self.pendingInspectorFilterBackingIdentity = nil
                    self.pendingInspectorFilterPacketLineageRevision = nil
                    if let nativeFilter = request.nativeFilter {
                        self.commitInspectorNativeFilter(nativeFilter)
                        completion?(true, nil)
                    } else {
                        self.rebuildSnapshot()
                        completion?(false, self.displayFilterFailureMessage(for: validation))
                    }
                    return
                }

                self.evaluateWiresharkFilter(
                    validation.normalizedExpression,
                    validation: validation,
                    application: .inspector(
                        nativeFallback: request.nativeFilter,
                        generation: applicationGeneration
                    ),
                    completion: completion
                )
            }
        }
    }

    func toggleQuickFilter(_ id: PacketQuickFilterID) {
        cancelPendingInspectorFilterApplication()
        quickFilterService.toggle(id)
        rebuildSnapshot(selectsFirstVisiblePacketAfterFiltering: true)
    }

    func resetQuickFilters() {
        cancelPendingInspectorFilterApplication()
        quickFilterService.apply(.all)
        rebuildSnapshot(clearsSelectedPacket: true)
    }

    // Select the closest sidebar scope while the endpoint filter keeps the packet match exact.
    @discardableResult
    func showRelatedPackets(forEndpoint rowID: EndpointStatisticsRow.ID) -> PacketSourceListSelection {
        cancelPendingInspectorFilterApplication()
        sourceListFilterText = ""
        endpointStatisticsFilter = rowID
        selectedSourceListSelection = sourceListSelection(forEndpoint: rowID)
        workspaceMode = .packets
        if case .view = selectedSidebar {
            selectedSidebar = .liveCapture
        }
        rebuildSnapshot(selectsFirstVisiblePacketAfterFiltering: true)
        return selectedSourceListSelection
    }

    private func sourceListSelection(forEndpoint rowID: EndpointStatisticsRow.ID) -> PacketSourceListSelection {
        let exactSelection: PacketSourceListSelection
        switch rowID.group {
        case .apps:
            exactSelection = .app(PacketSourceClientKey(rawValue: rowID.key))
        case .domains:
            exactSelection = .domain(PacketSourceDomainKey(rawValue: rowID.key, isMissingDomain: false))
        case .ipv4, .ipv6:
            exactSelection = .ipAddress(PacketSourceIPAddressKey(rawValue: rowID.key))
        case .tcp, .udp:
            return .allPackets
        }

        if snapshot.sourceListSnapshot.contains(selection: exactSelection) {
            return exactSelection
        }
        return rowID.group == .apps ? .apps : .domains
    }

    func clearEndpointStatisticsFilter() {
        guard endpointStatisticsFilter != nil else {
            return
        }

        endpointStatisticsFilter = nil
        rebuildSnapshot()
    }

    func packetSummariesForEndpointStatistics(_ identifiers: [PacketSummary.ID]) -> [PacketSummary] {
        let ingestState = controller.snapshot.packetIngestState
        if selectedSourceListSelection == .saved {
            return savedPacketService.packets(withIDs: identifiers)
        }

        // Live append batches normally resolve from the indexed ingest state, so avoid rescanning saved packets.
        var activePackets: [PacketSummary] = []
        activePackets.reserveCapacity(identifiers.count)
        for identifier in identifiers {
            guard let packet = ingestState.packet(withID: identifier) else {
                return identifiers.compactMap { identifier in
                    ingestState.packet(withID: identifier) ?? savedPacketService.packet(withID: identifier)
                }
            }
            activePackets.append(packet)
        }
        return activePackets
    }

    // Statistics recovery must read the workspace directly because the rendered snapshot is coalesced.
    func currentPacketIngestStateForEndpointStatistics() -> PacketIngestState {
        controller.snapshot.packetIngestState
    }

    // Save the current structured filter group as a reusable custom titlebar filter.
    @discardableResult
    func saveCustomFilter(name: String, group: PacketStructuredFilterGroup) throws -> PacketCustomFilter {
        let normalizedGroup = PacketStructuredFilterGroup(filters: group.filters, operator: group.operator)
        let savedFilter: PacketCustomFilter
        if let expression = normalizedGroup.wiresharkExpression {
            savedFilter = try customFilterService.save(
                name: name,
                mode: .wireshark,
                group: .default,
                wiresharkExpression: expression
            )
        } else {
            savedFilter = try customFilterService.save(name: name, group: normalizedGroup)
        }
        selectedCustomFilterID = savedFilter.id
        rebuildSnapshot()
        return savedFilter
    }

    @discardableResult
    func saveWiresharkCustomFilter(name: String) throws -> PacketCustomFilter {
        let expression = wiresharkFilterState.appliedExpression
        let savedFilter = try customFilterService.save(
            name: name,
            mode: .wireshark,
            group: .default,
            wiresharkExpression: expression
        )
        selectedCustomFilterID = savedFilter.id
        rebuildSnapshot()
        return savedFilter
    }

    // Toggle or replace the structured filter editor with a saved custom filter.
    func applyCustomFilter(id: PacketCustomFilter.ID) {
        guard let filter = customFilterService.filter(id: id) else {
            return
        }

        if isStructuredFilterVisible, selectedCustomFilterID == filter.id {
            isStructuredFilterVisible = false
            cancelWiresharkFilterEvaluation(clearMembership: true)
            if !isUsingSessionDocumentState {
                preferences.persistStructuredFilterVisible(false)
            }
            rebuildSnapshot()
            return
        }

        cancelWiresharkFilterEvaluation(clearMembership: filter.mode == .builder)
        filterMode = filter.mode
        selectedCustomFilterID = filter.id
        if !isStructuredFilterVisible {
            isStructuredFilterVisible = true
        }
        switch filter.mode {
        case .builder:
            structuredFilterGroup = PacketStructuredFilterGroup(filters: filter.group.filters, operator: filter.group.operator)
            if !isUsingSessionDocumentState {
                structuredFilterStore.save(structuredFilterGroup)
            }
        case .wireshark:
            let expression = filter.wiresharkExpression ?? ""
            structuredFilterGroup = .wireshark(expression: expression)
            wiresharkFilterState.draftExpression = expression
            if !isUsingSessionDocumentState {
                structuredFilterStore.save(structuredFilterGroup)
                preferences.persistWiresharkFilterDraft(expression)
            }
        }
        if !isUsingSessionDocumentState {
            preferences.persistStructuredFilterVisible(true)
            preferences.persistFilterMode(filter.mode)
        }
        rebuildSnapshot()
        if filter.mode == .wireshark {
            applyWiresharkFilter()
        }
    }

    // Rename a saved custom filter and refresh titlebar render models.
    func renameCustomFilter(id: PacketCustomFilter.ID, name: String) throws {
        try customFilterService.rename(id: id, name: name)
        captureWorkspace.publishChange()
        rebuildSnapshot()
    }

    // Replace a saved filter only with the matching editor mode so its payload stays valid.
    func overrideCustomFilter(id: PacketCustomFilter.ID, group: PacketStructuredFilterGroup) throws {
        let replacementGroup = PacketStructuredFilterGroup(filters: group.filters, operator: group.operator)
        let replacementMode: PacketFilterMode = replacementGroup.usesWiresharkFilter ? .wireshark : .builder
        guard customFilterService.filter(id: id)?.mode == replacementMode else {
            return
        }
        if let expression = replacementGroup.wiresharkExpression {
            try customFilterService.update(
                id: id,
                mode: .wireshark,
                group: .default,
                wiresharkExpression: expression
            )
        } else {
            try customFilterService.updateGroup(id: id, group: replacementGroup)
        }
        structuredFilterGroup = replacementGroup
        if !isUsingSessionDocumentState {
            structuredFilterStore.save(replacementGroup)
        }
        selectedCustomFilterID = id
        rebuildSnapshot()
    }

    // Replace only a Wireshark saved filter so builder payloads cannot be erased across modes.
    func overrideWiresharkCustomFilter(id: PacketCustomFilter.ID) throws {
        guard customFilterService.filter(id: id)?.mode == .wireshark else {
            return
        }
        try customFilterService.update(
            id: id,
            mode: .wireshark,
            group: .default,
            wiresharkExpression: wiresharkFilterState.appliedExpression
        )
        selectedCustomFilterID = id
        rebuildSnapshot()
    }

    // Duplicate a saved custom filter without changing the active structured filter group.
    func duplicateCustomFilter(id: PacketCustomFilter.ID) throws {
        _ = try customFilterService.duplicate(id: id)
        captureWorkspace.publishChange()
        rebuildSnapshot()
    }

    // Delete a saved custom filter while leaving any currently applied structured group intact.
    func deleteCustomFilter(id: PacketCustomFilter.ID) throws {
        try customFilterService.delete(id: id)
        if selectedCustomFilterID == id {
            selectedCustomFilterID = nil
        }
        captureWorkspace.publishChange()
        rebuildSnapshot()
    }

    private func validateWiresharkFilterDraft(
        _ expression: String,
        generation: UInt64,
        appliesAutomatically: Bool
    ) {
        controller.validateDisplayFilter(expression) { [weak self] validation in
            DispatchQueue.main.async {
                guard let self,
                      self.displayFilterValidationGeneration == generation,
                      self.wiresharkFilterState.draftExpression == expression else {
                    return
                }
                self.pendingDisplayFilterValidationWorkItem = nil
                self.wiresharkFilterState.isValidating = false
                self.wiresharkFilterState.validation = validation
                guard appliesAutomatically,
                      validation.isApplicable,
                      self.isStructuredFilterVisible,
                      self.filterMode == .wireshark else {
                    self.rebuildSnapshot()
                    return
                }
                self.evaluateWiresharkFilter(
                    validation.normalizedExpression,
                    validation: validation
                )
            }
        }
    }

    private func reapplyWiresharkFilterIfNeeded() {
        let expression = wiresharkFilterState.appliedExpression
        guard isStructuredFilterVisible,
              filterMode == .wireshark else {
            return
        }
        if wiresharkFilterState.draftExpression != expression {
            applyWiresharkFilter()
            return
        }
        guard !expression.isEmpty else {
            if !wiresharkFilterState.draftExpression.isEmpty {
                applyWiresharkFilter()
            }
            return
        }
        evaluateWiresharkFilter(
            expression,
            validation: DisplayFilterValidation(normalizedExpression: expression, status: .valid)
        )
    }

    private func commitInspectorWiresharkFilter(
        expression: String,
        validation: DisplayFilterValidation,
        membership: PacketWiresharkFilterMembership,
        packetLineageRevision: UInt64
    ) {
        resetFilteringScopesForInspectorRequest()
        structuredFilterGroup = .wireshark(expression: expression)
        filterMode = .wireshark
        isStructuredFilterVisible = true
        wiresharkFilterMembership = membership
        wiresharkFilterMembershipLineageRevision = packetLineageRevision
        var state = PacketWiresharkFilterState(draftExpression: expression)
        state.validation = validation
        state.appliedExpression = expression
        state.evaluatedPacketCount = membership.evaluatedPacketCount
        state.totalPacketCount = membership.evaluatedPacketCount
        wiresharkFilterState = state
        persistInspectorFilterReplacement()
        rebuildSnapshot()
    }

    private func commitInspectorNativeFilter(_ filter: PacketStructuredFilter) {
        cancelWiresharkFilterEvaluation(clearMembership: true)
        resetFilteringScopesForInspectorRequest()
        structuredFilterGroup = PacketStructuredFilterGroup(filters: [filter], operator: .and)
        filterMode = .builder
        isStructuredFilterVisible = true
        wiresharkFilterState = PacketWiresharkFilterState()
        persistInspectorFilterReplacement()
        rebuildSnapshot()
    }

    private func resetFilteringScopesForInspectorRequest() {
        selectedSourceListSelection = .allPackets
        workspaceMode = .packets
        displayFilterText = ""
        quickFilterService.apply(.all)
        endpointStatisticsFilter = nil
        selectedCustomFilterID = nil
    }

    private func persistInspectorFilterReplacement() {
        guard !isUsingSessionDocumentState else {
            return
        }
        preferences.persistDisplayFilter(displayFilterText)
        preferences.persistStructuredFilterVisible(isStructuredFilterVisible)
        preferences.persistFilterMode(filterMode)
        preferences.persistWiresharkFilterDraft(wiresharkFilterState.draftExpression)
        structuredFilterStore.save(structuredFilterGroup)
    }

    // Keep the old membership visible until the complete replacement result is ready.
    private func evaluateWiresharkFilter(
        _ expression: String,
        validation: DisplayFilterValidation,
        application: WiresharkFilterApplication = .activeEditor,
        completion: ((Bool, String?) -> Void)? = nil
    ) {
        if case .activeEditor = application {
            guard isStructuredFilterVisible, filterMode == .wireshark else {
                completion?(false, nil)
                return
            }
        } else if !isCurrentInspectorFilterApplication(application) {
            completion?(false, nil)
            return
        }

        if expression.isEmpty {
            cancelWiresharkFilterEvaluation(clearMembership: true)
            wiresharkFilterState.validation = validation
            wiresharkFilterState.appliedExpression = ""
            rebuildSnapshot()
            completion?(true, nil)
            return
        }

        let ingestState = controller.snapshot.packetIngestState
        let key = displayFilterCacheKey(expression: expression, ingestState: ingestState)
        var entry = displayFilterResultCache.entry(for: key) ?? PacketDisplayFilterCacheEntry()
        let unknownPacketIDs = entry.unknownPacketIDs(in: ingestState)
        if unknownPacketIDs.isEmpty {
            displayFilterEvaluationGeneration &+= 1
            let membership = entry.membership(
                generation: displayFilterEvaluationGeneration,
                expression: expression
            )
            switch application {
            case .activeEditor:
                wiresharkFilterMembership = membership
                wiresharkFilterMembershipLineageRevision = ingestState.packetLineageRevision
                wiresharkFilterState.validation = validation
                wiresharkFilterState.appliedExpression = expression
                wiresharkFilterState.isApplying = false
                wiresharkFilterState.evaluatedPacketCount = ingestState.packets.count
                wiresharkFilterState.totalPacketCount = ingestState.packets.count
                rebuildSnapshot()
            case .inspector:
                pendingInspectorFilterApplicationGeneration = nil
                pendingInspectorFilterBackingIdentity = nil
                pendingInspectorFilterPacketLineageRevision = nil
                commitInspectorWiresharkFilter(
                    expression: expression,
                    validation: validation,
                    membership: membership,
                    packetLineageRevision: ingestState.packetLineageRevision
                )
            }
            completion?(true, nil)
            return
        }

        displayFilterEvaluationCancellationToken?.cancel()
        displayFilterEvaluationGeneration &+= 1
        let generation = displayFilterEvaluationGeneration
        let cancellationToken = DisplayFilterEvaluationCancellationToken()
        displayFilterEvaluationCancellationToken = cancellationToken
        displayFilterEvaluationBackingIdentity = ingestState.backingIdentity
        displayFilterEvaluationPacketLineageRevision = ingestState.packetLineageRevision
        wiresharkFilterState.validation = validation
        wiresharkFilterState.isApplying = true
        wiresharkFilterState.evaluatedPacketCount = 0
        wiresharkFilterState.totalPacketCount = unknownPacketIDs.count
        rebuildSnapshot()

        controller.evaluateDisplayFilter(
            expression,
            generation: generation,
            packetIDs: unknownPacketIDs,
            cancellationToken: cancellationToken,
            progress: { [weak self] batch in
                DispatchQueue.main.async {
                    guard let self,
                          self.isCurrentDisplayFilterEvaluation(
                            generation: generation,
                            backingIdentity: ingestState.backingIdentity,
                            packetLineageRevision: ingestState.packetLineageRevision
                          ),
                          batch.generation == generation,
                          self.isCurrentInspectorFilterApplication(application) else {
                        return
                    }
                    self.wiresharkFilterState.evaluatedPacketCount = min(
                        self.wiresharkFilterState.evaluatedPacketCount + batch.evaluatedPacketIDs.count,
                        self.wiresharkFilterState.totalPacketCount
                    )
                    let evaluatedCount = self.wiresharkFilterState.evaluatedPacketCount
                    if evaluatedCount == self.wiresharkFilterState.totalPacketCount
                        || evaluatedCount % 1_024 < batch.evaluatedPacketIDs.count {
                        self.rebuildSnapshot()
                    }
                }
            },
            completion: { [weak self] result in
                DispatchQueue.main.async {
                    guard let self,
                          self.isCurrentDisplayFilterEvaluation(
                            generation: generation,
                            backingIdentity: ingestState.backingIdentity,
                            packetLineageRevision: ingestState.packetLineageRevision
                          ),
                          self.isCurrentInspectorFilterApplication(application) else {
                        completion?(false, nil)
                        return
                    }
                    self.displayFilterEvaluationCancellationToken = nil
                    self.displayFilterEvaluationBackingIdentity = nil
                    self.displayFilterEvaluationPacketLineageRevision = nil
                    self.wiresharkFilterState.isApplying = false
                    switch result {
                    case .failure(let error):
                        let message = (error as? TCPViewerCoreError)?.message ?? error.localizedDescription
                        self.wiresharkFilterState.validation = DisplayFilterValidation(
                            normalizedExpression: expression,
                            status: .unavailable,
                            diagnostics: [DisplayFilterDiagnostic(
                                severity: .error,
                                message: message
                            )]
                        )
                        self.clearPendingInspectorFilterApplication(application)
                        if case .inspector(let nativeFallback, _) = application,
                           let nativeFallback {
                            self.commitInspectorNativeFilter(nativeFallback)
                            completion?(true, nil)
                        } else {
                            self.rebuildSnapshot()
                            completion?(false, message)
                        }
                    case .success(let batch):
                        entry.record(batch: batch, packetIndexByID: ingestState.packetIndexByID)
                        self.displayFilterResultCache.store(entry, for: key)
                        let membership = entry.membership(
                            generation: generation,
                            expression: expression
                        )
                        switch application {
                        case .activeEditor:
                            self.wiresharkFilterMembership = membership
                            self.wiresharkFilterMembershipLineageRevision = ingestState.packetLineageRevision
                            self.wiresharkFilterState.appliedExpression = expression
                            self.wiresharkFilterState.evaluatedPacketCount = unknownPacketIDs.count
                            self.wiresharkFilterState.totalPacketCount = unknownPacketIDs.count
                            self.rebuildSnapshot()
                        case .inspector:
                            self.clearPendingInspectorFilterApplication(application)
                            self.commitInspectorWiresharkFilter(
                                expression: expression,
                                validation: validation,
                                membership: membership,
                                packetLineageRevision: ingestState.packetLineageRevision
                            )
                        }
                        completion?(true, nil)
                        self.evaluateNewPacketsForActiveWiresharkFilterIfNeeded()
                    }
                }
            }
        )
    }

    private func evaluateNewPacketsForActiveWiresharkFilterIfNeeded() {
        guard isStructuredFilterVisible,
              filterMode == .wireshark,
              !wiresharkFilterState.isApplying,
              !wiresharkFilterState.appliedExpression.isEmpty else {
            return
        }
        let ingestState = controller.snapshot.packetIngestState
        let key = displayFilterCacheKey(expression: wiresharkFilterState.appliedExpression, ingestState: ingestState)
        let entry = displayFilterResultCache.entry(for: key) ?? PacketDisplayFilterCacheEntry()
        guard !entry.unknownPacketIDs(in: ingestState, limit: 1).isEmpty else {
            return
        }
        evaluateWiresharkFilter(
            wiresharkFilterState.appliedExpression,
            validation: wiresharkFilterState.validation
        )
    }

    private func displayFilterCacheKey(
        expression: String,
        ingestState: PacketIngestState
    ) -> PacketDisplayFilterCacheKey {
        PacketDisplayFilterCacheKey(
            backingIdentity: ingestState.backingIdentity ?? ingestState.source?.rawValue ?? "empty",
            packetLineageRevision: ingestState.packetLineageRevision,
            expression: expression,
            dissectionRevision: "\(PacketDisplayFilterCacheKey.dissectionRevision)-\(ingestState.dissectionRevision)"
        )
    }

    private func displayFilterFailureMessage(for validation: DisplayFilterValidation) -> String {
        validation.diagnostics.first(where: { $0.severity == .error })?.message
            ?? validation.diagnostics.first?.message
            ?? "Wireshark could not apply the selected packet detail as a display filter."
    }

    private func isCurrentInspectorFilterApplication(_ generation: UInt64) -> Bool {
        inspectorFilterApplicationGeneration == generation
            && pendingInspectorFilterApplicationGeneration == generation
            && pendingInspectorFilterBackingIdentity == controller.snapshot.packetIngestState.backingIdentity
            && pendingInspectorFilterPacketLineageRevision == controller.snapshot.packetIngestState.packetLineageRevision
    }

    private func isCurrentDisplayFilterEvaluation(
        generation: UInt64,
        backingIdentity: String?,
        packetLineageRevision: UInt64
    ) -> Bool {
        let ingestState = controller.snapshot.packetIngestState
        return displayFilterEvaluationGeneration == generation
            && displayFilterEvaluationBackingIdentity == backingIdentity
            && displayFilterEvaluationPacketLineageRevision == packetLineageRevision
            && ingestState.backingIdentity == backingIdentity
            && ingestState.packetLineageRevision == packetLineageRevision
    }

    private func isCurrentInspectorFilterApplication(_ application: WiresharkFilterApplication) -> Bool {
        switch application {
        case .activeEditor:
            return true
        case .inspector(_, let generation):
            return isCurrentInspectorFilterApplication(generation)
        }
    }

    private func clearPendingInspectorFilterApplication(_ application: WiresharkFilterApplication) {
        guard case .inspector(_, let generation) = application,
              isCurrentInspectorFilterApplication(generation) else {
            return
        }
        pendingInspectorFilterApplicationGeneration = nil
        pendingInspectorFilterBackingIdentity = nil
        pendingInspectorFilterPacketLineageRevision = nil
    }

    private func cancelPendingInspectorFilterApplication() {
        guard pendingInspectorFilterApplicationGeneration != nil else {
            return
        }
        cancelWiresharkFilterEvaluation(clearMembership: false)
    }

    private func cancelWiresharkFilterEvaluation(clearMembership: Bool) {
        inspectorFilterApplicationGeneration &+= 1
        pendingInspectorFilterApplicationGeneration = nil
        pendingInspectorFilterBackingIdentity = nil
        pendingInspectorFilterPacketLineageRevision = nil
        pendingDisplayFilterValidationWorkItem?.cancel()
        pendingDisplayFilterValidationWorkItem = nil
        displayFilterValidationGeneration &+= 1
        displayFilterEvaluationGeneration &+= 1
        displayFilterEvaluationCancellationToken?.cancel()
        displayFilterEvaluationCancellationToken = nil
        displayFilterEvaluationBackingIdentity = nil
        displayFilterEvaluationPacketLineageRevision = nil
        wiresharkFilterState.isValidating = false
        wiresharkFilterState.isApplying = false
        wiresharkFilterState.evaluatedPacketCount = 0
        wiresharkFilterState.totalPacketCount = 0
        if clearMembership {
            wiresharkFilterMembership = nil
            wiresharkFilterMembershipLineageRevision = nil
            // Each evaluation owns its cancellation token; another pane may use the same native filter.
        }
    }

    // Clear the capture and presentation caches, then refresh memory after native cleanup finishes.
    func clearPackets() {
        paneSelection.select(nil)
        #if DEBUG
        logClearMemorySnapshot("before")
        #endif
        cancelWiresharkFilterEvaluation(clearMembership: true)
        cancelActivePacketTableFilterJob()
        endpointStatisticsFilter = nil
        controller.clearPackets { [weak self] in
            // Even synchronous clears must wait for the empty snapshot to release the table's rows.
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.isClosed else { return }
                self.statusMetricsService.sampleNow()
            }
        }
        packetTableContentCache.reset()
        sourceListService.reset()
        rebuildSnapshot()
        #if DEBUG
        logClearMemorySnapshot("after")
        #endif
    }

    func clearTablePackets() {
        sourceListService.retainEmptyApp(snapshot.sourceListSnapshot.item(for: selectedSourceListSelection))
        let identifiers: [PacketSummary.ID]
        if case .app = selectedSourceListSelection {
            identifiers = packetIDs(matching: selectedSourceListSelection)
        } else {
            identifiers = snapshot.packetRows.map(\.id)
        }
        deletePackets(identifiers)
    }

    func pinPacket(_ identifier: PacketSummary.ID, kind: PacketPinCreationKind, clickedColumn: PacketTableColumnRole) {
        guard let packet = packet(withID: identifier),
              let pin = try? pinService.upsertPin(from: packet, kind: kind, clickedColumn: clickedColumn) else {
            return
        }

        selectAfterPinning([pin])
    }

    func pinAppPackets(_ identifiers: [PacketSummary.ID]) {
        let pins = identifiers.compactMap { identifier -> PacketPin? in
            guard let packet = packet(withID: identifier),
                  let identity = PacketSourceListClassifier.clientIdentity(for: packet) else {
                return nil
            }
            return try? pinService.upsertClientPin(identity)
        }
        selectAfterPinning(pins)
    }

    func pinSourceListItems(_ targets: [PacketSourceListPinTarget]) {
        let pins = targets.compactMap { target -> PacketPin? in
            switch target {
            case .client(let identity):
                return try? pinService.upsertClientPin(identity)
            case .domain(let identity):
                return try? pinService.upsertDomainPin(identity)
            }
        }
        selectAfterPinning(pins)
    }

    func savePackets(_ identifiers: [PacketSummary.ID]) {
        let packets = packets(withIDs: identifiers)
        let activePacketIDs = Set(controller.snapshot.packetIngestState.packets.map(\.id))
        let backingIdentity = identifiers.allSatisfy { activePacketIDs.contains($0) }
            ? controller.snapshot.packetIngestState.backingIdentity
            : nil
        guard !packets.isEmpty, (try? savedPacketService.save(packets, backingIdentity: backingIdentity)) != nil else {
            return
        }

        captureWorkspace.publishChange()
        rebuildSnapshot()
    }

    // Apply one immutable mutation to active and saved copies, then refresh the visible rows once.
    func applyTextStyleMutation(
        _ mutation: PacketTextStyleMutation,
        toPackets identifiers: [PacketSummary.ID]
    ) {
        let packetIDs = Set(identifiers)
        guard !packetIDs.isEmpty else {
            return
        }

        let targets = packetAnnotationMutationTargets(for: packetIDs)

        do {
            _ = try savedPacketService.applyTextStyleMutation(mutation, packetIDs: targets.savedPacketIDs)
        } catch {
            packetExportService.presentFailure(error, title: "Style Update Failed")
            return
        }
        controller.applyTextStyleMutation(mutation, packetIDs: targets.activePacketIDs)
        captureWorkspace.publishChange()
        rebuildSnapshot()
    }

    // Store one sanitized comment in both active and matching saved packet copies.
    func setPacketComment(_ comment: String, onPackets identifiers: [PacketSummary.ID]) {
        let sanitizedComment = PacketComment.sanitized(comment)
        let packetIDs = Set(identifiers)
        guard !sanitizedComment.isEmpty, !packetIDs.isEmpty else {
            return
        }

        let targets = packetAnnotationMutationTargets(for: packetIDs)
        do {
            _ = try savedPacketService.setCustomComment(
                sanitizedComment,
                packetIDs: targets.savedPacketIDs
            )
        } catch {
            packetExportService.presentFailure(error, title: "Comment Update Failed")
            return
        }
        controller.setCustomComment(sanitizedComment, packetIDs: targets.activePacketIDs)
        captureWorkspace.publishChange()
        rebuildSnapshot()
    }

    private func packetAnnotationMutationTargets(
        for packetIDs: Set<PacketSummary.ID>
    ) -> (savedPacketIDs: Set<PacketSummary.ID>, activePacketIDs: Set<PacketSummary.ID>) {
        let ingestState = controller.snapshot.packetIngestState
        let matchingCurrentSavedIDs = Set(savedPacketService.records().compactMap { record -> PacketSummary.ID? in
            guard packetIDs.contains(record.packet.id),
                  record.backingIdentity == ingestState.backingIdentity,
                  let activePacket = ingestState.packet(withID: record.packet.id),
                  activePacket.backsSavedPacket(record.packet) else {
                return nil
            }
            return record.packet.id
        })
        if selectedSourceListSelection == .saved {
            return (packetIDs, matchingCurrentSavedIDs)
        }
        return (matchingCurrentSavedIDs, packetIDs)
    }

    func deletePackets(_ identifiers: [PacketSummary.ID]) {
        let packetIDs = Set(identifiers)
        guard !packetIDs.isEmpty else {
            return
        }

        cancelPendingInspectorFilterApplication()
        let nextSelectionID = nextVisiblePacketIDAfterDeleting(packetIDs)
        if selectedSourceListSelection == .saved {
            guard (try? savedPacketService.deletePacketIDs(packetIDs)) != nil else {
                return
            }
        } else {
            controller.deletePackets(packetIDs)
            packetTableContentCache.reset()
        }

        if let nextSelectionID,
           controller.snapshot.packetIngestState.packet(withID: nextSelectionID) != nil {
            paneSelection.select(nextSelectionID)
        }
        captureWorkspace.publishChange()
        rebuildSnapshot()
    }

    private func deletePin(_ pinID: PacketPinID) {
        guard (try? pinService.deletePin(id: pinID)) != nil else {
            return
        }

        cancelPendingInspectorFilterApplication()
        if selectedSourceListSelection == .pinnedItem(pinID) {
            selectedSourceListSelection = .pinned
        }
        captureWorkspace.publishChange()
        rebuildSnapshot()
    }

    private func selectAfterPinning(_ pins: [PacketPin]) {
        let uniquePins = uniquePins(pins)
        guard !uniquePins.isEmpty else {
            return
        }

        cancelPendingInspectorFilterApplication()
        selectedSourceListSelection = uniquePins.count == 1 ? .pinnedItem(uniquePins[0].id) : .pinned
        workspaceMode = .packets
        captureWorkspace.publishChange()
        rebuildSnapshot()
    }

    private func uniquePins(_ pins: [PacketPin]) -> [PacketPin] {
        var seenIDs = Set<PacketPinID>()
        var uniquePins: [PacketPin] = []

        for pin in pins where seenIDs.insert(pin.id).inserted {
            uniquePins.append(pin)
        }

        return uniquePins
    }

    private func makeTCPViewSessionExportSnapshot() -> TCPViewSessionExportSnapshot {
        let ingestState = controller.snapshot.packetIngestState
        let documentState = controller.snapshot.documentState
        let sourceMetadata = TCPViewSessionSourceMetadata(
            fileName: documentState.fileURL?.lastPathComponent,
            filePath: documentState.fileURL?.path,
            format: documentState.format?.rawValue,
            packetCount: ingestState.totalPacketCount
        )

        return TCPViewSessionExportSnapshot(
            packets: ingestState.packets,
            source: ingestState.source,
            backingIdentity: ingestState.backingIdentity,
            importedFiles: ingestState.importedFiles,
            importedPacketReferenceByID: ingestState.importedPacketReferenceByID,
            pins: pinService.pins(),
            savedPackets: savedPacketService.records(),
            customFilters: customFilterService.filters(),
            quickFilterSelection: quickFilterService.selection,
            structuredFilterGroup: structuredFilterGroup,
            displayFilterText: displayFilterText,
            sourceListFilterText: sourceListFilterText,
            selectedPacketID: paneSelection.state.selectedPacketID,
            selectedSourceListSelection: selectedSourceListSelection,
            workspaceMode: workspaceMode,
            inspectorTab: inspectorTab,
            inspectorPlacement: inspectorPlacement,
            isInspectorVisible: isInspectorVisible,
            isStructuredFilterVisible: isStructuredFilterVisible,
            filterMode: filterMode,
            wiresharkExpression: wiresharkFilterState.appliedExpression.isEmpty
                ? nil
                : wiresharkFilterState.appliedExpression,
            tableColumnLayout: packetTableColumnLayoutStore.load(),
            sourceMetadata: sourceMetadata
        )
    }

    private func presentExportPanel(
        identifiers: [PacketSummary.ID],
        scopeName: String,
        format: CaptureFileFormat,
        requiresSavedBacking: Bool,
        attachedTo window: NSWindow?
    ) {
        do {
            let identifiers = try validatedExportPacketIDs(identifiers, requiresSavedBacking: requiresSavedBacking)
            guard !identifiers.isEmpty else {
                return
            }

            guard let destination = packetExportService.chooseDestination(scopeName: scopeName, format: format) else {
                return
            }

            let cancellationToken = PacketExportCancellationToken()
            let progressSheet = packetExportService.showProgressSheet(
                attachedTo: window,
                fileName: destination.url.lastPathComponent
            ) {
                cancellationToken.cancel()
            }

            exportPackets(
                identifiers,
                to: destination.url,
                format: destination.format,
                requiresSavedBacking: requiresSavedBacking,
                progress: { progress in
                    DispatchQueue.main.async {
                        progressSheet.update(progress)
                    }
                },
                shouldCancel: {
                    cancellationToken.isCancelled()
                }
            ) { [weak self] result in
                DispatchQueue.main.async {
                    progressSheet.dismiss()
                    if case .failure(let error) = result,
                       self?.isExportCancellation(error) != true {
                        self?.packetExportService.presentFailure(error)
                    }
                }
            }
        } catch {
            packetExportService.presentFailure(error)
        }
    }

    private func exportPackets(
        _ identifiers: [PacketSummary.ID],
        to url: URL,
        format: CaptureFileFormat,
        requiresSavedBacking: Bool,
        progress: PacketExportProgressHandler? = nil,
        shouldCancel: PacketExportCancellationCheck? = nil,
        completion: @escaping TCPViewerVoidCompletion
    ) {
        guard let completion = trackRequest(completion) else { return }
        do {
            let identifiers = try validatedExportPacketIDs(identifiers, requiresSavedBacking: requiresSavedBacking)
            guard !identifiers.isEmpty else {
                completion(.failure(TCPViewerCoreError(code: .offlineFileSaveFailed, message: "There are no packets to export.")))
                return
            }

            controller.exportPackets(
                withIDs: identifiers,
                to: url,
                format: format,
                metadata: packetExportMetadata(for: identifiers, prefersSavedPackets: requiresSavedBacking),
                progress: progress,
                shouldCancel: { [lifetimeCancellation] in lifetimeCancellation.isCancelled() || shouldCancel?() == true }
            ) { [weak self] result in
                if case .success = result {
                    self?.packetExportService.rememberDestination(url)
                }
                self?.rebuildSnapshot()
                completion(result)
            }
        } catch {
            completion(.failure(error))
        }
    }

    // Snapshot every selected style, including plain resets, before export leaves the main queue.
    private func packetExportMetadata(
        for identifiers: [PacketSummary.ID],
        prefersSavedPackets: Bool
    ) -> PacketExportMetadata {
        let ingestState = controller.snapshot.packetIngestState
        var savedPacketsByID: [PacketSummary.ID: PacketSummary] = [:]
        if prefersSavedPackets {
            for record in savedPacketService.records() where savedPacketsByID[record.packet.id] == nil {
                savedPacketsByID[record.packet.id] = record.packet
            }
        }
        var styles: [PacketSummary.ID: PacketTextStyle] = [:]
        var comments: [PacketSummary.ID: String] = [:]
        styles.reserveCapacity(identifiers.count)
        comments.reserveCapacity(identifiers.count)
        for identifier in identifiers {
            if let packet = savedPacketsByID[identifier] ?? ingestState.packet(withID: identifier) {
                styles[identifier] = packet.resolvedTextStyle
                if let comment = packet.resolvedComment {
                    comments[identifier] = comment
                }
            }
        }
        return PacketExportMetadata(textStylesByPacketID: styles, commentsByPacketID: comments)
    }

    private func validatedExportPacketIDs(
        _ identifiers: [PacketSummary.ID],
        requiresSavedBacking: Bool
    ) throws -> [PacketSummary.ID] {
        var activePacketsByID: [PacketSummary.ID: PacketSummary] = [:]
        for packet in controller.snapshot.packetIngestState.packets where activePacketsByID[packet.id] == nil {
            activePacketsByID[packet.id] = packet
        }
        let missingActiveIDs = identifiers.filter { activePacketsByID[$0] == nil }
        guard missingActiveIDs.isEmpty else {
            throw TCPViewerCoreError(code: .offlineFileSaveFailed, message: "Some selected packets are no longer available in the active capture.")
        }

        guard requiresSavedBacking else {
            return identifiers
        }

        guard let activeBackingIdentity = controller.snapshot.packetIngestState.backingIdentity else {
            throw TCPViewerCoreError(code: .offlineFileSaveFailed, message: "Saved packets from another session cannot be exported because their raw bytes are not available.")
        }

        var savedRecordsByPacketID: [PacketSummary.ID: SavedPacketRecord] = [:]
        for record in savedPacketService.records() where savedRecordsByPacketID[record.packet.id] == nil {
            savedRecordsByPacketID[record.packet.id] = record
        }
        for identifier in identifiers {
            guard let record = savedRecordsByPacketID[identifier],
                  record.backingIdentity == activeBackingIdentity,
                  let activePacket = activePacketsByID[identifier],
                  activePacket.backsSavedPacket(record.packet) else {
                throw TCPViewerCoreError(code: .offlineFileSaveFailed, message: "Saved packets from another session cannot be exported because their raw bytes are not available.")
            }
        }

        return identifiers
    }

    private func isExportCancellation(_ error: Error) -> Bool {
        (error as? TCPViewerCoreError)?.code == .operationCancelled
    }

    private func exportPacketIDs(matching selection: PacketSourceListSelection) throws -> [PacketSummary.ID] {
        switch selection {
        case .saved:
            let identifiers = savedPacketService.records().map(\.packet.id)
            return try validatedExportPacketIDs(identifiers, requiresSavedBacking: true)
        default:
            let pins = pinService.pins()
            let ingestState = controller.snapshot.packetIngestState
            return controller.snapshot.packetIngestState.packets.compactMap { packet in
                PacketSourceListPacketMatcher.matches(packet, selection: selection, pinnedItems: pins, ingestState: ingestState) ? packet.id : nil
            }
        }
    }

    private func exportScopeName(for selection: PacketSourceListSelection) -> String {
        let title = snapshot.sourceListSnapshot.item(for: selection)?.title ?? "Selection"
        return "TCPViewer-\(title)"
    }

    private func importedFileSelection(for fileURLs: [URL]) -> PacketSourceListSelection {
        let importedFiles = controller.snapshot.packetIngestState.importedFiles
        var importedFilesByURL: [URL: ImportedCaptureFile] = [:]
        for file in importedFiles {
            importedFilesByURL[file.url] = file
        }
        let requestedURLs = fileURLs
            .map(TCPViewerCaptureFileImportPolicy.standardizedFileURL)
            .filter(TCPViewerCaptureFileImportPolicy.isSupportedCaptureFileURL)

        for url in requestedURLs.reversed() {
            if let file = importedFilesByURL[url] {
                return .file(file.id)
            }
        }

        return importedFiles.last.map { .file($0.id) } ?? .allPackets
    }

    private func packetIDs(matching selection: PacketSourceListSelection) -> [PacketSummary.ID] {
        let pins = pinService.pins()
        let ingestState = controller.snapshot.packetIngestState
        return controller.snapshot.packetIngestState.packets.compactMap { packet in
            PacketSourceListPacketMatcher.matches(packet, selection: selection, pinnedItems: pins, ingestState: ingestState) ? packet.id : nil
        }
    }

    func updateCaptureFilterText(_ text: String) {
        controller.updateCaptureFilterText(text)
        rebuildSnapshot()
    }

    func applyRecentCaptureFilter(_ value: String) {
        controller.applyRecentCaptureFilter(value)
        rebuildSnapshot()
    }

    func validateCaptureFilter(completion: (() -> Void)? = nil) {
        controller.validateCaptureFilter { [weak self] in
            self?.rebuildSnapshot()
            completion?()
        }
    }

    func toggleLiveCapture(completion: (() -> Void)? = nil) {
        guard !isOffline, !isClosed else { completion?(); return }
        if snapshot.base.sessionState.canStop {
            controller.stopLiveCapture { [weak self] in
                self?.rebuildSnapshot()
                completion?()
            }
        } else {
            cancelWiresharkFilterEvaluation(clearMembership: true)
            restorePersistentDocumentState()
            controller.startLiveCapture { [weak self] in
                self?.rebuildSnapshot()
                completion?()
            }
        }
    }

    private func applyPluggedDevices() {
        let iPhones = (IOSDeviceMonitor.shared.inventory?.devices ?? []).map {
            PacketSourceDevice(id: $0.udid, name: $0.name, kind: $0.isIPad ? .iPad : .iPhone)
        }
        let androids = (AndroidDeviceMonitor.shared.inventory?.devices ?? []).map {
            PacketSourceDevice(id: $0.serial, name: $0.name, kind: .android)
        }
        sourceListService.updatePluggedDevices(iPhones + androids)
        rebuildSnapshot()
    }

    // Add a device to the capture, so All holds this Mac's traffic and every device's: an iPhone's rvi interface,
    // or with `packetStream`, an Android device's tcpdump read through adb (the capture then owns and closes it).
    // With nothing capturing yet, this Mac's interface starts first. Completes with the error, if any.
    func captureDevice(
        interfaceName: String,
        device: PacketSourceDevice,
        packetStream: FileHandle? = nil,
        completion: @escaping (TCPViewerCoreError?) -> Void
    ) {
        guard !isOffline, !isClosed else {
            try? packetStream?.close()
            completion(TCPViewerCoreError(
                code: .liveSessionStartFailed,
                message: "This tab shows a saved capture. Open a new tab to capture \(device.name)."
            ))
            return
        }
        let identifier = device.captureIdentifier
        if sourceListService.rememberDevice(device, interfaceID: identifier) {
            rebuildSnapshot()
        }
        let attach = { [weak self] in
            guard let self else {
                try? packetStream?.close()
                return
            }
            let attached: (TCPViewerCoreError?) -> Void = { [weak self] error in
                self?.rebuildSnapshot()
                completion(error)
            }
            if let packetStream {
                self.controller.attachLivePacketStream(interfaceName, fileHandle: packetStream, completion: attached)
            } else {
                self.controller.attachLiveInterface(interfaceName, recordedAs: identifier, completion: attached)
            }
        }
        guard !snapshot.base.sessionState.canStop else {
            attach()
            return
        }
        if let macInterface = macCaptureInterfaceID(), macInterface != snapshot.base.sessionState.selectedInterfaceID {
            selectInterface(macInterface)
        }
        cancelWiresharkFilterEvaluation(clearMembership: true)
        restorePersistentDocumentState()
        controller.startLiveCapture { [weak self] in
            guard let self else { return }
            self.rebuildSnapshot()
            let session = self.snapshot.base.sessionState
            guard session.canStop else {
                try? packetStream?.close()
                completion(session.lastError ?? TCPViewerCoreError(code: .liveSessionStartFailed, message: "This Mac's capture didn't start."))
                return
            }
            attach()
        }
    }

    /// Stops capturing one device; this Mac's capture and the other devices carry on.
    func stopDeviceCapture(interfaceName: String) {
        controller.detachLiveInterface(interfaceName) { [weak self] _ in
            self?.rebuildSnapshot()
        }
    }

    /// Shows the device's packets once they arrive.
    func showDevicePackets(_ device: PacketSourceDevice) {
        selectSourceListWhenAvailable(.device(device.captureIdentifier, .allPackets))
    }

    // This Mac's own interface for a capture that devices join: the current one unless it's a device's,
    // else the default route, else any capturable interface.
    private func macCaptureInterfaceID() -> String? {
        let session = snapshot.base.sessionState
        let candidates = session.interfaceInventory.filter { $0.isSelectable && !DeviceCaptureInterface.isDevice($0.id) }
        if let selected = session.selectedInterfaceID, candidates.contains(where: { $0.id == selected }) {
            return selected
        }
        if let route = session.activeInterfaceID, candidates.contains(where: { $0.id == route }) {
            return route
        }
        return candidates.first?.id
    }

    func pauseLiveCapture(completion: (() -> Void)? = nil) {
        guard !isOffline, !isClosed else { completion?(); return }
        controller.pauseLiveCapture { [weak self] in
            self?.rebuildSnapshot()
            completion?()
        }
    }

    func resumeLiveCapture(completion: (() -> Void)? = nil) {
        guard !isOffline, !isClosed else { completion?(); return }
        controller.resumeLiveCapture { [weak self] in
            self?.rebuildSnapshot()
            completion?()
        }
    }

    func stopLiveCapture(completion: (() -> Void)? = nil) {
        guard !isOffline, !isClosed else { completion?(); return }
        controller.stopLiveCapture { [weak self] in
            self?.rebuildSnapshot()
            completion?()
        }
    }

    func openDocument(at fileURL: URL, completion: (() -> Void)? = nil) {
        cancelWiresharkFilterEvaluation(clearMembership: true)
        endpointStatisticsFilter = nil
        let standardizedURL = TCPViewerCaptureFileImportPolicy.standardizedFileURL(fileURL)
        let isSessionFile = TCPViewerCaptureFileImportPolicy.isSessionFileURL(standardizedURL)
        controller.openDocument(at: fileURL) { [weak self] in
            guard let self else {
                completion?()
                return
            }

            if self.controller.lastSessionImportSucceeded,
               let sessionState = self.controller.currentDocumentSessionState {
                self.applySessionDocumentState(sessionState)
                self.pendingSessionImportReport = self.controller.currentDocumentSessionImportReport
            } else if isSessionFile {
                self.pendingSessionImportReport = nil
            } else {
                self.pendingSessionImportReport = nil
                self.restorePersistentDocumentState()
                self.workspaceMode = .packets
                self.selectedSidebar = .liveCapture
                self.selectedSourceListSelection = .allPackets
            }
            self.rebuildSnapshot()
            completion?()
        }
    }

    func importDocuments(at fileURLs: [URL], completion: (() -> Void)? = nil) {
        importDocumentsWithResult(at: fileURLs) { _ in
            completion?()
        }
    }

    func importDocumentsWithResult(
        at fileURLs: [URL],
        completion: @escaping (TCPViewerCaptureImportResult) -> Void
    ) {
        cancelWiresharkFilterEvaluation(clearMembership: true)
        endpointStatisticsFilter = nil
        let hasSessionFile = fileURLs
            .map(TCPViewerCaptureFileImportPolicy.standardizedFileURL)
            .contains(where: TCPViewerCaptureFileImportPolicy.isSessionFileURL)
        controller.importDocumentsWithResult(at: fileURLs) { [weak self] result in
            guard let self else {
                completion(result)
                return
            }

            if self.controller.lastSessionImportSucceeded,
               let sessionState = self.controller.currentDocumentSessionState {
                self.applySessionDocumentState(sessionState)
                self.pendingSessionImportReport = self.controller.currentDocumentSessionImportReport
                self.rebuildSnapshot()
                completion(result)
            } else if hasSessionFile {
                self.pendingSessionImportReport = nil
                self.rebuildSnapshot()
                completion(result)
            } else {
                self.pendingSessionImportReport = nil
                self.restorePersistentDocumentState()
                self.finishImportedDocuments(fileURLs: fileURLs) {
                    completion(result)
                }
            }
        }
    }

    func presentOpenCapturePanel(completion: (() -> Void)? = nil) {
        controller.presentOpenCapturePanel { [weak self] fileURLs in
            self?.finishImportedDocuments(fileURLs: fileURLs, completion: completion)
        }
    }

    private func finishImportedDocuments(fileURLs: [URL], completion: (() -> Void)? = nil) {
        endpointStatisticsFilter = nil
        workspaceMode = .packets
        selectedSourceListSelection = importedFileSelection(for: fileURLs)
        rebuildSnapshot()
        completion?()
    }

    private func applySessionDocumentState(_ state: TCPViewSessionState) {
        isUsingSessionDocumentState = true
        endpointStatisticsFilter = nil
        pinService.useDocumentPins(state.pins)
        savedPacketService.useDocumentRecords(remappedSavedRecordsForCurrentDocument(state.savedPackets))
        customFilterService.useDocumentFilters(state.customFilters)
        quickFilterService.apply(state.quickFilterSelection)
        structuredFilterGroup = state.structuredFilterGroup
        displayFilterText = state.displayFilterText
        sourceListFilterText = state.sourceListFilterText
        selectedCustomFilterID = nil
        selectedSourceListSelection = state.selectedSourceListSelection?.selection() ?? .allPackets
        workspaceMode = NetworkInspectorWorkspaceMode(rawValue: state.workspaceMode) ?? .packets
        selectedSidebar = workspaceMode == .packets ? .liveCapture : .view(workspaceMode)
        inspectorTab = PacketInspectorTab(rawValue: state.inspectorTab) ?? .summary
        inspectorPlacement = NetworkInspectorPlacement(rawValue: state.inspectorPlacement) ?? .bottom
        isInspectorVisible = state.isInspectorVisible
        isStructuredFilterVisible = state.isStructuredFilterVisible
        filterMode = state.filterMode ?? .builder
        let wiresharkExpression = state.wiresharkExpression ?? ""
        if filterMode == .wireshark {
            structuredFilterGroup = .wireshark(expression: wiresharkExpression)
        }
        wiresharkFilterState = PacketWiresharkFilterState(
            draftExpression: wiresharkExpression,
            validation: DisplayFilterValidation(
                normalizedExpression: wiresharkExpression,
                status: .valid
            )
        )
        wiresharkFilterMembership = nil
        wiresharkFilterMembershipLineageRevision = nil
        displayFilterResultCache.removeAll()
        packetTableContentCache.reset()

        if let selectedPacketID = state.selectedPacketID,
           controller.snapshot.packetIngestState.packet(withID: selectedPacketID) != nil {
            paneSelection.select(selectedPacketID)
        }
        if isStructuredFilterVisible, filterMode == .wireshark {
            DispatchQueue.main.async { [weak self] in
                self?.applyWiresharkFilter()
            }
        }
    }

    private func restorePersistentDocumentState() {
        guard isUsingSessionDocumentState else {
            return
        }

        isUsingSessionDocumentState = false
        pinService.reloadPersistentPins()
        savedPacketService.reloadPersistentRecords()
        customFilterService.reloadPersistentFilters()
        quickFilterService.apply(.all)
        endpointStatisticsFilter = nil
        selectedCustomFilterID = nil
        sourceListFilterText = ""
        displayFilterText = preferences.displayFilterText
        structuredFilterGroup = structuredFilterStore.load()
        isStructuredFilterVisible = preferences.isStructuredFilterVisible
        filterMode = preferences.filterMode
        let wiresharkExpression = preferences.wiresharkFilterDraft
        if filterMode == .wireshark {
            structuredFilterGroup = .wireshark(expression: wiresharkExpression)
        }
        wiresharkFilterState = PacketWiresharkFilterState(draftExpression: wiresharkExpression)
        wiresharkFilterMembership = nil
        wiresharkFilterMembershipLineageRevision = nil
        displayFilterResultCache.removeAll()
        inspectorPlacement = preferences.inspectorPlacement
        isInspectorVisible = preferences.isInspectorVisible
        packetTableContentCache.reset()
    }

    private func remappedSavedRecordsForCurrentDocument(_ records: [SavedPacketRecord]) -> [SavedPacketRecord] {
        let backingIdentity = controller.snapshot.packetIngestState.backingIdentity
        return records.map { record in
            var remappedRecord = record
            remappedRecord.backingIdentity = backingIdentity
            return remappedRecord
        }
    }

    func saveDocument(completion: (() -> Void)? = nil) {
        controller.saveDocument { [weak self] in
            self?.rebuildSnapshot()
            completion?()
        }
    }

    func saveDocument(to url: URL, format: CaptureFileFormat, completion: (() -> Void)? = nil) {
        controller.saveDocument(to: url, format: format) { [weak self] in
            self?.rebuildSnapshot()
            completion?()
        }
    }

    func presentSaveCapturePanel(format: CaptureFileFormat) {
        controller.presentSaveCapturePanel(format: format)
        rebuildSnapshot()
    }

    func presentSessionExportPanel(format: CaptureFileFormat, attachedTo window: NSWindow?) {
        presentExportPanel(
            identifiers: controller.snapshot.packetIngestState.packets.map(\.id),
            scopeName: "TCPViewer-Session",
            format: format,
            requiresSavedBacking: false,
            attachedTo: window
        )
    }

    func presentTCPViewSessionExportPanel(attachedTo window: NSWindow?) {
        guard !controller.snapshot.packetIngestState.packets.isEmpty else {
            packetExportService.presentFailure(TCPViewerCoreError(code: .offlineFileSaveFailed, message: "There are no packets to export."))
            return
        }

        guard let destinationURL = packetExportService.chooseTCPViewSessionDestination(scopeName: "TCPViewer-Session") else {
            return
        }

        let cancellationToken = PacketExportCancellationToken()
        let progressSheet = packetExportService.showProgressSheet(
            attachedTo: window,
            fileName: destinationURL.lastPathComponent,
            progressTitle: "Exporting Session",
            unitLabel: "items"
        ) {
            cancellationToken.cancel()
        }

        exportTCPViewSession(
            to: destinationURL,
            progress: { progress in
                DispatchQueue.main.async {
                    progressSheet.update(progress)
                }
            },
            shouldCancel: {
                cancellationToken.isCancelled()
            }
        ) { [weak self] result in
            DispatchQueue.main.async {
                progressSheet.dismiss()
                if case .failure(let error) = result,
                   self?.isExportCancellation(error) != true {
                    self?.packetExportService.presentFailure(error)
                }
            }
        }
    }

    func presentPacketExportPanel(identifiers: [PacketSummary.ID], format: CaptureFileFormat, attachedTo window: NSWindow?) {
        presentExportPanel(
            identifiers: identifiers,
            scopeName: "TCPViewer-Selection",
            format: format,
            requiresSavedBacking: selectedSourceListSelection == .saved,
            attachedTo: window
        )
    }

    func presentSourceListExportPanel(selection: PacketSourceListSelection, format: CaptureFileFormat, attachedTo window: NSWindow?) {
        do {
            let identifiers = try exportPacketIDs(matching: selection)
            presentExportPanel(
                identifiers: identifiers,
                scopeName: exportScopeName(for: selection),
                format: format,
                requiresSavedBacking: selection == .saved,
                attachedTo: window
            )
        } catch {
            packetExportService.presentFailure(error)
        }
    }

    func exportSession(
        to url: URL,
        format: CaptureFileFormat,
        progress: PacketExportProgressHandler? = nil,
        shouldCancel: PacketExportCancellationCheck? = nil,
        completion: @escaping TCPViewerVoidCompletion
    ) {
        exportPackets(
            controller.snapshot.packetIngestState.packets.map(\.id),
            to: url,
            format: format,
            requiresSavedBacking: false,
            progress: progress,
            shouldCancel: { [lifetimeCancellation] in lifetimeCancellation.isCancelled() || shouldCancel?() == true },
            completion: completion
        )
    }

    func exportTCPViewSession(
        to url: URL,
        progress: PacketExportProgressHandler? = nil,
        shouldCancel: PacketExportCancellationCheck? = nil,
        completion: @escaping TCPViewerVoidCompletion
    ) {
        guard let completion = trackRequest(completion) else { return }
        let exportSnapshot = makeTCPViewSessionExportSnapshot()
        guard !exportSnapshot.packets.isEmpty else {
            completion(.failure(TCPViewerCoreError(code: .offlineFileSaveFailed, message: "There are no packets to export.")))
            return
        }

        controller.exportTCPViewSession(
            snapshot: exportSnapshot,
            to: url,
            exportService: tcpViewSessionExportService,
            progress: progress,
            shouldCancel: { [lifetimeCancellation] in lifetimeCancellation.isCancelled() || shouldCancel?() == true }
        ) { [weak self] result in
            if case .success = result {
                self?.packetExportService.rememberDestination(url)
            }
            self?.rebuildSnapshot()
            completion(result)
        }
    }

    func exportPackets(
        _ identifiers: [PacketSummary.ID],
        to url: URL,
        format: CaptureFileFormat,
        progress: PacketExportProgressHandler? = nil,
        shouldCancel: PacketExportCancellationCheck? = nil,
        completion: @escaping TCPViewerVoidCompletion
    ) {
        exportPackets(
            identifiers,
            to: url,
            format: format,
            requiresSavedBacking: selectedSourceListSelection == .saved,
            progress: progress,
            shouldCancel: { [lifetimeCancellation] in lifetimeCancellation.isCancelled() || shouldCancel?() == true },
            completion: completion
        )
    }

    func exportSourceList(
        _ selection: PacketSourceListSelection,
        to url: URL,
        format: CaptureFileFormat,
        progress: PacketExportProgressHandler? = nil,
        shouldCancel: PacketExportCancellationCheck? = nil,
        completion: @escaping TCPViewerVoidCompletion
    ) {
        do {
            let identifiers = try exportPacketIDs(matching: selection)
            exportPackets(
                identifiers,
                to: url,
                format: format,
                requiresSavedBacking: selection == .saved,
                progress: progress,
                shouldCancel: { [lifetimeCancellation] in lifetimeCancellation.isCancelled() || shouldCancel?() == true },
                completion: completion
            )
        } catch {
            completion(.failure(error))
        }
    }

    func cancelDocumentLoading(completion: (() -> Void)? = nil) {
        controller.cancelDocumentLoading { [weak self] in
            self?.rebuildSnapshot()
            completion?()
        }
    }

    func cancelSessionImport(completion: (() -> Void)? = nil) {
        controller.cancelSessionImport { [weak self] in
            self?.rebuildSnapshot()
            completion?()
        }
    }

    func dismissSessionImport() {
        controller.dismissSessionImport()
        rebuildSnapshot()
    }

    func selectPacket(_ identifier: PacketSummary.ID?) {
        print("[TCPViewer] \(NetworkInspectorDebugLog.timestamp()) 🎯 Packet row selected: \(identifier?.description ?? "nil")")
        paneSelection.select(identifier)
        if identifier != nil {
            inspectorTab = .summary
        }
        rebuildSnapshot()
    }

    func selectDetailNode(_ identifier: String?) {
        paneSelection.selectDetail(identifier)
        rebuildSnapshot()
    }

    func inspectPacket(_ identifier: PacketSummary.ID, completion: @escaping TCPViewerCompletion<PacketInspection>) {
        guard let completion = trackRequest(completion) else { return }
        controller.inspectPacket(id: identifier, completion: completion)
    }

    var followStreamCaptureIdentity: FollowStreamCaptureIdentity {
        controller.followStreamCaptureIdentity
    }

    // Provide capture-scoped stream IDs and representative packets for follow-window navigation.
    func followStreamNavigation(containing identifier: PacketSummary.ID) -> FollowStreamNavigation? {
        controller.followStreamNavigation(containing: identifier)
    }

    // Keep detached follow-window navigation scoped to its original capture lineage.
    func canRevealFollowStreamPacket(_ identifier: PacketSummary.ID, from identity: FollowStreamCaptureIdentity) -> Bool {
        controller.canRevealFollowStreamPacket(identifier, from: identity)
    }

    func followStream(
        containing identifier: PacketSummary.ID,
        streamProtocol: FollowStreamProtocol? = nil,
        limits: FollowStreamLimits = .default,
        progress: FollowStreamProgressHandler?,
        shouldCancel: FollowStreamCancellationCheck?,
        completion: @escaping TCPViewerCompletion<FollowStream>
    ) {
        guard let completion = trackRequest(completion) else { return }
        controller.followStream(
            containing: identifier,
            streamProtocol: streamProtocol,
            limits: limits,
            progress: progress,
            shouldCancel: { [lifetimeCancellation] in lifetimeCancellation.isCancelled() || shouldCancel?() == true },
            completion: completion
        )
    }

    func selectInspectorTab(_ tab: PacketInspectorTab) {
        inspectorTab = tab
        rebuildSnapshot()
    }

    func setInspectorVisible(_ isVisible: Bool) {
        guard isVisible != isInspectorVisible else {
            return
        }

        isInspectorVisible = isVisible
        if !isUsingSessionDocumentState {
            preferences.persistInspectorVisible(isVisible)
        }
        rebuildSnapshot()
    }

    func toggleInspector() {
        toggleInspector(placement: inspectorPlacement)
    }

    func toggleInspector(placement: NetworkInspectorPlacement) {
        if isInspectorVisible, inspectorPlacement == placement {
            setInspectorVisible(false)
            return
        }

        inspectorPlacement = placement
        isInspectorVisible = true
        if !isUsingSessionDocumentState {
            preferences.persistInspectorPlacement(placement)
            preferences.persistInspectorVisible(true)
        }
        rebuildSnapshot()
    }

    // Keep the last usable inspector size for its placement so reopen actions restore the same edge.
    func rememberInspectorThickness(_ thickness: CGFloat, placement: NetworkInspectorPlacement? = nil) {
        guard thickness.isFinite,
              thickness > NetworkInspectorLayoutMetrics.minimumInspectorThickness else {
            return
        }

        inspectorThicknessByPlacement[placement ?? inspectorPlacement] = thickness
        if !isUsingSessionDocumentState {
            preferences.persistInspectorThickness(thickness, placement: placement ?? inspectorPlacement)
        }
    }

    // Reject invalid or collapse-threshold sizes so reopen can fall back to a visible default.
    func preferredInspectorThickness(
        for availableLength: CGFloat,
        placement: NetworkInspectorPlacement? = nil
    ) -> CGFloat? {
        let placement = placement ?? inspectorPlacement
        guard availableLength.isFinite, availableLength > 0,
              let thickness = inspectorThicknessByPlacement[placement] ?? preferences.inspectorThickness(for: placement),
              thickness.isFinite,
              thickness > NetworkInspectorLayoutMetrics.minimumInspectorThickness,
              thickness < availableLength else {
            return nil
        }

        return thickness
    }

    // Use the saved inspector size when it is usable; otherwise reopen at a visible default size.
    func restoredInspectorThickness(
        for availableLength: CGFloat,
        placement: NetworkInspectorPlacement? = nil
    ) -> CGFloat? {
        guard availableLength.isFinite else {
            return nil
        }

        if let thickness = preferredInspectorThickness(for: availableLength, placement: placement) {
            return thickness
        }

        let maximumThickness = availableLength - 1
        guard maximumThickness > NetworkInspectorLayoutMetrics.minimumInspectorThickness else {
            return nil
        }

        return min(NetworkInspectorLayoutMetrics.defaultInspectorThickness, maximumThickness)
    }

    // Persist the sidebar's visibility so the root split view can restore it on the next launch.
    func setSidebarVisible(_ isVisible: Bool) {
        preferences.persistSidebarVisible(isVisible)
    }

    // Keep the last usable leading sidebar width for future launches and reopen actions.
    func rememberSidebarThickness(_ thickness: CGFloat) {
        guard thickness.isFinite, thickness > 0 else {
            return
        }

        preferences.persistSidebarThickness(thickness)
    }

    // Prefer saved widths, otherwise use the app default when the split view has enough room.
    func preferredSidebarThickness(for availableLength: CGFloat) -> CGFloat? {
        guard availableLength.isFinite, availableLength > 0 else {
            return nil
        }

        if let thickness = preferences.sidebarThickness,
           thickness.isFinite,
           thickness > 0,
           thickness < availableLength {
            return thickness
        }

        let maximumThickness = availableLength - 1
        guard maximumThickness > NetworkInspectorLayoutMetrics.minimumSidebarThickness else {
            return nil
        }

        return min(NetworkInspectorLayoutMetrics.defaultSidebarThickness, maximumThickness)
    }

    // Expose the launch preference without adding sidebar layout state to the main snapshot.
    func prefersSidebarVisibleOnLaunch() -> Bool {
        preferences.isSidebarVisible
    }

    func selectedInterfaceTitle() -> String {
        guard let selectedInterface = snapshot.base.sessionState.selectedInterface else {
            return "Interface"
        }

        return selectedInterface.friendlyName ?? selectedInterface.displayName
    }

    func captureButtonTitle() -> String {
        snapshot.base.sessionState.canStop ? "Stop" : "Start"
    }

    func captureButtonSystemImage() -> String {
        snapshot.base.sessionState.canStop ? "stop.fill" : "play.fill"
    }

    private func rebuildSnapshot(
        selectsFirstVisiblePacketAfterFiltering: Bool = false,
        clearsSelectedPacket: Bool = false
    ) {
        guard isActive || automationUseCount > 0, !isClosed else { return }
        cancelPendingRebuild()
        let pinnedItems = pinService.pins()
        let savedRecords = savedPacketService.records()
        let sourceListSnapshot = sourceListService.snapshot(
            for: controller.snapshot.packetIngestState,
            pinnedItems: pinnedItems,
            savedPacketCount: savedRecords.count
        )
        if let pendingSourceListSelection,
           sourceListSnapshot.contains(selection: pendingSourceListSelection) {
            selectedSourceListSelection = pendingSourceListSelection
            self.pendingSourceListSelection = nil
        }
        if !sourceListSnapshot.contains(selection: selectedSourceListSelection) {
            selectedSourceListSelection = .allPackets
        }

        // Only the visible editor mode contributes rows; both editors retain their drafts.
        let activeStructuredFilterGroup = isStructuredFilterVisible && filterMode == .builder ? structuredFilterGroup : .default
        let activeWiresharkFilterMembership = isStructuredFilterVisible && filterMode == .wireshark
            ? wiresharkFilterMembership
            : nil
        let packetTableInput = makePacketTableBuildInput(
            pinnedItems: pinnedItems,
            savedRecords: savedRecords,
            activeStructuredFilterGroup: activeStructuredFilterGroup
        )
        let packetTableContent: PacketTableContent
        if shouldKeepActivePacketTableFilterJob(for: packetTableInput) {
            packetTableContent = packetTableContentCache.loadingContent(displayFilterText: displayFilterText)
            isPacketTableFiltering = true
        } else {
            cancelActivePacketTableFilterJob()
            switch packetTableContentCache.content(
                for: controller.snapshot.packetIngestState,
                displayFilterText: displayFilterText,
                quickFilterSelection: quickFilterService.selection,
                quickFilterService: quickFilterService,
                structuredFilterGroup: activeStructuredFilterGroup,
                structuredFilterService: structuredFilterService,
                endpointStatisticsFilter: endpointStatisticsFilter,
                sourceListSelection: packetTableSourceListSelection,
                pinnedItems: pinnedItems,
                savedRecords: savedRecords,
                wiresharkFilterMembership: activeWiresharkFilterMembership,
                allowsAsyncRebuild: true,
                asyncRebuildThreshold: packetTableAsyncRebuildThreshold
            ) {
            case .ready(let content):
                packetTableContent = content
                isPacketTableFiltering = false
            case .deferred(let content, let input):
                packetTableContent = content
                startPacketTableFilterJob(input)
                isPacketTableFiltering = true
            }
        }
        if isPacketTableFiltering, selectsFirstVisiblePacketAfterFiltering {
            shouldSelectFirstVisiblePacketWhenFilteringCompletes = true
        }
        if clearsSelectedPacket {
            applyPacketSelectionDuringRebuild(nil)
        } else if selectsFirstVisiblePacketAfterFiltering, !isPacketTableFiltering {
            let shouldSelectFirstPacket = quickFilterService.selection.isActive || endpointStatisticsFilter != nil
            let firstVisiblePacketID = shouldSelectFirstPacket ? packetTableContent.rows.first?.id : nil
            applyPacketSelectionDuringRebuild(firstVisiblePacketID)
            if firstVisiblePacketID != nil {
                inspectorTab = .summary
            }
        }
        let updatedSnapshot = NetworkInspectorSnapshot.make(
            base: paneSnapshot(visibleIDs: packetTableContent.store.rowIDs),
            selectedSidebar: selectedSidebar,
            selectedSourceListSelection: selectedSourceListSelection,
            sourceListSnapshot: sourceListSnapshot,
            sourceListFilterText: sourceListFilterText,
            quickFilterItems: quickFilterService.items(),
            customFilterItems: customFilterItems(),
            quickFilterSelection: quickFilterService.selection,
            workspaceMode: workspaceMode,
            inspectorTab: inspectorTab,
            inspectorPlacement: inspectorPlacement,
            isInspectorVisible: isInspectorVisible,
            isStructuredFilterVisible: isStructuredFilterVisible,
            filterMode: filterMode,
            wiresharkFilterState: wiresharkFilterState,
            displayFilterText: displayFilterText,
            structuredFilterGroup: structuredFilterGroup,
            endpointStatisticsFilterLabel: endpointStatisticsFilterLabel,
            isPacketTableFiltering: isPacketTableFiltering,
            selectedCaptureDevice: sourceListSnapshot.pluggedDevice(withID: selectedCaptureDeviceID),
            packetTableContent: packetTableContent
        )
        guard updatedSnapshot != snapshot else {
            return
        }

        snapshot = updatedSnapshot
    }

    // Convert saved custom filters into stable button models for the quick-filter bar.
    private func customFilterItems() -> [PacketCustomFilterItem] {
        customFilterService.filters().map { filter in
            PacketCustomFilterItem(
                id: filter.id,
                title: filter.name,
                mode: filter.mode,
                isSelected: isStructuredFilterVisible && selectedCustomFilterID == filter.id
            )
        }
    }

    private func makePacketTableBuildInput(
        pinnedItems: [PacketPin],
        savedRecords: [SavedPacketRecord],
        activeStructuredFilterGroup: PacketStructuredFilterGroup
    ) -> PacketTableBuildInput {
        let signature = PacketTableFilterSignature(
            displayFilterText: displayFilterText,
            quickFilterSelection: quickFilterService.selection,
            structuredFilterGroup: activeStructuredFilterGroup,
            endpointStatisticsFilter: endpointStatisticsFilter,
            sourceListSelection: packetTableSourceListSelection,
            pinnedItems: pinnedItems,
            savedRecords: savedRecords,
            wiresharkFilterMembership: isStructuredFilterVisible && filterMode == .wireshark
                ? wiresharkFilterMembership
                : nil
        )
        return PacketTableBuildInput(
            ingestState: controller.snapshot.packetIngestState,
            signature: signature
        )
    }

    // The endpoint identity is canonical and exact; the sidebar selection only reveals its nearest navigation row.
    private var packetTableSourceListSelection: PacketSourceListSelection {
        endpointStatisticsFilter == nil ? selectedSourceListSelection : .allPackets
    }

    private func shouldKeepActivePacketTableFilterJob(for input: PacketTableBuildInput) -> Bool {
        guard let job = activePacketTableFilterJob,
              job.input.signature == input.signature,
              canApplyPacketTableFilterResult(from: job.input, to: input) else {
            return false
        }

        return !job.cancellationToken.isCancelled()
    }

    private func canApplyPacketTableFilterResult(
        from originalInput: PacketTableBuildInput,
        to currentInput: PacketTableBuildInput
    ) -> Bool {
        guard originalInput.signature == currentInput.signature else {
            return false
        }

        if originalInput.signature.sourceListSelection == .saved {
            return true
        }

        let originalState = originalInput.ingestState
        let currentState = currentInput.ingestState
        if currentState.packetRevision == originalState.packetRevision {
            return true
        }

        return currentState.packetLineageRevision == originalState.packetLineageRevision &&
            currentState.packets.count >= originalState.packets.count &&
            currentState.lastMutation.isAppendOnly(after: originalState.packets.count)
    }

    private func startPacketTableFilterJob(_ input: PacketTableBuildInput) {
        if shouldKeepActivePacketTableFilterJob(for: input) {
            return
        }

        cancelActivePacketTableFilterJob()
        packetTableFilterGeneration += 1
        let cancellationToken = PacketTableFilterCancellationToken()
        let job = PacketTableFilterJob(
            generation: packetTableFilterGeneration,
            input: input,
            cancellationToken: cancellationToken
        )
        activePacketTableFilterJob = job

        let buildHook = packetTableFilterBuildHook
        packetTableFilterQueue.async { [weak self] in
            // Tests can hold the worker here without slowing production builds.
            buildHook?()
            let output = PacketTableContentBuilder.rebuildContent(
                input: input,
                shouldCancel: cancellationToken.isCancelled
            )
            DispatchQueue.main.async {
                self?.completePacketTableFilterJob(job, output: output)
            }
        }
    }

    private func completePacketTableFilterJob(_ job: PacketTableFilterJob, output: PacketTableBuildOutput?) {
        guard let activeJob = activePacketTableFilterJob,
              activeJob.generation == job.generation,
              !job.cancellationToken.isCancelled() else {
            return
        }

        guard let output else {
            activePacketTableFilterJob = nil
            isPacketTableFiltering = false
            rebuildSnapshot()
            return
        }

        let pinnedItems = pinService.pins()
        let savedRecords = savedPacketService.records()
        let activeStructuredFilterGroup = isStructuredFilterVisible && filterMode == .builder ? structuredFilterGroup : .default
        let currentInput = makePacketTableBuildInput(
            pinnedItems: pinnedItems,
            savedRecords: savedRecords,
            activeStructuredFilterGroup: activeStructuredFilterGroup
        )
        guard canApplyPacketTableFilterResult(from: job.input, to: currentInput) else {
            activePacketTableFilterJob = nil
            isPacketTableFiltering = false
            rebuildSnapshot()
            return
        }

        _ = packetTableContentCache.storeAsyncRebuild(output, input: job.input)
        activePacketTableFilterJob = nil
        isPacketTableFiltering = false
        let shouldSelectFirst = shouldSelectFirstVisiblePacketWhenFilteringCompletes
        shouldSelectFirstVisiblePacketWhenFilteringCompletes = false
        rebuildSnapshot(selectsFirstVisiblePacketAfterFiltering: shouldSelectFirst)
    }

    private func cancelActivePacketTableFilterJob() {
        activePacketTableFilterJob?.cancellationToken.cancel()
        activePacketTableFilterJob = nil
        isPacketTableFiltering = false
        shouldSelectFirstVisiblePacketWhenFilteringCompletes = false
    }

    private func applyPacketSelectionDuringRebuild(_ identifier: PacketSummary.ID?) {
        guard paneSelection.state.selectedPacketID != identifier else {
            return
        }

        // Model-driven selection emits a workspace callback; this rebuild already owns the update.
        paneSelection.select(identifier)
        cancelPendingRebuild()
    }

    private func scheduleCoalescedRebuild() {
        guard isActive || automationUseCount > 0, !isClosed else { return }
        guard pendingRebuildWorkItem == nil else {
            return
        }
        let generation = rebuildGeneration
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else {
                return
            }
            // Skip canceled coalesced ticks that were queued before a user-driven rebuild.
            guard self.rebuildGeneration == generation else {
                return
            }
            self.pendingRebuildWorkItem = nil
            self.rebuildSnapshot()
        }
        pendingRebuildWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.rebuildCoalesceInterval, execute: workItem)
    }

    private func cancelPendingRebuild() {
        pendingRebuildWorkItem?.cancel()
        pendingRebuildWorkItem = nil
        rebuildGeneration += 1
    }

    private func applyStatusMetricsSnapshot(_ metrics: TCPViewerStatusMetricsSnapshot) {
        guard statusMetricsSnapshot != metrics else {
            return
        }

        statusMetricsSnapshot = metrics
        delegate?.networkInspectorViewModelDidUpdateStatusMetrics(self)
    }

    deinit {
        deviceMonitorObservers.forEach(NotificationCenter.default.removeObserver)
        pendingRebuildWorkItem?.cancel()
        activePacketTableFilterJob?.cancellationToken.cancel()
        lifetimeCancellation.cancel()
        captureWorkspace.unsubscribe(self)
    }

    #if DEBUG
    var hasPendingCoalescedRebuildForTesting: Bool {
        pendingRebuildWorkItem != nil
    }

    func flushPendingCoalescedRebuildForTesting() {
        guard pendingRebuildWorkItem != nil else {
            return
        }
        rebuildSnapshot()
    }
    #endif

    private func packet(withID identifier: PacketSummary.ID) -> PacketSummary? {
        controller.snapshot.packetIngestState.packet(withID: identifier) ??
            savedPacketService.records().first { $0.packet.id == identifier }?.packet
    }

    private func packets(withIDs identifiers: [PacketSummary.ID]) -> [PacketSummary] {
        var packetsByID: [PacketSummary.ID: PacketSummary] = [:]
        for record in savedPacketService.records() {
            packetsByID[record.packet.id] = record.packet
        }
        for packet in controller.snapshot.packetIngestState.packets {
            packetsByID[packet.id] = packet
        }

        return identifiers.compactMap { packetsByID[$0] }
    }

    private func nextVisiblePacketIDAfterDeleting(_ packetIDs: Set<PacketSummary.ID>) -> PacketSummary.ID? {
        // Prefer the row after the deleted range, then fall back to the previous remaining row.
        let rows = snapshot.packetRows
        let deletedIndexes = rows.indices.filter { packetIDs.contains(rows[$0].id) }
        guard let lastDeletedIndex = deletedIndexes.last else {
            return nil
        }

        let nextIndex = lastDeletedIndex + 1
        if rows.indices.contains(nextIndex) {
            return rows[nextIndex].id
        }

        return rows.indices.reversed()
            .first { $0 < lastDeletedIndex && !packetIDs.contains(rows[$0].id) }
            .map { rows[$0].id }
    }

    #if DEBUG
    func debugMemorySnapshot() -> NetworkInspectorMemoryDebugSnapshot {
        let tableSnapshot = packetTableContentCache.debugMemorySnapshot
        let sourceListSnapshot = sourceListService.debugMemorySnapshot()
        let workspaceSnapshot = controller.debugMemorySnapshot()
        return NetworkInspectorMemoryDebugSnapshot(
            ingestPacketCount: workspaceSnapshot.ingestPacketCount,
            packetIndexCount: workspaceSnapshot.packetIndexCount,
            navigationVisibleIDCount: workspaceSnapshot.navigationVisibleIDCount,
            tableRowCount: tableSnapshot.rowCount,
            tableVisiblePacketIndexCount: tableSnapshot.visiblePacketIndexCount,
            sourceListAppBucketCount: sourceListSnapshot.appBucketCount,
            sourceListDomainBucketCount: sourceListSnapshot.domainBucketCount,
            metadata: workspaceSnapshot.metadata,
            liveSession: workspaceSnapshot.liveSession
        )
    }

    private func logClearMemorySnapshot(_ phase: String) {
        let snapshot = debugMemorySnapshot()
        print("[TCPViewer] 🧹 Clear memory \(phase): \(snapshot.logDescription)")
    }
    #endif
}

extension NetworkInspectorViewModel: TCPViewerWorkspaceControllerDelegate {
    func tcpViewerWorkspaceControllerDidChange(_ controller: TCPViewerWorkspaceController) {
        guard isActive || automationUseCount > 0, !isClosed else { return }
        paneSelection.refreshSource()
        endpointStatisticsIngestHandler?(controller.snapshot.packetIngestState)
        applyStatusMetricsSnapshot(statusMetricsService.snapshot)
        let ingestState = controller.snapshot.packetIngestState
        let pendingInspectorCaptureChanged = pendingInspectorFilterApplicationGeneration != nil
            && !isCurrentInspectorFilterApplication(inspectorFilterApplicationGeneration)
        let activeEvaluationCaptureChanged = displayFilterEvaluationPacketLineageRevision != nil
            && (displayFilterEvaluationBackingIdentity != ingestState.backingIdentity
                || displayFilterEvaluationPacketLineageRevision != ingestState.packetLineageRevision)
        if pendingInspectorCaptureChanged || activeEvaluationCaptureChanged {
            cancelWiresharkFilterEvaluation(clearMembership: false)
        }
        let dissectedAgain = observedDissectionRevision != ingestState.dissectionRevision
        observedDissectionRevision = ingestState.dissectionRevision
        if let lineageRevision = wiresharkFilterMembershipLineageRevision,
           lineageRevision != ingestState.packetLineageRevision || dissectedAgain {
            // New packets, or the same packets dissected again (e.g. TLS decrypted), change which ones match.
            cancelWiresharkFilterEvaluation(clearMembership: true)
            reapplyWiresharkFilterIfNeeded()
        } else {
            evaluateNewPacketsForActiveWiresharkFilterIfNeeded()
        }
        scheduleCoalescedRebuild()
    }
}
