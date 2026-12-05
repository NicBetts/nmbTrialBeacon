//
//  RegistrySearchProbe.swift
//  nmbTrialBeacon
//
//  Homepage tests. Each tap downloads the complete ClinicalTrials.gov study
//  record, reads every field, then splits the NCT IDs into ones this file does
//  not have (new) and ones it already has (updated). Nothing runs until a
//  button is tapped. The studies are not shown on a page.
//

import Foundation
import SwiftUI

nonisolated struct RegistryProfileQuery: Hashable, Sendable {
    var conditions: [String]
    var sex: String?
    var ageRange: String?
    var ageYears: Int?
    var studyType: String?
    var acceptsHealthyVolunteers: Bool
    var country: String?

    var hasCriteria: Bool {
        !conditions.isEmpty || normalizedSex != nil || normalizedAge != nil
            || normalizedStudyType != nil || acceptsHealthyVolunteers || normalizedCountry != nil
    }

    var summary: String {
        var parts = ["Active studies"]
        if !conditions.isEmpty {
            parts.append(conditions.count == 1 ? "1 condition" : "\(conditions.count) conditions")
        }
        if let sex = normalizedSex {
            let name = sex == "MALE" ? "Male" : "Female"
            parts.append("\(name) or all sexes")
        }
        if let years = ageYears, (0...130).contains(years) {
            parts.append("age \(years)")
        } else if let age = normalizedAge {
            let name: String
            switch age {
            case "CHILD": name = "Child"
            case "ADULT": name = "Adult"
            case "OLDER_ADULT": name = "Older adult"
            default: name = age
            }
            parts.append(name)
        }
        if let study = normalizedStudyType {
            let name = switch study {
            case "INTERVENTIONAL": "Interventional"
            case "OBSERVATIONAL": "Observational"
            default: study.replacingOccurrences(of: "_", with: " ").localizedCapitalized
            }
            parts.append(name)
        }
        if acceptsHealthyVolunteers {
            parts.append("accepts healthy volunteers")
        }
        if let country = normalizedCountry {
            parts.append(country)
        }
        return parts.joined(separator: " · ")
    }

    /// One page of complete study records posted on or after `day`
    /// (`yyyy-MM-dd`). `activeOnly` keeps the patient test to studies still
    /// in progress. The researcher test leaves it off and passes an empty profile.
    func deltaPageURL(since day: String, activeOnly: Bool, pageToken: String?) -> URL? {
        var items = [
            URLQueryItem(name: "pageSize", value: "1000"),
        ]
        if let pageToken {
            items.append(URLQueryItem(name: "pageToken", value: pageToken))
        } else {
            items.append(URLQueryItem(name: "countTotal", value: "true"))
        }
        if activeOnly {
            items.append(URLQueryItem(
                name: "filter.overallStatus",
                value: "RECRUITING,NOT_YET_RECRUITING,ENROLLING_BY_INVITATION,ACTIVE_NOT_RECRUITING"
            ))
        }
        if !conditions.isEmpty {
            let expression = conditions.map(Self.quote).joined(separator: " OR ")
            items.append(URLQueryItem(name: "query.cond", value: expression))
        }
        var advanced = ["AREA[LastUpdatePostDate]RANGE[\(day),MAX]"]
        if let sex = normalizedSex {
            advanced.append("AREA[Sex](\(sex) OR ALL)")
        }
        if let age = normalizedAge {
            advanced.append("AREA[StdAge]\(age)")
        }
        if let study = normalizedStudyType {
            advanced.append("AREA[StudyType]\(study)")
        }
        if acceptsHealthyVolunteers {
            advanced.append("AREA[HealthyVolunteers]YES")
        }
        if let country = normalizedCountry {
            advanced.append("AREA[LocationCountry]\(Self.quote(country))")
        }
        items.append(URLQueryItem(name: "filter.advanced", value: advanced.joined(separator: " AND ")))
        var components = URLComponents(string: "https://clinicaltrials.gov/api/v2/studies")
        components?.queryItems = items
        return components?.url
    }

    /// Count or title page for the changes list. The timing tests keep
    /// `deltaPageURL`, which downloads complete records.
    func changesURL(
        since day: String,
        activeOnly: Bool,
        pageToken: String?,
        pageSize: Int,
        fields: String,
        countTotal: Bool
    ) -> URL? {
        var items = [
            URLQueryItem(name: "pageSize", value: String(pageSize)),
            URLQueryItem(name: "fields", value: fields),
        ]
        if let pageToken {
            items.append(URLQueryItem(name: "pageToken", value: pageToken))
        } else if countTotal {
            items.append(URLQueryItem(name: "countTotal", value: "true"))
        }
        if activeOnly {
            items.append(URLQueryItem(
                name: "filter.overallStatus",
                value: "RECRUITING,NOT_YET_RECRUITING,ENROLLING_BY_INVITATION,ACTIVE_NOT_RECRUITING"
            ))
        }
        if !conditions.isEmpty {
            let expression = conditions.map(Self.quote).joined(separator: " OR ")
            items.append(URLQueryItem(name: "query.cond", value: expression))
        }
        var advanced = ["AREA[LastUpdatePostDate]RANGE[\(day),MAX]"]
        if let sex = normalizedSex {
            advanced.append("AREA[Sex](\(sex) OR ALL)")
        }
        if let age = normalizedAge {
            advanced.append("AREA[StdAge]\(age)")
        }
        if let study = normalizedStudyType {
            advanced.append("AREA[StudyType]\(study)")
        }
        if acceptsHealthyVolunteers {
            advanced.append("AREA[HealthyVolunteers]YES")
        }
        if let country = normalizedCountry {
            advanced.append("AREA[LocationCountry]\(Self.quote(country))")
        }
        items.append(URLQueryItem(name: "filter.advanced", value: advanced.joined(separator: " AND ")))
        var components = URLComponents(string: "https://clinicaltrials.gov/api/v2/studies")
        components?.queryItems = items
        return components?.url
    }

    /// Stable across launches. Researcher and Patient keys stay distinct even
    /// when the profile fields are empty.
    var changesIdentity: String {
        [
            conditions.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.sorted().joined(separator: "\u{1f}"),
            normalizedSex ?? "",
            ageYears.map(String.init) ?? "",
            normalizedAge ?? "",
            normalizedStudyType ?? "",
            acceptsHealthyVolunteers ? "1" : "0",
            normalizedCountry ?? ""
        ].joined(separator: "\u{1e}")
    }

    static let catalog = RegistryProfileQuery(
        conditions: [],
        sex: nil,
        ageRange: nil,
        ageYears: nil,
        studyType: nil,
        acceptsHealthyVolunteers: false,
        country: nil
    )

    private var normalizedSex: String? {
        let value = sex?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
        return (value == "MALE" || value == "FEMALE") ? value : nil
    }

    private var normalizedAge: String? {
        if let years = ageYears, (0...130).contains(years) {
            if years < 18 { return "CHILD" }
            if years >= 65 { return "OLDER_ADULT" }
            return "ADULT"
        }
        let value = ageRange?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
        switch value {
        case "CHILD", "ADULT", "OLDER_ADULT": return value
        default: return nil
        }
    }

    private var normalizedStudyType: String? {
        let value = studyType?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
        return value.isEmpty ? nil : value
    }

    private var normalizedCountry: String? {
        let value = country?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? nil : value
    }

    private static func quote(_ term: String) -> String {
        let escaped = term
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}

struct RegistryRecordPull: Sendable {
    var nctId: String
    var briefTitle: String
    var milliseconds: Double
    var bytes: Int
    var fieldsRead: Int
}

struct RegistryDeltaResult: Sendable {
    var newCount: Int
    var updatedCount: Int
    var milliseconds: Double
    var pages: Int
    var listed: Int
    var apiTotal: Int?
    var localMilliseconds: Double
    var bytes: Int
    var fieldsRead: Int
}

enum RegistrySearchProbe {
    struct ListedIDs: Sendable {
        var ids: [String]
        var pages: Int
        var apiTotal: Int?
        var networkMilliseconds: Double
        var bytes: Int
        var fieldsRead: Int
    }

    /// One complete study record after every field has been read.
    struct ReadStudy: Sendable {
        var nctId: String
        var briefTitle: String
        var fieldsRead: Int
        var checksum: Int
    }

    /// Pages through every matching study posted on or after `day`. Each page
    /// is the complete record, and every field is read before the next page.
    nonisolated static func listIDs(
        query: RegistryProfileQuery,
        since day: String,
        activeOnly: Bool,
        onPage: @escaping @MainActor (Int, Int, Int?, Int) -> Void
    ) async throws -> ListedIDs {
        let started = ContinuousClock.now
        var pageToken: String?
        var pages = 0
        var ids = Set<String>()
        var apiTotal: Int?
        var bytes = 0
        var fieldsRead = 0
        repeat {
            try Task.checkCancellation()
            pages += 1
            if pages > 200 {
                throw ProbeError.message("Stopped after 200 pages so a stuck token cannot run forever.")
            }
            guard let url = query.deltaPageURL(since: day, activeOnly: activeOnly, pageToken: pageToken) else {
                throw ProbeError.message("The search could not be built.")
            }
            let page = try await fetchPage(url)
            if apiTotal == nil { apiTotal = page.total }
            ids.formUnion(page.ids)
            bytes += page.bytes
            fieldsRead += page.fieldsRead
            pageToken = page.next
            await onPage(pages, ids.count, apiTotal, bytes)
        } while pageToken != nil
        return ListedIDs(
            ids: Array(ids),
            pages: pages,
            apiTotal: apiTotal,
            networkMilliseconds: milliseconds(since: started),
            bytes: bytes,
            fieldsRead: fieldsRead)
    }

    /// Downloads one complete study and reads every field.
    nonisolated static func pullFullStudy(nctId: String) async throws -> (bytes: Int, study: ReadStudy) {
        guard let url = URL(string: "https://clinicaltrials.gov/api/v2/studies/\(nctId)") else {
            throw ProbeError.message("The study request could not be built.")
        }
        let data = try await fetchBody(url)
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ProbeError.message("The study could not be read.")
        }
        let study = root["protocolSection"] != nil
            ? root
            : ((root["studies"] as? [[String: Any]])?.first ?? root)
        return (data.count, readStudy(study, fallbackId: nctId))
    }

    /// Walks the whole record so the timing includes reading every field.
    nonisolated static func readStudy(_ study: [String: Any], fallbackId: String) -> ReadStudy {
        var fields = 0
        var checksum = 0
        countFields(study, into: &fields, checksum: &checksum)
        let identification = (study["protocolSection"] as? [String: Any])?["identificationModule"] as? [String: Any]
        let foundId = identification?["nctId"] as? String ?? ""
        let title = identification?["briefTitle"] as? String ?? ""
        return ReadStudy(
            nctId: foundId.isEmpty ? fallbackId : foundId,
            briefTitle: title,
            fieldsRead: fields,
            checksum: checksum)
    }

    nonisolated static func countFields(_ value: Any, into fields: inout Int, checksum: inout Int) {
        switch value {
        case let text as String:
            fields += 1
            for byte in text.utf8 { checksum = checksum &+ Int(byte) }
        case let number as NSNumber:
            fields += 1
            checksum = checksum &+ number.intValue
        case let items as [Any]:
            fields += 1
            for item in items { countFields(item, into: &fields, checksum: &checksum) }
        case let object as [String: Any]:
            fields += 1
            for (key, item) in object {
                for byte in key.utf8 { checksum = checksum &+ Int(byte) }
                countFields(item, into: &fields, checksum: &checksum)
            }
        default:
            fields += 1
        }
    }

    nonisolated static func fetchBody(_ url: URL) async throws -> Data {
        var last: Error = ProbeError.message("ClinicalTrials.gov did not respond.")
        for attempt in 0..<4 {
            try Task.checkCancellation()
            do {
                let (data, code) = try await fetchBodyAndStatus(url)
                if code == 429 || code >= 500 {
                    last = ProbeError.message("ClinicalTrials.gov did not respond (\(code)).")
                    if attempt < 3 {
                        try await Task.sleep(nanoseconds: UInt64(pow(2.0, Double(attempt)) * 1_500_000_000))
                    }
                    continue
                }
                guard (200..<300).contains(code) else {
                    throw ProbeError.message("ClinicalTrials.gov did not respond (\(code)).")
                }
                return data
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch let error as ProbeError {
                throw error
            } catch {
                last = error
                if attempt < 3 {
                    try await Task.sleep(nanoseconds: UInt64(pow(2.0, Double(attempt)) * 1_500_000_000))
                }
            }
        }
        throw last
    }

    nonisolated static func fetchPage(_ url: URL) async throws -> (ids: [String], next: String?, total: Int?, bytes: Int, fieldsRead: Int) {
        let data = try await fetchBody(url)
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ProbeError.message("The response could not be read.")
        }
        let total = root["totalCount"] as? Int ?? (root["totalCount"] as? NSNumber)?.intValue
        let studies = root["studies"] as? [[String: Any]] ?? []
        var ids: [String] = []
        var fieldsRead = 0
        ids.reserveCapacity(studies.count)
        for study in studies {
            let read = readStudy(study, fallbackId: "")
            fieldsRead += read.fieldsRead
            if read.checksum == Int.min { fieldsRead += 1 }
            if !read.nctId.isEmpty { ids.append(read.nctId) }
        }
        return (ids, root["nextPageToken"] as? String, total, data.count, fieldsRead)
    }

    nonisolated static func fetchBodyAndStatus(_ url: URL) async throws -> (Data, Int) {
        var request = URLRequest(url: url)
        request.timeoutInterval = 180
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        return (data, code)
    }

    nonisolated static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let elapsed = start.duration(to: .now)
        return Double(elapsed.components.seconds) * 1_000
            + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000
    }

    static func registryDay(from date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: date)
    }

    /// The first day that is not already inside the installed snapshot.
    static func dayAfterSnapshot(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let next = calendar.date(byAdding: .day, value: 1, to: date) ?? date
        return registryDay(from: next)
    }
}

