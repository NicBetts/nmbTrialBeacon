//
//  SavedFilters.swift
//  nmbTrialBeacon
//
//  Persistence for the Discover filter selection. This is plain storage with
//  no observable state, so it is a namespace rather than an object in the
//  environment.
//

import Foundation

enum SavedFilters {
    private static let key = "SavedTrialFilter"

    static func load() -> TrialFilter? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        guard let filter = TrialFilter.decoded(from: data), !filter.isEmpty else { return nil }
        return filter
    }

    static func save(_ filter: TrialFilter) {
        guard !filter.isEmpty else {
            UserDefaults.standard.removeObject(forKey: key)
            return
        }
        guard let data = try? JSONEncoder().encode(filter) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}
