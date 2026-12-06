//
//  TrialAIService.swift
//  nmbTrialBeacon
//
//  On-device language-model features, built on Foundation Models. Everything
//  here runs locally: no trial text, profile or query ever leaves the device,
//  which is the whole point of shipping the dataset in the bundle.
//
//  Two capabilities:
//    • a plain-language rewrite of a registry listing, generated from the
//      record's own text and the saved profile comparison so it can't
//      introduce facts the registry doesn't state;
//    • turning a sentence like "recruiting phase 3 lung cancer studies in
//      Spain" into the structured filters the SQL layer already understands.
//
//  Both are strictly additive — if Apple Intelligence is off or the device
//  isn't eligible, the entry points hide and the app behaves exactly as before.
//
//  The on-device safety filter is sensitive to medical wording. Prompts are
//  framed as rewriting a public registry listing (not advice), kept short, and
//  a smaller retry is used if the first attempt is refused.
//

import Foundation
import FoundationModels

// MARK: - Generated shapes

/// Three everyday paragraphs for the study screen. The profile notes are
/// wording context only. They are not an eligibility decision.
struct StudyReading: Equatable, Sendable {
    /// What the study is doing.
    var whatItIs: String
    /// Status, who the listing describes, and what taking part involves.
    var keyInfo: String
    /// How the listing sits beside the saved profile.
    var profileFit: String

    var spokenText: String {
        [whatItIs, keyInfo, profileFit]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }

    /// A partial reply, split the same way as a finished reading. Nil until a paragraph starts.
    static func paragraphs(in text: String) -> StudyReading? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return split(trimmed)
    }

    fileprivate static func split(_ trimmed: String) -> StudyReading {
        let blocks = trimmed
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if blocks.count >= 3 {
            return StudyReading(
                whatItIs: blocks[0],
                keyInfo: blocks[1],
                profileFit: blocks.dropFirst(2).joined(separator: "\n\n")
            )
        }
        let sentences = trimmed
            .split(whereSeparator: { $0 == "." || $0 == "!" || $0 == "?" })
            .map(String.init)
        let usable = sentences
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if blocks.count < 2, usable.count >= 3 {
            let firstEnd = max(1, usable.count / 3)
            let secondEnd = max(firstEnd + 1, (usable.count * 2) / 3)
            return StudyReading(
                whatItIs: restore(usable[..<firstEnd]),
                keyInfo: restore(usable[firstEnd..<secondEnd]),
                profileFit: restore(usable[secondEnd...])
            )
        }
        return StudyReading(
            whatItIs: blocks.first ?? trimmed,
            keyInfo: blocks.count > 1 ? blocks[1] : "",
            profileFit: ""
        )
    }

    private static func restore(_ lines: ArraySlice<String>) -> String {
        lines.map { $0.hasSuffix(".") ? $0 : $0 + "." }.joined(separator: " ")
    }
}

/// Saved profile details used only to shape the wording.
struct StudyReaderContext: Equatable, Sendable {
    var line: String
    var cacheKey: String

    static func make(profile: UserProfile?) -> StudyReaderContext {
        guard let profile else {
            return StudyReaderContext(
                line: "A general reader. No personal details were saved.",
                cacheKey: "general"
            )
        }
        var parts: [String] = []
        var key: [String] = []
        if let years = profile.ageYears, (0...130).contains(years) {
            parts.append("age \(years)")
            key.append("age:\(years)")
        } else if let band = profile.ageBandLabel {
            parts.append(band)
            key.append("band:\(band)")
        }
        if let sex = sexLabel(profile.gender) {
            parts.append(sex)
            key.append("sex:\(sex)")
        }
        if let country = profile.country?.trimmingCharacters(in: .whitespacesAndNewlines), !country.isEmpty {
            parts.append(country)
            key.append("country:\(country)")
        }
        let conditions = profile.conditionsOfInterest
            .map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .sorted()
        if !conditions.isEmpty {
            parts.append("interested in \(conditions.joined(separator: ", "))")
            key.append("conditions:\(conditions.joined(separator: "|"))")
        }
        guard !parts.isEmpty else {
            return StudyReaderContext(
                line: "A general reader. No personal details were saved.",
                cacheKey: "general"
            )
        }
        return StudyReaderContext(line: parts.joined(separator: ", "), cacheKey: key.joined(separator: ";"))
    }

