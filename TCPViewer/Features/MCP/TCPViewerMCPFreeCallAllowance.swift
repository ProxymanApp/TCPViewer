//
//  TCPViewerMCPFreeCallAllowance.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 13/12/26.
//

import Foundation

// Counts MCP tool calls made without PRO. The count lives in memory, so relaunching TCP Viewer gives a fresh allowance.
final class TCPViewerMCPFreeCallAllowance {
    static let shared = TCPViewerMCPFreeCallAllowance()
    static let didChangeNotification = Notification.Name("TCPViewerMCPFreeCallAllowanceDidChange")
    static let defaultLimit = 50

    let limit: Int
    private let lock = NSLock()
    private var usedCount = 0

    init(limit: Int = TCPViewerMCPFreeCallAllowance.defaultLimit) {
        precondition(limit >= 0)
        self.limit = limit
    }

    // Number of free calls left before MCP needs PRO or a relaunch.
    var remainingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return limit - usedCount
    }

    // Use one free call; returns false once every free call is used.
    func consume() -> Bool {
        lock.lock()
        let consumed = usedCount < limit
        if consumed {
            usedCount += 1
        }
        lock.unlock()

        if consumed {
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        }
        return consumed
    }
}
