//
//  StudyLiveCheck.swift
//  nmbTrialBeacon
//
//  Explicit, one-study lookup against ClinicalTrials.gov. The request sends
//  only the NCT id. Opening a study asks for the posted date in the background.
//  The full record is downloaded only when the person taps the badge. Status
//  and contacts from a manual check stay for this session. A shown update is
//  kept until the person asks, then saved by the caller.
//
//  Schema v15 stores the same contacts in the detail blob. This check remains
//  the fallback when the file has none, and it is the only way to see whether
//  status or contacts changed after the snapshot. Nothing here runs on appear.
//

import Foundation

nonisolated struct StudyContact: Hashable, Codable, Sendable {
    var name: String?
    var role: String?
    var phone: String?
    /// Shown next to the number. Never appended to the `tel:` URL.
    var phoneExt: String?
    var email: String?

    var hasReachableAddress: Bool {
        !(email ?? "").isEmpty || !(phone ?? "").isEmpty
    }

    var roleDisplay: String? {
        switch role?.uppercased() {
        case "CONTACT": return "Contact"
        case "PRINCIPAL_INVESTIGATOR": return "Principal investigator"
        case let other?:
            let cleaned = other.replacingOccurrences(of: "_", with: " ")
            return cleaned.localizedCapitalized
        default:
            return nil
        }
    }

    var phoneDisplay: String? {
        guard let phone, !phone.isEmpty else { return nil }
        if let phoneExt, !phoneExt.isEmpty { return "\(phone) ext. \(phoneExt)" }
        return phone
    }
}

struct StudyLiveLocation: Hashable, Sendable {
    var facility: String?
    var city: String?
    var state: String?
    var country: String?
    var status: String?
    var contacts: [StudyContact]
}

struct StudyLiveSnapshot: Hashable, Sendable {
    var nctId: String
    var overallStatus: String
    var statusDisplay: String
    var lastUpdateDisplay: String?
    var checkedAt: Date
    var centralContacts: [StudyContact]
    var locations: [StudyLiveLocation]

    func matches(_ site: TrialLocationInfo) -> StudyLiveLocation? {
        let wantFacility = Self.norm(site.facilityName)
        let wantCity = Self.norm(site.city)
        let wantCountry = Self.norm(site.country)
        return locations.first { loc in
            let facility = Self.norm(loc.facility)
            let city = Self.norm(loc.city)
            let country = Self.norm(loc.country)
            if !wantFacility.isEmpty, facility == wantFacility, city == wantCity { return true }
            if wantFacility.isEmpty, !wantCity.isEmpty, city == wantCity, country == wantCountry { return true }
            return false
        }
    }

    func contacts(for site: TrialLocationInfo?) -> (contacts: [StudyContact], isCentral: Bool) {
        if let site, let loc = matches(site) {
            let reachable = loc.contacts.filter(\.hasReachableAddress)
            if !reachable.isEmpty { return (reachable, false) }
        }
        let central = centralContacts.filter(\.hasReachableAddress)
        return (central, true)
    }

