//
//  LibpcapBindings.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 28/5/26.
//

import Darwin
import Foundation

private let pcapErrorBufferSize = 256

struct pcap_pkthdr {
    var ts: timeval
    var caplen: UInt32
    var len: UInt32
}

struct bpf_program {
    var bf_len: UInt32 = 0
    var bf_insns: UnsafeMutableRawPointer?
}

@_silgen_name("pcap_open_dead")
private func pcap_open_dead(_ linktype: Int32, _ snaplen: Int32) -> OpaquePointer?

@_silgen_name("pcap_open_live")
private func pcap_open_live(
    _ device: UnsafePointer<CChar>,
    _ snaplen: Int32,
    _ promisc: Int32,
    _ to_ms: Int32,
    _ errbuf: UnsafeMutablePointer<CChar>
) -> OpaquePointer?

@_silgen_name("pcap_create")
private func pcap_create(_ source: UnsafePointer<CChar>, _ errbuf: UnsafeMutablePointer<CChar>) -> OpaquePointer?

@_silgen_name("pcap_set_snaplen")
private func pcap_set_snaplen(_ p: OpaquePointer?, _ snaplen: Int32) -> Int32

@_silgen_name("pcap_set_timeout")
private func pcap_set_timeout(_ p: OpaquePointer?, _ to_ms: Int32) -> Int32

// Apple's libpcap: ask for DLT_PKTAP so each packet carries its interface, direction and process.
@_silgen_name("pcap_set_want_pktap")
private func pcap_set_want_pktap(_ p: OpaquePointer?, _ want: Int32) -> Int32

@_silgen_name("pcap_activate")
private func pcap_activate(_ p: OpaquePointer?) -> Int32

@_silgen_name("pcap_statustostr")
private func pcap_statustostr(_ status: Int32) -> UnsafePointer<CChar>?

@_silgen_name("pcap_offline_filter")
private func pcap_offline_filter(
    _ fp: UnsafePointer<bpf_program>,
    _ h: UnsafePointer<pcap_pkthdr>,
    _ pkt: UnsafePointer<UInt8>
) -> Int32

@_silgen_name("pcap_compile")
private func pcap_compile(
    _ p: OpaquePointer?,
    _ fp: UnsafeMutablePointer<bpf_program>,
    _ str: UnsafePointer<CChar>,
    _ optimize: Int32,
    _ netmask: UInt32
) -> Int32

@_silgen_name("pcap_setfilter")
private func pcap_setfilter(_ p: OpaquePointer?, _ fp: UnsafeMutablePointer<bpf_program>) -> Int32

@_silgen_name("pcap_freecode")
private func pcap_freecode(_ fp: UnsafeMutablePointer<bpf_program>)

@_silgen_name("pcap_close")
private func pcap_close(_ p: OpaquePointer?)

@_silgen_name("pcap_geterr")
private func pcap_geterr(_ p: OpaquePointer?) -> UnsafePointer<CChar>?

@_silgen_name("pcap_next_ex")
private func pcap_next_ex(
    _ p: OpaquePointer?,
    _ pkt_header: UnsafeMutablePointer<UnsafePointer<pcap_pkthdr>?>?,
    _ pkt_data: UnsafeMutablePointer<UnsafePointer<UInt8>?>?
) -> Int32

@_silgen_name("pcap_breakloop")
private func pcap_breakloop(_ p: OpaquePointer?)

@_silgen_name("pcap_stats")
private func pcap_stats(_ p: OpaquePointer?, _ ps: UnsafeMutablePointer<pcap_stat>) -> Int32

@_silgen_name("pcap_datalink")
private func pcap_datalink(_ p: OpaquePointer?) -> Int32

struct pcap_stat {
    var ps_recv: UInt32 = 0
    var ps_drop: UInt32 = 0
    var ps_ifdrop: UInt32 = 0
}

enum LibpcapPacketReadResult {
    case packet(header: pcap_pkthdr, bytes: Data)
    case timeout
    case stopped
    case failure(String)
}

enum Libpcap {
    static let dltNull: Int32 = 0
    static let dltEthernet: Int32 = 1
    static let dltRaw: Int32 = 12
    // LINKTYPE_* values that capture files store for raw IP and Linux "any"-interface captures.
    static let linktypeRaw: Int32 = 101
    static let linktypeLinuxSLL: Int32 = 113
    static let linktypeIPv4: Int32 = 228
    static let linktypeIPv6: Int32 = 229
    static let linktypeLinuxSLL2: Int32 = 276
    // Apple PKTAP: DLT_PKTAP (DLT_USER2) on a live Darwin handle, LINKTYPE_PKTAP in capture files.
    static let dltPKTAP: Int32 = 149
    static let linktypePKTAP: Int32 = 258

