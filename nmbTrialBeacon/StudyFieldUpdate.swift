//
//  StudyFieldUpdate.swift
//  nmbTrialBeacon
//
//  Protocol fields from one ClinicalTrials.gov study, used only on the study
//  page after the person asks to show an update. Search keeps using the
//  bundled database. The saved copy is dropped when the snapshot changes.
//

import Foundation

struct StudyFieldLocation: Codable, Sendable {
    var facility: String?
    var city: String?
    var state: String?
    var country: String?
    var postalCode: String?
    var status: String?
    var latitude: Double?
    var longitude: Double?
    var contacts: [StudyContact]

    var location: TrialLocationInfo {
        TrialLocationInfo(
            facilityName: facility,
            city: city,
            state: state,
            country: country,
            postalCode: postalCode,
            status: status,
            latitude: latitude,
            longitude: longitude,
            contacts: contacts
        )
    }
}

struct StudyFieldUpdate: Codable, Sendable {
    var nctId: String
    var briefTitle: String
    var officialTitle: String?
    var overallStatus: String
    var statusDisplay: String
    var phaseDisplay: String?
    var includesPhase: Bool
    var studyTypeDisplay: String?
    /// `yyyy-MM-dd` from `lastUpdatePostDateStruct`.
    var lastUpdateDay: String
    var lastUpdateDisplay: String?
    var startDateDisplay: String?
    var completionDateDisplay: String?
    var firstPostedDay: String?
    var firstPostedDisplay: String?
    var briefSummary: String?
    var detailedDescription: String?
    var whyStopped: String?
    var leadSponsorName: String?
    var enrollmentCount: Int?
    var hasEligibility: Bool
    var genderEligibilityDisplay: String?
    var minAgeDisplay: String?
    var maxAgeDisplay: String?
    var stdAges: [String]
    var healthyVolunteers: Bool?
    var eligibilityInclusion: String?
    var eligibilityExclusion: String?
    var eligibilityRaw: String?
    var studyPopulation: String?
    var samplingMethod: String?
    var hasResults: Bool?
    var fdaRegulatedDrug: Bool?
    var hasExpandedAccess: Bool?
    var hasConditions: Bool
    var conditions: [String]
    var hasLocations: Bool
    var locations: [StudyFieldLocation]
    var centralContacts: [StudyContact]

    var eligibility: TrialEligibilityInfo {
        TrialEligibilityInfo(
            inclusion: eligibilityInclusion,
            exclusion: eligibilityExclusion,
            rawText: eligibilityRaw,
            studyPopulation: studyPopulation,
            samplingMethod: samplingMethod
        )
    }

    /// Later calendar day than the date stored for this study. Both are UTC days.
    func isNewer(than saved: Date) -> Bool {
        lastUpdateDay > Self.utcDay(saved)
    }

    nonisolated static func utcDay(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    nonisolated static func date(fromDay day: String) -> Date? {
        let parts = day.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(year: year, month: month, day: day))
    }

