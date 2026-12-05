//
//  HomeFocus.swift
//  nmbTrialBeacon
//
//  The Settings persona. Researcher keeps the catalog home. Patient builds
//  Home from the saved profile. Discover, Search, and study pages stay available.
//

import Foundation

enum HomeFocus: String, CaseIterable, Identifiable {
    case research
    case forMe

    static let storageKey = "homeFocus"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .research: return "Researcher"
        case .forMe: return "Patient"
        }
    }

    var footnote: String {
        switch self {
        case .research:
            return "Home is the catalog: Featured, nearby studies, On this day, and recent activity."
        case .forMe:
            return "Home lists active studies that match the details below. A saved sex also includes studies listed as all sexes. This is not a medical assessment."
        }
    }
}
