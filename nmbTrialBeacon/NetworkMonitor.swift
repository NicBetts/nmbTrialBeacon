//
//  NetworkMonitor.swift
//  nmbTrialBeacon
//
//  Whether the phone has a connection the registry can use. Cellular counts.
//  The trial database on the device does not depend on this.
//

import Foundation
import Network

@MainActor
@Observable
final class NetworkMonitor {
    static let shared = NetworkMonitor()

    /// Nil until the first path update, so the mode line does not flash Offline.
    private(set) var isOnline: Bool?

    private let monitor = NWPathMonitor()
    private var started = false

    private init() {}

    func start() {
        guard !started else { return }
        started = true
        let queue = DispatchQueue(label: "trialbeacon.network")
        monitor.pathUpdateHandler = { path in
            let online = Self.online(path)
            DispatchQueue.main.async {
                NetworkMonitor.shared.apply(online)
            }
        }
        monitor.start(queue: queue)
        apply(Self.online(monitor.currentPath))
    }

    /// Reads the path again. Used when the app becomes active, so a change
    /// made in Control Center is on the subtitle without waiting for a redraw.
    func refresh() {
        apply(Self.online(monitor.currentPath))
    }

    private func apply(_ online: Bool) {
        if isOnline != online { isOnline = online }
    }

    private nonisolated static func online(_ path: NWPath) -> Bool {
        path.status == .satisfied
    }
}