    private static func sexLabel(_ raw: String?) -> String? {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "MALE": return "male"
        case "FEMALE": return "female"
        case "ALL": return "all sexes"
        default: return nil
        }
    }
}

/// A search request in the user's own words, pulled apart into the dimensions
/// the database indexes. Constrained fields use `anyOf` so the small model
/// emits values the SQL layer already understands.
@Generable
struct ParsedTrialSearch: Equatable, Sendable {
    @Guide(description: "Disease or condition mentioned, e.g. breast cancer. Empty if none.")
    var condition: String

    @Guide(description: "Recruitment status if mentioned, otherwise empty.",
           .anyOf(["", "RECRUITING", "NOT_YET_RECRUITING", "ACTIVE_NOT_RECRUITING",
                   "ENROLLING_BY_INVITATION", "COMPLETED", "TERMINATED", "SUSPENDED", "WITHDRAWN"]))
    var status: String

    @Guide(description: "Study phase if mentioned, otherwise empty.",
           .anyOf(["", "EARLY_PHASE1", "PHASE1", "PHASE1_PHASE2", "PHASE2",
                   "PHASE2_PHASE3", "PHASE3", "PHASE4"]))
    var phase: String

    @Guide(description: "Study type if mentioned, otherwise empty.",
           .anyOf(["", "INTERVENTIONAL", "OBSERVATIONAL", "EXPANDED_ACCESS"]))
    var studyType: String

    @Guide(description: "Country name in English if mentioned, e.g. United States. Empty if none.")
    var country: String

    @Guide(description: "Age group if mentioned, otherwise empty.",
           .anyOf(["", "CHILD", "ADULT", "OLDER_ADULT"]))
    var ageGroup: String

    @Guide(description: "Sex if mentioned, otherwise empty.",
           .anyOf(["", "FEMALE", "MALE", "ALL"]))
    var sex: String

    @Guide(description: "Days back if the request asks for recent listings. 0 if none.",
           .range(0...3650))
    var updatedWithinDays: Int

    @Guide(description: "Leftover search words such as a drug or device name. Empty if none.")
    var keywords: String
}

/// Short bookmark title for a saved trial search (from filter chips / query).
@Generable
struct SavedSearchTitleSuggestion: Equatable, Sendable {
    @Guide(description: "A short bookmark title, at most six words. No quotes or trailing punctuation.")
    var title: String
}

// MARK: - Service

@MainActor
@Observable
final class TrialAIService {
    static let shared = TrialAIService()

    enum Readiness: Equatable {
        case ready
        case unsupported(String)

        var isReady: Bool { self == .ready }
    }

    private(set) var readiness: Readiness = .unsupported("Checking…")

    var isReady: Bool { readiness.isReady }

    /// Explanations are expensive enough that re-opening a trial should not pay
    /// for one twice. Bounded because a long browsing session would otherwise
    /// hold every trial the user looked at.
    @ObservationIgnored private var summaryCache: [String: StudyReading] = [:]
    @ObservationIgnored private var summaryOrder: [String] = []
    @ObservationIgnored private let summaryCacheLimit = 30

    private init() {
        refreshReadiness()
    }

    func refreshReadiness() {
        switch SystemLanguageModel.default.availability {
        case .available:
            readiness = .ready
        case .unavailable(.deviceNotEligible):
            readiness = .unsupported("This device doesn't support Apple Intelligence.")
        case .unavailable(.appleIntelligenceNotEnabled):
            readiness = .unsupported("Turn on Apple Intelligence in Settings to use this.")
        case .unavailable(.modelNotReady):
            readiness = .unsupported("The on-device model is still downloading. Try again shortly.")
        case .unavailable:
            readiness = .unsupported("The on-device model isn't available right now.")
        }
    }

    // MARK: - Plain-language summary

    func cachedReading(for key: String) -> StudyReading? { summaryCache[key] }

    private func cache(_ summary: StudyReading, for key: String) {
        if summaryCache[key] == nil { summaryOrder.append(key) }
        summaryCache[key] = summary
        while summaryOrder.count > summaryCacheLimit {
            summaryCache.removeValue(forKey: summaryOrder.removeFirst())
        }
    }

