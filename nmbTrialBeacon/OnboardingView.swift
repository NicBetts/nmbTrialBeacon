//
//  OnboardingView.swift
//  nmbTrialBeacon
//
//  Shown once, before the main shell. Its only real job is collecting a few
//  conditions of interest: without them the Home screen opens on an empty
//  recommendations slot, which is the weakest possible first impression.
//  Everything here is skippable and editable later in Settings.
//

import SwiftUI
import SwiftData

struct OnboardingView: View {
    @Environment(TrialDataService.self) private var data
    @Environment(\.modelContext) private var modelContext
    @Query private var profiles: [UserProfile]

    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false
    @AppStorage(HomeFocus.storageKey) private var homeFocusRaw = HomeFocus.research.rawValue
    @AppStorage("smartRecommendationsEnabled") private var smartRecommendationsEnabled = true

    /// An explicit step rather than a paged `TabView`: the condition step hosts a
    /// searchable `List`, whose own gestures and search presentation fight the
    /// pager's horizontal swipe.
    private enum Step: Equatable { case welcome, persona, about, conditions }

    @State private var step: Step = .welcome
    @State private var selected: Set<String> = []
    @State private var query = ""
    @State private var searchResults: [LookupValue] = []
    @State private var ageYears: Int?
    @State private var sex: String?
    @State private var country: String?
    @State private var studyType: String?
    @State private var wantsHealthyVolunteerStudies = false
    @State private var didLoadProfile = false
    @State private var skippedAbout = false

    private var suggestions: [LookupValue] {
        query.isEmpty ? Array(data.conditions.prefix(30)) : searchResults
    }

    private var isPatient: Bool { homeFocusRaw == HomeFocus.forMe.rawValue }

    var body: some View {
        NavigationStack {
            ZStack {
                switch step {
                case .welcome:
                    welcome.transition(.opacity.combined(with: .move(edge: .leading)))
                case .persona:
                    persona.transition(.opacity.combined(with: .move(edge: .trailing)))
                case .about:
                    about.transition(.opacity.combined(with: .move(edge: .trailing)))
                case .conditions:
                    conditions.transition(.opacity.combined(with: .move(edge: .trailing)))
                }
            }
            .background(Color(.systemGroupedBackground))
            .animation(.smooth(duration: 0.3), value: step)
            .onAppear(perform: loadExistingProfile)
        }
    }

    // MARK: - Pages

