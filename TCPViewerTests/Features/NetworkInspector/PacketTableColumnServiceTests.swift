//
//  PacketTableColumnServiceTests.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 26/4/26.
//

import AppKit
import Testing
@testable import TCPViewer

@Suite(.serialized)
struct PacketTableColumnServiceTests {
    @Test func defaultDefinitionsMatchInitialVisiblePacketTableColumns() {
        let service = PacketTableColumnService()

        #expect(service.definitions.map(\.identifier) == [
            "number",
            "time",
            "source",
            "destination",
            "sourcePort",
            "destinationPort",
            "protocol",
            "client",
            "device",
            "domain",
            "streamID",
            "direction",
            "deltaTime",
            "streamDeltaTime",
            "tcpFlags",
            "tcpPayloadBytes",
            "pid",
            "bundleIdentifier",
            "decodeStatus",
            "interface",
            "length",
            "summary",
            "tags",
            "comment",
        ])
        #expect(service.visibleColumnIdentifiers == PacketTableColumnRole.visibleColumnIdentifiers)
        #expect(service.menuEntries.filter { $0.isVisible }.map(\.identifier) == PacketTableColumnRole.visibleColumnIdentifiers)
        #expect(service.menuEntries.filter { !$0.isVisible }.map(\.identifier) == [
            "sourcePort",
            "destinationPort",
            "device",
            "streamID",
            "direction",
            "deltaTime",
            "streamDeltaTime",
            "tcpFlags",
            "tcpPayloadBytes",
            "pid",
            "bundleIdentifier",
            "decodeStatus",
            "interface",
        ])
    }

    @Test func togglesHiddenDefaultAndCustomColumnsThenResetsToInitialState() {
        let service = PacketTableColumnService(definitions: [
            .builtIn(.number, title: "#", defaultWidth: 68, minimumWidth: 52),
            .builtIn(.time, title: "Time", defaultWidth: 112, minimumWidth: 96, isDefaultVisible: false),
            .custom(identifier: "custom.tcpFlags", title: "TCP Flags", defaultWidth: 96, minimumWidth: 72),
        ])

        #expect(service.visibleColumnIdentifiers == ["number"])
        #expect(!service.isColumnVisible(identifier: "time"))
        #expect(!service.isColumnVisible(identifier: "custom.tcpFlags"))

        #expect(service.toggleColumnVisibility(identifier: "time"))
        #expect(service.setColumnVisibility(identifier: "custom.tcpFlags", isVisible: true))
        #expect(service.visibleColumnIdentifiers == ["number", "time", "custom.tcpFlags"])

        service.resetToDefaults()

        #expect(service.visibleColumnIdentifiers == ["number"])
        #expect(!service.isColumnVisible(identifier: "time"))
        #expect(!service.isColumnVisible(identifier: "custom.tcpFlags"))
    }

    @Test func appendsCustomColumnsAfterBuiltInsAndIgnoresDuplicateFields() {
        let service = PacketTableColumnService()
        let customColumns = [
            PacketCustomColumn(identifier: "custom.field.ip.src", fieldName: "ip.src", title: "Source Address"),
            PacketCustomColumn(identifier: "custom.field.tcp.srcport", fieldName: "tcp.srcport", title: "TCP Source Port"),
        ]

        service.setCustomColumns(customColumns)

        #expect(service.definitions.suffix(3).map(\.identifier) == [
            "custom.field.ip.src",
            "custom.field.tcp.srcport",
            "comment",
        ])
        #expect(!service.isColumnVisible(identifier: "custom.field.ip.src"))
        #expect(service.setColumnVisibility(identifier: "custom.field.ip.src", isVisible: true))
        #expect(service.isColumnVisible(identifier: "custom.field.ip.src"))

        service.setCustomColumns([customColumns[0]])

        #expect(service.definition(identifier: "custom.field.tcp.srcport") == nil)
        #expect(service.isColumnVisible(identifier: "custom.field.ip.src"))
    }

    @Test func preventsHidingTheLastVisibleColumn() {
        let service = PacketTableColumnService(definitions: [
            .builtIn(.number, title: "#", defaultWidth: 68, minimumWidth: 52),
            .builtIn(.time, title: "Time", defaultWidth: 112, minimumWidth: 96, isDefaultVisible: false),
        ])

        #expect(!service.canToggleColumnVisibility(identifier: "number"))
        #expect(!service.setColumnVisibility(identifier: "number", isVisible: false))
        #expect(service.isColumnVisible(identifier: "number"))

        #expect(service.setColumnVisibility(identifier: "time", isVisible: true))
        #expect(service.setColumnVisibility(identifier: "number", isVisible: false))
        #expect(service.visibleColumnIdentifiers == ["time"])
    }

    @Test func appliesSavedVisibilityAndIgnoresInvalidAllHiddenLayouts() {
        let service = PacketTableColumnService(definitions: [
            .builtIn(.number, title: "#", defaultWidth: 68, minimumWidth: 52),
            .builtIn(.time, title: "Time", defaultWidth: 112, minimumWidth: 96),
            .builtIn(.source, title: "Source", defaultWidth: 180, minimumWidth: 100, isDefaultVisible: false),
        ])

        service.applyVisibility(from: PacketTableColumnLayout(columns: [
            .init(identifier: "number", isVisible: false, width: 68),
            .init(identifier: "time", isVisible: true, width: 112),
            .init(identifier: "source", isVisible: true, width: 180),
            .init(identifier: "stale", isVisible: true, width: 200),
        ]))

        #expect(service.visibleColumnIdentifiers == ["time", "source"])

        service.applyVisibility(from: PacketTableColumnLayout(columns: [
            .init(identifier: "number", isVisible: false, width: 68),
            .init(identifier: "time", isVisible: false, width: 112),
            .init(identifier: "source", isVisible: false, width: 180),
        ]))

        #expect(service.visibleColumnIdentifiers == ["time", "source"])
    }

    @Test func layoutStoreRoundTripsAndClearsColumnLayout() throws {
        let defaults = Self.makeUserDefaults()
        let store = PacketTableColumnLayoutStore(defaults: defaults)
        let customColumn = PacketCustomColumn(identifier: "custom.field.ip.src", fieldName: "ip.src", title: "Source Address")
        let layout = PacketTableColumnLayout(columns: [
            .init(identifier: "number", isVisible: true, width: 70),
            .init(identifier: "sourcePort", isVisible: false, width: 92),
        ], customColumns: [customColumn])

        #expect(store.load() == nil)

        store.save(layout)
        #expect(store.load() == layout)

        store.clear()
        #expect(store.load() == nil)
    }

    @Test func layoutDecodesOlderPayloadWithoutCustomColumns() throws {
        let data = try #require("""
        {
          "version": 1,
          "columns": [
            { "identifier": "number", "isVisible": true, "width": 70 }
          ]
        }
        """.data(using: .utf8))

        let layout = try JSONDecoder().decode(PacketTableColumnLayout.self, from: data)

        #expect(layout.columns == [
            PacketTableColumnLayout.Column(identifier: "number", isVisible: true, width: 70),
        ])
        #expect(layout.customColumns.isEmpty)
    }

    @MainActor
    @Test func columnVisibilityMenuUsesNativeCheckedItemsAndResetAtBottom() throws {
        let service = PacketTableColumnService(definitions: [
            .builtIn(.number, title: "#", defaultWidth: 68, minimumWidth: 52),
            .builtIn(.time, title: "Time", defaultWidth: 112, minimumWidth: 96, isDefaultVisible: false),
        ])
        service.setCustomColumns([
            PacketCustomColumn(identifier: "custom.field.ip.src", fieldName: "ip.src", title: "Source Address"),
        ])
        let controller = PacketTableColumnVisibilityMenuController(columnService: service)
        let actionHandler = ColumnMenuActionHandler()
        controller.actionHandler = actionHandler

        let menu = controller.makeMenu()
        controller.menuNeedsUpdate(menu)

        let visibleTitles = menu.items.compactMap { $0.isSeparatorItem ? nil : $0.title }
        let numberItem = menu.items[0]
        let timeItem = menu.items[1]
        let resetItem = try #require(menu.items.last)

        #expect(menu.showsStateColumn)
        #expect(visibleTitles == ["#", "Time", "Source Address", "Reset All Columns"])
        #expect(menu.items[3].isSeparatorItem)
        #expect(numberItem.view == nil)
        #expect(timeItem.view == nil)
        #expect(resetItem.view == nil)
        #expect(numberItem.state == .on)
        #expect(timeItem.state == .off)
        #expect(resetItem.state == .off)
        #expect(numberItem.action == #selector(PacketTableColumnVisibilityMenuActionHandling.togglePacketTableColumnVisibilityFromMenu(_:)))
        #expect(resetItem.action == #selector(PacketTableColumnVisibilityMenuActionHandling.resetPacketTableColumnsFromMenu(_:)))
        #expect(numberItem.target === actionHandler)
        #expect(resetItem.target === actionHandler)
    }
}

private final class ColumnMenuActionHandler: NSObject, PacketTableColumnVisibilityMenuActionHandling {
    func togglePacketTableColumnVisibilityFromMenu(_ sender: Any?) {}
    func resetPacketTableColumnsFromMenu(_ sender: Any?) {}
}

private extension PacketTableColumnServiceTests {
    static func makeUserDefaults() -> UserDefaults {
        let suiteName = "PacketTableColumnServiceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }
}