    // Packets that start directly with an IPv4 or IPv6 header.
    static func isRawIP(_ linkType: Int32) -> Bool {
        linkType == dltRaw || linkType == linktypeRaw || linkType == linktypeIPv4 || linkType == linktypeIPv6
    }

    static func isPKTAP(_ linkType: Int32) -> Bool {
        linkType == dltPKTAP || linkType == linktypePKTAP
    }

    /// `rviN` is the Remote Virtual Interface `rvictl` creates for a USB-connected iPhone or iPad.
    static func isRemoteVirtualInterface(_ interfaceName: String) -> Bool {
        interfaceName.hasPrefix("rvi")
    }

    static func validateFilter(_ expression: String, linkType: Int32 = dltEthernet, snapshotLength: Int32 = 65_535) -> String? {
        guard let handle = pcap_open_dead(linkType, snapshotLength) else {
            return "libpcap could not create a validation handle."
        }
        defer { pcap_close(handle) }

        var program = bpf_program()
        let result = expression.withCString { filterPointer in
            pcap_compile(handle, &program, filterPointer, 1, 0xffff_ffff)
        }
        defer {
            if program.bf_insns != nil {
                pcap_freecode(&program)
            }
        }

        guard result == 0 else {
            guard let errorPointer = pcap_geterr(handle) else {
                return "Invalid libpcap syntax."
            }
            return String(cString: errorPointer)
        }
        return nil
    }

    static func openLive(interfaceName: String, options: PCPPNativeCaptureOptionsDescriptor) throws -> OpaquePointer {
        let usesPKTAP = isRemoteVirtualInterface(interfaceName)
        let handle = usesPKTAP
            ? try openPKTAP(interfaceName: interfaceName, options: options)
            : try openClassic(interfaceName: interfaceName, options: options)

        if let expression = options.captureFilterExpression, !expression.isEmpty {
            do {
                // Apple's libpcap can't compile any filter for DLT_PKTAP, so a PKTAP handle only checks the
                // expression here; its capture loop filters the device frames (`LibpcapUserFilter`).
                if usesPKTAP {
                    if let message = validateFilter(expression) {
                        throw NativeNSError(.invalidFilter, "Invalid libpcap syntax: \(message)")
                    }
                } else {
                    try setFilter(expression, on: handle)
                }
            } catch {
                pcap_close(handle)
                throw error
            }
        }

        return handle
    }

    private static func openClassic(interfaceName: String, options: PCPPNativeCaptureOptionsDescriptor) throws -> OpaquePointer {
        var errorBuffer = [CChar](repeating: 0, count: pcapErrorBufferSize)
        let handle = interfaceName.withCString { namePointer in
            pcap_open_live(
                namePointer,
                Int32(max(options.snapshotLength, 1)),
                options.promiscuousMode ? 1 : 0,
                Int32(max(options.readTimeoutMilliseconds, 1)),
                &errorBuffer
            )
        }

        guard let handle else {
            let message = String(cString: errorBuffer).trimmingCharacters(in: .whitespacesAndNewlines)
            throw NativeNSError(.captureStartFailed, message.isEmpty ? "libpcap could not open \(interfaceName)." : message)
        }
        return handle
    }

    // An iOS device's rvi interface gives plain raw IP unless asked for PKTAP, which keeps each packet's
    // Ethernet frame, device interface, direction and process. pcap_open_live can't ask, so build the handle.
    private static func openPKTAP(interfaceName: String, options: PCPPNativeCaptureOptionsDescriptor) throws -> OpaquePointer {
        var errorBuffer = [CChar](repeating: 0, count: pcapErrorBufferSize)
        let created = interfaceName.withCString { pcap_create($0, &errorBuffer) }
        guard let handle = created else {
            let message = String(cString: errorBuffer).trimmingCharacters(in: .whitespacesAndNewlines)
            throw NativeNSError(.captureStartFailed, message.isEmpty ? "libpcap could not open \(interfaceName)." : message)
        }

        _ = pcap_set_snaplen(handle, Int32(max(options.snapshotLength, 1)))
        _ = pcap_set_timeout(handle, Int32(max(options.readTimeoutMilliseconds, 1)))
        _ = pcap_set_want_pktap(handle, 1)
        let status = pcap_activate(handle)
        // Positive values are warnings; negative ones mean the handle can't capture.
        guard status >= 0 else {
            let detail = pcapError(handle)
            let message = detail == "unknown libpcap error"
                ? pcap_statustostr(status).map { String(cString: $0) } ?? detail
                : detail
            pcap_close(handle)
            throw NativeNSError(.captureStartFailed, "libpcap could not open \(interfaceName): \(message)")
        }
        return handle
    }

