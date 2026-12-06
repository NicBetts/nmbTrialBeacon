# TrialBeacon — Database Placement

The app reads the clinical-trials dataset **directly** from a bundled,
read-only SQLite file. Nothing is imported into SwiftData at runtime.

## Where to put the database

```
nmbTrialBeacon/nmbTrialBeacon/trialbeacon.sqlite
```

### Important details

- **Exact file name:** `trialbeacon.sqlite`
- Prefer **schema version 18** (`IOS_CHANGES_schema_v18.md`): study arms,
  site-backed hospitals, and held-back outcome paragraphs, on top of v17.
- **Supported range only:** schema **v17 and v18**.
  - Client: `TrialStore.minimumSchemaVersion = 17`,
    `supportedSchemaVersion = 18`.
  - Older than 17 or newer than 18 is **refused** at open.
- Per-version deltas: `IOS_CHANGES_schema_v17.md` and `IOS_CHANGES_schema_v18.md`.
- Condition counts / filter-menu entries can shift across label-merge eras —
  do not assert exact counts from an older snapshot against a newer file.

## Analytics scopes

| Toggle combo | `scope` |
|---|---|
| (none) | `all` |
| Active only | `active` |
| Exclude Healthy | `all_excl_healthy` |
| Both | `active_excl_healthy` |

`agg_condition_by_year` queries **must** include `AND scope = ?` on v6+ files.