    /// Generates the explanation. Uses a full prompt first, then one shorter
    /// retry if Apple Intelligence refuses the medical-ish wording.
    @discardableResult
    func generateReading(
        for detail: TrialDetail,
        reader: StudyReaderContext,
        profile: UserProfile?,
        cacheKey: String,
        extraDescription: String?,
        extraCriteria: String?,
        onPartial: @escaping (String) -> Void = { _ in }
    ) async throws -> StudyReading {
        refreshReadiness()
        guard isReady else {
            throw AIFeatureError.unavailable(readinessMessage)
        }
        let alignment = Self.alignmentNotes(profile: profile, detail: detail)

        do {
            return try await runReading(
                for: detail, reader: reader, cacheKey: cacheKey,
                extraDescription: extraDescription, extraCriteria: extraCriteria,
                alignment: alignment, compact: false, onPartial: onPartial
            )
        } catch AIFeatureError.declined {
            print("⚠️ [TrialAI] reading declined; retrying with a shorter listing")
            return try await runReading(
                for: detail, reader: reader, cacheKey: cacheKey,
                extraDescription: nil, extraCriteria: nil,
                alignment: alignment, compact: true, onPartial: onPartial
            )
        } catch let error as LanguageModelSession.GenerationError {
            switch error {
            case .guardrailViolation, .refusal, .exceededContextWindowSize:
                print("⚠️ [TrialAI] reading rejected (\(error)); retrying with shorter prompt")
                return try await runReading(
                    for: detail, reader: reader, cacheKey: cacheKey,
                    extraDescription: nil, extraCriteria: nil,
                    alignment: alignment, compact: true, onPartial: onPartial
                )
            default:
                throw error
            }
        }
    }

    private func runReading(
        for detail: TrialDetail,
        reader: StudyReaderContext,
        cacheKey: String,
        extraDescription: String?,
        extraCriteria: String?,
        alignment: String,
        compact: Bool,
        onPartial: @escaping (String) -> Void
    ) async throws -> StudyReading {
        // Structured output always uses the strict guardrail, which refuses a
        // study listing. Plain-text rewriting is the supported path for this.
        let session = LanguageModelSession(model: Self.rewritingModel, instructions: Self.summaryInstructions)
        let prompt = Self.readingPrompt(
            for: detail, reader: reader, compact: compact,
            extraDescription: extraDescription, extraCriteria: extraCriteria,
            alignment: alignment
        )
        let options = GenerationOptions(temperature: 0.2, maximumResponseTokens: 720)
        var latest = ""

        do {
            let stream = session.streamResponse(to: prompt, options: options)
            for try await snapshot in stream {
                latest = snapshot.content
                onPartial(latest)
            }
        } catch {
            print("⚠️ [TrialAI] stream failed (\(error)); trying one-shot respond")
            let response = try await LanguageModelSession(model: Self.rewritingModel, instructions: Self.summaryInstructions)
                .respond(to: prompt, options: options)
            latest = response.content
            onPartial(latest)
        }

        guard let reading = Self.reading(from: latest) else { throw AIFeatureError.declined }
        cache(reading, for: cacheKey)
        return reading
    }

