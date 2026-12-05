//
//  SuitabilityCompare.swift
//  nmbTrialBeacon
//
//  Compares the saved profile with structured eligibility fields only.
//  Inclusion and exclusion prose is shown as not assessed. There is no score.
//

import SwiftUI

enum SuitabilityKind: String {
    case fits = "Fits what you saved"
    case conflict = "Conflicts with what you saved"
    case unknown = "Not in your profile"
    case notAssessed = "Not assessed"
}

struct SuitabilityRow: Identifiable {
    let id = UUID()
    let title: String
    let detail: String
    let kind: SuitabilityKind
}

enum SuitabilityCompare {
    static func rows(profile: UserProfile?, detail: TrialDetail) -> [SuitabilityRow] {
        [
            sex(profile: profile, detail: detail),
            age(profile: profile, detail: detail),
            country(profile: profile, detail: detail),
            SuitabilityRow(
                title: "Inclusion and exclusion criteria",
                detail: "The published criteria in this section were not compared with your profile, and this is not a medical assessment.",
                kind: .notAssessed
            )
        ]
    }

    private static func sex(profile: UserProfile?, detail: TrialDetail) -> SuitabilityRow {
        guard let saved = norm(profile?.gender), !saved.isEmpty else {
            return SuitabilityRow(title: "Sex", detail: "Sex is not in your saved profile.", kind: .unknown)
        }
        guard let listed = norm(detail.genderEligibilityDisplay), !listed.isEmpty else {
            return SuitabilityRow(title: "Sex", detail: "This study does not list a sex requirement.", kind: .unknown)
        }
        if listed == "all" || listed == "both" || listed.contains("all") {
            return SuitabilityRow(
                title: "Sex",
                detail: "The study lists all sexes. That does not conflict with \(label(saved)).",
                kind: .fits
            )
        }
        if listed == saved || listed.contains(saved) {
            return SuitabilityRow(
                title: "Sex",
                detail: "Your saved sex (\(label(saved))) matches the study listing.",
                kind: .fits
            )
        }
        return SuitabilityRow(
            title: "Sex",
            detail: "Your saved sex is \(label(saved)). The study lists \(detail.genderEligibilityDisplay ?? listed).",
            kind: .conflict
        )
    }

    private static func age(profile: UserProfile?, detail: TrialDetail) -> SuitabilityRow {
        if let years = profile?.ageYears, (0...130).contains(years) {
            return exactAge(years, detail: detail)
        }
        guard let saved = profile?.ageRange, !saved.isEmpty else {
            return SuitabilityRow(title: "Age", detail: "An age is not in your saved profile.", kind: .unknown)
        }
        return ageBand(saved, detail: detail)
    }

    private static func exactAge(_ years: Int, detail: TrialDetail) -> SuitabilityRow {
        let minimum = yearsValue(detail.minAgeDisplay)
        let maximum = yearsValue(detail.maxAgeDisplay)
        let band = UserProfile.ageBand(for: years)
        if let minimum, Double(years) < minimum {
            return SuitabilityRow(
                title: "Age",
                detail: "Your saved age is \(years). This study lists a minimum of \(detail.minAgeDisplay ?? "\(minimum)").",
                kind: .conflict
            )
        }
        if let maximum, Double(years) > maximum {
            return SuitabilityRow(
                title: "Age",
                detail: "Your saved age is \(years). This study lists a maximum of \(detail.maxAgeDisplay ?? "\(maximum)").",
                kind: .conflict
            )
        }
        if minimum != nil || maximum != nil {
            let window = [detail.minAgeDisplay, detail.maxAgeDisplay].compactMap { $0 }.joined(separator: " – ")
            return SuitabilityRow(
                title: "Age",
                detail: "Your saved age is \(years). This study lists \(window).",
                kind: .fits
            )
        }
        var row = ageBand(band, detail: detail)
        row = SuitabilityRow(
            title: "Age",
            detail: "Your saved age is \(years). \(row.detail)",
            kind: row.kind
        )
        return row
    }

    private static func ageBand(_ saved: String, detail: TrialDetail) -> SuitabilityRow {
        let groups = Set(detail.stdAges.map { $0.uppercased() })
        guard !groups.isEmpty else {
            return SuitabilityRow(
                title: "Age",
                detail: "This study does not list a standard age group, so it was not compared.",
                kind: .unknown
            )
        }
        let name = ageLabel(saved)
        if groups.contains(saved.uppercased()) {
            return SuitabilityRow(
                title: "Age",
                detail: "Your saved age group (\(name)) is one of the groups this study lists.",
                kind: .fits
            )
        }
        return SuitabilityRow(
            title: "Age",
            detail: "Your saved age group is \(name). This study lists \(groups.sorted().map(ageLabel).joined(separator: ", ")).",
            kind: .conflict
        )
    }

    /// "18 Years", "6 Months", and the other registry units, as years.
    private static func yearsValue(_ display: String?) -> Double? {
        guard let display else { return nil }
        let parts = display.split(separator: " ")
        guard let number = Double(parts.first ?? "") else { return nil }
        let unit = parts.dropFirst().joined(separator: " ").lowercased()
        if unit.contains("month") { return number / 12 }
        if unit.contains("week") { return number / 52 }
        if unit.contains("day") { return number / 365 }
        return number
    }

    private static func country(profile: UserProfile?, detail: TrialDetail) -> SuitabilityRow {
        guard let saved = profile?.country?.trimmingCharacters(in: .whitespacesAndNewlines), !saved.isEmpty else {
            return SuitabilityRow(title: "Country", detail: "A country is not in your saved profile.", kind: .unknown)
        }
        let sites = detail.locations.compactMap(\.country).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard !sites.isEmpty else {
            return SuitabilityRow(title: "Country", detail: "This study has no listed sites to compare.", kind: .unknown)
        }
        if sites.contains(where: { $0.caseInsensitiveCompare(saved) == .orderedSame }) {
            return SuitabilityRow(
                title: "Country",
                detail: "A listed site is in \(saved). That is not a promise you can enrol there.",
                kind: .fits
            )
        }
        return SuitabilityRow(
            title: "Country",
            detail: "None of the listed sites are in \(saved).",
            kind: .conflict
        )
    }

    private static func norm(_ value: String?) -> String? {
        value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func label(_ token: String) -> String {
        switch token {
        case "female": return "female"
        case "male": return "male"
        default: return token.replacingOccurrences(of: "_", with: " ")
        }
    }

    private static func ageLabel(_ token: String) -> String {
        switch token.uppercased() {
        case "CHILD": return "Child (0–17)"
        case "ADULT": return "Adult (18–64)"
        case "OLDER_ADULT": return "Older adult (65+)"
        default: return token.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    static func shareSentence(profile: UserProfile?, detail: TrialDetail) -> String {
        let parts = rows(profile: profile, detail: detail).map { "\($0.title): \($0.detail)" }
        return "Compared with the profile saved on this device. " + parts.joined(separator: " ")
    }
}

extension SuitabilityKind {
    var tint: Color {
        switch self {
        case .fits: return .green
        case .conflict: return .orange
        case .unknown, .notAssessed: return .secondary
        }
    }
}
