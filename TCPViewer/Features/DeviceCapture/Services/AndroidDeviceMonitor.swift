//
//  AndroidDeviceMonitor.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 30/11/26.
//

import Foundation

/// Watches adb's device list for every window, so the sidebar lists an Android device as soon as adb sees it.
/// A poll is one round trip to the adb server; adb's server is started only while a Device page shows Android.
final class AndroidDeviceMonitor {
    static let shared = AndroidDeviceMonitor()
    /// Posted on the main queue when `inventory` changes.
    static let didChangeNotification = Notification.Name("com.proxyman.tcpviewer.AndroidDeviceMonitor.didChange")
    static let pollInterval: TimeInterval = 2

    private(set) var inventory: AndroidDeviceInventory?
    private let service: AndroidDeviceServicing
    private let notificationCenter: NotificationCenter
    private var timer: Timer?
    private var isRefreshing = false
    private var pendingRefresh = false
    /// Android guides on screen: while any is, a poll starts adb's server if it isn't running.
    private var pageDemand = 0
    /// A caller asked the next read to start adb's server, e.g. automation listing devices.
    private var startsServerOnNextRead = false
    /// Callers of `refresh(startingServer:completion:)` waiting for the next read to land.
    private var refreshCompletions: [() -> Void] = []

    init(service: AndroidDeviceServicing = AndroidDeviceService.shared, notificationCenter: NotificationCenter = .default) {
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

    // An Android guide counts itself in while visible, so adb's server runs for it.
    func setPageVisible(_ isVisible: Bool) {
        pageDemand = max(0, pageDemand + (isVisible ? 1 : -1))
        if isVisible { refresh() }
    }

    /// Reads the device list now, e.g. when the user asks to check again. `startingServer` starts adb's server for
    /// this read; `completion` runs on the main queue once a read started after this call has landed in `inventory`.
    func refresh(startingServer: Bool = false, completion: (() -> Void)? = nil) {
        if startingServer { startsServerOnNextRead = true }
        if let completion { refreshCompletions.append(completion) }
        guard !isRefreshing else {
            pendingRefresh = true
            return
        }
        read()
    }

    private func poll() {
        guard !isRefreshing else { return }
        read()
    }

    private func read() {
        isRefreshing = true
        let startsServer = pageDemand > 0 || startsServerOnNextRead
        startsServerOnNextRead = false
        service.refresh(startsServer: startsServer) { [weak self] inventory in
            guard let self else { return }
            self.isRefreshing = false
            if inventory != self.inventory {
                self.inventory = inventory
                self.notificationCenter.post(name: Self.didChangeNotification, object: self)
            }
            if self.pendingRefresh {
                self.pendingRefresh = false
                self.read()
                return
            }
            let completions = self.refreshCompletions
            self.refreshCompletions = []
            completions.forEach { $0() }
        }
    }
}
