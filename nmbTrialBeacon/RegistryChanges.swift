//
//  RegistryChanges.swift
//  nmbTrialBeacon
//
//  Studies posted since this database. Home asks only for a count. The list
//  asks for titles. A row downloads one study through the study page.
//  Counts and titles are kept until the snapshot date changes.
//

import Foundation

struct ChangeHeader: Codable, Hashable, Identifiable, Sendable {
    var nctId: String
    var title: String
    var status: String
    var inCopy: Bool

    var id: String { nctId }
}

/// How many of the registry posts are absent from this file, and how many are already in it.
struct ChangeSplit: Codable, Hashable, Sendable {
    var newCount: Int
    var updatedCount: Int
    var complete: Bool

    var total: Int { newCount + updatedCount }

    /// The installed database's UTC day. Local time would show the day before.
    static func title(since date: Date?) -> String {
        guard let date else { return "Since this install" }
        let formatted = date.formatted(
            Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: .gmt)
        )
        return "Since \(formatted)"
    }

    func caption(matchingProfile: Bool) -> String {
        var parts: [String] = []
        if newCount > 0 { parts.append("\(newCount.formatted()) new") }
        if updatedCount > 0 { parts.append("\(updatedCount.formatted()) updated") }
        var line = parts.joined(separator: " · ")
        if matchingProfile { line += ", matching your profile" }
        if !complete { line += " · more remain" }
        return line
    }
}

struct ChangesRoute: Hashable {
    var activeOnly: Bool
    var query: RegistryProfileQuery
    var reportedTotal: Int
}

struct ChangeHeaderPull: Sendable {
    var rows: [ChangeHeader]
    var total: Int?
    var complete: Bool
}

struct ChangeIDPull: Sendable {
    var ids: [String]
    var total: Int?
    var complete: Bool
}

enum ChangesError: LocalizedError {
    case unavailable

    var errorDescription: String? {
        "ClinicalTrials.gov didn't return this list."
    }
}

enum ChangesClient {
    private nonisolated static let headerFields = "NCTId,BriefTitle,OverallStatus"
    private nonisolated static let pageSize = 1000
    private nonisolated static let pageCap = 40