private enum ProbeError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}

private enum DeltaTest: String {
    case patient
    case researcher
    case record
}

struct RegistrySearchProbeSection: View {
    let profile: UserProfile?

    @Environment(TrialDataService.self) private var data

    @State private var running: DeltaTest?
    @State private var progress = ""
    @State private var patient: RegistryDeltaResult?
    @State private var researcher: RegistryDeltaResult?
    @State private var record: RegistryRecordPull?
    @State private var patientError: String?
    @State private var researcherError: String?
    @State private var recordError: String?
    @State private var task: Task<Void, Never>?
    @State private var expanded = false

    private var query: RegistryProfileQuery {
        RegistryProfileQuery(
            conditions: profile?.conditionsOfInterest.map(\.name) ?? [],
            sex: profile?.gender,
            ageRange: profile?.ageRange,
            ageYears: profile?.ageYears,
            studyType: profile?.studyTypeInterest,
            acceptsHealthyVolunteers: profile?.wantsHealthyVolunteerStudies == true,
            country: profile?.country
        )
    }

    private var snapshot: Date? { data.stats?.sourceSnapshotDate }

    /// Same age as Data Status: days since the snapshot, or the build date when
    /// this copy has no snapshot.
    private var developerTestingTitle: String {
        guard let days = data.dataAgeDays, days >= 0 else { return "Developer testing only" }
        if days == 0 { return "Developer testing only · built today" }
        let word = days == 1 ? "day" : "days"
        return "Developer testing only · \(days) \(word) since last build"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Divider()
                .padding(.vertical, 6)
            Button {
                withAnimation(.smooth(duration: 0.2)) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Text(developerTestingTitle)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(developerTestingTitle)
            .accessibilityHint(expanded ? "Hides the tests" : "Shows the tests")
            if expanded {
            Text("Changes since this copy")
                .font(.title2.bold())
            Text("Each test downloads the complete study record and reads every field. The time includes that read. Patient and Researcher then check which of those studies are already in this copy.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let snapshot {
                Text("Since \(snapshot.formatted(date: .abbreviated, time: .omitted)) · \(RegistrySearchProbe.registryDay(from: snapshot))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            } else {
                Text("This copy has no snapshot date, so the tests cannot choose a start day.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            testBlock(
                kind: .patient,
                title: "Patient",
                detail: query.hasCriteria
                    ? "Complete records for active studies matching \(query.summary), posted since this copy."
                    : "Add a condition, sex, age group, or country to run the patient test.",
                result: patient,
                error: patientError
            )
            testBlock(
                kind: .researcher,
                title: "Researcher",
                detail: "Complete records for every study of any status posted since this copy.",
                result: researcher,
                error: researcherError
            )
            recordBlock
            }
        }
        .onDisappear { task?.cancel() }
    }

    @ViewBuilder
    private func testBlock(
        kind: DeltaTest,
        title: String,
        detail: String,
        result: RegistryDeltaResult?,
        error: String?
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.headline)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                if running == kind {
                    task?.cancel()
                } else {
                    task = Task { await run(kind) }
                }
            } label: {
                Text(buttonTitle(kind))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(snapshot == nil || (running != nil && running != kind) || (kind == .patient && !query.hasCriteria))

            if running == kind, !progress.isEmpty {
                Text(progress)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if let error, running != kind {
                Text(error)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let result, running != kind {
                resultView(result)
            }
        }
    }

    private var recordBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("One active study")
                .font(.headline)
            Text("Complete record for one active trial chosen at random from this copy. Every field is read, and the time includes that read.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                if running == .record {
                    task?.cancel()
                } else {
                    task = Task { await runRecord() }
                }
            } label: {
                Text(buttonTitle(.record))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(running != nil && running != .record)

            if running == .record, !progress.isEmpty {
                Text(progress)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if let recordError, running != .record {
                Text(recordError)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let record, running != .record {
                VStack(alignment: .leading, spacing: 2) {
                    Text(record.briefTitle.isEmpty ? record.nctId : record.briefTitle)
                        .lineLimit(2)
                    HStack {
                        Text(record.nctId)
                        Spacer()
                        Text(Self.format(milliseconds: record.milliseconds))
                            .monospacedDigit()
                            .fontWeight(.semibold)
                    }
                    Text("\(Self.format(bytes: record.bytes)) · \(record.fieldsRead.formatted()) fields read")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline)
            }
        }
    }

    private func buttonTitle(_ kind: DeltaTest) -> String {
        if running == kind { return "Stop" }
        let done: Bool
        switch kind {
        case .patient: done = patient != nil
        case .researcher: done = researcher != nil
        case .record: done = record != nil
        }
        return done ? "Time again" : "Time this"
    }

    private func resultView(_ result: RegistryDeltaResult) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("New")
                Spacer()
                Text(result.newCount.formatted())
                    .monospacedDigit()
            }
            HStack {
                Text("Updated")
                Spacer()
                Text(result.updatedCount.formatted())
                    .monospacedDigit()
            }
            HStack {
                Text("Time")
                Spacer()
                Text(Self.format(milliseconds: result.milliseconds))
                    .monospacedDigit()
                    .fontWeight(.semibold)
            }
            .font(.subheadline)
            Text(caption(result))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
    }

