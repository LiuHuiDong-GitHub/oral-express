//  NetworkMonitor.swift
//  原生网络状态监听（原版用 navigator.onLine）。用 NWPathMonitor 持续跟踪，供手动同步判断。

import Foundation
import Network

final class NetworkMonitor {

    static let shared = NetworkMonitor()

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.oralexpress.network")
    private var _isOnline = true

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            self?._isOnline = path.status == .satisfied
        }
        monitor.start(queue: queue)
    }

    var isOnline: Bool { _isOnline }
    var isOffline: Bool { !_isOnline }
}
