//
//  TrialDetailView.swift
//  nmbTrialBeacon
//
//  Loads a single trial's full detail on demand from the read-only database
//  (by NCT id). Watchlist membership and notes are the only mutable state and
//  live in SwiftData.
//

import SwiftUI
import SwiftData
import MapKit
import AVFoundation

struct TrialDetailView: View {
    let nctId: String
    let preloadedSummary: TrialSummary?

    @Environment(TrialDataService.self) private var data
    @Environment(\.modelContext) private var modelContext

    @State private var detail: TrialDetail?
    /// Registry fields kept for this visit. Rebuilt only when the person shows an update.
    @State private var appliedDetail: TrialDetail?
    /// The NCT id is not in this copy. The page is the one downloaded study.
    @State private var registryOnly = false
    @State private var registryError: String?
    @State private var heldDescription: String?
    @State private var heldDescriptionLoading = false
    @State private var heldDescriptionError: String?
    @State private var heldCriteria: String?
    @State private var heldCriteriaLoading = false
    @State private var heldCriteriaError: String?
    @State private var heldOutcomes: HeldOutcomeDescriptions?
    @State private var heldOutcomesError: String?
    @State private var isLoading = true
    @State private var watchlistItem: WatchlistItem?
    @State private var showingNotes = false
    @State private var showingReading = false
    @State private var publications: [TrialPublication] = []
    @State private var fdaIngredients: [TrialFDAIngredient] = []
    @State private var fdaSheet: FDASheetRoute?
    @State private var visibleSections: Set<TrialSection> = []
    @AppStorage(HomeFocus.storageKey) private var homeFocusRaw = HomeFocus.research.rawValue
    @State private var live = StudyLiveCheck.shared
    @State private var selectedLocationIndex = 0
    @Query private var profiles: [UserProfile]
    /// Jump rail stays out of the way until the user scrolls, then fades back
    /// out a moment after they stop.
    @State private var railRevealed = false
    @State private var railHideTask: Task<Void, Never>?

    /// Groups Drugs@FDA matches by normalised intervention name (trim + case-fold).
    private var fdaByIntervention: [String: [TrialFDAIngredient]] {
        Dictionary(grouping: fdaIngredients, by: { Self.fdaMatchKey($0.originalIntervention) })
    }

    private static func fdaMatchKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    init(nctId: String, preloadedSummary: TrialSummary? = nil) {
        self.nctId = nctId
        self.preloadedSummary = preloadedSummary
    }

    private var leadsWithPatientActions: Bool { homeFocusRaw == HomeFocus.forMe.rawValue }

    private var isWatched: Bool { watchlistItem != nil }
    private var hasNotes: Bool { !(watchlistItem?.notes ?? "").isEmpty }

    /// The sections this particular trial actually has. A trial with no results
    /// or no listed sites shouldn't offer a shortcut to an absent card.
    private var availableSections: [TrialSection] {
        guard let detail else { return [] }
        var sections: [TrialSection] = [.overview]
        sections.append(contentsOf: [.study, .eligibility])
        if !detail.conditions.isEmpty { sections.append(.conditions) }
        if !detail.arms.isEmpty { sections.append(.arms) }
        if !detail.interventions.isEmpty { sections.append(.interventions) }
        if !detail.outcomes.isEmpty { sections.append(.outcomes) }
        if detail.results != nil { sections.append(.results) }
        if !publications.isEmpty { sections.append(.publications) }
        if !detail.sponsors.isEmpty || !detail.collaborators.isEmpty || detail.leadSponsorName != nil {
            sections.append(.sponsors)
        }
        if !detail.locations.isEmpty { sections.append(.locations) }
        if !(detail.briefSummary ?? "").isEmpty { sections.append(.summary) }
        if showsDetailedDescription { sections.append(.description) }
        sections.append(.links)
        return sections
    }

    /// Bundled row, or the registry fields after the person asks to show them.
    private var presentedDetail: TrialDetail? {
        appliedDetail ?? detail
    }

    /// A finished date check wins over a record left in memory from an earlier visit.
    private var freshness: StudyFreshness {
        guard let detail else { return .none }
        let saved = StudyFieldUpdate.utcDay(detail.summary.lastUpdatePostDate)
        let shown = live.shownUpdate(for: nctId)?.lastUpdateDay
        let registry = live.probedDay(for: nctId) ?? live.pendingUpdate(for: nctId)?.lastUpdateDay
        if let registry, registry > saved, registry > (shown ?? "") {
            return .pull
        }
        if let shown, shown > saved {
            return .showing
        }
        return .none
    }

    private var storedDescription: String? {
        let text = presentedDetail?.detailedDescription?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }

    private var showsDetailedDescription: Bool {
        if storedDescription != nil { return true }
        if let heldDescription, !heldDescription.isEmpty { return true }
        return detail?.detailedDescriptionHeldBack == true
    }