    /// NCT numbers only, so Home can split new from updated without titles.
    nonisolated static func identifiers(
        query: RegistryProfileQuery,
        since day: String,
        activeOnly: Bool
    ) async throws -> ChangeIDPull {
        var token: String?
        var ids: [String] = []
        var total: Int?
        var pages = 0
        var complete = false
        repeat {
            try Task.checkCancellation()
            pages += 1
            if pages > pageCap {
                return ChangeIDPull(ids: ids, total: total, complete: false)
            }
            guard let url = query.changesURL(
                since: day,
                activeOnly: activeOnly,
                pageToken: token,
                pageSize: pageSize,
                fields: "NCTId",
                countTotal: token == nil
            ) else { throw ChangesError.unavailable }
            let root = try await fetch(url)
            if total == nil { total = integer(root["totalCount"]) }
            let studies = root["studies"] as? [[String: Any]] ?? []
            for study in studies {
                let identification = (study["protocolSection"] as? [String: Any])?["identificationModule"] as? [String: Any]
                let nctId = (identification?["nctId"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if nctId.hasPrefix("NCT") { ids.append(nctId) }
            }
            token = root["nextPageToken"] as? String
            if token?.isEmpty == true { token = nil }
            if token == nil { complete = true }
        } while token != nil
        return ChangeIDPull(ids: ids, total: total, complete: complete)
    }

    /// Titles, NCT ids, and status. Stops after `pageCap` pages so a long
    /// delta cannot run without a bound. `complete` is false when more remain.
    nonisolated static func headers(
        query: RegistryProfileQuery,
        since day: String,
        activeOnly: Bool,
        onPage: @escaping @MainActor (Int, Int) -> Void
    ) async throws -> ChangeHeaderPull {
        var token: String?
        var rows: [ChangeHeader] = []
        var total: Int?
        var pages = 0
        var complete = false
        repeat {
            try Task.checkCancellation()
            pages += 1
            if pages > pageCap {
                return ChangeHeaderPull(rows: rows, total: total, complete: false)
            }
            guard let url = query.changesURL(
                since: day,
                activeOnly: activeOnly,
                pageToken: token,
                pageSize: pageSize,
                fields: headerFields,
                countTotal: token == nil
            ) else { throw ChangesError.unavailable }
            let root: [String: Any]
            do {
                root = try await fetch(url)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if rows.isEmpty { throw ChangesError.unavailable }
                return ChangeHeaderPull(rows: rows, total: total, complete: false)
            }
            if total == nil { total = integer(root["totalCount"]) }
            let studies = root["studies"] as? [[String: Any]] ?? []
            for study in studies {
                if let row = header(from: study) { rows.append(row) }
            }
            token = root["nextPageToken"] as? String
            if token?.isEmpty == true { token = nil }
            let loaded = rows.count
            let known = total
            await onPage(loaded, known ?? loaded)
            if token == nil { complete = true }
        } while token != nil
        return ChangeHeaderPull(rows: rows, total: total, complete: complete)
    }

    private nonisolated static func header(from study: [String: Any]) -> ChangeHeader? {
        let protocolSection = study["protocolSection"] as? [String: Any]
        let identification = protocolSection?["identificationModule"] as? [String: Any]
        let status = protocolSection?["statusModule"] as? [String: Any]
        let nctId = (identification?["nctId"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard nctId.hasPrefix("NCT") else { return nil }
        let title = (identification?["briefTitle"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let raw = (status?["overallStatus"] as? String) ?? ""
        let display = raw.isEmpty
            ? "Unknown"
            : raw.replacingOccurrences(of: "_", with: " ").localizedCapitalized
        return ChangeHeader(nctId: nctId, title: title.isEmpty ? nctId : title, status: display, inCopy: false)
    }

    private nonisolated static func fetch(_ url: URL) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        var last: Error = ChangesError.unavailable
        for attempt in 0..<3 {
            try Task.checkCancellation()
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                if code == 429 || code >= 500 {
                    last = ChangesError.unavailable
                    if attempt < 2 {
                        try await Task.sleep(nanoseconds: UInt64(attempt + 1) * 1_000_000_000)
                    }
                    continue
                }
                guard (200..<300).contains(code),
                      let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                else { throw ChangesError.unavailable }
                return root
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch let error as ChangesError {
                throw error
            } catch {
                last = error
                if attempt < 2 {
                    try await Task.sleep(nanoseconds: UInt64(attempt + 1) * 1_000_000_000)
                }
            }
        }
        throw last
    }

    private nonisolated static func integer(_ value: Any?) -> Int? {
        if let number = value as? Int { return number }
        if let number = value as? NSNumber { return number.intValue }
        return nil
    }
}

enum ChangesCache {
    struct ListBody: Codable {
        var total: Int
        var complete: Bool
        var headers: [ChangeHeader]
    }

    private struct File: Codable {
        var snapshot: TimeInterval
        var counts: [String: ChangeSplit]
        var lists: [String: ListBody]
    }

    static func split(key: String, snapshot: TimeInterval) -> ChangeSplit? {
        let file = load()
        guard file.snapshot == snapshot else { return nil }
        return file.counts[key]
    }

    static func list(key: String, snapshot: TimeInterval) -> ListBody? {
        let file = load()
        guard file.snapshot == snapshot else { return nil }
        return file.lists[key]
    }

    static func saveSplit(_ split: ChangeSplit, key: String, snapshot: TimeInterval) {
        var file = load()
        if file.snapshot != snapshot {
            file = File(snapshot: snapshot, counts: [:], lists: [:])
        }
        file.counts[key] = split
        if split.total == 0 { file.lists[key] = nil }
        write(file)
    }

    static func saveList(_ list: ListBody, split: ChangeSplit, key: String, snapshot: TimeInterval) {
        var file = load()
        if file.snapshot != snapshot {
            file = File(snapshot: snapshot, counts: [:], lists: [:])
        }
        file.lists[key] = list
        file.counts[key] = split
        write(file)
    }

    private static var url: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("trialbeacon-changes.json")
    }

    private static func load() -> File {
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data) else {
            return File(snapshot: -1, counts: [:], lists: [:])
        }
        return file
    }

    private static func write(_ file: File) {
        guard let data = try? JSONEncoder().encode(file) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
