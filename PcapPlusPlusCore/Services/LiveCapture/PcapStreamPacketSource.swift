//
//  PcapStreamPacketSource.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 30/11/26.
//

import Darwin
import Foundation

/// Parses a classic pcap byte stream as it arrives, such as `tcpdump -w -` running on an Android device.
/// Bytes come in chunks of any size; each complete record comes out once, and a partial one waits for more bytes.
struct PcapStreamParser {
    /// A record this large means the stream isn't pcap or is corrupt; tcpdump's own largest snapshot is 262,144 bytes.
    static let maximumRecordLength = 1 << 20
    private static let fileHeaderLength = 24
    private static let recordHeaderLength = 16

    /// Known once the file header has arrived.
    private(set) var linkLayerType: Int32?
    private var isLittleEndian = true
    private var hasNanosecondTimestamps = false
    private var buffer = Data()
    /// Bytes of `buffer` already handed out; dropped on the next append.
    private var consumed = 0

    /// Bytes received that don't make a whole record yet.
    var hasPartialData: Bool { buffer.count > consumed }

    mutating func append(_ bytes: Data) {
        if consumed > 0 {
            buffer.removeSubrange(buffer.startIndex..<(buffer.startIndex + consumed))
            consumed = 0
        }
        buffer.append(bytes)
    }

    /// The next complete packet, or nil until more bytes arrive. Throws when the stream isn't pcap.
    mutating func nextPacket() throws -> (header: pcap_pkthdr, bytes: Data)? {
        if linkLayerType == nil {
            guard available >= Self.fileHeaderLength else { return nil }
            try readFileHeader()
        }
        guard available >= Self.recordHeaderLength else { return nil }
        let seconds = uint32(at: 0)
        let fraction = uint32(at: 4)
        let capturedLength = Int(uint32(at: 8))
        let originalLength = uint32(at: 12)
        guard capturedLength <= Self.maximumRecordLength else {
            throw NativeNSError(.captureStartFailed, "The capture stream has a \(capturedLength)-byte packet, so it isn't valid pcap.")
        }
        guard available >= Self.recordHeaderLength + capturedLength else { return nil }

        let start = buffer.startIndex + consumed + Self.recordHeaderLength
        let bytes = buffer.subdata(in: start..<(start + capturedLength))
        consumed += Self.recordHeaderLength + capturedLength
        let microseconds = hasNanosecondTimestamps ? fraction / 1_000 : fraction
        let header = pcap_pkthdr(
            ts: timeval(tv_sec: Int(seconds), tv_usec: Int32(clamping: microseconds)),
            caplen: UInt32(capturedLength),
            len: max(originalLength, UInt32(capturedLength))
        )
        return (header, bytes)
    }

    private var available: Int { buffer.count - consumed }

    // The magic number gives the byte order and timestamp resolution; the link type is the header's last field.
    private mutating func readFileHeader() throws {
        isLittleEndian = true
        switch uint32(at: 0) {
        case 0xa1b2_c3d4:
            hasNanosecondTimestamps = false
        case 0xa1b2_3c4d:
            hasNanosecondTimestamps = true
        case 0xd4c3_b2a1:
            isLittleEndian = false
            hasNanosecondTimestamps = false
        case 0x4d3c_b2a1:
            isLittleEndian = false
            hasNanosecondTimestamps = true
        default:
            throw NativeNSError(.captureStartFailed, "The capture stream isn't pcap.")
        }
        // The top bits of the link type field carry FCS details, not the link type.
        linkLayerType = Int32(uint32(at: 20) & 0xffff)
        consumed += Self.fileHeaderLength
    }

    private func uint32(at offset: Int) -> UInt32 {
        let raw = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: consumed + offset, as: UInt32.self) }
        return isLittleEndian ? UInt32(littleEndian: raw) : UInt32(bigEndian: raw)
    }
}

/// Reads an attached capture from another program's pcap output, such as an Android device's tcpdump through adb.
/// Each read waits at most the capture's read timeout, so the loop sees a stop without the stream ending first.
final class PcapStreamPacketSource: PCPPNativeLivePacketSource {
    private static let chunkLength = 64 * 1024

    private let fileHandle: FileHandle
    private let timeoutMilliseconds: Int32
    private var parser = PcapStreamParser()
    private var chunk = [UInt8](repeating: 0, count: PcapStreamPacketSource.chunkLength)

    init(fileHandle: FileHandle, timeoutMilliseconds: Int) {
        self.fileHandle = fileHandle
        self.timeoutMilliseconds = Int32(clamping: max(timeoutMilliseconds, 1))
    }

    var linkLayerType: Int32 { parser.linkLayerType ?? Libpcap.dltEthernet }
    /// tcpdump on the device captures everything; the session's capture filter runs in its loop.
    var isKernelFiltered: Bool { false }

    // A buffered packet first; otherwise wait for bytes, and report a packet only once a whole one is in.
    func read() -> LibpcapPacketReadResult {
        if let result = bufferedPacket() { return result }

        var descriptor = pollfd(fd: fileHandle.fileDescriptor, events: Int16(POLLIN), revents: 0)
        let ready = poll(&descriptor, 1, timeoutMilliseconds)
        if ready == 0 || (ready < 0 && errno == EINTR) { return .timeout }
        guard ready > 0 else { return .failure(String(cString: strerror(errno))) }

        let count = chunk.withUnsafeMutableBytes { Darwin.read(fileHandle.fileDescriptor, $0.baseAddress, $0.count) }
        if count == 0 {
            return parser.hasPartialData ? .failure("The capture stream ended in the middle of a packet.") : .stopped
        }
        guard count > 0 else {
            return errno == EINTR || errno == EAGAIN ? .timeout : .failure(String(cString: strerror(errno)))
        }
        parser.append(Data(chunk[0..<count]))
        return bufferedPacket() ?? .timeout
    }

    // Reads time out on their own, so there's nothing to wake.
    func interrupt() {}

    func close() {
        try? fileHandle.close()
    }

    private func bufferedPacket() -> LibpcapPacketReadResult? {
        do {
            return try parser.nextPacket().map { .packet(header: $0.header, bytes: $0.bytes) }
        } catch {
            return .failure(error.localizedDescription)
        }
    }
}