    private func caption(_ result: RegistryDeltaResult) -> String {
        var line = "\(result.pages) \(result.pages == 1 ? "page" : "pages") · \(result.listed.formatted()) studies · \(Self.format(bytes: result.bytes)) · \(result.fieldsRead.formatted()) fields read · local check \(Self.format(milliseconds: result.localMilliseconds))"
        if let total = result.apiTotal, total != result.listed {
            line += " · registry reported \(total.formatted())"
        }
        return line
    }

    private func runRecord() async {
        guard running == nil else { return }
        running = .record
        progress = "Choosing an active study…"
        recordError = nil
        defer {
            running = nil
            progress = ""
            task = nil
        }
        do {
            guard let nctId = await data.randomActiveNCTId() else {
                recordError = "No active study was found in this copy."
                return
            }
            try Task.checkCancellation()
            progress = "Reading \(nctId)…"
            let started = ContinuousClock.now
            let pulled = try await RegistrySearchProbe.pullFullStudy(nctId: nctId)
            try Task.checkCancellation()
            let milliseconds = RegistrySearchProbe.milliseconds(since: started)
            record = RegistryRecordPull(
                nctId: pulled.study.nctId,
                briefTitle: pulled.study.briefTitle,
                milliseconds: milliseconds,
                bytes: pulled.bytes,
                fieldsRead: pulled.study.fieldsRead)
            PerfTrace.shared.finish(
                "Registry record · one active study",
                since: started,
                detail: "\(pulled.study.nctId) · \(pulled.study.fieldsRead.formatted()) fields · \(pulled.study.checksum)"
            )
        } catch is CancellationError {
            progress = ""
        } catch {
            recordError = error.localizedDescription
        }
    }

