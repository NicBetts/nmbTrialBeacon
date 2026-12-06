//
//  HeldOutcomes.swift
//  nmbTrialBeacon
//
//  Schema v18 leaves some outcome paragraphs out of the database and stores
//  a URL template plus a JSON path in db_metadata. The paragraphs load when
//  the study is opened, then stay on this device until the snapshot changes.
//  The template is not the human study page.
//

import Foundation

struct HeldOutcomeDescriptions: Codable, Equatable, Sendable {
    var primary: [String]
    var secondary: [String]
    var other: [String]

    /// Fills empty paragraphs in file order. A paragraph already in the file stays.
    func applied(to outcomes: [TrialOutcomeInfo]) -> [TrialOutcomeInfo] {
        var primary = primary
        var secondary = secondary
        var other = other
        return outcomes.map { outcome in
            let incoming: String
            switch outcome.type.uppercased() {
            case "PRIMARY":
                incoming = primary.isEmpty ? "" : primary.removeFirst()
            case "SECONDARY":
                incoming = secondary.isEmpty ? "" : secondary.removeFirst()
            default:
                incoming = other.isEmpty ? "" : other.removeFirst()
            }
            let stored = outcome.details?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard stored.isEmpty, !incoming.isEmpty else { return outcome }
            var filled = outcome
            filled.details = incoming
            return filled
        }
    }
}

enum HeldOutcomeError: LocalizedError {
    case unavailable
    case missing
    case failed

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return "This copy has no address for the outcome descriptions."
        case .missing:
            return "ClinicalTrials.gov did not include outcome descriptions."
        case .failed:
            return "The outcome descriptions couldn’t be loaded. The saved study is unchanged."
        }
    }
}

enum HeldOutcomeFetch {
    nonisolated static func load(nctId: String, template: String, path: String) async throws -> HeldOutcomeDescriptions {
        let concrete = template.replacingOccurrences(of: "{nct_id}", with: nctId)
        guard let url = URL(string: concrete) else { throw HeldOutcomeError.unavailable }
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
            throw HeldOutcomeError.failed
        }
        guard (200..<300).contains(code),
              let json = try? JSONSerialization.jsonObject(with: data),
              let module = object(at: path, in: json)
        else { throw HeldOutcomeError.missing }
        return HeldOutcomeDescriptions(
            primary: descriptions(module["primaryOutcomes"]),
            secondary: descriptions(module["secondaryOutcomes"]),
            other: descriptions(module["otherOutcomes"])
        )
    }

    private nonisolated static func object(at path: String, in json: Any) -> [String: Any]? {
        var node: Any = json
        for key in path.split(separator: ".").map(String.init) {
            guard let object = node as? [String: Any], let next = object[key] else { return nil }
            node = next
        }
        return node as? [String: Any]
    }

    private nonisolated static func descriptions(_ value: Any?) -> [String] {
        guard let rows = value as? [[String: Any]] else { return [] }
        return rows.map { row in
            let text = (row["description"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return text
        }
    }
}

enum HeldOutcomeStore {
    private struct File: Codable {
        var snapshot: TimeInterval
        var texts: [String: HeldOutcomeDescriptions]
    }

    static func text(nctId: String, snapshot: TimeInterval) -> HeldOutcomeDescriptions? {
        let file = load()
        guard file.snapshot == snapshot else { return nil }
        return file.texts[nctId]
    }

    static func save(nctId: String, text: HeldOutcomeDescriptions, snapshot: TimeInterval) {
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
        return base.appendingPathComponent("trialbeacon-held-outcomes.json")
    }

    private static func load() -> File {
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data) else {
            return File(snapshot: -1, texts: [:])
        }
        return file
    }
}
