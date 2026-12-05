//
//  HeldCriteria.swift
//  nmbTrialBeacon
//
//  Schema v17 leaves some eligibility criteria out of the database and stores
//  a URL template plus a JSON path in db_metadata. The text is fetched only
//  when the user asks, then kept on this device until the snapshot changes.
//  The template is not the human study page.
//

import Foundation

enum HeldCriteriaError: LocalizedError {
    case unavailable
    case missing
    case failed

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return "This copy has no address for the eligibility criteria."
        case .missing:
            return "ClinicalTrials.gov did not include eligibility criteria."
        case .failed:
            return "The eligibility criteria couldn’t be loaded. The saved study is unchanged."
        }
    }
}

enum HeldCriteriaFetch {
    nonisolated static func load(nctId: String, template: String, path: String) async throws -> String {
        do {
            return try await HeldDescriptionFetch.load(nctId: nctId, template: template, path: path)
        } catch let error as HeldDescriptionError {
            switch error {
            case .unavailable: throw HeldCriteriaError.unavailable
            case .missing: throw HeldCriteriaError.missing
            case .failed: throw HeldCriteriaError.failed
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw HeldCriteriaError.failed
        }
    }
}

enum HeldCriteriaStore {
    private struct File: Codable {
        var snapshot: TimeInterval
        var texts: [String: String]
    }

    static func text(nctId: String, snapshot: TimeInterval) -> String? {
        let file = load()
        guard file.snapshot == snapshot else { return nil }
        return file.texts[nctId]
    }

    static func save(nctId: String, text: String, snapshot: TimeInterval) {
        var file = load()
        if file.snapshot != snapshot {
            file = File(snapshot: snapshot, texts: [:])
        }
        file.texts[nctId] = text
        guard let data = try? JSONEncoder().encode(file) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private static var url: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("trialbeacon-held-criteria.json")
    }

    private static func load() -> File {
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data) else {
            return File(snapshot: -1, texts: [:])
        }
        return file
    }
}
