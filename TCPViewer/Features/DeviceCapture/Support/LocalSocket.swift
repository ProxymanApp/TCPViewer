//
//  LocalSocket.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 30/11/26.
//

import Darwin
import Foundation

/// Blocking calls to a local daemon's socket (usbmuxd, the adb server); a 2 s timeout bounds a wedged one.
enum LocalSocket {
    struct Failure: Error {}

    /// A stream socket with send and receive timeouts that never raises SIGPIPE; the caller connects and closes it.
    static func make(family: Int32) -> Int32? {
        let descriptor = socket(family, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var noSigPipe: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        return descriptor
    }

    static func write(_ data: Data, to descriptor: Int32) throws {
        var sent = 0
        while sent < data.count {
            let count = data.withUnsafeBytes { Darwin.send(descriptor, $0.baseAddress!.advanced(by: sent), data.count - sent, 0) }
            guard count > 0 else { throw Failure() }
            sent += count
        }
    }

    static func read(count: Int, from descriptor: Int32) throws -> Data {
        var data = Data(count: count)
        var received = 0
        while received < count {
            let chunk = data.withUnsafeMutableBytes { Darwin.recv(descriptor, $0.baseAddress!.advanced(by: received), count - received, 0) }
            guard chunk > 0 else { throw Failure() }
            received += chunk
        }
        return data
    }
}
