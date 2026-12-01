//
//  IOSDeviceMonitor.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 30/11/26.
//

import Foundation

/// Watches for iPhones and iPads on USB for every window, so the sidebar lists a device as soon as it's plugged in.
/// A poll is one usbmuxd round trip; devicectl runs only when the USB list changes or a Device page is open.
final class IOSDeviceMonitor {
    static let shared = IOSDeviceMonitor()
    /// Posted on the main queue when `inventory` changes.
    static let didChangeNotification = Notification.Name("com.proxyman.tcpviewer.IOSDeviceMonitor.didChange")
    static let pollInterval: TimeInterval = 2

    private(set) var inventory: IOSDeviceInventory?
    private let service: IOSDeviceServicing
    private let notificationCenter: NotificationCenter
    private var timer: Timer?
    private var isRefreshing = false
    private var pendingDetailRefresh = false
    /// Device pages on screen: while any is, every poll reads trust and Developer Mode too.
    private var detailDemand = 0
    /// Callers of `refresh(completion:)` waiting for the next full read to land.
    private var refreshCompletions: [() -> Void] = []

    init(service: IOSDeviceServicing = IOSDeviceService.shared, notificationCenter: NotificationCenter = .default) {
        self.service = service
        self.notificationCenter = notificationCenter
    }

    deinit {
        timer?.invalidate()
    }

    func start() {
        guard timer == nil else { return }
        refresh()
        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in self?.poll() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    // A Device page counts itself in while visible; the polls get full details until it leaves.
    func setWantsDetails(_ wantsDetails: Bool) {
        detailDemand = max(0, detailDemand + (wantsDetails ? 1 : -1))
        if wantsDetails { refresh() }
    }

    /// Reads everything now (devicectl included), e.g. when the user asks to reconnect. `completion` runs on the
    /// main queue once a full read started after this call has landed in `inventory`.
    func refresh(completion: (() -> Void)? = nil) {
        if let completion { refreshCompletions.append(completion) }
        guard !isRefreshing else {
            pendingDetailRefresh = true
            return
        }
        read(includeDetails: true)
    }

    private func poll() {
        guard !isRefreshing else { return }
        read(includeDetails: detailDemand > 0 || inventory == nil)
    }

    private func read(includeDetails: Bool) {
        isRefreshing = true
        service.refresh(previous: inventory, includeDetails: includeDetails) { [weak self] inventory in
            guard let self else { return }
            self.isRefreshing = false
            if inventory != self.inventory {
                self.inventory = inventory
                self.notificationCenter.post(name: Self.didChangeNotification, object: self)
            }
            if self.pendingDetailRefresh {
                self.pendingDetailRefresh = false
                self.read(includeDetails: true)
                return
            }
            let completions = self.refreshCompletions
            self.refreshCompletions = []
            completions.forEach { $0() }
        }
    }
}