    private var welcome: some View {
        VStack(spacing: 24) {
            Spacer(minLength: 0)

            Image(systemName: "cross.case.circle.fill")
                .font(.system(size: 84))
                .foregroundStyle(.blue.gradient)
                .symbolEffect(.bounce, options: .nonRepeating)

            VStack(spacing: 10) {
                Text("Welcome to TrialBeacon")
                    .font(.largeTitle.bold())
                    .multilineTextAlignment(.center)
                    // Duo outer display is narrow; force wrap instead of a single
                    // truncated largeTitle line.
                    .fixedSize(horizontal: false, vertical: true)
                    .minimumScaleFactor(0.8)
                Text("Search \(data.totalTrials.formatted()) clinical trials from ClinicalTrials.gov — entirely on your device, with no account and no network.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)

            VStack(alignment: .leading, spacing: 16) {
                OnboardingPoint(icon: "magnifyingglass",
                                title: "Search instantly",
                                message: "Full-text search across every study, offline.")
                OnboardingPoint(icon: "bookmark.fill",
                                title: "Track what matters",
                                message: "Save trials to your watchlist and add private notes.")
                OnboardingPoint(icon: "lock.fill",
                                title: "Private by design",
                                message: "Nothing you enter ever leaves this device.")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 8)

            Spacer(minLength: 0)

            Button {
                step = .persona
            } label: {
                Text("Get Started").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
        }
        // Slightly tighter than 28 so Duo’s closed portrait width can wrap titles.
        .padding(.horizontal, 20)
        .padding(.vertical, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var persona: some View {
        VStack(spacing: 24) {
            Spacer(minLength: 0)
            VStack(spacing: 10) {
                Text("How will you use TrialBeacon?")
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Text("This chooses your Home page. You can change it in Settings.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 12) {
                personaChoice(.research, icon: "books.vertical", message: "Featured studies, nearby research, and what changed in the snapshot.")
                personaChoice(.forMe, icon: "person.text.rectangle", message: "Active studies that match your age, sex, country, and conditions.")
            }
            Spacer(minLength: 0)
            Button {
                step = isPatient ? .about : .conditions
            } label: {
                Text("Continue").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func personaChoice(_ focus: HomeFocus, icon: String, message: String) -> some View {
        let selected = homeFocusRaw == focus.rawValue
        return Button {
            homeFocusRaw = focus.rawValue
        } label: {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(.blue)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 4) {
                    Text(focus.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? .blue : .secondary)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color(.secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
        }
        .buttonStyle(.plain)
    }

    private var about: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                Text("A few details")
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                Text("Patient uses these to filter Home. They stay on this device. Sex also includes studies listed as all sexes.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 28)
            .padding(.top, 32)
            .padding(.bottom, 8)

            Form {
                Section {
                    AgeNumberField(years: $ageYears)
                    Picker("Sex", selection: $sex) {
                        Text("Not specified").tag(nil as String?)
                        ForEach(data.genders) { Text($0.display).tag($0.value as String?) }
                    }
                    NavigationLink {
                        SingleSelectList(title: "Country", options: data.countries, selection: $country)
                    } label: {
                        LabeledContent("Country", value: country ?? "Not specified")
                    }
                    Picker("Study type", selection: $studyType) {
                        Text("Any").tag(nil as String?)
                        ForEach(data.studyTypes) { Text($0.display).tag($0.value as String?) }
                    }
                    Toggle("Accepts healthy volunteers", isOn: $wantsHealthyVolunteerStudies)
                } footer: {
                    Text("On keeps only studies that accept healthy volunteers. Off leaves that choice open.")
                }
            }
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            .scrollDismissesKeyboard(.immediately)

            GlassEffectContainer(spacing: 10) {
                VStack(spacing: 10) {
                    Button {
                        skippedAbout = false
                        step = .conditions
                    } label: {
                        Text("Continue").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    Button("Skip details") {
                        skippedAbout = true
                        step = .conditions
                    }
                    .font(.subheadline)
                    .buttonStyle(.glass)
                }
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 28)
        }
    }

    private var conditions: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                Text("What are you interested in?")
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                Text(isPatient
                     ? "Patient matches active studies for these conditions. You can change them in Settings."
                     : "These personalize Featured and Discover. You can change them in Settings.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 28)
            .padding(.top, 32)
            .padding(.bottom, 16)

            List {
                if !selected.isEmpty {
                    Section("Selected") {
                        ForEach(Array(selected).sorted(), id: \.self) { value in
                            ConditionRow(title: value, count: nil, isSelected: true) {
                                selected.remove(value)
                            }
                        }
                    }
                }

                Section(query.isEmpty ? "Most studied" : "Results") {
                    if suggestions.isEmpty, !query.isEmpty {
                        Text("No conditions match “\(query)”.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(suggestions.filter { !selected.contains($0.value) }) { item in
                        ConditionRow(title: item.display, count: item.count, isSelected: false) {
                            selected.insert(item.value)
                        }
                    }
                }
            }
            .searchable(text: $query, prompt: "Search conditions")
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            .sensoryFeedback(.selection, trigger: selected)

            GlassEffectContainer(spacing: 10) {
                VStack(spacing: 10) {
                    Button {
                        finish()
                    } label: {
                        Text(selected.isEmpty ? "Continue" : "Continue with \(selected.count)")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)

                    if !selected.isEmpty {
                        Button("Skip for now") { selected = []; finish() }
                            .font(.subheadline)
                            .buttonStyle(.glass)
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 28)
        }
        .task(id: query) {
            guard !query.isEmpty else { searchResults = []; return }
            try? await Task.sleep(for: .milliseconds(200))
            if Task.isCancelled { return }
            searchResults = await data.searchConditions(query, limit: 60)
        }
    }

    // MARK: - Completion

    private func loadExistingProfile() {
        guard !didLoadProfile, let profile = profiles.first else { return }
        didLoadProfile = true
        selected = Set(profile.conditionsOfInterest.map(\.name))
        ageYears = profile.ageYears
        sex = profile.gender
        country = profile.country
        studyType = profile.studyTypeInterest
        wantsHealthyVolunteerStudies = profile.wantsHealthyVolunteerStudies == true
    }

    private func finish() {
        let profile = profiles.first ?? {
            let new = UserProfile()
            modelContext.insert(new)
            return new
        }()

        if isPatient && !skippedAbout {
            profile.ageYears = ageYears
            if let ageYears, (0...130).contains(ageYears) {
                profile.ageRange = UserProfile.ageBand(for: ageYears)
            }
            profile.gender = sex
            profile.country = country
            profile.studyTypeInterest = studyType
            profile.wantsHealthyVolunteerStudies = wantsHealthyVolunteerStudies ? true : nil
            smartRecommendationsEnabled = true
        }

        for condition in profile.conditionsOfInterest where !selected.contains(condition.name) {
            modelContext.delete(condition)
        }
        for value in selected where !profile.conditionsOfInterest.contains(where: { $0.name == value }) {
            modelContext.insert(UserCondition(name: value, userProfile: profile))
        }
        try? modelContext.save()

        withAnimation(.smooth) { hasCompletedOnboarding = true }
    }
}

/// A tappable row that still reads as content. A bare `Button` in a `List`
/// tints its whole label blue, which made every condition look like a link.
private struct ConditionRow: View {
    let title: String
    let count: Int?
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                ConditionDomainIcon(condition: title)
                    .foregroundStyle(.secondary)
                Text(title)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                if let count {
                    Text(count.formatted())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Image(systemName: isSelected ? "checkmark.circle.fill" : "plus.circle")
                    .foregroundStyle(isSelected ? .blue : .secondary)
                    .contentTransition(.symbolEffect(.replace))
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

private struct OnboardingPoint: View {
    let icon: String
    let title: String
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(.blue)
                .symbolRenderingMode(.hierarchical)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    // HStack otherwise gives the label its ideal single-line
                    // width and truncates on Duo’s narrow outer display.
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
