//
//  HeldDescription.swift
//  nmbTrialBeacon
//
//  Schema v16 leaves some detailed descriptions out of the database and
//  stores a URL template plus a JSON path in db_metadata. The text is fetched
//  only when the user asks, then kept on this device until the snapshot changes.
//  The template is not the human study page.
//

import Foundation

enum HeldDescriptionError: LocalizedError {
    case unavailable
    case missing
    case failed

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return "This copy has no address for the description."
        case .missing:
            return "ClinicalTrials.gov did not include a detailed description."
        case .failed:
            return "The description couldn’t be loaded. The saved study is unchanged."
        }
    }
}

enum HeldDescriptionFetch {
    nonisolated static func load(nctId: String, template: String, path: String) async throws -> String {
        let concrete = template.replacingOccurrences(of: "{nct_id}", with: nctId)
        guard let url = URL(string: concrete) else { throw HeldDescriptionError.unavailable }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data: Data
        let code: Int
        do {
            let (body, response) = try await URLSession.shared.data(for: request)
            data = body
            code = (response as? HTTPURLResponse)?.statusCode ?? 0
        } catch {
            throw HeldDescriptionError.failed
        }
        guard (200..<300).contains(code) else { throw HeldDescriptionError.failed }
        guard let json = try? JSONSerialization.jsonObject(with: data),
              let text = string(at: path, in: json) else {
            throw HeldDescriptionError.missing
        }
        return text
    }

    nonisolated static func string(at path: String, in json: Any) -> String? {
        var node: Any = json
        for key in path.split(separator: ".").map(String.init) {
            guard let object = node as? [String: Any], let next = object[key] else { return nil }
            node = next
        }
        guard let text = node as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

enum HeldDescriptionStore {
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
        return base.appendingPathComponent("trialbeacon-held-descriptions.json")
    }

    private static func load() -> File {
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data) else {
            return File(snapshot: -1, texts: [:])
        }
        return file
    }
}