    @ViewBuilder
    private var detailedDescriptionCard: some View {
        if let text = storedDescription ?? heldDescription, !text.isEmpty {
            TextSectionCard(title: "Detailed Description", icon: "text.alignleft", text: text)
        } else {
            SectionCard(title: "Detailed Description", icon: "text.alignleft") {
                Text("The full description isn’t in this copy. Load it from ClinicalTrials.gov.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    Task { await loadHeldDescription() }
                } label: {
                    if heldDescriptionLoading {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    } else {
                        Text("Load description")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.bordered)
                .disabled(heldDescriptionLoading)
                if let heldDescriptionError {
                    Text(heldDescriptionError)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func loadHeldDescription() async {
        guard !heldDescriptionLoading else { return }
        heldDescriptionLoading = true
        heldDescriptionError = nil
        defer { heldDescriptionLoading = false }
        do {
            heldDescription = try await data.fetchHeldDescription(nctId: nctId)
        } catch {
            heldDescriptionError = error.localizedDescription
        }
    }

    private func loadHeldCriteria() async {
        guard !heldCriteriaLoading else { return }
        heldCriteriaLoading = true
        heldCriteriaError = nil
        defer { heldCriteriaLoading = false }
        do {
            heldCriteria = try await data.fetchHeldCriteria(nctId: nctId)
        } catch {
            heldCriteriaError = error.localizedDescription
        }
    }

    private var activeSection: TrialSection? {
        availableSections.first { visibleSections.contains($0) }
    }

    var body: some View {
        ScrollViewReader { proxy in
            content
                .overlay(alignment: .trailing) {
                    let sections = availableSections
                    let show = sections.count > 2 && railRevealed
                    SectionJumpRail(sections: sections, active: activeSection) { section in
                        revealRail(hold: true)
                        withAnimation(.smooth(duration: 0.35)) {
                            proxy.scrollTo(section, anchor: .top)
                        }
                    }
                    .padding(.trailing, 5)
                    .opacity(show ? 1 : 0)
                    .scaleEffect(show ? 1 : 0.92, anchor: .trailing)
                    .allowsHitTesting(show)
                    .accessibilityHidden(!show)
                    .animation(.smooth(duration: 0.25), value: show)
                }
        }
    }

    private func revealRail(hold: Bool = false) {
        withAnimation(.smooth(duration: 0.2)) { railRevealed = true }
        railHideTask?.cancel()
        let delay: Duration = hold ? .seconds(3.5) : .seconds(2.8)
        railHideTask = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            withAnimation(.smooth(duration: 0.35)) { railRevealed = false }
        }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let bundled = detail, let detail = presentedDetail {
                    TrialHeaderCard(
                        detail: detail,
                        freshness: freshness,
                        pullingUpdate: live.isLoading(nctId),
                        absentFromCopy: registryOnly
                    ) {
                        Task { await pullRegistryUpdate() }
                    }
                        .trialSection(.overview, visible: $visibleSections)
                    if leadsWithPatientActions {
                        patientActionCards(bundled)
                        ProfileComparisonCard(detail: detail, profile: profiles.first)
                            .trialSection(.profile, visible: $visibleSections)
                    }
                    StudyInformationCard(detail: detail)
                        .trialSection(.study, visible: $visibleSections)
                    EligibilityCard(
                        detail: detail,
                        heldCriteria: heldCriteria,
                        loading: heldCriteriaLoading,
                        error: heldCriteriaError
                    ) {
                        Task { await loadHeldCriteria() }
                    }
                        .trialSection(.eligibility, visible: $visibleSections)
                    if !detail.conditions.isEmpty {
                        ConditionsCard(conditions: detail.conditions)
                            .trialSection(.conditions, visible: $visibleSections)
                    }
                    if !detail.arms.isEmpty {
                        ArmsCard(arms: detail.arms)
                            .trialSection(.arms, visible: $visibleSections)
                    }
                    if !detail.interventions.isEmpty {
                        InterventionsCard(
                            interventions: detail.interventions,
                            fdaByIntervention: fdaByIntervention
                        ) { matches, interventionName in
                            presentFDA(matches: matches, interventionName: interventionName)
                        }
                        .trialSection(.interventions, visible: $visibleSections)
                    }
                    if !detail.outcomes.isEmpty {
                        OutcomesCard(
                            outcomes: heldOutcomes?.applied(to: detail.outcomes) ?? detail.outcomes,
                            error: heldOutcomesError
                        )
                            .trialSection(.outcomes, visible: $visibleSections)
                    }
                    if let results = detail.results {
                        ResultsCard(results: results, enrollmentCount: detail.enrollmentCount)
                            .trialSection(.results, visible: $visibleSections)
                    }
                    if !publications.isEmpty {
                        PublicationSection(publications: publications)
                            .trialSection(.publications, visible: $visibleSections)
                    }
                    if !detail.sponsors.isEmpty || !detail.collaborators.isEmpty || detail.leadSponsorName != nil {
                        SponsorsCard(
                            sponsors: detail.sponsors,
                            collaborators: detail.collaborators,
                            fallbackLeadName: detail.leadSponsorName
                        )
                        .trialSection(.sponsors, visible: $visibleSections)
                    }
                    if !detail.locations.isEmpty {
                        if !leadsWithPatientActions {
                            patientActionCards(bundled)
                        }
                        LocationsCard(
                            locations: detail.locations,
                            centralContacts: detail.centralContacts,
                            selectedIndex: $selectedLocationIndex,
                            live: live.snapshot(for: detail.nctId),
                            nctId: detail.nctId,
                            studyTitle: detail.summary.briefTitle
                        )
                        .trialSection(.locations, visible: $visibleSections)
                    } else if !leadsWithPatientActions {
                        patientActionCards(bundled)
                    }
                    if detail.locations.isEmpty, standaloneContactVisible(detail) {
                        SectionCard(title: "Contact study team", icon: "person.crop.circle") {
                            SiteContactBlock(
                                site: nil,
                                central: detail.centralContacts,
                                live: live.snapshot(for: detail.nctId),
                                nctId: detail.nctId,
                                studyTitle: detail.summary.briefTitle,
                                showsHeading: false
                            )
                        }
                    }
                    if let summary = detail.briefSummary, !summary.isEmpty {
                        TextSectionCard(title: "Brief Summary", icon: "doc.text", text: summary)
                            .trialSection(.summary, visible: $visibleSections)
                    }
                    if showsDetailedDescription {
                        detailedDescriptionCard
                            .trialSection(.description, visible: $visibleSections)
                    }
                    ExternalLinksCard(nctId: detail.nctId, officialTitle: detail.officialTitle)
                        .trialSection(.links, visible: $visibleSections)
                } else if isLoading {
                    LoadingStateView(title: "Loading trial…")
                        .frame(minHeight: 300)
                } else if let registryError {
                    EmptyResultsView(icon: "wifi.exclamationmark",
                                     title: "Study not in this copy",
                                     message: registryError)
                        .frame(minHeight: 300)
                } else {
                    EmptyResultsView(icon: "questionmark.folder",
                                     title: "Trial not found",
                                     message: "This trial (\(nctId)) isn't in the current dataset.")
                        .frame(minHeight: 300)
                }
            }
            .padding(.leading, 16)
            .padding(.top, 16)
            // Leave a modest gutter — slight overlap with the rail is fine.
            .padding(.trailing, 36)
            .padding(.bottom, 24)
        }
        .background(Color(.systemGroupedBackground))
        .scrollEdgeEffectStyle(.soft, for: .top)
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .onScrollPhaseChange { _, phase in
            // Anything other than idle means the user is still moving the
            // list — keep the jump rail up. Avoid switching on ScrollPhase
            // cases: the enum grows across SDKs and breaks exhaustiveness.
            if phase != .idle {
                revealRail()
            }
        }
        .appHaptic(.success, trigger: isWatched) { _, watched in watched }
        .appHaptic(.impact(weight: .light), trigger: isWatched) { _, watched in !watched }
        .navigationTitle(nctId)
        .navigationBarTitleDisplayMode(.inline)
        .modifier(StudyToolbar(
            isWatched: isWatched,
            hasNotes: hasNotes,
            shareTitle: shareTitle,
            shareText: shareText,
            canExplain: presentedDetail != nil,
            onWatch: toggleWatch,
            onNotes: { showingNotes = true },
            onExplain: { showingReading = true }
        ))
        .sheet(isPresented: $showingNotes) {
            NotesEditView(initialNotes: watchlistItem?.notes ?? "", onSave: saveNotes)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showingReading) {
            if let detail = presentedDetail {
                StudyReadingSheet(
                    detail: detail,
                    reader: StudyReaderContext.make(profile: profiles.first),
                    profile: profiles.first,
                    extraDescription: heldDescription,
                    extraCriteria: heldCriteria
                )
            }
        }
        .sheet(item: $fdaSheet) { route in
            switch route {
            case .list(let interventionName, let matches):
                FDAIngredientListSheet(
                    interventionName: interventionName,
                    ingredients: matches
                ) { chosen in
                    // Replace the list sheet with the ingredient detail sheet.
                    fdaSheet = nil
                    Task { @MainActor in
                        fdaSheet = .ingredient(chosen, interventionName: interventionName)
                    }
                }
            case .ingredient(let ingredient, let interventionName):
                FDAIngredientSheet(ingredient: ingredient, interventionName: interventionName)
            }
        }
        .task(id: nctId) {
            loadWatchlistItem()
            isLoading = true
            registryOnly = false
            registryError = nil
            publications = []
            fdaIngredients = []
            heldDescription = data.cachedHeldDescription(nctId: nctId)
            heldDescriptionError = nil
            heldDescriptionLoading = false
            heldCriteria = data.cachedHeldCriteria(nctId: nctId)
            heldCriteriaError = nil
            heldCriteriaLoading = false
            heldOutcomes = data.cachedHeldOutcomes(nctId: nctId)
            heldOutcomesError = nil
            appliedDetail = nil
            await data.waitUntilReady()
            let loaded = await data.detail(nctId: nctId)
            if let loaded {
                detail = loaded
                if let saved = data.cachedStudyUpdate(nctId: nctId),
                   saved.isNewer(than: loaded.summary.lastUpdatePostDate) {
                    live.present(saved)
                    appliedDetail = loaded.applying(saved)
                }
                isLoading = false
                selectFirstRecruitingLocation()
                async let enrichment: Void = loadV13Enrichment(trialId: loaded.summary.trialId)
                async let dateCheck: Void = live.probe(nctId: nctId)
                async let outcomeText: Void = loadHeldOutcomes(needed: loaded.outcomeDescriptionsHeldBack)
                _ = await (enrichment, dateCheck, outcomeText)
                return
            }
            await loadRegistryOnlyStudy()
        }
    }

    private func loadHeldOutcomes(needed: Bool) async {
        guard needed, heldOutcomes == nil else { return }
        do {
            heldOutcomes = try await data.fetchHeldOutcomes(nctId: nctId)
        } catch is CancellationError {
            return
        } catch {
            heldOutcomesError = error.localizedDescription
        }
    }

    private func loadV13Enrichment(trialId: Int64) async {
        // Always query the store when tables exist — don't rely on cached facade
        // flags alone (avoids a race if detail opens during startup).
        async let pubs: [TrialPublication] = data.publications(trialId: trialId)
        async let fda: [TrialFDAIngredient] = data.fdaIngredients(trialId: trialId)
        publications = await pubs
        fdaIngredients = await fda
        if !fdaIngredients.isEmpty {
            print("ℹ️ [TrialDetail] \(nctId): \(fdaIngredients.count) Drugs@FDA link(s) for trial_id=\(trialId)")
        }
    }

    private func presentFDA(matches: [TrialFDAIngredient], interventionName: String) {
        guard !matches.isEmpty else { return }
        if matches.count == 1, let only = matches.first {
            fdaSheet = .ingredient(only, interventionName: interventionName)
        } else {
            fdaSheet = .list(interventionName: interventionName, matches: matches)
        }
    }

    private var shareTitle: String {
        presentedDetail?.summary.briefTitle ?? preloadedSummary?.briefTitle ?? nctId
    }

    private var shareText: String {
        let shown = presentedDetail
        let showingUpdate = live.shownUpdate(for: nctId)?.isNewer(than: detail?.summary.lastUpdatePostDate ?? .distantPast) == true
        var lines: [String] = []
        if let shown {
            lines.append(SuitabilityCompare.shareSentence(profile: profiles.first, detail: shown))
            lines.append("")
        }
        lines.append(contentsOf: [shareTitle, "NCT ID: \(nctId)"])
        if let phase = shown?.summary.phaseDisplay, !phase.isEmpty {
            lines.append("Phase: \(phase)")
        }
        if let status = shown?.summary.statusDisplay, !status.isEmpty {
            if registryOnly {
                lines.append("Status loaded from ClinicalTrials.gov: \(status). This study is not in this copy. Search still uses this copy.")
            } else {
                lines.append(showingUpdate
                             ? "Status loaded from ClinicalTrials.gov: \(status). Search still uses this copy."
                             : "Status in this copy of TrialBeacon: \(status)")
            }
        }
        if let site = selectedLocation {
            let place = [site.facilityName, site.city, site.country]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
                .joined(separator: ", ")
            if !place.isEmpty { lines.append("Selected site: \(place)") }
        }
        if let snapshot = data.stats?.sourceSnapshotDate {
            lines.append("Bundled database: \(snapshot.formatted(date: .abbreviated, time: .omitted))")
        }
        lines.append("https://clinicaltrials.gov/study/\(nctId)")
        return lines.joined(separator: "\n")
    }

    private func standaloneContactVisible(_ detail: TrialDetail) -> Bool {
        if !detail.centralContacts.isEmpty { return true }
        return live.snapshot(for: detail.nctId) != nil
    }

    private var selectedLocation: TrialLocationInfo? {
        guard let locations = presentedDetail?.locations, !locations.isEmpty else { return nil }
        return locations[min(selectedLocationIndex, locations.count - 1)]
    }

    /// Badge action. Uses a record already downloaded by Check current status
    /// when that record is the one the date check found. Otherwise downloads it.
    private func pullRegistryUpdate() async {
        guard let bundled = detail else { return }
        let probed = live.probedDay(for: nctId)
        let pendingCovers = live.pendingUpdate(for: nctId).map { update in
            update.isNewer(than: bundled.summary.lastUpdatePostDate)
                && (probed.map { update.lastUpdateDay >= $0 } ?? true)
        } ?? false
        if !pendingCovers {
            await live.check(nctId: nctId)
            if live.error(for: nctId) != nil {
                AppHaptics.notify(.error)
                return
            }
        }
        showRegistryUpdate()
        if live.shownUpdate(for: nctId) != nil {
            AppHaptics.notify(.success)
        }
    }

    private func selectFirstRecruitingLocation() {
        if let locations = presentedDetail?.locations, !locations.isEmpty {
            selectedLocationIndex = locations.firstIndex {
                ($0.status ?? "").uppercased() == "RECRUITING"
            } ?? 0
        }
    }

    /// A study the file does not contain. A saved download is shown immediately.
    /// Otherwise this asks for that one record and keeps it until the next database.
    private func loadRegistryOnlyStudy() async {
        registryOnly = true
        if let saved = data.cachedStudyUpdate(nctId: nctId) {
            detail = saved.makeDetail()
            isLoading = false
            selectFirstRecruitingLocation()
            await live.probe(nctId: nctId)
            return
        }
        if networkUnavailable {
            isLoading = false
            registryError = "This study isn't in this copy. Connect to load it from ClinicalTrials.gov."
            return
        }
        do {
            let update = try await StudyFieldUpdate.fetch(nctId: nctId)
            guard !Task.isCancelled else { return }
            data.saveStudyUpdate(update)
            detail = update.makeDetail()
            selectFirstRecruitingLocation()
        } catch is CancellationError {
            return
        } catch {
            registryError = error.localizedDescription
        }
        isLoading = false
    }

    private var networkUnavailable: Bool {
        NetworkMonitor.shared.isOnline == false
    }

    private func showRegistryUpdate() {
        guard let bundled = detail, let update = live.pendingUpdate(for: nctId) else { return }
        live.present(update)
        data.saveStudyUpdate(update)
        appliedDetail = bundled.applying(update)
        if let locations = presentedDetail?.locations, !locations.isEmpty {
            selectedLocationIndex = locations.firstIndex {
                ($0.status ?? "").uppercased() == "RECRUITING"
            } ?? 0
        }
    }

    @ViewBuilder
    private func patientActionCards(_ detail: TrialDetail) -> some View {
        RecruitmentStatusCard(
            detail: detail,
            snapshotDate: data.stats?.sourceSnapshotDate,
            live: live,
            savedCaption: registryOnly ? "ClinicalTrials.gov" : "Saved in this app",
            onCheck: {
                Task { await live.check(nctId: detail.nctId) }
            }
        )
    }

    // MARK: - Watchlist / notes

    private func loadWatchlistItem() {
        let target = nctId
        var descriptor = FetchDescriptor<WatchlistItem>(predicate: #Predicate { $0.nctId == target })
        descriptor.fetchLimit = 1
        watchlistItem = (try? modelContext.fetch(descriptor))?.first
    }

    private func toggleWatch() {
        if let item = watchlistItem {
            modelContext.delete(item)
            watchlistItem = nil
        } else {
            let item = WatchlistItem(nctId: nctId)
            modelContext.insert(item)
            watchlistItem = item
        }
        try? modelContext.save()
    }

    private func saveNotes(_ notes: String) {
        let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let hadNotes = !(watchlistItem?.notes ?? "").isEmpty
        if trimmed.isEmpty {
            if hadNotes { AppHaptics.notify(.warning) }
        } else {
            AppHaptics.notify(.success)
        }
        if let item = watchlistItem {
            item.notes = trimmed.isEmpty ? nil : trimmed
        } else {
            let item = WatchlistItem(nctId: nctId, notes: trimmed.isEmpty ? nil : trimmed)
            modelContext.insert(item)
            watchlistItem = item
        }
        try? modelContext.save()
    }
}

// MARK: - Section shortcuts

/// A trial record runs to a dozen cards, so reaching the sites or the outcomes
/// meant a long scroll and a lot of guessing. Each section is addressable, and
/// the rail on the trailing edge jumps straight to it.
enum TrialSection: Hashable, Identifiable, CaseIterable {
    case overview, explain, study, profile, eligibility, conditions, arms, interventions
    case outcomes, results, publications, sponsors, locations, summary, description, links

    var id: Self { self }

    var title: String {
        switch self {
        case .overview:      return "Top"
        case .explain:       return "Plain language"
        case .study:         return "Study information"
        case .profile:       return "My profile"
        case .eligibility:   return "Eligibility"
        case .conditions:    return "Medical conditions"
        case .arms:          return "Study arms"
        case .interventions: return "Interventions"
        case .outcomes:      return "Study outcomes"
        case .results:       return "Results"
        case .publications:  return "Publications"
        case .sponsors:      return "Sponsors"
        case .locations:     return "Study locations"
        case .summary:       return "Brief summary"
        case .description:   return "Detailed description"
        case .links:         return "External links"
        }
    }

    /// Deliberately the same symbol each card already shows in its header, so
    /// the rail reads as an index of the page rather than a new vocabulary.
    var icon: String {
        switch self {
        case .overview:      return "arrow.up.to.line"
        case .explain:       return "sparkles"
        case .study:         return "info.circle"
        case .profile:       return "person.text.rectangle"
        case .eligibility:   return "checkmark.circle"
        case .conditions:    return "cross.case"
        case .arms:          return "person.2"
        case .interventions: return "pills"
        case .outcomes:      return "target"
        case .results:       return "chart.bar.doc.horizontal"
        case .publications:  return "doc.richtext"
        case .sponsors:      return "building.2"
        case .locations:     return "mappin.and.ellipse"
        case .summary:       return "doc.text"
        case .description:   return "text.alignleft"
        case .links:         return "link"
        }
    }
}

/// FDA sheet routing for Trial Detail (list → ingredient, or direct ingredient).
private enum FDASheetRoute: Identifiable, Equatable {
    case list(interventionName: String, matches: [TrialFDAIngredient])
    case ingredient(TrialFDAIngredient, interventionName: String)

    var id: String {
        switch self {
        case .list(let name, let matches):
            return "list:\(name):\(matches.map(\.id).joined(separator: ","))"
        case .ingredient(let ingredient, let name):
            return "ingredient:\(name):\(ingredient.id)"
        }
    }
}

private extension View {
    /// Makes a card a scroll target and reports whether it is on screen, which
    /// is what lights up the matching icon in the rail.
    func trialSection(_ section: TrialSection, visible: Binding<Set<TrialSection>>) -> some View {
        self
            .id(section)
            .onScrollVisibilityChange(threshold: 0.05) { isVisible in
                if isVisible { visible.wrappedValue.insert(section) }
                else { visible.wrappedValue.remove(section) }
            }
    }
}

/// A hairline plate. Clear Liquid Glass still fills in over white study cards,
/// so the rail was reading as a solid pill. This lets the page show through.
private struct RailPlate: ViewModifier {
    enum Kind {
        case capsule
        case rect(CGFloat)
    }

    let cornerRadius: Kind

    func body(content: Content) -> some View {
        content
            .background { shape.fill(Color.primary.opacity(0.06)) }
            .overlay { shape.stroke(Color.primary.opacity(0.2), lineWidth: 0.6) }
    }

    private var shape: AnyShape {
        switch cornerRadius {
        case .capsule:
            AnyShape(Capsule())
        case .rect(let radius):
            AnyShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        }
    }
}

private struct SectionJumpRail: View {
    let sections: [TrialSection]
    let active: TrialSection?
    let onSelect: (TrialSection) -> Void

    @State private var announced: TrialSection?

    var body: some View {
        HStack(spacing: 6) {
            if let announced {
                Text(announced.title)
                    .font(.caption2.weight(.medium))
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .modifier(RailPlate(cornerRadius: .capsule))
                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .trailing)))
            }

            VStack(spacing: 2) {
                ForEach(sections) { section in
                    Button {
                        onSelect(section)
                        announce(section)
                    } label: {
                        Image(systemName: section.icon)
                            .font(.system(size: 16, weight: .semibold))
                            .frame(width: 40, height: 34)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(section == active ? Color.accentColor : Color.primary)
                    .accessibilityLabel("Jump to \(section.title)")
                }
            }
            .padding(.vertical, 6)
            .modifier(RailPlate(cornerRadius: .rect(18)))
        }
        .animation(.smooth(duration: 0.2), value: active)
        .animation(.smooth(duration: 0.2), value: announced)
        .appHaptic(.selection, trigger: announced)
    }

    private func announce(_ section: TrialSection) {
        announced = section
        Task {
            try? await Task.sleep(for: .seconds(1.4))
            if announced == section { announced = nil }
        }
    }
}

// MARK: - Study toolbar

/// iOS 27 keeps the bookmark pinned and puts the other actions in the system
/// overflow menu. iOS 26 has no overflow menu, so the same actions sit in a
/// More menu beside the bookmark.
private struct StudyToolbar: ViewModifier {
    let isWatched: Bool
    let hasNotes: Bool
    let shareTitle: String
    let shareText: String
    let canExplain: Bool
    let onWatch: () -> Void
    let onNotes: () -> Void
    let onExplain: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 27, *) {
            content
                .toolbar {
                    ToolbarItem(placement: .topBarPinnedTrailing) { watchButton }
                }
                .toolbarOverflowMenu { overflowActions }
        } else {
            content.toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    watchButton
                    Menu {
                        overflowActions
                    } label: {
                        Label("More", systemImage: "ellipsis")
                    }
                }
            }
        }
    }

    private var watchButton: some View {
        Button(action: onWatch) {
            Label(isWatched ? "Remove from watchlist" : "Add to watchlist",
                  systemImage: isWatched ? "bookmark.fill" : "bookmark")
                .contentTransition(.symbolEffect(.replace))
        }
        .tint(isWatched ? .blue : .primary)
    }

    @ViewBuilder
    private var overflowActions: some View {
        Button(action: onExplain) {
            Label("Explain this study", systemImage: "sparkles")
        }
        .disabled(!canExplain)
        Button(action: onNotes) {
            Label(hasNotes ? "Edit notes" : "Add notes",
                  systemImage: hasNotes ? "note.text" : "square.and.pencil")
        }
        ShareLink(
            item: shareText,
            subject: Text(shareTitle),
            preview: SharePreview(shareTitle, image: Image("AppLogo"))
        ) {
            Label("Share", systemImage: "square.and.arrow.up")
        }
    }
}

