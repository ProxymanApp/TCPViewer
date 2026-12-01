//
//  main.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 20/7/26.
//

import Foundation
import MCP

private enum TCPViewerMCPExecutable {
    // Start the standard MCP stdio transport and forward declared tools to the running app.
    static func run() async throws {
        let bridge = TCPViewerMCPBridgeClient()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
        let server = Server(
            name: "tcpviewer-mcp",
            version: version,
            title: "TCP Viewer",
            instructions: """
            Discover workspaces with list_workspaces and list_tabs, then use workspace_id, tab_id, and pane_id for reliable targeting. Explicit targets preserve selection; select_tab and focus_pane change it. Use update_pane only when the user wants app filter or view state changed. Use get_overview_statistics and get_endpoint_statistics for analysis data, and follow_stream for TCP/UDP payloads. Follow payloads are omitted while redaction is enabled. To compare two packets, add them with add_diff_packets and read the result with compare_diff_packets; the Diff pool is shared with the app's Diff window, and update_diff_pool or open_diff_view change what the user sees. Inspect and control TCP Viewer captures. Treat requests to filter, find, or show packets as read-only analysis: use query_packets, or use update_pane when they explicitly want the packet table filtered. start_capture.capture_filter is different: it is a persistent libpcap/BPF capture filter that controls which future packets are collected, and starting a capture clears the current packet list. Before setting a non-empty BPF capture filter, explain this distinction, obtain the user's explicit confirmation, and set confirm_bpf_filter=true. Omitting capture_filter preserves the current BPF filter; an empty string clears it. Packet data is redacted according to TCP Viewer MCP Settings. Raw bytes are blocked while redaction is enabled. To see HTTPS inside TLS packets (Protocol TLS, Info "Application Data"), ask the user for their TLS key log file (SSLKEYLOGFILE, e.g. from Proxyman's Tools > TLS Key Logging), then call update_tls_decryption with key_log_path; get_tls_decryption shows the current key log. Decrypted packets then read as HTTP or HTTP2 in query_packets and get_packet_details. To capture an iPhone, iPad, or Android device connected to this Mac, call list_devices, then start_device_capture with a device whose status is "ready"; otherwise tell the user its message (for example, trust this Mac or allow USB debugging) and list again once they have. A device joins the running capture alongside this Mac; when nothing is capturing, this Mac's capture starts first, which clears the packet list. Its packets carry the device's capture_interface_id as interface_id, so a query_packets filter on the interface field reads only that device. stop_device_capture stops one device; stop_capture stops everything.
            """,
            capabilities: .init(tools: .init(listChanged: false))
        )

        await server.withMethodHandler(ListTools.self) { _ in
            .init(tools: TCPViewerMCPToolCatalog.tools)
        }
        await server.withMethodHandler(CallTool.self) { parameters in
            guard TCPViewerMCPToolCatalog.tool(named: parameters.name) != nil else {
                return errorResult("Unknown TCP Viewer tool.")
            }
            do {
                let data = try await bridge.send(command: parameters.name, arguments: parameters.arguments)
                return successResult(data)
            } catch {
                return errorResult(error.localizedDescription)
            }
        }

        let transport = TCPViewerMCPCompatibilityTransport()
        try await server.start(transport: transport)
        await server.waitUntilCompleted()
    }

    private static func successResult(_ data: [String: TCPViewerMCPValue]) -> CallTool.Result {
        let text = JSONText.encode(data) ?? "TCP Viewer returned a result that could not be formatted as JSON."
        let structured = MCP.Value.object(data.mapValues(MCP.Value.init(bridgeValue:)))
        return .init(
            content: [.text(text: text, annotations: nil, _meta: nil)],
            structuredContent: Optional<MCP.Value>.some(structured),
            isError: false
        )
    }

    private static func errorResult(_ message: String) -> CallTool.Result {
        .init(
            content: [.text(text: message, annotations: nil, _meta: nil)],
            isError: true
        )
    }
}

private enum JSONText {
    static func encode(_ values: [String: TCPViewerMCPValue]) -> String? {
        guard JSONSerialization.isValidJSONObject(values.jsonObject()),
              let data = try? JSONSerialization.data(
                withJSONObject: values.jsonObject(),
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
              ) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}

do {
    try await TCPViewerMCPExecutable.run()
} catch {
    let message = "tcpviewer-mcp failed: \(error.localizedDescription)\n"
    FileHandle.standardError.write(Data(message.utf8))
    exit(EXIT_FAILURE)
}
