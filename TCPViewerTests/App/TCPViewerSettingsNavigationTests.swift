//
//  TCPViewerSettingsNavigationTests.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 1/12/26.
//

import AppKit
import Foundation
import SwiftUI
import Testing
@testable import TCPViewer

struct TCPViewerSettingsNavigationTests {
    @Test func listsEveryPaneUnderItsSectionWithoutAQuery() {
        let navigation = TCPViewerSettingsNavigation()

        #expect(navigation.sidebarRows == [
            .section(.app), .pane(.appearance), .pane(.privacy),
            .section(.capture), .pane(.helperTool), .pane(.tlsDecryption),
            .section(.integrations), .pane(.mcp),
            .section(.proxyman), .pane(.moreApps),
        ])
        #expect(navigation.selectedPane == .appearance)
    }

    @Test func searchKeepsOnlyMatchingPanesAndTheirSections() {
        var navigation = TCPViewerSettingsNavigation()

        navigation.updateQuery("sentry")

        #expect(navigation.sidebarRows == [.section(.app), .pane(.privacy)])
    }

    @Test func searchMovesSelectionToFirstMatchOnlyWhenTheSelectedPaneDropsOut() {
        var navigation = TCPViewerSettingsNavigation(selectedPane: .mcp)

        navigation.updateQuery("proxyman")
        #expect(navigation.selectedPane == .privacy)

        navigation.updateQuery("share")
        #expect(navigation.selectedPane == .privacy)
    }

    @Test func searchWithoutResultsKeepsTheCurrentPane() {
        var navigation = TCPViewerSettingsNavigation(selectedPane: .privacy)

        navigation.updateQuery("zzz-no-such-setting")

        #expect(navigation.sidebarRows.isEmpty)
        #expect(navigation.selectedPane == .privacy)
    }

    @Test func showingAPaneFromElsewhereClearsTheSearch() {
        var navigation = TCPViewerSettingsNavigation()
        navigation.updateQuery("sentry")

        navigation.show(.tlsDecryption)

        #expect(navigation.query.isEmpty)
        #expect(navigation.selectedPane == .tlsDecryption)
        #expect(navigation.sidebarRows.contains(.pane(.tlsDecryption)))
    }

    @Test func backAndForwardFollowVisitedPanesAndClearTheSearch() {
        var navigation = TCPViewerSettingsNavigation()
        navigation.select(.privacy)
        navigation.select(.mcp)
        #expect(navigation.canGoBack)
        #expect(!navigation.canGoForward)

        navigation.updateQuery("mcp")
        navigation.goBack()
        #expect(navigation.selectedPane == .privacy)
        #expect(navigation.query.isEmpty)

        navigation.goForward()
        #expect(navigation.selectedPane == .mcp)
        #expect(!navigation.canGoForward)
    }

    @Test func choosingAPaneAfterGoingBackDropsTheForwardBranch() {
        var navigation = TCPViewerSettingsNavigation()
        navigation.select(.privacy)
        navigation.select(.mcp)
        navigation.goBack()

        navigation.select(.moreApps)

        #expect(!navigation.canGoForward)
        navigation.goBack()
        #expect(navigation.selectedPane == .privacy)
    }

    @Test func reselectingTheCurrentPaneDoesNotAddHistory() {
        var navigation = TCPViewerSettingsNavigation()

        navigation.select(.appearance)

        #expect(!navigation.canGoBack)
    }

    @Test func paneMatchesTitleAndKeywordsIgnoringCaseAndSurroundingSpaces() {
        #expect(TCPViewerSettingsPane.helperTool.matches("  HELPER "))
        #expect(TCPViewerSettingsPane.tlsDecryption.matches("sslkeylogfile"))
        #expect(!TCPViewerSettingsPane.appearance.matches("sentry"))
        #expect(TCPViewerSettingsPane.appearance.matches("   "))
    }

    @Test func matchRangesFindsEveryOccurrenceIgnoringCaseAndDiacritics() {
        let text = "Café keys: Key log, KEY"

        let matches = TCPViewerSettingsSearch.matchRanges(of: " key ", in: text).map { String(text[$0]) }

        #expect(matches == ["key", "Key", "KEY"])
        #expect(TCPViewerSettingsSearch.matchRanges(of: "cafe", in: text).map { String(text[$0]) } == ["Café"])
        #expect(TCPViewerSettingsSearch.matchRanges(of: "  ", in: text).isEmpty)
    }

    @Test func panesTypedThroughDuringOneSearchShareOneHistoryEntry() {
        var navigation = TCPViewerSettingsNavigation()

        // "se" matches Privacy (Sentry) and "sens" matches MCP (Sensitive Data), never Appearance.
        for query in ["s", "se", "sen", "sens"] {
            navigation.updateQuery(query)
        }
        #expect(navigation.selectedPane == .mcp)

        navigation.goBack()
        #expect(navigation.selectedPane == .appearance)
        #expect(!navigation.canGoBack)
    }

    @Test func clearingTheSearchKeepsItsPaneInHistory() {
        var navigation = TCPViewerSettingsNavigation()
        navigation.updateQuery("sentry")
        navigation.updateQuery("")

        navigation.updateQuery("finder")

        #expect(navigation.selectedPane == .tlsDecryption)
        navigation.goBack()
        #expect(navigation.selectedPane == .privacy)
    }

    @Test func searchFindsLabelsShownInsidePanes() {
        func panes(_ query: String) -> [TCPViewerSettingsPane] {
            var navigation = TCPViewerSettingsNavigation()
            navigation.updateQuery(query)
            return navigation.results
        }

        #expect(panes("proxyman").contains(.privacy))
        #expect(panes("finder") == [.tlsDecryption])
        #expect(panes("macos") == [.appearance, .moreApps])
    }

    @Test func highlightedTextMarksOnlyTheMatchedCharactersForSwiftUIAndAppKit() {
        var base = AttributeContainer()
        base.appKit.foregroundColor = NSColor.labelColor
        let attributed = TCPViewerSettingsSearch.highlighted("Font Size", query: "size", attributes: base)

        let swiftUIMatches = attributed.runs
            .filter { $0.attributes[AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute.self] != nil }
            .map { String(attributed[$0.range].characters) }
        let appKitMatches = attributed.runs
            .filter { $0.attributes[AttributeScopes.AppKitAttributes.BackgroundColorAttribute.self] != nil }
            .map { String(attributed[$0.range].characters) }
        let unmatchedColor = attributed.runs.first?.attributes[AttributeScopes.AppKitAttributes.ForegroundColorAttribute.self]

        #expect(swiftUIMatches == ["Size"])
        #expect(appKitMatches == ["Size"])
        #expect(unmatchedColor == NSColor.labelColor)
        #expect(String(attributed.characters) == "Font Size")
    }
}