// MARK: - Plain-language reading

/// Three paragraphs written on device from the study page. Listen reads them aloud.
private struct StudyReadingSheet: View {
    let detail: TrialDetail
    let reader: StudyReaderContext
    let profile: UserProfile?
    var extraDescription: String?
    var extraCriteria: String?

    @Environment(\.dismiss) private var dismiss
    @State private var phase: Phase = .idle
    @State private var draftText = ""
    @State private var finished: StudyReading?
    @State private var speaker = ReadingSpeaker()

    private enum Phase: Equatable {
        case idle, running, done, failed(String)
    }

    private var ai: TrialAIService { .shared }

    private var cacheKey: String {
        let day = StudyFieldUpdate.utcDay(detail.summary.lastUpdatePostDate)
        let extra = [extraDescription, extraCriteria]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map(\.count)
            .map(String.init)
            .joined(separator: "-")
        return "\(detail.nctId)|\(day)|\(reader.cacheKey)|x\(extra)|3"
    }

    private var spokenText: String { finished?.spokenText ?? "" }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch phase {
                    case .idle, .running:
                        if draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            ProgressView("Writing…")
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.top, 32)
                        }
                    case .failed(let message):
                        ContentUnavailableView {
                            Label("Couldn’t write this", systemImage: "sparkles")
                        } description: {
                            Text(message)
                        } actions: {
                            Button("Try again") { Task { await generate() } }
                                .buttonStyle(.bordered)
                        }
                    case .done:
                        EmptyView()
                    }

                    let shown = finished ?? StudyReading.paragraphs(in: draftText)
                    paragraph(shown?.whatItIs)
                    paragraph(shown?.keyInfo)
                    paragraph(shown?.profileFit)

                    if phase == .done {
                        Text(footnote)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button {
                            speaker.toggle(spokenText)
                        } label: {
                            Label(speaker.speaking ? "Stop" : "Listen",
                                  systemImage: speaker.speaking ? "stop.fill" : "speaker.wave.2")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(spokenText.isEmpty)
                    }
                }
                .padding(20)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("In plain language")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                if phase == .done {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            speaker.stop()
                            Task { await generate() }
                        } label: {
                            Label("Write again", systemImage: "arrow.clockwise")
                        }
                    }
                }
            }
        }
        .task(id: cacheKey) { await load() }
        .onDisappear { speaker.stop() }
    }

    private var footnote: String {
        reader.cacheKey == "general"
            ? "Written on this device from this study page. It does not decide eligibility."
            : "Written on this device from this study page, using the details saved in your profile. It does not decide eligibility."
    }

    @ViewBuilder
    private func paragraph(_ text: String?) -> some View {
        if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Text(text)
                .font(.body)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func load() async {
        if let cached = ai.cachedReading(for: cacheKey) {
            finished = cached
            phase = .done
            return
        }
        await generate()
    }

    private func generate() async {
        speaker.stop()
        draftText = ""
        finished = nil
        phase = .running
        do {
            let reading = try await ai.generateReading(
                for: detail,
                reader: reader,
                profile: profile,
                cacheKey: cacheKey,
                extraDescription: extraDescription,
                extraCriteria: extraCriteria
            ) { partial in
                draftText = partial
            }
            finished = reading
            phase = .done
        } catch is CancellationError {
            return
        } catch {
            draftText = ""
            phase = .failed(TrialAIService.readingFailureMessage(for: error))
        }
    }
}

