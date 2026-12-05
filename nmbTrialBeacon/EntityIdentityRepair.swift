//
//  EntityIdentityRepair.swift
//  nmbTrialBeacon
//
//  Organisation and site row ids are rebuilt with the database. Favourites,
//  recently viewed rows, and saved searches that stored those ids are rewritten
//  onto the natural key (name + class, or facility + city + country) before
//  the UI reads them.
//

import Foundation
import SwiftData

enum EntityIdentityRepair {
    @MainActor
    static func run(container: ModelContainer, store: TrialStore) async {
        let context = ModelContext(container)
        let orgHints = await repairOrganisations(context: context, store: store)
        let siteHints = await repairSites(context: context, store: store)
        let searches = await repairSearches(
            context: context,
            store: store,
            organisationHints: orgHints,
            siteHints: siteHints
        )
        if let saved = SavedFilters.load() {
            let repaired = await store.repairedSearchFilter(
                saved,
                title: "",
                organisationHints: orgHints,
                siteHints: siteHints
            )
            if repaired != saved { SavedFilters.save(repaired) }
        }
        try? context.save()
        if orgHints.count + siteHints.count + searches > 0 {
            print("ℹ️ [Identity] reattached \(orgHints.count) organisation favourite(s), \(siteHints.count) site favourite(s); updated \(searches) saved search(es)")
        }
    }

    @MainActor
    private static func repairOrganisations(
        context: ModelContext,
        store: TrialStore
    ) async -> [Int64: OrganisationStableIdentity] {
        var hints: [Int64: OrganisationStableIdentity] = [:]
        let favourites = (try? context.fetch(FetchDescriptor<FavouriteOrganisation>())) ?? []
        for row in favourites {
            guard let repaired = await store.repairedOrganisationKey(
                legacyKey: row.identityKey,
                displayName: row.displayName
            ) else { continue }
            if let id = repaired.formerId, let ident = repaired.identity {
                hints[id] = ident
            }
            claim(repaired.key, displayName: repaired.identity?.displayName, on: row, context: context)
        }
        let recent = (try? context.fetch(FetchDescriptor<RecentlyViewedOrganisation>())) ?? []
        for row in recent {
            guard let repaired = await store.repairedOrganisationKey(
                legacyKey: row.identityKey,
                displayName: row.displayName
            ) else { continue }
            claim(repaired.key, displayName: repaired.identity?.displayName, on: row, context: context)
        }
        return hints
    }

    @MainActor
    private static func repairSites(
        context: ModelContext,
        store: TrialStore
    ) async -> [Int64: SiteStableIdentity] {
        var hints: [Int64: SiteStableIdentity] = [:]
        let favourites = (try? context.fetch(FetchDescriptor<FavouriteSite>())) ?? []
        for row in favourites {
            guard let repaired = await store.repairedSiteKey(
                legacyKey: row.identityKey,
                displayName: row.displayName
            ) else { continue }
            if let id = repaired.formerId, let ident = repaired.identity {
                hints[id] = ident
            }
            claim(repaired.key, displayName: repaired.identity?.displayName, on: row, context: context)
        }
        let recent = (try? context.fetch(FetchDescriptor<RecentlyViewedSite>())) ?? []
        for row in recent {
            guard let repaired = await store.repairedSiteKey(
                legacyKey: row.identityKey,
                displayName: row.displayName
            ) else { continue }
            claim(repaired.key, displayName: repaired.identity?.displayName, on: row, context: context)
        }
        return hints
    }

    @MainActor
    private static func repairSearches(
        context: ModelContext,
        store: TrialStore,
        organisationHints: [Int64: OrganisationStableIdentity],
        siteHints: [Int64: SiteStableIdentity]
    ) async -> Int {
        let rows = (try? context.fetch(FetchDescriptor<SavedSearch>())) ?? []
        var updated = 0
        for row in rows {
            guard let filter = TrialFilter.decoded(from: row.filterData) else { continue }
            let repaired = await store.repairedSearchFilter(
                filter,
                title: row.name,
                organisationHints: organisationHints,
                siteHints: siteHints
            )
            guard repaired != filter, let data = try? JSONEncoder().encode(repaired) else { continue }
            row.filterData = data
            updated += 1
        }
        return updated
    }

    /// SwiftData unique `identityKey`. A second row that repairs to the same
    /// organisation is dropped; the earlier one keeps the star.
    @MainActor
    private static func claim(
        _ key: String,
        displayName: String?,
        on row: FavouriteOrganisation,
        context: ModelContext
    ) {
        if favouriteOrganisationExists(key, except: row, context: context) {
            context.delete(row)
            return
        }
        row.identityKey = key
        if let displayName, !displayName.isEmpty { row.displayName = displayName }
    }

    @MainActor
    private static func claim(
        _ key: String,
        displayName: String?,
        on row: RecentlyViewedOrganisation,
        context: ModelContext
    ) {
        if recentOrganisationExists(key, except: row, context: context) {
            context.delete(row)
            return
        }
        row.identityKey = key
        if let displayName, !displayName.isEmpty { row.displayName = displayName }
    }

    @MainActor
    private static func claim(
        _ key: String,
        displayName: String?,
        on row: FavouriteSite,
        context: ModelContext
    ) {
        if favouriteSiteExists(key, except: row, context: context) {
            context.delete(row)
            return
        }
        row.identityKey = key
        if let displayName, !displayName.isEmpty { row.displayName = displayName }
    }

    @MainActor
    private static func claim(
        _ key: String,
        displayName: String?,
        on row: RecentlyViewedSite,
        context: ModelContext
    ) {
        if recentSiteExists(key, except: row, context: context) {
            context.delete(row)
            return
        }
        row.identityKey = key
        if let displayName, !displayName.isEmpty { row.displayName = displayName }
    }

    @MainActor
    private static func favouriteOrganisationExists(
        _ key: String,
        except row: FavouriteOrganisation,
        context: ModelContext
    ) -> Bool {
        let matches = (try? context.fetch(
            FetchDescriptor<FavouriteOrganisation>(predicate: #Predicate { $0.identityKey == key })
        )) ?? []
        return matches.contains { $0.persistentModelID != row.persistentModelID }
    }

    @MainActor
    private static func recentOrganisationExists(
        _ key: String,
        except row: RecentlyViewedOrganisation,
        context: ModelContext
    ) -> Bool {
        let matches = (try? context.fetch(
            FetchDescriptor<RecentlyViewedOrganisation>(predicate: #Predicate { $0.identityKey == key })
        )) ?? []
        return matches.contains { $0.persistentModelID != row.persistentModelID }
    }

    @MainActor
    private static func favouriteSiteExists(
        _ key: String,
        except row: FavouriteSite,
        context: ModelContext
    ) -> Bool {
        let matches = (try? context.fetch(
            FetchDescriptor<FavouriteSite>(predicate: #Predicate { $0.identityKey == key })
        )) ?? []
        return matches.contains { $0.persistentModelID != row.persistentModelID }
    }

    @MainActor
    private static func recentSiteExists(
        _ key: String,
        except row: RecentlyViewedSite,
        context: ModelContext
    ) -> Bool {
        let matches = (try? context.fetch(
            FetchDescriptor<RecentlyViewedSite>(predicate: #Predicate { $0.identityKey == key })
        )) ?? []
        return matches.contains { $0.persistentModelID != row.persistentModelID }
    }
}