    nonisolated static func make(from root: [String: Any], nctId: String) -> StudyFieldUpdate? {
        guard let protocolSection = root["protocolSection"] as? [String: Any],
              let status = protocolSection["statusModule"] as? [String: Any],
              let overall = text(status["overallStatus"]),
              let lastDay = dateText(status["lastUpdatePostDateStruct"])
        else { return nil }

        let identification = protocolSection["identificationModule"] as? [String: Any]
        let description = protocolSection["descriptionModule"] as? [String: Any]
        let design = protocolSection["designModule"] as? [String: Any]
        let eligibility = protocolSection["eligibilityModule"] as? [String: Any]
        let conditionsModule = protocolSection["conditionsModule"] as? [String: Any]
        let contacts = protocolSection["contactsLocationsModule"] as? [String: Any]
        let oversight = protocolSection["oversightModule"] as? [String: Any]
        let sponsors = protocolSection["sponsorCollaboratorsModule"] as? [String: Any]
        let criteria = splitCriteria(text(eligibility?["eligibilityCriteria"]))
        let phases = design?["phases"] as? [String]

        return StudyFieldUpdate(
            nctId: nctId,
            briefTitle: text(identification?["briefTitle"]) ?? "",
            officialTitle: text(identification?["officialTitle"]),
            overallStatus: overall,
            statusDisplay: overall.replacingOccurrences(of: "_", with: " ").localizedCapitalized,
            phaseDisplay: phaseDisplay(phases ?? []),
            includesPhase: phases != nil,
            studyTypeDisplay: text(design?["studyType"]).map {
                $0.replacingOccurrences(of: "_", with: " ").localizedCapitalized
            },
            lastUpdateDay: lastDay,
            lastUpdateDisplay: display(lastDay),
            startDateDisplay: display(dateText(status["startDateStruct"])),
            completionDateDisplay: display(dateText(status["completionDateStruct"])),
            firstPostedDay: dateText(status["studyFirstPostDateStruct"]),
            firstPostedDisplay: display(dateText(status["studyFirstPostDateStruct"])),
            briefSummary: text(description?["briefSummary"]),
            detailedDescription: text(description?["detailedDescription"]),
            whyStopped: text(status["whyStopped"]),
            leadSponsorName: text((sponsors?["leadSponsor"] as? [String: Any])?["name"]),
            enrollmentCount: int((design?["enrollmentInfo"] as? [String: Any])?["count"]),
            hasEligibility: eligibility != nil,
            genderEligibilityDisplay: sexDisplay(text(eligibility?["sex"])),
            minAgeDisplay: text(eligibility?["minimumAge"]),
            maxAgeDisplay: text(eligibility?["maximumAge"]),
            stdAges: eligibility?["stdAges"] as? [String] ?? [],
            healthyVolunteers: eligibility?["healthyVolunteers"] as? Bool,
            eligibilityInclusion: criteria.inclusion,
            eligibilityExclusion: criteria.exclusion,
            eligibilityRaw: criteria.raw,
            studyPopulation: text(eligibility?["studyPopulation"]),
            samplingMethod: text(eligibility?["samplingMethod"]),
            hasResults: root["hasResults"] as? Bool,
            fdaRegulatedDrug: oversight?["isFdaRegulatedDrug"] as? Bool,
            hasExpandedAccess: (status["expandedAccessInfo"] as? [String: Any])?["hasExpandedAccess"] as? Bool,
            hasConditions: conditionsModule != nil,
            conditions: conditionsModule?["conditions"] as? [String] ?? [],
            hasLocations: contacts != nil,
            locations: (contacts?["locations"] as? [[String: Any]] ?? []).map(location),
            centralContacts: (contacts?["centralContacts"] as? [[String: Any]] ?? []).map(contact)
        )
    }

    private nonisolated static func phaseDisplay(_ phases: [String]) -> String? {
        let labels: [String] = phases.compactMap { token in
            switch token.uppercased() {
            case "EARLY_PHASE1": return "Early Phase 1"
            case "PHASE1": return "Phase 1"
            case "PHASE2": return "Phase 2"
            case "PHASE3": return "Phase 3"
            case "PHASE4": return "Phase 4"
            case "NA", "": return nil
            default: return token.replacingOccurrences(of: "_", with: " ").localizedCapitalized
            }
        }
        return labels.isEmpty ? nil : labels.joined(separator: " / ")
    }

    private nonisolated static func sexDisplay(_ token: String?) -> String? {
        switch token?.uppercased() {
        case "ALL": return "All"
        case "FEMALE": return "Female"
        case "MALE": return "Male"
        case let other?: return other.replacingOccurrences(of: "_", with: " ").localizedCapitalized
        case nil: return nil
        }
    }