    static func setFilter(_ expression: String, on handle: OpaquePointer) throws {
        var program = bpf_program()
        let compileResult = expression.withCString { filterPointer in
            pcap_compile(handle, &program, filterPointer, 1, 0xffff_ffff)
        }
        defer {
            if program.bf_insns != nil {
                pcap_freecode(&program)
            }
        }

        guard compileResult == 0 else {
            throw NativeNSError(.invalidFilter, "Invalid libpcap syntax: \(pcapError(handle))")
        }

        guard pcap_setfilter(handle, &program) == 0 else {
            throw NativeNSError(.invalidFilter, "libpcap could not apply the capture filter: \(pcapError(handle))")
        }
    }

    // Preserve every pcap_next_ex outcome so fatal reads cannot become a retry loop.
    static func nextPacket(from handle: OpaquePointer) -> LibpcapPacketReadResult {
        var headerPointer: UnsafePointer<pcap_pkthdr>?
        var dataPointer: UnsafePointer<UInt8>?
        let status = pcap_next_ex(handle, &headerPointer, &dataPointer)

        switch status {
        case 1:
            guard let headerPointer, let dataPointer else {
                return .failure("libpcap returned a packet without packet data.")
            }
            let header = headerPointer.pointee
            return .packet(
                header: header,
                bytes: Data(bytes: dataPointer, count: Int(header.caplen))
            )
        case 0:
            return .timeout
        case -2:
            return .stopped
        default:
            return .failure(pcapError(handle))
        }
    }

    static func stats(for handle: OpaquePointer) -> pcap_stat? {
        var stats = pcap_stat()
        guard pcap_stats(handle, &stats) == 0 else {
            return nil
        }
        return stats
    }

    static func dataLink(for handle: OpaquePointer) -> Int32 {
        let dataLink = pcap_datalink(handle)
        return dataLink >= 0 ? dataLink : dltEthernet
    }

    static func close(_ handle: OpaquePointer?) {
        guard let handle else {
            return
        }
        pcap_close(handle)
    }

    static func breakLoop(_ handle: OpaquePointer?) {
        guard let handle else {
            return
        }
        pcap_breakloop(handle)
    }

    private static func pcapError(_ handle: OpaquePointer) -> String {
        guard let pointer = pcap_geterr(handle) else {
            return "unknown libpcap error"
        }
        let message = String(cString: pointer).trimmingCharacters(in: .whitespacesAndNewlines)
        return message.isEmpty ? "unknown libpcap error" : message
    }
}

/// A capture filter applied to frames after capture, for handles the kernel can't filter (Apple PKTAP on an iPhone's
/// rvi interface). Compiled once per link type it meets; used by one capture loop only.
final class LibpcapUserFilter {
    private let expression: String
    private let snapshotLength: Int32
    /// nil for a link type the expression can't apply to (e.g. `ether host` on raw IP): those frames never match.
    private var filters: [Int32: CompiledFilter?] = [:]

    /// nil when there's no expression, so callers skip filtering entirely.
    init?(expression: String?, snapshotLength: Int) {
        guard let expression, !expression.isEmpty else { return nil }
        self.expression = expression
        self.snapshotLength = Int32(max(snapshotLength, 1))
    }

    func matches(_ bytes: Data, originalLength: Int, linkLayerType: Int32) -> Bool {
        let filter: CompiledFilter?
        if let cached = filters[linkLayerType] {
            filter = cached
        } else {
            filter = CompiledFilter(expression: expression, linkLayerType: linkLayerType, snapshotLength: snapshotLength)
            filters[linkLayerType] = filter
        }
        return filter?.matches(bytes, originalLength: originalLength) ?? false
    }

    private final class CompiledFilter {
        private let handle: OpaquePointer
        private var program: bpf_program

        init?(expression: String, linkLayerType: Int32, snapshotLength: Int32) {
            guard let handle = pcap_open_dead(linkLayerType, snapshotLength) else { return nil }
            var program = bpf_program()
            let result = expression.withCString { pcap_compile(handle, &program, $0, 1, 0xffff_ffff) }
            guard result == 0 else {
                pcap_close(handle)
                return nil
            }
            self.handle = handle
            self.program = program
        }

        deinit {
            pcap_freecode(&program)
            pcap_close(handle)
        }

        func matches(_ bytes: Data, originalLength: Int) -> Bool {
            var header = pcap_pkthdr(ts: timeval(), caplen: UInt32(bytes.count), len: UInt32(max(originalLength, bytes.count)))
            return bytes.withUnsafeBytes { buffer in
                guard let base = buffer.bindMemory(to: UInt8.self).baseAddress else { return false }
                return pcap_offline_filter(&program, &header, base) != 0
            }
        }
    }
}