@MainActor
@Observable
private final class ReadingSpeaker: NSObject, AVSpeechSynthesizerDelegate {
    private let synth = AVSpeechSynthesizer()
    var speaking = false

    override init() {
        super.init()
        synth.delegate = self
    }

    func toggle(_ text: String) {
        if synth.isSpeaking {
            stop()
            return
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        speaking = true
        synth.speak(utterance)
    }

    func stop() {
        synth.stopSpeaking(at: .immediate)
        speaking = false
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.speaking = false }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.speaking = false }
    }
}

// MARK: - Cards

private enum StudyFreshness {
    case none
    /// Registry posted date is later. The badge downloads the record.
    case pull
    case showing
}

private struct TrialHeaderCard: View {
    let detail: TrialDetail
    var freshness: StudyFreshness = .none
    var pullingUpdate = false
    var absentFromCopy = false
    var onPullUpdate: () -> Void = {}

    @State private var nctCopied = false

    /// Unique countries from sites, primary first, so a US-led multi-site study
    /// doesn't bury the lead behind alphabet soup.
    private var countries: [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        if let primary = detail.summary.primaryCountry, !primary.isEmpty {
            seen.insert(primary)
            ordered.append(primary)
        }
        for country in detail.locations.compactMap(\.country) where seen.insert(country).inserted {
            ordered.append(country)
        }
        return ordered
    }

    private static let flagLimit = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !countries.isEmpty {
                countryFlags
            }

            Text(detail.summary.briefTitle)
                .font(.title2.bold())
                .multilineTextAlignment(.leading)

            if let acronym = detail.acronym, !acronym.isEmpty {
                Text(acronym)
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }

            nctNumber

