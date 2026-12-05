 //
//  ContentView.swift
//  nmbTrialBeacon
//
//  App shell (Liquid Glass tab bar) + Home dashboard.
//

import SwiftUI
import SwiftData
import CoreLocation

// MARK: - Tab shell

struct MainTabView: View {
    /// Duo (and any vertical-bar pose) reports a large leading/trailing safe
    /// area for the side chrome. Minimize-on-scroll turns that bar into a
    /// floating pill that overlays content — fine for bottom tabs on iPhone,
    /// broken for Duo closed portrait. Keep minimize only when chrome is bottom.
    @State private var usesVerticalTabChrome = false

    var body: some View {
        @Bindable var router = AppRouter.shared

        TabView(selection: $router.selectedTab) {
            Tab("Home", systemImage: "house.fill", value: AppTab.home) {
                HomeView()
            }
            // Normal tab (not search-role): Discover owns its search field so the
            // query stays visible and sort/filter chrome doesn't disappear.
            Tab("Discover", systemImage: "magnifyingglass", value: AppTab.discover) {
                DiscoverView()
            }
            Tab("Watchlist", systemImage: "bookmark.fill", value: AppTab.watchlist) {
                WatchlistView()
            }
            Tab("Analytics", systemImage: "chart.pie.fill", value: AppTab.analytics) {
                AnalyticsView()
            }
            Tab("Settings", systemImage: "gearshape.fill", value: AppTab.settings) {
                SettingsView()
            }
        }
        .tabBarMinimizeBehavior(usesVerticalTabChrome ? .never : .onScrollDown)
        .onGeometryChange(for: Bool.self) { proxy in
            // Vertical tab/status column is ~84pt; normal iPhone L/R insets are 0.
            proxy.safeAreaInsets.leading >= 60 || proxy.safeAreaInsets.trailing >= 60
        } action: { usesVerticalTabChrome = $0 }
    }
}

enum AppTab: Hashable {
    case home, watchlist, analytics, settings, discover
}

/// Cross-tab navigation. Screens can hand the user off to a destination that
/// lives under a different tab — which a `NavigationLink` cannot do — and say
/// what should be brought into view once they arrive.
///
/// Reached through `shared` rather than the environment. `@Environment(AppRouter.self)`
/// traps at runtime if no ancestor injected the value, and there is only ever
/// one router, so the lookup bought nothing but a crash if the two halves of
/// the wiring ever drifted apart. Observation still tracks reads made through
/// the singleton, so views update exactly as they did before.
@MainActor
@Observable
final class AppRouter {
    static let shared = AppRouter()

    enum SettingsFocus: Hashable { case profile }

    var selectedTab: AppTab = .home
    var settingsFocus: SettingsFocus?

    private init() {}

    func openProfileSetup() {
        settingsFocus = .profile
        selectedTab = .settings
    }
}

// MARK: - Trials-for-me count cache

/// The slow part of Patient home: the status totals. Featured and Nearby are not stored here.
private enum TrialsForMeCountCache {
    struct File: Codable {
        var token: String
        var counts: [StatusCount]
    }