    /// The on-device model may still answer with a refusal sentence. That is not a reading.
    private static func reading(from text: String) -> StudyReading? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isRefusal(trimmed) else { return nil }
        return StudyReading.split(trimmed)
    }

    private static func isRefusal(_ text: String) -> Bool {
        guard text.count < 500 else { return false }
        let lower = text.lowercased()
        let cues = [
            "i can't", "i cannot", "i’m sorry", "i'm sorry", "i am sorry",
            "not able to", "unable to", "cannot provide", "can't help", "cannot help"
        ]
        return cues.contains { lower.contains($0) }
    }

    private static let rewritingModel = SystemLanguageModel(guardrails: .permissiveContentTransformations)

    private var readinessMessage: String {
        if case .unsupported(let message) = readiness { return message }
        return "Apple Intelligence isn't available right now."
    }

    private static let summaryInstructions = """
    You rewrite a public research-study listing into three short paragraphs of \
    everyday English.

    Rules:
    - Use only facts in the listing and the comparison notes.
    - The comparison notes line up saved profile details with listed fields. They are not a decision about who may take part.
    - Do not say the reader qualifies, is eligible, matches the study, is a candidate, or should join.
    - Do not give advice or recommendations.
    - Do not number the paragraphs or add headings.
    - Paragraph 1 says what the study is doing.
    - Paragraph 2 gives the key information: status, phase, the condition, what is being studied, the ages and sex the listing names, and what taking part involves.
    - Paragraph 3 sets the listing beside the saved profile. Say where a saved detail lines up with the listing and where it does not. If no personal details were saved, say that.
    - Separate the paragraphs with a blank line.
    - If a detail is not in the listing or the notes, leave it out.
    """

    private static func readingPrompt(
        for detail: TrialDetail,
        reader: StudyReaderContext,
        compact: Bool,
        extraDescription: String?,
        extraCriteria: String?,
        alignment: String
    ) -> String {
        var lines: [String] = []
        lines.append("Reader: \(reader.line)")
        lines.append("Title: \(detail.summary.briefTitle)")
        if let acronym = detail.acronym, !acronym.isEmpty { lines.append("Short name: \(acronym)") }
        if let official = detail.officialTitle, official != detail.summary.briefTitle {
            lines.append("Official title: \(truncate(official, to: 180))")
        }
        lines.append("Status: \(detail.summary.statusDisplay)")
        if let phase = detail.summary.phaseDisplay { lines.append("Phase: \(phase)") }
        if let type = detail.summary.studyTypeDisplay { lines.append("Type: \(type)") }

        let conditions = detail.conditions.prefix(compact ? 3 : 8)
        if !conditions.isEmpty { lines.append("Conditions: \(conditions.joined(separator: ", "))") }

        let arms = detail.arms.prefix(compact ? 2 : 4)
        if !arms.isEmpty {
            let text = arms.map { arm in
                [arm.label, arm.type, arm.description]
                    .compactMap { $0 }
                    .joined(separator: " — ")
            }.joined(separator: " | ")
            lines.append("Groups: \(truncate(text, to: compact ? 240 : 500))")
        }

        let interventions = detail.interventions.prefix(compact ? 3 : 6)
        if !interventions.isEmpty {
            let names = interventions.map { item in
                item.otherNames.isEmpty ? item.name : "\(item.name) (\(item.otherNames.joined(separator: ", ")))"
            }.joined(separator: "; ")
            lines.append("Approaches named: \(truncate(names, to: 300))")
        }

        if let ages = detail.ageRangePhrase { lines.append("Ages listed: \(ages)") }
        if let sex = detail.genderEligibilityDisplay { lines.append("Sex listed: \(sex)") }
        if !detail.stdAges.isEmpty {
            lines.append("Age groups listed: \(detail.stdAges.joined(separator: ", "))")
        }
        let countries = uniqueCountries(detail)
        if !countries.isEmpty {
            let cap = compact ? 4 : 8
            let shown = countries.prefix(cap)
            var place = "Sites listed in: \(shown.joined(separator: ", "))"
            if countries.count > cap { place += " (and \(countries.count - cap) more)" }
            lines.append(place)
        }
        if !compact {
            if let enrollment = detail.enrollmentCount { lines.append("Planned size: \(enrollment)") }
            if let population = detail.eligibility?.studyPopulation, !population.isEmpty {
                lines.append("Population note: \(truncate(population, to: 240))")
            }
        }

        if let summary = detail.briefSummary, !summary.isEmpty {
            lines.append("Summary: \(truncate(summary, to: compact ? 420 : 800))")
        }
        if !compact, let description = extraDescription ?? detail.detailedDescription, !description.isEmpty {
            lines.append("Longer description: \(truncate(description, to: 700))")
        }
        if !compact, let criteria = extraCriteria ?? detail.eligibility?.inclusion, !criteria.isEmpty {
            lines.append("Who may take part, from the listing: \(truncate(criteria, to: 360))")
        }

        lines.append("Comparison notes:\n\(alignment)")
        return "Rewrite this public listing in three short paragraphs:\n\n" + lines.joined(separator: "\n")
    }

    /// Facts the study page already compares. The model rewrites them. It does not re-decide them.
    private static func alignmentNotes(profile: UserProfile?, detail: TrialDetail) -> String {
        var lines = SuitabilityCompare.rows(profile: profile, detail: detail)
            .filter { $0.kind != .notAssessed }
            .map { "\($0.title): \($0.detail)" }

        let interests = profile?.conditionsOfInterest
            .map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .sorted() ?? []
        let listed = detail.conditions
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if interests.isEmpty {
            lines.append("Conditions of interest: none are saved in the profile.")
        } else {
            lines.append("Conditions of interest saved in the profile: \(interests.joined(separator: ", ")).")
            if listed.isEmpty {
                lines.append("This listing does not name a condition.")
            } else {
                lines.append("Conditions named by this listing: \(listed.prefix(8).joined(separator: ", ")).")
                let overlap = interests.filter { interest in
                    listed.contains { study in namesOverlap(interest, study) }
                }
                if overlap.isEmpty {
                    lines.append("None of the saved condition names appear in this listing's condition names.")
                } else {
                    lines.append("Saved condition names that also appear among this listing's condition names: \(overlap.joined(separator: ", ")). That is a name overlap, not a decision about taking part.")
                }
            }
        }

        if let wanted = profile?.studyTypeInterest?.trimmingCharacters(in: .whitespacesAndNewlines), !wanted.isEmpty {
            let listedType = detail.summary.studyTypeDisplay ?? "not stated"
            lines.append("Study type saved in the profile: \(studyTypeName(wanted)). This listing's type: \(listedType).")
        }
        if profile?.wantsHealthyVolunteerStudies == true {
            switch detail.healthyVolunteers {
            case true:
                lines.append("The profile asks to keep studies that accept healthy volunteers. This listing says it accepts healthy volunteers.")
            case false:
                lines.append("The profile asks to keep studies that accept healthy volunteers. This listing does not say it accepts healthy volunteers.")
            default:
                lines.append("The profile asks to keep studies that accept healthy volunteers. This listing does not state that.")
            }
        }
        if let city = profile?.preferredCity?.trimmingCharacters(in: .whitespacesAndNewlines), !city.isEmpty {
            let hit = detail.locations.contains {
                $0.city?.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(city) == .orderedSame
            }
            if hit {
                lines.append("A listed site names \(city), the city saved in the profile. That is not a promise of a place to enrol.")
            } else if !detail.locations.isEmpty {
                lines.append("The profile names \(city). None of the listed sites use that city name.")
            }
        }
        lines.append("Inclusion and exclusion criteria were not compared with the profile.")
        return lines.joined(separator: "\n")
    }

    private static func uniqueCountries(_ detail: TrialDetail) -> [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for location in detail.locations {
            guard let country = location.country?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !country.isEmpty else { continue }
            let key = country.lowercased()
            if seen.insert(key).inserted { ordered.append(country) }
        }
        return ordered.sorted()
    }

    private static func namesOverlap(_ saved: String, _ listed: String) -> Bool {
        let a = saved.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = listed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard a.count >= 4, b.count >= 4 else {
            return a.caseInsensitiveCompare(b) == .orderedSame
        }
        return a.caseInsensitiveCompare(b) == .orderedSame
            || b.localizedCaseInsensitiveContains(a)
            || a.localizedCaseInsensitiveContains(b)
    }

    private static func studyTypeName(_ code: String) -> String {
        switch code.uppercased() {
        case "INTERVENTIONAL": return "interventional"
        case "OBSERVATIONAL": return "observational"
        case "EXPANDED_ACCESS": return "expanded access"
        default: return code.replacingOccurrences(of: "_", with: " ").lowercased()
        }
    }

    private static func truncate(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        let clipped = String(text.prefix(limit))
        if let stop = clipped.lastIndex(of: ".") { return String(clipped[...stop]) }
        return clipped + "…"
    }

    // MARK: - Natural-language search

    func parseSearch(_ request: String) async throws -> ParsedTrialSearch {
        refreshReadiness()
        guard isReady else {
            throw AIFeatureError.unavailable(readinessMessage)
        }

        let options = GenerationOptions(temperature: 0.0, maximumResponseTokens: 250)
        do {
            let response = try await LanguageModelSession(instructions: Self.searchInstructions)
                .respond(
                    to: """
                    Extract search fields from this request. Put only mentioned \
                    values; leave the rest empty or zero.

                    Request: \(request)
                    """,
                    generating: ParsedTrialSearch.self,
                    options: options
                )
            return response.content
        } catch let error as LanguageModelSession.GenerationError {
            // Medical words in the user's sentence can trip the filter even when
            // the task is just field extraction — one softer retry, new session.
            switch error {
            case .guardrailViolation, .refusal:
                print("⚠️ [TrialAI] search rejected (\(error)); retrying softer prompt")
                let retry = try await LanguageModelSession(instructions: Self.searchInstructions)
                    .respond(
                        to: """
                        Turn this into database search fields. Use empty strings \
                        when a field is not mentioned.

                        Text: \(request)
                        """,
                        generating: ParsedTrialSearch.self,
                        options: options
                    )
                return retry.content
            default:
                throw error
            }
        }
    }

    private static let searchInstructions = """
    You extract structured search fields from a short user request about \
    research-study listings in a local database.

    Rules:
    - Fill only fields the request clearly mentions.
    - Use empty string or zero for everything else.
    - Do not invent a condition, place, phase or status.
    - Do not give medical advice.
    """

    /// Maps the model's guesses onto values the database actually holds. The
    /// model works from a fixed vocabulary, but the shipped dataset decides
    /// which of those values exist, so anything unrecognised is dropped rather
    /// than sent to SQL where it would silently return nothing.
    func resolve(_ parsed: ParsedTrialSearch,
                 using data: TrialDataService) async -> ResolvedSearch {
        var filter = TrialFilter()
        var unmatched: [String] = []

        filter.status = Self.match(parsed.status, in: data.statuses)
        filter.phase = Self.match(parsed.phase, in: data.phases)
        filter.studyType = Self.match(parsed.studyType, in: data.studyTypes)
        filter.gender = Self.match(parsed.sex, in: data.genders)
        filter.ageRange = Self.match(parsed.ageGroup, in: data.ageRanges)

        let country = Self.clean(parsed.country)
        if !country.isEmpty {
            if let hit = Self.match(country, in: data.countries) {
                filter.country = hit
            } else {
                unmatched.append(country)
            }
        }

        if parsed.updatedWithinDays > 0 {
            filter.lastUpdatedWithinDays = parsed.updatedWithinDays
        }

        let condition = Self.clean(parsed.condition)
        var searchTerms: [String] = []
        if !condition.isEmpty {
            let matches = await data.searchConditions(condition, limit: 25)
            if let best = Self.bestCondition(for: condition, among: matches) {
                filter.conditions = [best]
            } else {
                searchTerms.append(condition)
            }
        }

        let keywords = Self.clean(parsed.keywords)
        if !keywords.isEmpty { searchTerms.append(keywords) }
        searchTerms.append(contentsOf: unmatched)

        return ResolvedSearch(filter: filter,
                              searchText: searchTerms.joined(separator: " "),
                              unmatched: unmatched)
    }

    struct ResolvedSearch: Equatable, Sendable {
        var filter: TrialFilter
        var searchText: String
        var unmatched: [String]

        var isEmpty: Bool { filter.isEmpty && searchText.isEmpty }
    }

    // MARK: - Saved search titles

    /// Suggests a short name from chip labels + optional query. Falls back to a
    /// deterministic join when the on-device model is unavailable or refuses.
    func suggestSavedSearchTitle(
        chipLabels: [String],
        query: String,
        fallback: String
    ) async -> String {
        refreshReadiness()
        guard isReady else { return fallback }

        let chips = chipLabels
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !chips.isEmpty || !q.isEmpty else { return fallback }

        var lines: [String] = []
        if !q.isEmpty { lines.append("Typed words: \(q)") }
        if !chips.isEmpty { lines.append("Active filters: \(chips.joined(separator: ", "))") }

        let options = GenerationOptions(temperature: 0.2, maximumResponseTokens: 40)
        do {
            let response = try await LanguageModelSession(instructions: Self.savedSearchTitleInstructions)
                .respond(
                    to: """
                    Suggest one short bookmark title for this study-listing search.

                    \(lines.joined(separator: "\n"))
                    """,
                    generating: SavedSearchTitleSuggestion.self,
                    options: options
                )
            return Self.sanitizeSavedSearchTitle(response.content.title, fallback: fallback)
        } catch {
            print("⚠️ [TrialAI] saved-search title failed (\(error)); using fallback")
            return fallback
        }
    }

    private static let savedSearchTitleInstructions = """
    You name bookmarks for study-listing searches in a local database app.

    Rules:
    - Return a short title only (at most six words).
    - Prefer condition, place, or status words from the filters.
    - No quotes, no emoji, no trailing punctuation.
    - Do not give medical advice.
    """

    private static func sanitizeSavedSearchTitle(_ raw: String, fallback: String) -> String {
        var title = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”"))
        while title.last == "." || title.last == "!" || title.last == "?" {
            title.removeLast()
            title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let words = title.split(whereSeparator: \.isWhitespace)
        if words.count > 6 {
            title = words.prefix(6).joined(separator: " ")
        }
        if title.count > 48 {
            title = String(title.prefix(48)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return title.isEmpty ? fallback : title
    }

    // MARK: - Value matching

    private static func clean(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let rejected: Set<String> = ["", "none", "n/a", "na", "null", "any", "unknown", "not mentioned"]
        return rejected.contains(trimmed.lowercased()) ? "" : trimmed
    }

    private static func match(_ raw: String, in options: [LookupValue]) -> String? {
        let value = clean(raw)
        guard !value.isEmpty else { return nil }
        let needle = normalize(value)

        if let exact = options.first(where: { normalize($0.value) == needle }) { return exact.value }
        if let display = options.first(where: { normalize($0.display) == needle }) { return display.value }
        if let alias = aliases[needle],
           let hit = options.first(where: { normalize($0.value) == alias || normalize($0.display) == alias }) {
            return hit.value
        }
        return nil
    }

    private static func normalize(_ value: String) -> String {
        value.lowercased()
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "-", with: " ")
            .split(separator: " ")
            .joined(separator: " ")
    }

    private static let aliases: [String: String] = [
        "usa": "united states", "us": "united states", "u s a": "united states",
        "america": "united states", "uk": "united kingdom", "britain": "united kingdom",
        "england": "united kingdom", "holland": "netherlands", "uae": "united arab emirates",
        "children": "child", "kids": "child",
        "elderly": "older adult", "seniors": "older adult", "women": "female", "men": "male"
    ]

    private static func bestCondition(for request: String, among options: [LookupValue]) -> String? {
        guard !options.isEmpty else { return nil }
        let needle = normalize(request)
        if let exact = options.first(where: { normalize($0.display) == needle || normalize($0.value) == needle }) {
            return exact.value
        }
        let contains = options.filter {
            normalize($0.display).contains(needle) || normalize($0.value).contains(needle)
        }
        return (contains.isEmpty ? options : contains).max { $0.count < $1.count }?.value
    }

    // MARK: - User-facing errors

    /// Turns Foundation Models errors into something a person can act on.
    static func readingFailureMessage(for error: Error) -> String {
        if let generation = error as? LanguageModelSession.GenerationError {
            switch generation {
            case .guardrailViolation, .refusal:
                return "Apple Intelligence wouldn’t rewrite this study. The study page is unchanged."
            default:
                break
            }
        }
        return userMessage(for: error)
    }

    static func userMessage(for error: Error) -> String {
        if let feature = error as? AIFeatureError {
            if case .declined = feature {
                return "Apple Intelligence wouldn’t rewrite this study. The study page is unchanged."
            }
            return feature.localizedDescription
        }
        if let generation = error as? LanguageModelSession.GenerationError {
            switch generation {
            case .guardrailViolation:
                return "Apple Intelligence declined this text. Try a shorter request, or a different trial."
            case .refusal:
                return "Apple Intelligence declined to answer. Try rewording, or open a different trial."
            case .exceededContextWindowSize:
                return "This listing is too long for the on-device model. Try another trial."
            case .assetsUnavailable, .rateLimited:
                return "The on-device model is busy. Wait a moment and try again."
            case .concurrentRequests:
                return "Another AI request is still running. Wait a moment and try again."
            case .unsupportedLanguageOrLocale:
                return "This language isn't supported by the on-device model yet."
            case .decodingFailure:
                return "The model returned something we couldn't use. Try again."
            default:
                return generation.errorDescription
                    ?? generation.failureReason
                    ?? "Something went wrong with Apple Intelligence. Try again."
            }
        }
        return error.localizedDescription
    }
}

enum AIFeatureError: LocalizedError {
    case unavailable(String)
    case incomplete
    case declined

    var errorDescription: String? {
        switch self {
        case .unavailable(let message): return message
        case .incomplete: return "The model stopped before finishing. Try again."
        case .declined: return "Apple Intelligence wouldn’t rewrite this study. The study page is unchanged."
        }
    }
}