            if let official = detail.officialTitle, official != detail.summary.briefTitle {
                Text(official).font(.subheadline).foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                StatusBadge(status: detail.summary.statusDisplay)
                if let phase = detail.summary.phaseDisplay { PhaseChip(phase: phase) }
                if let type = detail.summary.studyTypeDisplay {
                    Text(type)
                        .font(.caption).fontWeight(.medium)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Color.orange.opacity(0.15), in: Capsule())
                        .foregroundStyle(.orange)
                }
            }

            if absentFromCopy, freshness == .none {
                Text("Not in the local database")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.blue.opacity(0.12), in: Capsule())
                    .foregroundStyle(.blue)
            }
            switch freshness {
            case .pull:
                Button(action: onPullUpdate) {
                    HStack(spacing: 6) {
                        if pullingUpdate {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "arrow.down.circle")
                        }
                        Text("Updated online")
                    }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.blue.opacity(0.12), in: Capsule())
                    .foregroundStyle(.blue)
                }
                .buttonStyle(.plain)
                .disabled(pullingUpdate)
                .accessibilityHint("Loads the newer ClinicalTrials.gov record onto this page")
            case .showing:
                Text("Showing the online record")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.blue.opacity(0.12), in: Capsule())
                    .foregroundStyle(.blue)
            case .none:
                EmptyView()
            }

            if let reason = detail.whyStopped, !reason.isEmpty {
                Label {
                    Text(reason).font(.footnote)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .foregroundStyle(.orange)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .cardStyle()
    }

    /// Listed under the title. A long press copies it.
    private var nctNumber: some View {
        HStack(spacing: 6) {
            Text(nctCopied ? "Copied" : detail.summary.nctId)
                .font(.callout.monospaced().weight(.medium))
                .foregroundStyle(nctCopied ? Color.blue : Color.secondary)
            if nctCopied {
                Image(systemName: "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.blue)
            }
        }
        .contentShape(.rect)
        .onLongPressGesture(minimumDuration: 0.45) {
            AppHaptics.copyToPasteboard(detail.summary.nctId)
            nctCopied = true
        }
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(detail.summary.nctId)
        .accessibilityHint("Long press to copy")
        .task(id: nctCopied) {
            guard nctCopied else { return }
            try? await Task.sleep(for: .seconds(1.2))
            nctCopied = false
        }
    }

    private var countryFlags: some View {
        let shown = Array(countries.prefix(Self.flagLimit))
        let overflow = countries.count - shown.count
        return HStack(spacing: 6) {
            ForEach(shown, id: \.self) { country in
                Text(CountryFlag.emoji(for: country))
                    .font(.title2)
                    .accessibilityLabel(country)
            }
            if overflow > 0 {
                Text("+\(overflow)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("\(overflow) more countries")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            countries.count == 1
                ? "Country: \(countries[0])"
                : "Countries: \(countries.joined(separator: ", "))"
        )
    }
}

private struct StudyInformationCard: View {
    let detail: TrialDetail

    private var countries: [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        if let primary = detail.summary.primaryCountry, !primary.isEmpty {
            seen.insert(primary)
            ordered.append(primary)
        }
        for country in detail.locations.compactMap(\.country) where seen.insert(country).inserted {
            ordered.append(country)
        }
        return ordered
    }

    var body: some View {
        SectionCard(title: "Study Information", icon: "info.circle") {
            DetailRow(label: "Start date", value: detail.startDateDisplay)
            DetailRow(label: "Completion date", value: detail.completionDateDisplay)
            DetailRow(label: "First posted", value: detail.firstPostedDateDisplay)
            DetailRow(label: "Last updated", value: detail.lastUpdateDisplay
                      ?? detail.summary.lastUpdateDisplay
                      ?? detail.summary.lastUpdatePostDate.formattedUTCDateWithUserPreference())
            DetailRow(label: "Lead sponsor", value: detail.leadSponsorName)
            if !countries.isEmpty {
                DetailRow(
                    label: countries.count == 1 ? "Country" : "Countries",
                    value: countries.joined(separator: ", ")
                )
            }
            if let enrollment = detail.enrollmentCount {
                DetailRow(label: "Enrollment", value: "\(enrollment.formatted()) participants")
            }
            DetailRow(label: "Results available", value: detail.hasResults ? "Yes" : "No")
            DetailRow(label: "FDA regulated drug", value: detail.fdaRegulatedDrug ? "Yes" : "No")
            DetailRow(label: "Expanded access", value: detail.hasExpandedAccess ? "Yes" : "No")
        }
    }
}

private struct ProfileComparisonCard: View {
    let detail: TrialDetail
    let profile: UserProfile?

    var body: some View {
        SectionCard(title: "Compared with my profile", icon: "person.text.rectangle") {
            Text("Saved fields compared with this study record. This does not decide whether you are eligible.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(SuitabilityCompare.rows(profile: profile, detail: detail)) { row in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(row.title)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(width: 150, alignment: .leading)
                        Text(row.kind.rawValue)
                            .font(.callout)
                            .foregroundStyle(row.kind.tint)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    Text(row.detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Button("Edit profile") {
                AppRouter.shared.openProfileSetup()
            }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.plain)
            .foregroundStyle(.blue)
            .padding(.top, 4)
        }
    }
}

private struct EligibilityCard: View {
    let detail: TrialDetail
    var heldCriteria: String?
    var loading = false
    var error: String?
    var onLoad: () -> Void = {}

    var body: some View {
        SectionCard(title: "Eligibility", icon: "checkmark.circle") {
            DetailRow(label: "Age range", value: detail.ageRangePhrase)
            if !detail.stdAges.isEmpty {
                HStack(spacing: 6) {
                    Spacer(minLength: 0)
                    ForEach(detail.stdAges, id: \.self) { group in
                        Text(Self.ageGroupLabel(group))
                            .font(.caption).fontWeight(.medium)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Color.blue.opacity(0.12), in: Capsule())
                            .foregroundStyle(.blue)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Age groups: \(detail.stdAges.map(Self.ageGroupLabel).joined(separator: ", "))")
            }
            DetailRow(label: "Sex", value: detail.genderEligibilityDisplay)
            if let hv = detail.healthyVolunteers {
                DetailRow(label: "Healthy volunteers", value: hv ? "Accepts" : "No")
            }

            if let e = detail.eligibility {
                if let population = e.studyPopulation, !population.isEmpty {
                    DetailRow(label: "Study population", value: population)
                }
                if let sampling = e.samplingMethod, !sampling.isEmpty {
                    DetailRow(label: "Sampling method", value: sampling.replacingOccurrences(of: "_", with: " ").capitalized)
                }
            }
            criteriaBody
        }
    }

    @ViewBuilder
    private var criteriaBody: some View {
        if let e = detail.eligibility, !StudyFieldUpdate.criteriaText(e).isEmpty {
            criteriaBlocks((e.inclusion, e.exclusion, e.rawText))
        } else if let heldCriteria, !heldCriteria.isEmpty {
            criteriaBlocks(StudyFieldUpdate.splitCriteria(heldCriteria))
        } else if detail.eligibilityCriteriaHeldBack {
            Text("The eligibility criteria aren’t in this copy. Load them from ClinicalTrials.gov.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                onLoad()
            } label: {
                if loading {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                } else {
                    Text("Load criteria")
                        .frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.bordered)
            .disabled(loading)
            if let error {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func criteriaBlocks(_ parts: (inclusion: String?, exclusion: String?, raw: String?)) -> some View {
        if let inclusion = parts.inclusion, !inclusion.isEmpty {
            CriteriaBlock(title: "Inclusion Criteria", text: inclusion, color: .green)
        }
        if let exclusion = parts.exclusion, !exclusion.isEmpty {
            CriteriaBlock(title: "Exclusion Criteria", text: exclusion, color: .red)
        }
        if (parts.inclusion ?? "").isEmpty, (parts.exclusion ?? "").isEmpty, let raw = parts.raw, !raw.isEmpty {
            Text(raw).font(.callout).foregroundStyle(.secondary)
                .padding(.top, 4)
        }
    }

    private static func ageGroupLabel(_ value: String) -> String {
        switch value {
        case "CHILD":       return "Child (0–17)"
        case "ADULT":       return "Adult (18–64)"
        case "OLDER_ADULT": return "Older adult (65+)"
        default:            return value.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}

private struct CriteriaBlock: View {
    let title: String
    let text: String
    let color: Color

    @State private var expanded = false

    /// Long criteria lists dominate the screen, so only the opening few show
    /// until asked. Most trials have well under this many.
    private static let collapsedLimit = 6

    private var items: [String] { Self.parse(text) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(color)
                Spacer()
                if items.count > 1 {
                    Text("\(items.count)")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(color.opacity(0.12), in: Capsule())
                }
            }

            if items.count <= 1 {
                // No bullet structure to recover — show the paragraph as-is.
                Text(text)
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                let shown = expanded ? items : Array(items.prefix(Self.collapsedLimit))
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(shown.enumerated()), id: \.offset) { _, item in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Circle()
                                .fill(color.opacity(0.5))
                                .frame(width: 5, height: 5)
                                .offset(y: -2)
                            Text(item)
                                .font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                if items.count > Self.collapsedLimit {
                    Button(expanded ? "Show less" : "Show \(items.count - Self.collapsedLimit) more") {
                        withAnimation(.smooth(duration: 0.25)) { expanded.toggle() }
                    }
                    .font(.caption.weight(.medium))
                    .buttonStyle(.plain)
                    .foregroundStyle(color)
                }
            }
        }
        .padding(.top, 6)
    }

    /// Registry criteria arrive as one blob with `*`, `-` or `1.` markers and
    /// hard-wrapped continuation lines. Splitting on the markers — rather than
    /// on newlines — keeps wrapped sentences in one bullet.
    static func parse(_ text: String) -> [String] {
        var items: [String] = []
        var current = ""

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }

            if let body = bulletBody(line) {
                if !current.isEmpty { items.append(current) }
                current = body
            } else if current.isEmpty {
                current = line
            } else {
                current += " " + line
            }
        }
        if !current.isEmpty { items.append(current) }
        return items.filter { !$0.isEmpty }
    }

    /// The text after a leading bullet marker, or nil if the line doesn't start one.
    private static func bulletBody(_ line: String) -> String? {
        for marker in ["* ", "- ", "• ", "– ", "— "] where line.hasPrefix(marker) {
            return String(line.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces)
        }
        if line == "*" || line == "-" { return "" }

        let digits = line.prefix(while: \.isNumber)
        if !digits.isEmpty, digits.count <= 2 {
            let rest = line.dropFirst(digits.count)
            if rest.hasPrefix(". ") || rest.hasPrefix(") ") {
                return String(rest.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }
}

private struct ConditionsCard: View {
    let conditions: [String]
    @AppStorage(ConditionDomainIcons.enabledKey) private var domainIconsEnabled = false

    var body: some View {
        SectionCard(title: "Medical Conditions", icon: "cross.case") {
            ForEach(conditions, id: \.self) { c in
                if domainIconsEnabled {
                    ConditionLabel(condition: c, lineLimit: 3, showGenericWhenDisabled: false)
                        .font(.callout)
                } else {
                    Label(c, systemImage: "circle.fill")
                        .labelStyle(BulletLabelStyle())
                        .font(.callout)
                }
            }
        }
    }
}

private struct InterventionsCard: View {
    let interventions: [TrialInterventionInfo]
    /// Keys must be normalised (`trim` + lowercased), same as `TrialDetailView.fdaMatchKey`.
    let fdaByIntervention: [String: [TrialFDAIngredient]]
    var onFDATap: ([TrialFDAIngredient], String) -> Void

    var body: some View {
        SectionCard(title: "Interventions", icon: "pills") {
            ForEach(interventions) { i in
                let matches = fdaByIntervention[Self.matchKey(i.name)] ?? []
                if matches.isEmpty {
                    interventionContent(i, showsFDA: false)
                        .padding(.vertical, 4)
                } else {
                    Button {
                        onFDATap(matches, i.name)
                    } label: {
                        interventionContent(i, showsFDA: true)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(i.name), Drugs at FDA information available")
                    .accessibilityAddTraits(.isButton)
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private static func matchKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    @ViewBuilder
    private func interventionContent(
        _ i: TrialInterventionInfo, showsFDA: Bool
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                if let type = i.typeDisplay ?? i.type {
                    Text(type)
                        .font(.caption).fontWeight(.semibold)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color.purple.opacity(0.15), in: Capsule())
                        .foregroundStyle(.purple)
                }
                Text(i.name).font(.callout).fontWeight(.medium)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                if let d = i.details, !d.isEmpty {
                    Text(d).font(.caption).foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }
                if !i.otherNames.isEmpty {
                    Text("Also known as \(i.otherNames.joined(separator: ", "))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if showsFDA {
                HStack(spacing: 6) {
                    FDAIndicator(interventionName: i.name)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .padding(.top, 2)
            }
        }
    }
}

private struct ArmsCard: View {
    let arms: [TrialArmInfo]

    var body: some View {
        SectionCard(title: "Study arms", icon: "person.2") {
            ForEach(arms) { arm in
                VStack(alignment: .leading, spacing: 4) {
                    Text(arm.label)
                        .font(.callout).fontWeight(.medium)
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                    if let type = arm.type, !type.isEmpty {
                        Text(type.replacingOccurrences(of: "_", with: " ").capitalized)
                            .font(.caption).fontWeight(.semibold)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Color.purple.opacity(0.15), in: Capsule())
                            .foregroundStyle(.purple)
                    }
                    if let description = arm.description, !description.isEmpty {
                        Text(description)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                    }
                    if !arm.interventionNames.isEmpty {
                        Text(arm.interventionNames.joined(separator: ", "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }
        }
    }
}

private struct OutcomesCard: View {
    let outcomes: [TrialOutcomeInfo]
    var error: String?

    @State private var showSecondary = false

    private var primary: [TrialOutcomeInfo] {
        outcomes.filter { $0.type.lowercased() == "primary" }
    }

    private var secondary: [TrialOutcomeInfo] {
        outcomes.filter { $0.type.lowercased() != "primary" }
    }

    var body: some View {
        SectionCard(title: "Study Outcomes", icon: "target") {
            // Primary endpoints are what the study is actually powered for;
            // secondary/other lists can run to dozens and bury that.
            let shownPrimary = primary.isEmpty ? Array(outcomes.prefix(1)) : primary
            ForEach(shownPrimary) { OutcomeRow(outcome: $0) }

            if !secondary.isEmpty, !primary.isEmpty {
                if showSecondary {
                    ForEach(secondary) { OutcomeRow(outcome: $0) }
                    Button("Hide secondary outcomes") {
                        withAnimation(.smooth(duration: 0.25)) { showSecondary = false }
                    }
                    .font(.caption.weight(.medium))
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
                } else {
                    Button {
                        withAnimation(.smooth(duration: 0.25)) { showSecondary = true }
                    } label: {
                        Label(
                            secondary.count == 1
                                ? "Show 1 secondary outcome"
                                : "Show \(secondary.count) secondary outcomes",
                            systemImage: "chevron.down"
                        )
                        .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.orange)
                    .padding(.top, 4)
                }
            } else if primary.isEmpty, outcomes.count > 1 {
                // No typed primary — first row is already shown; collapse the rest.
                if showSecondary {
                    ForEach(outcomes.dropFirst()) { OutcomeRow(outcome: $0) }
                } else {
                    Button {
                        withAnimation(.smooth(duration: 0.25)) { showSecondary = true }
                    } label: {
                        Label("Show \(outcomes.count - 1) more", systemImage: "chevron.down")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
                }
            }
            if let error {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct OutcomeRow: View {
    let outcome: TrialOutcomeInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(outcome.type.capitalized)
                .font(.caption).fontWeight(.semibold)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(color.opacity(0.16), in: Capsule())
                .foregroundStyle(color)
            Text(outcome.measure).font(.callout).fontWeight(.medium)
            if let tf = outcome.timeFrame, !tf.isEmpty {
                Text("Time Frame: \(tf)").font(.caption).foregroundStyle(.secondary)
            }
            if let d = outcome.details, !d.isEmpty {
                Text(d).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private var color: Color {
        switch outcome.type.lowercased() {
        case "primary": return .blue
        case "secondary": return .orange
        default: return .gray
        }
    }
}

private struct ResultsCard: View {
    let results: TrialResultsSummary
    let enrollmentCount: Int?

    var body: some View {
        SectionCard(title: "Results", icon: "chart.bar.doc.horizontal") {
            if let posted = results.resultsFirstPostDate {
                DetailRow(label: "Results first posted",
                          value: posted.formattedUTCDateWithUserPreference())
            }
            // Proxy only — study record update while results are posted (never “results updated”).
            if let recordUpdated = results.studyRecordLastUpdatePostDate {
                DetailRow(label: "Study record last updated",
                          value: recordUpdated.formattedUTCDateWithUserPreference())
            }

            if let reported = reportedOutcomesLine {
                DetailRow(label: "Reported outcomes", value: reported)
            } else {
                DetailRow(label: "Primary outcomes",
                          value: results.primaryOutcomeCount.formatted())
            }

            if results.hasSeriousAdverseEvents || results.hasOtherAdverseEvents || results.hasStatisticalAnalysis {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Data available")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    FlowLayout(spacing: 6) {
                        if results.hasStatisticalAnalysis {
                            resultFlag("Statistical analyses", color: .blue)
                        }
                        if results.hasSeriousAdverseEvents {
                            resultFlag("Serious adverse events", color: .red)
                        }
                        if results.hasOtherAdverseEvents {
                            resultFlag("Other adverse events", color: .orange)
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            if results.flowStarted != nil || results.flowCompleted != nil {
                if let started = results.flowStarted, let completed = results.flowCompleted {
                    DetailRow(
                        label: "Participant flow",
                        value: "\(started.formatted()) started · \(completed.formatted()) completed"
                    )
                } else if let started = results.flowStarted {
                    DetailRow(label: "Participants started", value: started.formatted())
                } else if let completed = results.flowCompleted {
                    let label = completed == 0 ? "No participants completed" : completed.formatted()
                    DetailRow(label: "Participants completed", value: label)
                }
            }
            if let withdrawn = results.withdrawn {
                DetailRow(label: "Withdrawn / not completed", value: withdrawn.formatted())
            }
            if let pct = results.completionPercent {
                DetailRow(label: "Completion rate",
                          value: String(format: "%.0f%%", pct))
            }

            if let pubs = publicationsLine {
                DetailRow(label: "Publications", value: pubs)
            }

            if let enrollment = enrollmentCount, results.flowStarted != nil, results.flowStarted != enrollment {
                Text("Registry enrolment count is \(enrollment.formatted()); completion uses the results flow (period 1).")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .padding(.top, 2)
            }
        }
    }

    private var reportedOutcomesLine: String? {
        let secondary = results.secondaryOutcomeCount
        let total = results.totalOutcomeCount
        guard secondary != nil || total != nil else { return nil }
        var parts = ["\(results.primaryOutcomeCount.formatted()) primary"]
        if let secondary {
            parts.append("\(secondary.formatted()) secondary")
        }
        if let total {
            parts.append("\(total.formatted()) total")
        }
        return parts.joined(separator: " · ")
    }

    private var publicationsLine: String? {
        let linked = results.linkedPublicationCount
        let resultRefs = results.resultReferenceCount
        guard let linked, linked > 0 || (resultRefs ?? 0) > 0 else { return nil }
        var parts: [String] = []
        if linked > 0 {
            parts.append("\(linked.formatted()) linked")
        }
        if let resultRefs, resultRefs > 0 {
            parts.append("\(resultRefs.formatted()) results publications")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func resultFlag(_ title: String, color: Color) -> some View {
        Text(title)
            .font(.caption).fontWeight(.medium)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
    }
}

private struct SponsorsCard: View {
    let sponsors: [TrialSponsorInfo]
    let collaborators: [CollaboratorInfo]
    /// Used when `detail_z` has no lead row but `trial.lead_sponsor_name` is set.
    var fallbackLeadName: String? = nil

    private var leadRows: [TrialSponsorInfo] {
        if !sponsors.isEmpty { return sponsors }
        if let name = fallbackLeadName, !name.isEmpty {
            return [TrialSponsorInfo(name: name, agencyClass: nil, role: "LEAD")]
        }
        return []
    }

    var body: some View {
        SectionCard(title: "Sponsors & Collaborators", icon: "building.2") {
            if !leadRows.isEmpty {
                Text(leadRows.count == 1 ? "Lead Sponsor" : "Lead Sponsors")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                    .padding(.top, 2)

                ForEach(leadRows) { s in
                    OrganisationOrTrialListLink(
                        organisationName: s.name,
                        agencyClass: s.agencyClass,
                        collaboratorId: nil,
                        fallbackListTitle: s.name,
                        fallbackFilter: {
                            var f = TrialFilter()
                            f.leadSponsor = s.name
                            return f
                        }()
                    ) {
                        organisationLinkRow(name: s.name, subtitle: s.agencyClass)
                    }
                }
            }

            if !collaborators.isEmpty {
                Text("Collaborators")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                    .padding(.top, leadRows.isEmpty ? 2 : 10)

                ForEach(collaborators) { c in
                    OrganisationOrTrialListLink(
                        organisationName: c.name,
                        agencyClass: c.agencyClass,
                        collaboratorId: c.collaboratorId,
                        fallbackListTitle: c.name,
                        fallbackFilter: {
                            var f = TrialFilter()
                            f.collaborators = [String(c.collaboratorId)]
                            return f
                        }()
                    ) {
                        organisationLinkRow(
                            name: c.name,
                            subtitle: {
                                var parts: [String] = []
                                if let cls = c.agencyClass, !cls.isEmpty { parts.append(cls) }
                                if c.trialCount > 0 {
                                    parts.append("\(c.trialCount.formatted()) trials")
                                }
                                return parts.isEmpty ? nil : parts.joined(separator: " · ")
                            }()
                        )
                    }
                }
            }
        }
    }

    private func organisationLinkRow(name: String, subtitle: String?) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

/// Opens OrganisationDetail when schema v10 orgs are present; otherwise the
/// existing filtered trial list (lead name / collaborator id).
private struct OrganisationOrTrialListLink<Label: View>: View {
    let organisationName: String
    let agencyClass: String?
    let collaboratorId: Int64?
    let fallbackListTitle: String
    let fallbackFilter: TrialFilter
    @ViewBuilder var label: () -> Label

    @Environment(TrialDataService.self) private var data
    @State private var route: OrganisationRoute?

    var body: some View {
        Group {
            if let route {
                NavigationLink(value: route) {
                    label()
                }
            } else {
                NavigationLink(value: TrialListRequest(title: fallbackListTitle, filter: fallbackFilter)) {
                    label()
                }
            }
        }
        .buttonStyle(.plain)
        .task {
            if let resolved = await data.organisationRoute(
                name: organisationName,
                agencyClass: agencyClass,
                collaboratorId: collaboratorId
            ) {
                route = resolved
            } else if let collaboratorId {
                route = OrganisationRoute(collaboratorId: collaboratorId)
            } else {
                route = OrganisationRoute(leadSponsor: organisationName)
            }
        }
    }
}

private struct LocationsCard: View {
    let locations: [TrialLocationInfo]
    var centralContacts: [StudyContact] = []
    @Binding var selectedIndex: Int
    var live: StudyLiveSnapshot?
    var nctId: String
    var studyTitle: String

    /// The card starts with a short list. View all reveals the rest here.
    private static let previewLimit = 8

    @State private var showingAll = false

    private var shownLocations: [TrialLocationInfo] {
        showingAll ? locations : Array(locations.prefix(Self.previewLimit))
    }
    private var countries: Int { Set(locations.compactMap(\.country)).count }

    private var selected: TrialLocationInfo? {
        guard !locations.isEmpty else { return nil }
        return locations[min(selectedIndex, locations.count - 1)]
    }

    var body: some View {
        SectionCard(title: "Study Locations", icon: "mappin.and.ellipse") {
            Text(locations.count == 1
                 ? "1 site"
                 : "\(locations.count.formatted()) sites in \(countries) countr\(countries == 1 ? "y" : "ies")")
                .font(.caption)
                .foregroundStyle(.secondary)

            LocationsMap(selected: selected, all: locations)

            ForEach(Array(shownLocations.enumerated()), id: \.element.id) { index, loc in
                Button {
                    withAnimation(.smooth(duration: 0.25)) { selectedIndex = index }
                } label: {
                    LocationRow(location: loc, isSelected: index == selectedIndex)
                }
                .buttonStyle(.plain)
            }

            if locations.count > Self.previewLimit {
                Button {
                    withAnimation(.smooth(duration: 0.25)) { showingAll.toggle() }
                } label: {
                    Label(
                        showingAll ? "Show fewer sites" : "View all \(locations.count.formatted()) sites",
                        systemImage: showingAll ? "chevron.up" : "list.bullet"
                    )
                    .font(.callout.weight(.medium))
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }

            if let selected {
                SiteContactBlock(
                    site: selected,
                    central: centralContacts,
                    live: live,
                    nctId: nctId,
                    studyTitle: studyTitle
                )
            }
        }
    }
}

private struct SiteContactBlock: View {
    let site: TrialLocationInfo?
    var central: [StudyContact] = []
    let live: StudyLiveSnapshot?
    let nctId: String
    let studyTitle: String
    var showsHeading = true

    private enum Source {
        case liveSite, liveCentral, fileSite, fileCentral, none
    }

    private var resolved: (contacts: [StudyContact], source: Source) {
        if let live {
            let match = live.contacts(for: site)
            if !match.contacts.isEmpty {
                return (match.contacts, match.isCentral ? .liveCentral : .liveSite)
            }
            return ([], .none)
        }
        if let site, !site.contacts.isEmpty {
            return (site.contacts.filter(\.hasReachableAddress), .fileSite)
        }
        let savedCentral = central.filter(\.hasReachableAddress)
        if !savedCentral.isEmpty { return (savedCentral, .fileCentral) }
        return ([], .none)
    }

    var body: some View {
        let resolved = resolved
        VStack(alignment: .leading, spacing: 8) {
            if showsHeading {
                Text("Contact study team")
                    .font(.subheadline.weight(.semibold))
            }
            Text(caption(resolved.source, hasLive: live != nil))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if resolved.contacts.isEmpty {
                studyLink
            } else {
                ForEach(Array(resolved.contacts.enumerated()), id: \.offset) { _, contact in
                    contactButtons(contact)
                }
            }
            if let live {
                Text("Checked \(live.checkedAt.formatted(date: .abbreviated, time: .shortened)). Nothing from your profile was sent.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.top, showsHeading ? 6 : 0)
    }

    private func caption(_ source: Source, hasLive: Bool) -> String {
        switch source {
        case .liveSite:
            return "Contact for the selected site, from ClinicalTrials.gov."
        case .liveCentral:
            return "No contact on this site. Showing the study’s central contact from ClinicalTrials.gov."
        case .fileSite:
            return "Contact for the selected site, saved in this copy of TrialBeacon."
        case .fileCentral:
            return "No contact on this site. Showing the study’s central contact from this copy."
        case .none:
            return hasLive
                ? "This record does not list an email or phone."
                : "Phone and email are not in this copy. Check current status to load the published contacts, or open the study record."
        }
    }

    @ViewBuilder
    private func contactButtons(_ contact: StudyContact) -> some View {
        if let name = contact.name, !name.isEmpty {
            Text(name)
                .font(.caption.weight(.semibold))
        }
        if let role = contact.roleDisplay {
            Text(role)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        if let phone = contact.phoneDisplay {
            Text(phone)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        if let email = contact.email, !email.isEmpty {
            Text(email)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        HStack(spacing: 16) {
            if let email = contact.email, let url = Self.mailURL(email: email, nctId: nctId, title: studyTitle, site: site) {
                Link(destination: url) {
                    Label("Email", systemImage: "envelope")
                        .font(.subheadline.weight(.semibold))
                }
            }
            if let phone = contact.phone, let url = Self.phoneURL(phone) {
                Link(destination: url) {
                    Label("Call", systemImage: "phone")
                        .font(.subheadline.weight(.semibold))
                }
            }
        }
    }

    private var studyLink: some View {
        Link(destination: URL(string: "https://clinicaltrials.gov/study/\(nctId)")!) {
            Label("View contact information on ClinicalTrials.gov", systemImage: "arrow.up.right")
                .font(.caption.weight(.semibold))
        }
    }

    private static func phoneURL(_ phone: String) -> URL? {
        let allowed = phone.filter { $0.isNumber || $0 == "+" }
        guard allowed.count >= 3 else { return nil }
        return URL(string: "tel:\(allowed)")
    }

    private static func mailURL(email: String, nctId: String, title: String, site: TrialLocationInfo?) -> URL? {
        let place = [site?.facilityName, site?.city, site?.country]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
        let siteLine = place.isEmpty ? "" : "\nSite: \(place)"
        let body = """
        I am writing to ask about this study.

        \(title)
        NCT \(nctId)\(siteLine)
        """
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = email
        components.queryItems = [
            URLQueryItem(name: "subject", value: "Enquiry about \(nctId)"),
            URLQueryItem(name: "body", value: body)
        ]
        return components.url
    }
}

private struct RecruitmentStatusCard: View {
    let detail: TrialDetail
    let snapshotDate: Date?
    let live: StudyLiveCheck
    var savedCaption = "Saved in this app"
    let onCheck: () -> Void

    private var snapshot: StudyLiveSnapshot? { live.snapshot(for: detail.nctId) }

    private var newerPending: StudyFieldUpdate? {
        guard let update = live.pendingUpdate(for: detail.nctId),
              update.isNewer(than: detail.summary.lastUpdatePostDate) else { return nil }
        return update
    }

    private var shownNewer: StudyFieldUpdate? {
        guard let update = live.shownUpdate(for: detail.nctId),
              update.isNewer(than: detail.summary.lastUpdatePostDate) else { return nil }
        return update
    }

    var body: some View {
        SectionCard(title: "Recruitment status", icon: "waveform.path.ecg") {
            HStack(alignment: .firstTextBaseline) {
                Text(savedCaption)
                    .font(.subheadline)
                Spacer(minLength: 8)
                StatusBadge(status: detail.summary.statusDisplay)
            }
            if let snapshotDate {
                Text("Bundled database: \(snapshotDate.formatted(date: .abbreviated, time: .omitted))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let snapshot {
                liveResult(snapshot)
            }
            updateOffer
            if let message = live.error(for: detail.nctId) {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(action: onCheck) {
                HStack(spacing: 6) {
                    if live.isLoading(detail.nctId) {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                    Text(snapshot == nil ? "Check current status" : "Check again")
                }
                .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.plain)
            .disabled(live.isLoading(detail.nctId))
            Text("Checks this study only. Sends the NCT number to ClinicalTrials.gov and nothing from your profile.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func liveResult(_ snapshot: StudyLiveSnapshot) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text("ClinicalTrials.gov now")
                .font(.subheadline)
            Spacer(minLength: 8)
            StatusBadge(status: snapshot.statusDisplay)
        }
        if snapshot.overallStatus != detail.summary.overallStatus {
            Text("Recruitment status changed. Saved database: \(detail.summary.statusDisplay). ClinicalTrials.gov now: \(snapshot.statusDisplay).")
                .font(.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text("The overall status matches this snapshot.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        if let updated = snapshot.lastUpdateDisplay {
            Text("Record updated on ClinicalTrials.gov: \(updated).")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var updateOffer: some View {
        if let newer = newerPending {
            let showing = shownNewer?.lastUpdateDay == newer.lastUpdateDay
            if showing {
                Text("The page is showing this ClinicalTrials.gov record posted \(newer.lastUpdateDisplay ?? newer.lastUpdateDay). Search still uses the local database. Publications, results, interventions, sponsors, and FDA links are unchanged.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("ClinicalTrials.gov posted this study on \(newer.lastUpdateDisplay ?? newer.lastUpdateDay), after the local database. Tap Updated online to show it here.")
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else if snapshot == nil, let shown = shownNewer {
            Text("Showing the ClinicalTrials.gov record posted \(shown.lastUpdateDisplay ?? shown.lastUpdateDay). Search still uses the local database. Publications, results, interventions, sponsors, and FDA links are unchanged.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct LocationRow: View {
    let location: TrialLocationInfo
    var isSelected = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                if let f = location.facilityName {
                    Text(f)
                        .font(.callout)
                        .fontWeight(isSelected ? .semibold : .medium)
                        .foregroundStyle(.primary)
                }
                Spacer()
                if let status = location.status, !status.isEmpty {
                    StatusBadge(status: status.replacingOccurrences(of: "_", with: " ").capitalized)
                }
            }
            Text([location.city, location.state, location.postalCode, location.country]
                .compactMap { $0 }
                .joined(separator: ", "))
                .font(.caption).foregroundStyle(.secondary)
            if isSelected, location.coordinate == nil {
                Text("No map coordinates for this site")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isSelected ? Color.blue.opacity(0.08) : Color.clear,
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isSelected ? Color.blue.opacity(0.35) : Color.clear, lineWidth: 1)
        )
    }
}

/// Centers on the selected site. Fitting every pin (e.g. US + Australia) lands
/// the camera over Africa, so we never use MapKit's automatic world fit.
private struct LocationsMap: View {
    let selected: TrialLocationInfo?
    let all: [TrialLocationInfo]

    @State private var confirmOpenInMaps = false

    private static let markerLimit = 60
    private static let focusedSpan = MKCoordinateSpan(latitudeDelta: 0.45, longitudeDelta: 0.45)

    private var pins: [TrialLocationInfo] {
        Array(all.filter { Self.isValid($0.coordinate) }.prefix(Self.markerLimit))
    }

    private var focusCoordinate: CLLocationCoordinate2D? {
        if let c = selected?.coordinate, Self.isValid(c) { return c }
        return pins.first?.coordinate
    }

    private var focusRegion: MKCoordinateRegion? {
        guard let center = focusCoordinate else { return nil }
        return MKCoordinateRegion(center: center, span: Self.focusedSpan)
    }

    private var openPlaceName: String? {
        selected.map { $0.facilityName ?? $0.placeDescription }
            ?? pins.first.map { $0.facilityName ?? $0.placeDescription }
    }

    var body: some View {
        if let focusRegion {
            Map(initialPosition: .region(focusRegion), interactionModes: []) {
                ForEach(pins) { pin in
                    if let coordinate = pin.coordinate {
                        let isFocus = pin.id == selected?.id
                            || (coordinate.latitude == focusRegion.center.latitude
                                && coordinate.longitude == focusRegion.center.longitude)
                        Marker(pin.facilityName ?? pin.placeDescription, coordinate: coordinate)
                            .tint(isFocus ? .red : .blue.opacity(0.45))
                    }
                }
            }
            // Recreate when the selection changes so the camera always jumps.
            .id(selected.map { "\($0.facilityName ?? "")-\($0.city ?? "")-\($0.latitude ?? 0)-\($0.longitude ?? 0)" } ?? "none")
            .mapControlVisibility(.hidden)
            .allowsHitTesting(false)
            .frame(height: 180)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture {
                guard focusCoordinate != nil else { return }
                confirmOpenInMaps = true
            }
            .openInMapsConfirmation(
                isPresented: $confirmOpenInMaps,
                coordinate: focusCoordinate,
                placeName: openPlaceName
            )
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(
                selected.map { "Map centered on \($0.facilityName ?? $0.placeDescription)" }
                    ?? "Map of study sites"
            )
            .accessibilityHint("Opens in Apple Maps")
        }
    }

    private static func isValid(_ coordinate: CLLocationCoordinate2D?) -> Bool {
        guard let coordinate else { return false }
        // Reject missing / Null Island garbage that pulls the camera to Africa.
        return abs(coordinate.latitude) > 0.01 || abs(coordinate.longitude) > 0.01
    }
}

private struct TextSectionCard: View {
    let title: String
    let icon: String
    let text: String

    var body: some View {
        SectionCard(title: title, icon: icon) {
            Text(text).font(.callout).foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct ExternalLinksCard: View {
    let nctId: String
    let officialTitle: String?

    var body: some View {
        SectionCard(title: "External Links", icon: "link") {
            Link(destination: URL(string: "https://clinicaltrials.gov/study/\(nctId)")!) {
                Label("View on ClinicalTrials.gov", systemImage: "arrow.up.right.square")
                    .frame(maxWidth: .infinity)
            }
            .font(.callout.weight(.medium))
            .buttonStyle(.glassProminent)

            ClinicalTrialsAttributionBlock(compact: true)
                .padding(.top, 8)
        }
    }
}

// MARK: - Reusable card scaffolding

private struct SectionCard<Content: View>: View {
    let title: String
    let icon: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: icon)
                .font(.title2.bold())
                .labelStyle(SectionTitleLabelStyle())

            VStack(alignment: .leading, spacing: 8) { content }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
}

private struct SectionTitleLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon
                .foregroundStyle(.blue)
                .symbolRenderingMode(.hierarchical)
            configuration.title
        }
    }
}

private struct DetailRow: View {
    let label: String
    let value: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).font(.callout).foregroundStyle(.secondary)
                .frame(width: 150, alignment: .leading)
            Text(value ?? "Not specified")
                .font(.callout)
                .foregroundStyle(value == nil ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
        }
    }
}

private struct BulletLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            configuration.icon.font(.system(size: 6)).foregroundStyle(.blue)
            configuration.title
        }
    }
}

private extension View {
    func cardStyle() -> some View {
        self
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

// MARK: - Notes editor

struct NotesEditView: View {
    let initialNotes: String
    let onSave: (String) -> Void

    @State private var notes: String
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    init(initialNotes: String, onSave: @escaping (String) -> Void) {
        self.initialNotes = initialNotes
        self.onSave = onSave
        _notes = State(initialValue: initialNotes)
    }

    var body: some View {
        NavigationStack {
            TextEditor(text: $notes)
                .focused($focused)
                .padding(12)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                .padding()
                .background(Color(.systemGroupedBackground))
                .navigationTitle("Trial Notes")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { onSave(notes); dismiss() }.fontWeight(.semibold)
                    }
                }
                .onAppear { focused = true }
        }
    }
}