    private static var url: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("trialbeacon-trials-for-me.json")
    }

    static func read(matching token: String) -> [StatusCount]? {
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data),
              file.token == token else { return nil }
        return file.counts
    }

    static func write(token: String, counts: [StatusCount]) {
        let file = File(token: token, counts: counts)
        guard let data = try? JSONEncoder().encode(file) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

// MARK: - Home

struct HomeView: View {
    @Environment(TrialDataService.self) private var data
    @Environment(AIMatchingService.self) private var ai
    @Environment(LocationService.self) private var location
    @Environment(NetworkMonitor.self) private var network
    @Environment(\.modelContext) private var modelContext
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase

    @Query private var userProfiles: [UserProfile]
    @Query(sort: \FavouriteOrganisation.favoritedAt, order: .reverse)
    private var favouriteOrgs: [FavouriteOrganisation]
    @Query(sort: \RecentlyViewedOrganisation.viewedAt, order: .reverse)
    private var recentlyViewedOrgs: [RecentlyViewedOrganisation]
    @Query(sort: \WatchlistItem.dateAdded, order: .reverse)
    private var watchlist: [WatchlistItem]

    @AppStorage("nearbyRadiusMiles") private var nearbyRadiusMiles = LocationService.defaultRadiusMiles
    @AppStorage(HomeFocus.storageKey) private var homeFocusRaw = HomeFocus.research.rawValue
    @AppStorage("featuredTrialLog") private var featuredTrialLog = ""

    @State private var profile: UserProfile?
    @State private var showingDataStatus = false
    @State private var showingPulse = false
    @State private var viewportSize: CGSize = .zero
    @State private var featured: FeaturedTrialPick?
    @State private var nearbySpotlight: NearbyTrial?
    @State private var patientStudy: PatientStudyPick?
    @State private var patientCounts: [StatusCount] = []
    @State private var patientCountsLoaded = false
    @State private var nearbyEmptyMessage: String?
    @State private var nearbyLoading = false
    @State private var onThisDay: PulseOnThisDay?
    @State private var interestingTrial: PulseInterestingTrial?
    @State private var pulseOnThisDayPresent = false
    @State private var pulseInterestingPresent = false
    @State private var articlesLoading = true
    @State private var patientArticlesReady = false
    @State private var researcherArticlesReady = false
    @State private var activity: PulseRecentActivity?
    @State private var momentum: [PulseConditionGrowth] = []
    @State private var momentumPresent = false
    /// Nil until the split is known. A total of zero hides the button.
    @State private var changesSplit: ChangeSplit?

    private var resolvedProfile: UserProfile? { profile ?? userProfiles.first }

    private var useLandscapeHome: Bool {
        HomeLayout.isLandscapeRegular(
            viewport: viewportSize,
            horizontalSizeClass: horizontalSizeClass
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    if let days = data.dataAgeDays, days >= DataFreshnessBanner.warningAfterDays {
                        DataFreshnessBanner(daysOld: days)
                    }

                    if homeIsReady {
                        homeContent
                        RegistrySearchProbeSection(profile: resolvedProfile)
                    } else {
                        VStack(spacing: 14) {
                            ProgressView()
                            Text("Loading Home")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 320)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 16)
            }
            .background(Color(.systemGroupedBackground))
            .environment(\.homeLandscapeLayout, useLandscapeHome)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            .navigationTitle("TrialBeacon")
            .navigationSubtitle(Text(homeModeLabel))
            .trialNavigationDestinations()
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !isPatientHome {
                        Button {
                            showingPulse = true
                        } label: {
                            Image(systemName: "waveform.path.ecg")
                        }
                        .accessibilityLabel("Clinical Research Pulse")
                    }

                    Button {
                        showingDataStatus = true
                    } label: {
                        Image(systemName: "checkmark.seal.fill")
                    }
                    .tint(.green)
                    .accessibilityLabel("Data status, \(data.totalTrials.formatted()) trials")
                }
            }
            .sheet(isPresented: $showingDataStatus) {
                DataStatusSheet()
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $showingPulse) {
                ClinicalResearchPulseView()
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
            .task {
                loadProfile()
                location.prepare()
                network.refresh()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { network.refresh() }
            }
            .task(id: homeArticlesToken) {
                await loadHomeArticles()
            }
            .task(id: trialsForMeToken) {
                await loadTrialsForMeCounts()
            }
            .task(id: nearbyToken) {
                await loadNearby()
            }
            .task(id: changesToken, priority: .utility) {
                await refreshChangesCount()
            }
        }
        // Measure the navigation canvas (window), not ScrollView content height —
        // content is always taller than wide, which previously blocked landscape.
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { _, newSize in
            viewportSize = newSize
        }
    }

    @ViewBuilder
    private var homeContent: some View {
        if let changesSplit, changesSplit.total > 0 {
            changesButton(changesSplit)
        }
        if isPatientHome {
            let hasConditions = !(resolvedProfile?.conditionsOfInterest.isEmpty ?? true)
            TrialsForMeSection(profile: resolvedProfile, counts: patientCounts, loaded: patientCountsLoaded)
            if hasConditions, patientStudy != nil {
                PatientStudySection(pick: patientStudy)
            }
            if hasConditions {
                if let nearbySpotlight {
                    HomeRecruitingNearYouSection(spotlight: nearbySpotlight)
                } else if nearbyLoading {
                    nearbyLoadingCard
                } else if let nearbyEmptyMessage {
                    patientNearbyEmptyCard(message: nearbyEmptyMessage)
                }
            }
        } else {
            if useLandscapeHome {
                landscapeEditorialGrid
            } else {
                portraitEditorialStack
            }
            DashboardCardsSection(activity: activity)
            PulseResearchMomentumSection(growth: momentum, tablePresent: momentumPresent)
        }
    }

    /// iPhone / iPad portrait — one editorial column (existing order).
    @ViewBuilder
    private var portraitEditorialStack: some View {
        if let featured {
            FeaturedTrialSection(pick: featured)
        }
        nearbySlot
        PulseOnThisDaySection(
            item: onThisDay,
            loading: articlesLoading,
            tablePresent: pulseOnThisDayPresent
        )
        PulseInterestingTrialSection(
            item: interestingTrial,
            loading: articlesLoading,
            tablePresent: pulseInterestingPresent
        )
    }

    /// iPad landscape — 2×2: Featured | Near You / On This Day | Interesting.
    private var landscapeEditorialGrid: some View {
        VStack(spacing: 16) {
            EqualHeightHStack(spacing: 16) {
                if let featured {
                    FeaturedTrialSection(pick: featured)
                }
                nearbySlot
            }

            EqualHeightHStack(spacing: 16) {
                PulseOnThisDaySection(
                    item: onThisDay,
                    loading: articlesLoading,
                    tablePresent: pulseOnThisDayPresent
                )
                if interestingTrial != nil || articlesLoading {
                    PulseInterestingTrialSection(
                        item: interestingTrial,
                        loading: articlesLoading,
                        tablePresent: pulseInterestingPresent
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Home highlights")
    }

    /// Featured and the other cards. Live GPS is not in here, so a location
    /// fix does not cancel this load and start it again.
    private var homeArticlesToken: String {
        let p = resolvedProfile
        let conditions = (p?.conditionsOfInterest.map(\.name) ?? []).sorted().joined(separator: ",")
        let favs = favouriteOrgs.map(\.identityKey).sorted().joined(separator: ",")
        let watched = watchlist.map(\.nctId).sorted().joined(separator: ",")
        let city = p?.preferredCity ?? ""
        return [
            FeaturedTrialLog.dayStamp(),
            homeFocusRaw,
            "\(city)|\(nearbyRadiusMiles)",
            conditions,
            p?.gender ?? "",
            p?.ageRange ?? "",
            String(p?.ageYears ?? -1),
            p?.studyTypeInterest ?? "",
            p?.wantsHealthyVolunteerStudies == true ? "healthy" : "",
            p?.country ?? "",
            watched,
            favs
        ].joined(separator: "#")
    }

    /// Nearby only. Rounded so a GPS wobble does not reload it.
    private var nearbyToken: String {
        let lat = location.coordinate.map { String(format: "%.2f", $0.latitude) } ?? "-"
        let lon = location.coordinate.map { String(format: "%.2f", $0.longitude) } ?? "-"
        return "\(homeFocusRaw)|\(nearbyRadiusMiles)|\(location.isAuthorized)|\(lat)|\(lon)"
    }

    /// Loading Home stays up until Featured and the other non-location cards are ready.
    private var homeIsReady: Bool {
        if isPatientHome { return patientArticlesReady && patientCountsLoaded }
        return researcherArticlesReady
    }

    /// Status totals. Changes with the profile or the database, not with GPS or the day.
    private var trialsForMeToken: String {
        let snapshot = data.stats?.sourceSnapshotDate?.timeIntervalSince1970 ?? 0
        let database = "\(data.stats?.schemaVersion ?? 0)|\(data.stats?.generatorVersion ?? "")|\(Int(snapshot))"
        let profile = resolvedProfile.map(patientCountKey) ?? ""
        return database + "|" + profile
    }

    private func loadProfile() {
        var descriptor = FetchDescriptor<UserProfile>()
        descriptor.fetchLimit = 1
        profile = try? modelContext.fetch(descriptor).first
    }

    private var isPatientHome: Bool { homeFocusRaw == HomeFocus.forMe.rawValue }

    private var homeModeLabel: String {
        let name = isPatientHome ? "Patient Mode" : "Researcher Mode"
        let base: String
        if isPatientHome {
            guard patientCountsLoaded else {
                base = name
                return offlineMark(base)
            }
            let matches = patientCounts.reduce(0) { $0 + $1.count }
            let word = matches == 1 ? "trial" : "trials"
            base = "\(name) · \(matches.formatted()) \(word)"
        } else if data.totalTrials > 0 {
            base = "\(name) · \(data.totalTrials.formatted())"
        } else {
            base = name
        }
        return offlineMark(base)
    }

    private func offlineMark(_ label: String) -> String {
        // Read in the line the navigation bar displays, so a path change
        // rebuilds the subtitle.
        let online = network.isOnline
        return online == false ? "\(label) · Offline" : label
    }

    private var profileQuery: RegistryProfileQuery {
        RegistryProfileQuery(
            conditions: resolvedProfile?.conditionsOfInterest.map(\.name) ?? [],
            sex: resolvedProfile?.gender,
            ageRange: resolvedProfile?.ageRange,
            ageYears: resolvedProfile?.ageYears,
            studyType: resolvedProfile?.studyTypeInterest,
            acceptsHealthyVolunteers: resolvedProfile?.wantsHealthyVolunteerStudies == true,
            country: resolvedProfile?.country
        )
    }

    private var changesQuery: RegistryProfileQuery {
        isPatientHome ? profileQuery : .catalog
    }

    private var changesCacheKey: String {
        (isPatientHome ? "patient|" : "research|") + changesQuery.changesIdentity + "|after-snapshot"
    }

    /// Recounts when the database, the persona, or the patient profile changes.
    private var changesToken: String {
        let snapshot = data.stats?.sourceSnapshotDate?.timeIntervalSince1970 ?? 0
        return "\(Int(snapshot))|\(changesCacheKey)"
    }

    private func changesButton(_ split: ChangeSplit) -> some View {
        NavigationLink(value: ChangesRoute(
            activeOnly: isPatientHome,
            query: changesQuery,
            reportedTotal: split.total
        )) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ChangeSplit.title(since: data.stats?.sourceSnapshotDate))
                        .font(.subheadline.bold())
                        .foregroundStyle(.primary)
                    Text(split.caption(matchingProfile: isPatientHome))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color(.secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
        }
        .buttonStyle(.plain)
    }

    /// Shows a saved count, then replaces it when the registry answers.
    /// A failure leaves the saved count alone. No profile criteria means no button.
    /// Home cards finish first. This check does not hold the loading screen.
    private func refreshChangesCount() async {
        while !homeIsReady {
            do { try await Task.sleep(for: .milliseconds(50)) }
            catch { return }
        }
        guard !Task.isCancelled else { return }
        await data.waitUntilReady()
        loadProfile()
        let snapshot = data.stats?.sourceSnapshotDate?.timeIntervalSince1970 ?? 0
        guard snapshot > 0 else { return }
        let key = changesCacheKey
        let patient = isPatientHome
        let query = changesQuery
        if patient, !query.hasCriteria {
            changesSplit = nil
            return
        }
        if let saved = ChangesCache.split(key: key, snapshot: snapshot) {
            changesSplit = saved
        }
        guard network.isOnline != false else { return }
        guard let day = data.stats?.sourceSnapshotDate.map(RegistrySearchProbe.dayAfterSnapshot) else { return }
        do {
            let pull = try await ChangesClient.identifiers(query: query, since: day, activeOnly: patient)
            let known = await data.containedNCTIds(pull.ids)
            guard !Task.isCancelled, key == changesCacheKey else { return }
            let split = ChangeSplit(
                newCount: pull.ids.filter { !known.contains($0) }.count,
                updatedCount: pull.ids.filter { known.contains($0) }.count,
                complete: pull.complete
            )
            changesSplit = split
            ChangesCache.saveSplit(split, key: key, snapshot: snapshot)
        } catch is CancellationError {
            return
        } catch {
            return
        }
    }

    @ViewBuilder
    private var nearbySlot: some View {
        if let nearbySpotlight {
            HomeRecruitingNearYouSection(spotlight: nearbySpotlight)
        } else if nearbyLoading {
            nearbyLoadingCard
        }
    }

    private var nearbyLoadingCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Recruiting Near You")
                .font(.title2.bold())
            HStack(spacing: 10) {
                ProgressView()
                Text("Finding studies near you")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func patientNearbyEmptyCard(message: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Recruiting Near You")
                .font(.title2.bold())
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
        }
    }

    /// Featured and the other cards. Nearby loads on its own so a location
    /// search cannot hold this up.
    private func loadHomeArticles() async {
        let token = homeArticlesToken
        articlesLoading = true
        if isPatientHome {
            patientArticlesReady = false
        } else {
            researcherArticlesReady = false
        }
        await data.waitUntilReady()
        loadProfile()
        guard !Task.isCancelled, token == homeArticlesToken else { return }
        if isPatientHome {
            featured = nil
            onThisDay = nil
            interestingTrial = nil
            activity = nil
            momentum = []
            momentumPresent = false
            await loadPatientArticles()
        } else {
            patientStudy = nil
            await loadResearcherArticles()
        }
    }

    /// Reuses the saved totals unless the profile or the database changed.
    private func loadTrialsForMeCounts() async {
        await data.waitUntilReady()
        loadProfile()
        guard isPatientHome, let profile = resolvedProfile, !profile.conditionsOfInterest.isEmpty else {
            patientCounts = []
            patientCountsLoaded = true
            return
        }
        let token = trialsForMeToken
        if let cached = data.cachedStatusCounts(for: token) ?? TrialsForMeCountCache.read(matching: token) {
            data.rememberStatusCounts(cached, cacheKey: token)
            guard !Task.isCancelled, token == trialsForMeToken else { return }
            patientCounts = cached
            patientCountsLoaded = true
            return
        }
        let rows = await data.statusCounts(filter: profile.patientListFilter(), cacheKey: token)
        guard !Task.isCancelled, token == trialsForMeToken else { return }
        patientCounts = rows
        patientCountsLoaded = true
        TrialsForMeCountCache.write(token: token, counts: rows)
    }

    /// A short wait so Nearby can use a fix. Featured does not call this.
    private func waitForLocationFix() async {
        guard location.isAuthorized, location.coordinate == nil else { return }
        for _ in 0..<8 {
            try? await Task.sleep(for: .milliseconds(150))
            if location.coordinate != nil { return }
        }
    }

    /// The patient featured study is the latest recruiting match. The nearest
    /// site is filled in by Nearby, which does not hold this up.
    private func loadPatientArticles() async {
        let token = homeArticlesToken
        guard let profile = resolvedProfile, !profile.conditionsOfInterest.isEmpty else {
            patientStudy = nil
            patientArticlesReady = true
            return
        }
        let study = await data.patientRecruitingStudy(
            filter: profile.patientListFilter(),
            latitude: nil,
            longitude: nil,
            radiusMeters: 0
        )
        guard !Task.isCancelled, token == homeArticlesToken else { return }
        patientStudy = study
        patientArticlesReady = true
    }

    /// Recruiting Near You. A saved city is used immediately. Device location
    /// gets about a second; if it never arrives, Home continues without it.
    private func loadNearby() async {
        let token = nearbyToken
        nearbyLoading = true
        nearbyEmptyMessage = nil
        defer { nearbyLoading = false }
        await data.waitUntilReady()
        loadProfile()
        guard !Task.isCancelled, token == nearbyToken else { return }

        let saved = resolvedProfile?.nearbyAnchor
        let coordinate: CLLocationCoordinate2D?
        let countryHint: String?
        if let saved {
            coordinate = saved.coordinate
            countryHint = saved.countryHint ?? location.countryName
        } else {
            await waitForLocationFix()
            guard !Task.isCancelled, token == nearbyToken else { return }
            coordinate = location.coordinate
            countryHint = location.countryName
        }
        guard let coordinate else {
            nearbySpotlight = nil
            if location.canRequestAuthorization {
                nearbyEmptyMessage = nil
            } else if location.isAuthorized {
                nearbyEmptyMessage = "Location isn’t available. Recruiting Near You will appear if a fix arrives."
            } else {
                nearbyEmptyMessage = "Recruiting near you uses your location. Allow it in Settings, or set a city."
            }
            return
        }

        if isPatientHome {
            guard let profile = resolvedProfile, !profile.conditionsOfInterest.isEmpty else {
                nearbySpotlight = nil
                return
            }
            let filter = profile.patientListFilter()
            let anywhere = LocationService.isAnywhereInCountry(nearbyRadiusMiles)
            let found = await data.nearbyRecruitingForRadius(
                miles: nearbyRadiusMiles,
                latitude: coordinate.latitude,
                longitude: coordinate.longitude,
                filter: filter,
                countryHint: countryHint,
                limit: 1
            )
            guard !Task.isCancelled, token == nearbyToken else { return }
            let nearby = found.trials.first
            nearbySpotlight = nearby
            if let nearby {
                patientStudy = PatientStudyPick(
                    trial: nearby.trial,
                    siteCity: nearby.site.city,
                    siteCountry: nearby.site.country,
                    distanceMeters: nearby.distanceMeters,
                    usedNearestSite: true
                )
                nearbyEmptyMessage = nil
            } else {
                nearbyEmptyMessage = anywhere
                    ? "No recruiting study matched your profile."
                    : "No recruiting study matched your profile within \(nearbyRadiusMiles) miles."
            }
            return
        }
        let found = await data.nearbyRecruitingForRadius(
            miles: nearbyRadiusMiles,
            latitude: coordinate.latitude,
            longitude: coordinate.longitude,
            filter: TrialFilter(),
            countryHint: countryHint,
            limit: 40
        )
        guard !Task.isCancelled, token == nearbyToken else { return }
        var reserved = Set<String>()
        if let onThisDay { reserved.insert(onThisDay.nctId) }
        if let interestingTrial { reserved.insert(interestingTrial.nctId) }
        if let featured { reserved.insert(featured.trial.nctId) }
        let ranked = ai.rankNearby(found.trials, profile: resolvedProfile)
        nearbySpotlight = ranked.first { !reserved.contains($0.trial.nctId) }
    }

    private func loadResearcherArticles() async {
        let token = homeArticlesToken
        let p = resolvedProfile
        let anchor = p?.nearbyAnchor
        var log = FeaturedTrialLog(raw: featuredTrialLog)

        var featuredContext = FeaturedTrialEngine.Context()
        featuredContext.profileConditions = p?.conditionsOfInterest.map(\.name) ?? []
        featuredContext.ageRange = p?.ageRange
        featuredContext.country = p?.country
        featuredContext.watchlistNctIds = watchlist.map(\.nctId)
        featuredContext.favouriteOrgNames = favouriteOrgs.map(\.displayName)
        featuredContext.recentOrgNames = recentlyViewedOrgs.prefix(4).map(\.displayName)
        featuredContext.coordinate = anchor?.coordinate ?? location.coordinate
        featuredContext.countryHint = anchor?.countryHint ?? location.countryName
        featuredContext.radiusMiles = nearbyRadiusMiles
        featuredContext.excludedNctIds = log.previousIds
        featuredContext.preferredNctId = log.todaysId
        let featuredContextSnapshot = featuredContext

        async let capsTask = data.pulseCapabilities()
        async let dayTask = data.pulseOnThisDay()
        async let interestingTask = data.pulseInterestingTrial()
        async let featuredTask = FeaturedTrialEngine.pick(data: data, context: featuredContextSnapshot)
        async let activityTask = data.pulseRecentActivity(withinDays: 30)
        async let growthTask = data.pulseConditionGrowth(limit: 24)

        let caps = await capsTask
        let day = await dayTask
        var interesting = await interestingTask
        if let day, interesting?.nctId == day.nctId {
            interesting = nil
        }
        guard !Task.isCancelled, token == homeArticlesToken else { return }
        pulseOnThisDayPresent = caps.onThisDay
        pulseInterestingPresent = caps.interestingTrial
        momentumPresent = caps.conditionGrowth
        onThisDay = day
        interestingTrial = interesting
        articlesLoading = false

        activity = await activityTask
        let rawGrowth = await growthTask
        momentum = Array(rawGrowth.filter { row in
            guard let ratio = row.growthRatio, ratio.isFinite else { return false }
            return ratio > 2
        }.prefix(6))

        var reserved = Set<String>()
        if let day { reserved.insert(day.nctId) }
        if let interesting { reserved.insert(interesting.nctId) }

        var pick = await featuredTask
        if let current = pick, reserved.contains(current.trial.nctId) {
            var retryContext = featuredContextSnapshot
            retryContext.reservedEditorialNctIds = reserved
            retryContext.preferredNctId = nil
            pick = await FeaturedTrialEngine.pick(data: data, context: retryContext)
        }
        guard !Task.isCancelled, token == homeArticlesToken else { return }
        if let pick {
            log.record(nctId: pick.trial.nctId)
            featuredTrialLog = log.raw
        }
        featured = pick
        researcherArticlesReady = true
    }

    private func patientCountKey(_ profile: UserProfile) -> String {
        [
            profile.conditionsOfInterest.map(\.name).sorted().joined(separator: "\u{1e}"),
            profile.gender ?? "",
            profile.ageRange ?? "",
            String(profile.ageYears ?? -1),
            profile.studyTypeInterest ?? "",
            profile.wantsHealthyVolunteerStudies == true ? "healthy" : "",
            profile.country ?? ""
        ].joined(separator: "|")
    }
}

// MARK: - Patient study

private struct PatientStudySection: View {
    let pick: PatientStudyPick?

    @Environment(\.homeLandscapeLayout) private var landscapeLayout

    /// Same photo treatment as Researcher Featured, at the On This Day height.
    private var bandHeight: CGFloat {
        landscapeLayout ? HomeLayout.landscapeCardMediaHeight : HomeLayout.portraitPulseMediaHeight
    }

    var body: some View {
        if let pick {
            VStack(alignment: .leading, spacing: 12) {
                Text("Featured Study")
                    .font(.title2.bold())
                NavigationLink(value: pick.trial.nctId) {
                    card(pick)
                }
                .buttonStyle(.plain)
                .trialWatchlistContextMenu(nctId: pick.trial.nctId)
                .accessibilityLabel(accessibilitySummary(pick))
            }
            .frame(maxWidth: .infinity, maxHeight: landscapeLayout ? .infinity : nil, alignment: .topLeading)
        }
    }

    private func card(_ pick: PatientStudyPick) -> some View {
        let condition = pick.trial.primaryCondition
        let assetName = DomainHeroImage.assetName(forCondition: condition)
        return VStack(alignment: .leading, spacing: 0) {
            photoBand(assetName: assetName, overlay: overlayLine(for: pick))
                .frame(maxWidth: .infinity)
                .frame(height: bandHeight)
                .clipped()

            VStack(alignment: .leading, spacing: 8) {
                Text(pick.trial.briefTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .topLeading)

                StatusBadge(status: pick.trial.statusDisplay)

                Text(caption(for: pick))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground))
        }
        .frame(maxWidth: .infinity, maxHeight: landscapeLayout ? .infinity : nil, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func photoBand(assetName: String, overlay: String) -> some View {
        ZStack(alignment: .bottomLeading) {
            Image(assetName)
                .resizable()
                .scaledToFill()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()

            LinearGradient(
                colors: [
                    .black.opacity(0.55),
                    .black.opacity(0.15),
                    .clear
                ],
                startPoint: .bottom,
                endPoint: .top
            )
            .allowsHitTesting(false)

            Text(overlay)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                .lineLimit(1)
                .padding(12)
        }
    }

    /// The study's condition picks the same domain photo Researcher Featured uses.
    private func overlayLine(for pick: PatientStudyPick) -> String {
        if pick.usedNearestSite, let distance = pick.distanceMeters {
            return "Nearest site · \(NearbyDistance.formatMiles(distance))"
        }
        if pick.usedNearestSite {
            return "Nearest site"
        }
        return "Recently updated"
    }

    private func caption(for pick: PatientStudyPick) -> String {
        if pick.usedNearestSite {
            let place = [pick.siteCity, pick.siteCountry].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
            let distance = pick.distanceMeters.map { NearbyDistance.formatMiles($0) }
            if !place.isEmpty, let distance {
                return "Recruiting. Nearest site is \(place), \(distance)."
            }
            if !place.isEmpty {
                return "Recruiting. Nearest site is \(place)."
            }
        }
        return "Recruiting. The most recently updated match in this copy."
    }

    private func accessibilitySummary(_ pick: PatientStudyPick) -> String {
        [pick.trial.briefTitle, pick.trial.statusDisplay, caption(for: pick)]
            .joined(separator: ", ")
    }
}

// MARK: - Trials for me

private struct TrialsForMeSection: View {
    let profile: UserProfile?
    var counts: [StatusCount] = []
    var loaded: Bool = true

    @Environment(TrialDataService.self) private var data

    private var conditions: [String] {
        profile?.conditionsOfInterest.map(\.name) ?? []
    }

    private var ready: Bool { !conditions.isEmpty }

    private var total: Int { counts.reduce(0) { $0 + $1.count } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Your studies")
                    .font(.title2.bold())
                Spacer(minLength: 8)
                if ready {
                    NavigationLink(value: request()) {
                        Text("See all")
                            .font(.subheadline.weight(.semibold))
                    }
                }
            }

            if !ready {
                Text("Add conditions of interest to see a summary here. Eligibility criteria are not compared.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Edit profile") {
                    AppRouter.shared.openProfileSetup()
                }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.plain)
            } else if !loaded {
                ProgressView()
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if total == 0 {
                Text("No active studies matched your saved profile.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                FlowLayout(spacing: 8) {
                    summaryPill(title: "Active", count: total, request: request())
                    ForEach(counts) { row in
                        summaryPill(
                            title: data.displayName(for: .status, value: row.status),
                            count: row.count,
                            request: request(status: row.status)
                        )
                    }
                }
                Text(profileFootnote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func summaryPill(title: String, count: Int, request: TrialListRequest) -> some View {
        NavigationLink(value: request) {
            HStack(spacing: 6) {
                Text(count.formatted())
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .contentTransition(.numericText())
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .glassEffect(.regular, in: .capsule)
        }
        .buttonStyle(.plain)
    }

    private func request(status: String? = nil) -> TrialListRequest {
        var filter = profile?.patientListFilter() ?? TrialFilter()
        filter.status = status
        let title = status.map { data.displayName(for: .status, value: $0) } ?? "Your studies"
        return TrialListRequest(title: title, filter: filter)
    }

    private var profileFootnote: String {
        let sex = profile?.gender?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased() ?? ""
        let sexes = (sex == "MALE" || sex == "FEMALE")
            ? " Studies listed as all sexes are included."
            : ""
        return "Based on your private profile.\(sexes) Eligibility criteria were not compared."
    }
}

// MARK: - Dashboard cards

struct DashboardCardsSection: View {
    var activity: PulseRecentActivity?
    @Environment(TrialDataService.self) private var data

    private let cardSpacing: CGFloat = 10
    private let scrollCardWidth: CGFloat = 118

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: cardSpacing) {
                    cards(flexible: true)
                }

                ScrollView(.horizontal) {
                    HStack(spacing: cardSpacing) {
                        cards(flexible: false)
                    }
                    .scrollTargetLayout()
                }
                .scrollIndicators(.hidden)
                .scrollTargetBehavior(.viewAligned)
            }

            Text("30 days to the data snapshot")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func cards(flexible: Bool) -> some View {
        let a = activity
        dashboardCard(
            title: "New",
            count: a?.newTrials ?? 0,
            icon: "sparkles",
            color: .teal,
            filter: {
                var f = TrialFilter()
                f.firstPostedWithinDays = 30
                return f
            }(),
            sort: .firstPostedDesc,
            flexible: flexible
        )
        dashboardCard(
            title: "Recruiting",
            count: a?.beganRecruiting ?? 0,
            icon: "person.badge.plus",
            color: .green,
            filter: {
                var f = TrialFilter()
                f.status = "RECRUITING"
                f.lastUpdatedWithinDays = 30
                return f
            }(),
            flexible: flexible
        )
        dashboardCard(
            title: "Completed",
            count: a?.completed ?? 0,
            icon: "checkmark.circle",
            color: .blue,
            filter: {
                var f = TrialFilter()
                f.status = "COMPLETED"
                f.lastUpdatedWithinDays = 30
                return f
            }(),
            flexible: flexible
        )
        dashboardCard(
            title: "Terminated",
            count: a?.terminated ?? 0,
            icon: "xmark.circle",
            color: .orange,
            filter: {
                var f = TrialFilter()
                f.status = "TERMINATED"
                f.lastUpdatedWithinDays = 30
                return f
            }(),
            flexible: flexible
        )
    }

    private func dashboardCard(
        title: String,
        count: Int,
        icon: String,
        color: Color,
        filter: TrialFilter,
        sort: TrialSort = .lastUpdatedDesc,
        flexible: Bool
    ) -> some View {
        DashboardCard(title: title, count: count, icon: icon, color: color, filter: filter, sort: sort)
            .frame(width: flexible ? nil : scrollCardWidth)
            .frame(maxWidth: flexible ? .infinity : nil)
    }
}

struct DashboardCard: View {
    let title: String
    let count: Int
    let icon: String
    let color: Color
    let filter: TrialFilter
    var sort: TrialSort = .lastUpdatedDesc
    /// Defaults to home’s “Title · last 30 days” when nil.
    var listTitle: String? = nil

    private var destinationTitle: String {
        listTitle ?? "\(title) · last 30 days"
    }

    var body: some View {
        NavigationLink(value: TrialListRequest(
            title: destinationTitle,
            filter: filter,
            sort: sort
        )) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(count.formatted())
                        .font(.title3.bold())
                        .foregroundStyle(.primary)
                        .contentTransition(.numericText())
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: icon)
                        .font(.subheadline)
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(color)
                }
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
            .frame(height: 68)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Supporting tiles

struct InfoTile: View {
    let icon: String
    let title: String
    let message: String
    var showsDisclosure = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(.blue)
                .symbolRenderingMode(.hierarchical)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline).fontWeight(.medium).foregroundStyle(.primary)
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if showsDisclosure {
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

struct DataFreshnessBanner: View {
    /// Show the Home banner once the bundled snapshot is this old (or older).
    static let warningAfterDays = 60
    /// Stronger (red) treatment past this age.
    static let urgentAfterDays = 90

    let daysOld: Int

    private var isUrgent: Bool { daysOld >= Self.urgentAfterDays }
    private var color: Color { isUrgent ? .red : .orange }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: isUrgent ? "exclamationmark.triangle.fill" : "clock.badge.exclamationmark")
                .font(.title3)
                .foregroundStyle(color)
                .symbolRenderingMode(.hierarchical)
            VStack(alignment: .leading, spacing: 2) {
                Text("Data is \(daysOld) days old").font(.subheadline).fontWeight(.medium)
                Text("A newer dataset may be available via an app update.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

// MARK: - Data status sheet

struct DataStatusSheet: View {
    @Environment(TrialDataService.self) private var data
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ClinicalTrialsAttributionBlock()
                } header: {
                    Text("Attribution")
                }

                Section("Database") {
                    LabeledContent("Total trials", value: data.totalTrials.formatted())
                    if let schema = data.stats?.schemaVersion, schema > 0 {
                        LabeledContent("Schema", value: "v\(schema)")
                    }
                    if let generator = data.stats?.generatorVersion, !generator.isEmpty {
                        LabeledContent("Generator", value: generator)
                    }
                    if let snapshot = data.stats?.sourceSnapshotDate {
                        LabeledContent("Data snapshot", value: snapshot.formatted(
                            Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: .gmt)
                        ))
                    }
                    if let created = data.stats?.createdAt {
                        LabeledContent("Built", value: created.formatted(date: .abbreviated, time: .omitted))
                    }
                    if let days = data.dataAgeDays {
                        LabeledContent("Age", value: "\(days) day\(days == 1 ? "" : "s")")
                    }
                    if let cap = data.capabilityReport {
                        LabeledContent("Bundled file", value: "\(cap.databaseFileName) · \(cap.fileSizeLabel)")
                        if let modified = cap.databaseModifiedAt {
                            LabeledContent("File modified", value: modified.formatted(date: .abbreviated, time: .shortened))
                        }
                    }
                }
                Section("Organisations capability") {
                    if let cap = data.capabilityReport {
                        LabeledContent("Org tables", value: cap.hasOrganisationTables ? "Present" : "Missing")
                        LabeledContent("active_trial_count", value: cap.hasOrganisationActiveTrialCount ? "Present" : "Missing")
                        LabeledContent("HQ / website", value: cap.hasOrganisationHQ ? "Present (hq_*)" : "Missing")
                        LabeledContent("linked_publication_count", value: cap.hasOrganisationPublicationCounts ? "Present (v13)" : "Missing")
                    } else {
                        Text("Capability report unavailable")
                            .foregroundStyle(.secondary)
                    }
                }
                Section("Sites capability") {
                    if let cap = data.capabilityReport {
                        LabeledContent("Site tables", value: cap.sitesReadyLabel)
                        LabeledContent("trial_site rows", value: cap.trialSiteRowCount.formatted())
                        LabeledContent("Query path", value: cap.sitesQueryPath.rawValue)
                        ForEach(cap.siteCompanionTables, id: \.0) { name, present in
                            LabeledContent(name, value: present ? "Present" : "Missing")
                        }
                    } else {
                        Text("Capability report unavailable")
                            .foregroundStyle(.secondary)
                    }
                    if data.supportsCanonicalSites {
                        Label("Using bundled site catalogue", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                    } else {
                        Label("Using slow recruiting fallback", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
                Section("Publications (v13+)") {
                    if let cap = data.capabilityReport {
                        LabeledContent("Publication records", value: cap.publicationRowCount.formatted())
                        LabeledContent("Publication references", value: cap.trialPublicationRowCount.formatted())
                        LabeledContent("results pub counts", value: cap.hasTrialResultsPublicationCounts ? "Present" : "Missing")
                        LabeledContent("org pub counts", value: cap.hasOrganisationPublicationCounts ? "Present" : "Missing")
                        LabeledContent("site pub counts", value: cap.hasSitePublicationCounts ? "Present (v14)" : "Live join / missing")
                        ForEach(cap.publicationCompanionTables, id: \.0) { name, present in
                            LabeledContent(name, value: present ? "Present" : "Missing")
                        }
                    } else {
                        Text("Capability report unavailable")
                            .foregroundStyle(.secondary)
                    }
                }
                Section("Discover browse (v14)") {
                    if let cap = data.capabilityReport {
                        LabeledContent("popular_condition", value: cap.hasPopularCondition ? "Present" : "Missing")
                        LabeledContent("lookup_intervention", value: cap.hasLookupIntervention ? "Present" : "Missing")
                        LabeledContent("popular_intervention", value: cap.hasPopularIntervention ? "Present" : "Missing")
                    } else {
                        Text("Capability report unavailable")
                            .foregroundStyle(.secondary)
                    }
                }
                Section("Drugs@FDA (v13)") {
                    if let cap = data.capabilityReport {
                        LabeledContent("FDA drug ingredients", value: cap.fdaDrugRowCount.formatted())
                        LabeledContent("Trial ↔ drug links", value: cap.trialDrugRowCount.formatted())
                        LabeledContent("Trials with FDA link", value: cap.trialsWithFdaLinkCount.formatted())
                        if cap.hasFdaDrugs, cap.trialDrugRowCount == 0 {
                            Text("Ingredient catalogue is present, but no trial interventions are linked yet. Re-run Drugs@FDA matching in the database generator, then rebundle.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        } else if cap.trialsWithFdaLinkCount > 0, cap.trialsWithFdaLinkCount < 100 {
                            Text("Only \(cap.trialsWithFdaLinkCount.formatted()) trials have Drugs@FDA links in this snapshot. FDA tags appear only on those trials.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        ForEach(cap.fdaCompanionTables, id: \.0) { name, present in
                            LabeledContent(name, value: present ? "Present" : "Missing")
                        }
                    } else {
                        Text("Capability report unavailable")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Data Status")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