    private func run(_ kind: DeltaTest) async {
        guard let snapshot, running == nil else { return }
        if kind == .patient, !query.hasCriteria { return }
        running = kind
        progress = "Asking ClinicalTrials.gov…"
        if kind == .patient { patientError = nil } else { researcherError = nil }
        defer {
            running = nil
            progress = ""
            task = nil
        }

        let profileQuery = kind == .patient ? query : RegistryProfileQuery(
            conditions: [], sex: nil, ageRange: nil, ageYears: nil,
            studyType: nil, acceptsHealthyVolunteers: false, country: nil)
        let day = RegistrySearchProbe.registryDay(from: snapshot)
        let started = ContinuousClock.now
        do {
            let listed = try await RegistrySearchProbe.listIDs(
                query: profileQuery,
                since: day,
                activeOnly: kind == .patient
            ) { pages, count, total, bytes in
                var line = "Page \(pages) · \(count.formatted()) studies"
                if let total { line += " of \(total.formatted())" }
                line += " · \(Self.format(bytes: bytes))"
                progress = line
            }
            try Task.checkCancellation()
            let localStart = ContinuousClock.now
            let known = await data.containedNCTIds(listed.ids)
            let localMilliseconds = RegistrySearchProbe.milliseconds(since: localStart)
            let updated = listed.ids.reduce(0) { $0 + (known.contains($1) ? 1 : 0) }
            let result = RegistryDeltaResult(
                newCount: listed.ids.count - updated,
                updatedCount: updated,
                milliseconds: RegistrySearchProbe.milliseconds(since: started),
                pages: listed.pages,
                listed: listed.ids.count,
                apiTotal: listed.apiTotal,
                localMilliseconds: localMilliseconds,
                bytes: listed.bytes,
                fieldsRead: listed.fieldsRead)
            if kind == .patient { patient = result } else { researcher = result }
            PerfTrace.shared.finish(
                kind == .patient ? "Registry delta · patient" : "Registry delta · researcher",
                since: .now.advanced(by: .milliseconds(-result.milliseconds)),
                detail: "new \(result.newCount) · updated \(result.updatedCount) · \(listed.fieldsRead.formatted()) fields"
            )
        } catch is CancellationError {
            progress = ""
        } catch {
            let message = error.localizedDescription
            if kind == .patient { patientError = message } else { researcherError = message }
        }
    }

    private static func format(milliseconds: Double) -> String {
        if milliseconds >= 1000 {
            return String(format: "%.1f s", milliseconds / 1000)
        }
        return "\(Int(milliseconds.rounded())) ms"
    }

    private static func format(bytes: Int) -> String {
        if bytes >= 1_000_000 {
            return String(format: "%.1f MB", Double(bytes) / 1_000_000)
        }
        if bytes >= 1_000 {
            return String(format: "%.0f KB", Double(bytes) / 1_000)
        }
        return "\(bytes) bytes"
    }
}
