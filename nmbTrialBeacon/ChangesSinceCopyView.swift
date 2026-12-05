//
//  ChangesSinceCopyView.swift
//  nmbTrialBeacon
//
//  Titles posted since this database. Updated means the NCT id is already in
//  the file. New means it is not. Opening a row uses the study page, which
//  downloads that one record when the file does not have it.
//

import SwiftData
import SwiftUI

struct ChangesSinceCopyView: View {
    let route: ChangesRoute

    @Environment(TrialDataService.self) private var data
    @Environment(NetworkMonitor.self) private var network
    @Query(sort: \WatchlistItem.dateAdded, order: .reverse)
    private var watchlist: [WatchlistItem]

    @State private var headers: [ChangeHeader] = []
    @State private var loading = true
    @State private var refreshing = false
    @State private var progress = ""
    @State private var errorMessage: String?
    @State private var truncated = false
    @State private var search = ""
    @State private var kind: ChangeKind = .all
    @State private var statusFilter: String?
    /// One point under the body size used on the study titles.
    @ScaledMetric(relativeTo: .body) private var studyTitleSize: CGFloat = 16

    private enum ChangeKind: String, CaseIterable, Identifiable {
        case all, fresh, updated
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: "All"
            case .fresh: "New"
            case .updated: "Updated"
            }
        }
    }

    private var cacheKey: String {
        (route.activeOnly ? "patient|" : "research|") + route.query.changesIdentity + "|after-snapshot"
    }

    private var statuses: [String] {
        Array(Set(headers.map(\.status))).sorted()
    }

    private var visible: [ChangeHeader] {
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return headers.filter { row in
            switch kind {
            case .all: break
            case .fresh: if row.inCopy { return false }
            case .updated: if !row.inCopy { return false }
            }
            if let statusFilter, row.status != statusFilter { return false }
            guard !needle.isEmpty else { return true }
            if row.nctId.localizedCaseInsensitiveContains(needle) { return true }
            return row.title.localizedCaseInsensitiveContains(needle)
        }
        .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    private var updated: [ChangeHeader] { visible.filter(\.inCopy) }
    private var fresh: [ChangeHeader] { visible.filter { !$0.inCopy } }
    private var watchedIds: Set<String> { Set(watchlist.map(\.nctId)) }

    var body: some View {
        List {
            Section {
                Text(route.activeOnly
                     ? "Active studies that match your profile and were posted after the database installed with this app. New means that database does not have the study. Updated means it does, and ClinicalTrials.gov has posted it again."
                     : "Studies ClinicalTrials.gov has posted since the database installed with this app. New means that database does not have the study. Updated means it does, and the registry has posted it again.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .changesRow()
                Picker("Show", selection: $kind) {
                    ForEach(ChangeKind.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .changesRow()
            }

            if loading, headers.isEmpty {
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(progress.isEmpty ? "Loading titles" : progress)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .changesRow()
                }
            }

            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .changesRow()
                }
            }

            if !updated.isEmpty {
                Section {
                    ForEach(updated) { row in
                        changeRow(row)
                    }
                } header: {
                    changesSectionTitle("Updated · \(updated.count.formatted())")
                } footer: {
                    Text("Already in the local database. Updated online appears on the study page only when ClinicalTrials.gov has posted a later day than the one saved here.")
                }
            }

            if !fresh.isEmpty {
                Section {
                    ForEach(fresh) { row in
                        changeRow(row)
                    }
                } header: {
                    changesSectionTitle("New · \(fresh.count.formatted())")
                } footer: {
                    Text("Not in the local database. Opening one loads it from ClinicalTrials.gov.")
                }
            }

            if !headers.isEmpty, visible.isEmpty {
                Section {
                    Text("Nothing matches this search.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .changesRow()
                }
            }

            if truncated {
                Section {
                    Text("This list stopped after \(headers.count.formatted()) titles. More were posted than this list holds.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .changesRow()
                }
            }

            if refreshing, !headers.isEmpty {
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(progress.isEmpty ? "Refreshing titles" : progress)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .changesRow()
                }
            }
        }
        .listStyle(.insetGrouped)
        .contentMargins(.horizontal, 16, for: .scrollContent)
        .navigationTitle(ChangeSplit.title(since: data.stats?.sourceSnapshotDate))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "Title or NCT number")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Status", selection: $statusFilter) {
                        Text("Any status").tag(String?.none)
                        ForEach(statuses, id: \.self) { status in
                            Text(status).tag(Optional(status))
                        }
                    }
                } label: {
                    Image(systemName: statusFilter == nil
                          ? "line.3.horizontal.decrease.circle"
                          : "line.3.horizontal.decrease.circle.fill")
                }
                .accessibilityLabel(statusFilter ?? "Any status")
            }
        }
        .onChange(of: kind) { _, _ in
            AppHaptics.selection()
        }
        .task { await load() }
    }

    /// One point under the standard list header, same weight as Search.
    private func changesSectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(nil)
    }

    private func changeRow(_ row: ChangeHeader) -> some View {
        NavigationLink(value: row.nctId) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(row.title)
                        .font(.system(size: studyTitleSize))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if watchedIds.contains(row.nctId) {
                        Image(systemName: "bookmark.fill")
                            .font(.caption)
                            .foregroundStyle(.blue)
                            .accessibilityLabel("On watchlist")
                    }
                }
                HStack(spacing: 8) {
                    Text(row.inCopy ? "Updated" : "New")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background((row.inCopy ? Color.orange : Color.blue).opacity(0.15), in: Capsule())
                        .foregroundStyle(row.inCopy ? Color.orange : Color.blue)
                    Text(row.nctId)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                    StatusBadge(status: row.status)
                }
            }
            .padding(.vertical, 2)
        }
        .changesRow()
    }

    private func load() async {
        let snapshot = data.stats?.sourceSnapshotDate?.timeIntervalSince1970 ?? 0
        guard snapshot > 0, let day = data.stats?.sourceSnapshotDate.map(RegistrySearchProbe.dayAfterSnapshot) else {
            loading = false
            errorMessage = "This copy has no snapshot date, so changes cannot be listed."
            return
        }
        if let cached = ChangesCache.list(key: cacheKey, snapshot: snapshot) {
            headers = cached.headers
            truncated = !cached.complete
            loading = false
            let unfinished = !cached.complete && cached.headers.count < 40_000
            let current = cached.total == route.reportedTotal && !unfinished
            if current || network.isOnline == false { return }
            refreshing = true
        } else if network.isOnline == false {
            loading = false
            errorMessage = "These titles aren't on this device yet. Open this list when you have a connection."
            return
        }

        do {
            let pull = try await ChangesClient.headers(
                query: route.query,
                since: day,
                activeOnly: route.activeOnly
            ) { loaded, total in
                progress = "\(loaded.formatted()) of \(total.formatted())"
            }
            var rows = pull.rows
            let known = await data.containedNCTIds(rows.map(\.nctId))
            for index in rows.indices {
                rows[index].inCopy = known.contains(rows[index].nctId)
            }
            headers = rows
            truncated = !pull.complete
            errorMessage = nil
            let total = rows.count
            let split = ChangeSplit(
                newCount: rows.filter { !$0.inCopy }.count,
                updatedCount: rows.filter(\.inCopy).count,
                complete: pull.complete
            )
            ChangesCache.saveList(
                ChangesCache.ListBody(total: total, complete: pull.complete, headers: rows),
                split: split,
                key: cacheKey,
                snapshot: snapshot
            )
        } catch is CancellationError {
            return
        } catch {
            if headers.isEmpty {
                errorMessage = error.localizedDescription
            }
        }
        loading = false
        refreshing = false
    }
}

private extension View {
    /// Same side inset as the home page's `.padding()`.
    func changesRow() -> some View {
        listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
    }
}