    private static func norm(_ value: String?) -> String {
        (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

@MainActor
@Observable
final class StudyLiveCheck {
    static let shared = StudyLiveCheck()

    private(set) var snapshots: [String: StudyLiveSnapshot] = [:]
    /// Posted day (`yyyy-MM-dd`) from the background date check.
    private(set) var probedDays: [String: String] = [:]
    /// Parsed from the last full check. Not shown until the person taps the badge.
    private(set) var pendingUpdates: [String: StudyFieldUpdate] = [:]
    /// Shown on the study page. Also restored from disk for this database.
    private(set) var shownUpdates: [String: StudyFieldUpdate] = [:]
    private(set) var loading: Set<String> = []
    private(set) var errors: [String: String] = [:]

    private init() {}

    func snapshot(for nctId: String) -> StudyLiveSnapshot? { snapshots[nctId] }
    func probedDay(for nctId: String) -> String? { probedDays[nctId] }
    func pendingUpdate(for nctId: String) -> StudyFieldUpdate? { pendingUpdates[nctId] }
    func shownUpdate(for nctId: String) -> StudyFieldUpdate? { shownUpdates[nctId] }
    func isLoading(_ nctId: String) -> Bool { loading.contains(nctId) }
    func error(for nctId: String) -> String? { errors[nctId] }

    /// Puts a registry record on the study page. Saving it is the caller's job.
    func present(_ update: StudyFieldUpdate) {
        shownUpdates[update.nctId] = update
    }

    /// Date-only check used when a study page opens. Failures stay quiet: the
    /// bundled record is already on screen. Does not download the study body.
    func probe(nctId: String) async {
        guard Self.isNCT(nctId), !loading.contains(nctId) else { return }
        guard let url = URL(string: "https://clinicaltrials.gov/api/v2/studies/\(nctId)?fields=protocolSection.statusModule") else { return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let protocolSection = root["protocolSection"] as? [String: Any],
                  let status = protocolSection["statusModule"] as? [String: Any],
                  let day = (status["lastUpdatePostDateStruct"] as? [String: Any])?["date"] as? String,
                  !day.isEmpty
            else { return }
            probedDays[nctId] = day
        } catch {
            return
        }
    }

    func check(nctId: String) async {
        guard Self.isNCT(nctId) else {
            errors[nctId] = "This is not a ClinicalTrials.gov NCT number."
            return
        }
        loading.insert(nctId)
        errors[nctId] = nil
        defer { loading.remove(nctId) }

        guard let url = URL(string: "https://clinicaltrials.gov/api/v2/studies/\(nctId)") else { return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code) else {
                errors[nctId] = code == 404
                    ? "ClinicalTrials.gov has no study with this NCT number."
                    : "ClinicalTrials.gov did not respond (\(code)). The saved record is unchanged."
                return
            }
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let snapshot = Self.parse(root, nctId: nctId) else {
                errors[nctId] = "The response could not be read. The saved record is unchanged."
                return
            }
            snapshots[nctId] = snapshot
            if let update = StudyFieldUpdate.make(from: root, nctId: nctId) {
                pendingUpdates[nctId] = update
            }
        } catch {
            errors[nctId] = "Could not reach ClinicalTrials.gov. The saved record is unchanged."
        }
    }

    private static func isNCT(_ id: String) -> Bool {
        id.range(of: #"^NCT\d{8}$"#, options: .regularExpression) != nil
    }

    private static func parse(_ root: [String: Any], nctId: String) -> StudyLiveSnapshot? {
        guard let protocolSection = root["protocolSection"] as? [String: Any],
              let status = protocolSection["statusModule"] as? [String: Any],
              let overall = status["overallStatus"] as? String,
              !overall.isEmpty
        else { return nil }

        let updated = (status["lastUpdatePostDateStruct"] as? [String: Any])?["date"] as? String
        let contactsModule = protocolSection["contactsLocationsModule"] as? [String: Any]
        let central = (contactsModule?["centralContacts"] as? [[String: Any]] ?? []).map(contact)
        let locations = (contactsModule?["locations"] as? [[String: Any]] ?? []).map { row in
            StudyLiveLocation(
                facility: text(row["facility"]),
                city: text(row["city"]),
                state: text(row["state"]),
                country: text(row["country"]),
                status: text(row["status"]),
                contacts: (row["contacts"] as? [[String: Any]] ?? []).map(contact)
            )
        }
        return StudyLiveSnapshot(
            nctId: nctId,
            overallStatus: overall,
            statusDisplay: overall.replacingOccurrences(of: "_", with: " ").localizedCapitalized,
            lastUpdateDisplay: updated,
            checkedAt: Date(),
            centralContacts: central,
            locations: locations
        )
    }

    private static func contact(_ row: [String: Any]) -> StudyContact {
        StudyContact(
            name: text(row["name"]),
            role: text(row["role"]),
            phone: text(row["phone"]),
            phoneExt: text(row["phoneExt"]),
            email: text(row["email"])
        )
    }

    /// Facility is a string in API v2. Older payloads used an object with a name.
    private static func text(_ value: Any?) -> String? {
        if let string = value as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let object = value as? [String: Any] {
            return text(object["name"]) ?? text(object["value"])
        }
        return nil
    }
}