    /// Registry criteria are one block with Inclusion / Exclusion headings.
    nonisolated static func criteriaText(_ info: TrialEligibilityInfo) -> String {
        [info.inclusion, info.exclusion, info.rawText]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    nonisolated static func splitCriteria(_ text: String?) -> (inclusion: String?, exclusion: String?, raw: String?) {
        guard let text, !text.isEmpty else { return (nil, nil, nil) }
        var mode = ""
        var inclusion: [String] = []
        var exclusion: [String] = []
        for line in text.components(separatedBy: .newlines) {
            let key = line.trimmingCharacters(in: .whitespaces)
                .lowercased()
                .trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            if key == "inclusion criteria" {
                mode = "inclusion"
                continue
            }
            if key == "exclusion criteria" {
                mode = "exclusion"
                continue
            }
            if mode == "exclusion" { exclusion.append(line) }
            else if mode == "inclusion" { inclusion.append(line) }
        }
        let included = inclusion.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let excluded = exclusion.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if included.isEmpty, excluded.isEmpty { return (nil, nil, text) }
        return (included.isEmpty ? nil : included, excluded.isEmpty ? nil : excluded, nil)
    }

    private nonisolated static func display(_ day: String?) -> String? {
        guard let day else { return nil }
        let parts = day.split(separator: "-")
        let precision: DatePrecision
        var full = day
        switch parts.count {
        case 3:
            precision = .day
        case 2:
            precision = .month
            full = day + "-01"
        case 1:
            precision = .year
            full = day + "-01-01"
        default:
            return day
        }
        guard let date = date(fromDay: full) else { return day }
        return TrialDateFormat.string(epochSeconds: Int64(date.timeIntervalSince1970), precision: precision) ?? day
    }

    private nonisolated static func dateText(_ value: Any?) -> String? {
        text((value as? [String: Any])?["date"])
    }

    private nonisolated static func location(_ row: [String: Any]) -> StudyFieldLocation {
        let geo = row["geoPoint"] as? [String: Any]
        return StudyFieldLocation(
            facility: text(row["facility"]),
            city: text(row["city"]),
            state: text(row["state"]),
            country: text(row["country"]),
            postalCode: text(row["zip"]),
            status: text(row["status"]),
            latitude: double(geo?["lat"]),
            longitude: double(geo?["lon"]),
            contacts: (row["contacts"] as? [[String: Any]] ?? []).map(contact)
        )
    }

    private nonisolated static func contact(_ row: [String: Any]) -> StudyContact {
        StudyContact(
            name: text(row["name"]),
            role: text(row["role"]),
            phone: text(row["phone"]),
            phoneExt: text(row["phoneExt"]),
            email: text(row["email"])
        )
    }

    private nonisolated static func text(_ value: Any?) -> String? {
        if let string = value as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let object = value as? [String: Any] {
            return text(object["name"]) ?? text(object["value"])
        }
        return nil
    }

    private nonisolated static func int(_ value: Any?) -> Int? {
        if let number = value as? Int { return number }
        if let number = value as? Double { return Int(number) }
        if let number = value as? NSNumber { return number.intValue }
        return nil
    }

    private nonisolated static func double(_ value: Any?) -> Double? {
        if let number = value as? Double { return number }
        if let number = value as? Int { return Double(number) }
        if let number = value as? NSNumber { return number.doubleValue }
        return nil
    }
}

extension TrialDetail {
    /// Protocol fields from a registry record. Interventions, outcomes, sponsors,
    /// results, publications, and FDA links stay on the bundled row.
    func applying(_ update: StudyFieldUpdate) -> TrialDetail {
        let updatedSummary = TrialSummary(
            trialId: summary.trialId,
            nctId: summary.nctId,
            briefTitle: update.briefTitle.isEmpty ? summary.briefTitle : update.briefTitle,
            overallStatus: update.overallStatus,
            statusDisplay: update.statusDisplay,
            phaseDisplay: update.includesPhase ? update.phaseDisplay : summary.phaseDisplay,
            studyTypeDisplay: update.studyTypeDisplay ?? summary.studyTypeDisplay,
            primaryCondition: update.hasConditions ? update.conditions.first : summary.primaryCondition,
            primaryCountry: update.hasLocations
                ? (update.locations.compactMap(\.country).first ?? summary.primaryCountry)
                : summary.primaryCountry,
            lastUpdatePostDate: StudyFieldUpdate.date(fromDay: update.lastUpdateDay) ?? summary.lastUpdatePostDate,
            firstPostedDate: update.firstPostedDay.flatMap(StudyFieldUpdate.date(fromDay:)) ?? summary.firstPostedDate,
            firstPostedDisplay: update.firstPostedDisplay ?? summary.firstPostedDisplay,
            lastUpdateDisplay: update.lastUpdateDisplay ?? summary.lastUpdateDisplay,
            conditionCount: update.hasConditions ? update.conditions.count : summary.conditionCount,
            locationCount: update.hasLocations ? update.locations.count : summary.locationCount,
            isActive: summary.isActive,
            summarySnippet: summary.summarySnippet
        )
        return TrialDetail(
            summary: updatedSummary,
            officialTitle: update.officialTitle ?? officialTitle,
            acronym: acronym,
            briefSummary: update.briefSummary ?? briefSummary,
            detailedDescription: update.detailedDescription ?? detailedDescription,
            detailedDescriptionHeldBack: update.detailedDescription == nil ? detailedDescriptionHeldBack : false,
            eligibilityCriteriaHeldBack: StudyFieldUpdate.criteriaText(update.eligibility).isEmpty ? eligibilityCriteriaHeldBack : false,
            outcomeDescriptionsHeldBack: outcomeDescriptionsHeldBack,
            startDateDisplay: update.startDateDisplay ?? startDateDisplay,
            completionDateDisplay: update.completionDateDisplay ?? completionDateDisplay,
            firstPostedDateDisplay: update.firstPostedDisplay ?? firstPostedDateDisplay,
            lastUpdateDisplay: update.lastUpdateDisplay ?? lastUpdateDisplay,
            genderEligibilityDisplay: update.hasEligibility ? update.genderEligibilityDisplay : genderEligibilityDisplay,
            minAgeDisplay: update.hasEligibility ? update.minAgeDisplay : minAgeDisplay,
            maxAgeDisplay: update.hasEligibility ? update.maxAgeDisplay : maxAgeDisplay,
            stdAges: update.hasEligibility ? update.stdAges : stdAges,
            healthyVolunteers: update.hasEligibility ? update.healthyVolunteers : healthyVolunteers,
            enrollmentCount: update.enrollmentCount ?? enrollmentCount,
            whyStopped: update.whyStopped,
            leadSponsorName: update.leadSponsorName ?? leadSponsorName,
            hasResults: update.hasResults ?? hasResults,
            fdaRegulatedDrug: update.fdaRegulatedDrug ?? fdaRegulatedDrug,
            hasExpandedAccess: update.hasExpandedAccess ?? hasExpandedAccess,
            conditions: update.hasConditions ? update.conditions : conditions,
            locations: update.hasLocations ? update.locations.map(\.location) : locations,
            interventions: interventions,
            arms: arms,
            outcomes: outcomes,
            sponsors: sponsors,
            collaborators: collaborators,
            results: results,
            eligibility: update.hasEligibility ? update.eligibility : eligibility,
            centralContacts: update.hasLocations ? update.centralContacts : centralContacts
        )
    }
}

extension StudyFieldUpdate {
    /// One complete study, used when the NCT id is not in this copy.
    nonisolated static func fetch(nctId: String) async throws -> StudyFieldUpdate {
        guard let url = URL(string: "https://clinicaltrials.gov/api/v2/studies/\(nctId)") else {
            throw StudyRecordError.unavailable
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data: Data
        let code: Int
        do {
            let (body, response) = try await URLSession.shared.data(for: request)
            data = body
            code = (response as? HTTPURLResponse)?.statusCode ?? 0
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw StudyRecordError.unavailable
        }
        guard (200..<300).contains(code),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let update = make(from: root, nctId: nctId)
        else { throw StudyRecordError.unavailable }
        return update
    }

    /// A study page for an NCT id this copy does not contain. `trialId` is 0
    /// so publication and FDA lookups must not run against it.
    func makeDetail() -> TrialDetail {
        let posted = Self.date(fromDay: lastUpdateDay) ?? Date()
        let active: Set<String> = [
            "RECRUITING", "NOT_YET_RECRUITING", "ENROLLING_BY_INVITATION", "ACTIVE_NOT_RECRUITING"
        ]
        let summary = TrialSummary(
            trialId: 0,
            nctId: nctId,
            briefTitle: briefTitle.isEmpty ? nctId : briefTitle,
            overallStatus: overallStatus,
            statusDisplay: statusDisplay,
            phaseDisplay: phaseDisplay,
            studyTypeDisplay: studyTypeDisplay,
            primaryCondition: conditions.first,
            primaryCountry: locations.compactMap(\.country).first,
            lastUpdatePostDate: posted,
            firstPostedDate: firstPostedDay.flatMap(Self.date(fromDay:)),
            firstPostedDisplay: firstPostedDisplay,
            lastUpdateDisplay: lastUpdateDisplay,
            conditionCount: conditions.count,
            locationCount: locations.count,
            isActive: active.contains(overallStatus),
            summarySnippet: nil
        )
        return TrialDetail(
            summary: summary,
            officialTitle: officialTitle,
            acronym: nil,
            briefSummary: briefSummary,
            detailedDescription: detailedDescription,
            detailedDescriptionHeldBack: false,
            eligibilityCriteriaHeldBack: false,
            outcomeDescriptionsHeldBack: false,
            startDateDisplay: startDateDisplay,
            completionDateDisplay: completionDateDisplay,
            firstPostedDateDisplay: firstPostedDisplay,
            lastUpdateDisplay: lastUpdateDisplay,
            genderEligibilityDisplay: hasEligibility ? genderEligibilityDisplay : nil,
            minAgeDisplay: hasEligibility ? minAgeDisplay : nil,
            maxAgeDisplay: hasEligibility ? maxAgeDisplay : nil,
            stdAges: hasEligibility ? stdAges : [],
            healthyVolunteers: hasEligibility ? healthyVolunteers : nil,
            enrollmentCount: enrollmentCount,
            whyStopped: whyStopped,
            leadSponsorName: leadSponsorName,
            hasResults: hasResults ?? false,
            fdaRegulatedDrug: fdaRegulatedDrug ?? false,
            hasExpandedAccess: hasExpandedAccess ?? false,
            conditions: hasConditions ? conditions : [],
            locations: hasLocations ? locations.map(\.location) : [],
            interventions: [],
            arms: [],
            outcomes: [],
            sponsors: [],
            collaborators: [],
            results: nil,
            eligibility: hasEligibility ? eligibility : nil,
            centralContacts: hasLocations ? centralContacts : []
        )
    }
}

enum StudyRecordError: LocalizedError {
    case unavailable

    var errorDescription: String? {
        "This study isn't in this copy. The record couldn't be loaded from ClinicalTrials.gov."
    }
}

enum StudyFieldUpdateStore {
    private struct File: Codable {
        var snapshot: TimeInterval
        var studies: [String: StudyFieldUpdate]
    }

    static func record(nctId: String, snapshot: TimeInterval) -> StudyFieldUpdate? {
        let file = load()
        guard file.snapshot == snapshot else { return nil }
        return file.studies[nctId]
    }

    static func save(_ update: StudyFieldUpdate, snapshot: TimeInterval) {
        var file = load()
        if file.snapshot != snapshot {
            file = File(snapshot: snapshot, studies: [:])
        }
        file.studies[update.nctId] = update
        guard let data = try? JSONEncoder().encode(file) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private static var url: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("trialbeacon-study-updates.json")
    }

    private static func load() -> File {
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data) else {
            return File(snapshot: -1, studies: [:])
        }
        return file
    }
}
