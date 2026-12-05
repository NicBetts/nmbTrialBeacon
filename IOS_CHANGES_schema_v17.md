# iOS changes — schema v17 (held-back eligibility criteria)

**Schema version:** `17` (`PRAGMA user_version = 17` == `db_metadata.schema_version`)  
**Generator:** `ArtifactBuilder.schemaVersion = 17`  
**Builds on:** schema 16 (`IOS_CHANGES_schema_v16.md`)  
**Full contract:** `TRIALBEACON_DATABASE.md` §3.1, §3.4, §3.12

The compressor did not change. Search did not change. Age, sex, healthy volunteers, sampling method, and `study_population_z` stay in the file.

| From | Action |
|------|--------|
| v16 | **Create Database** so every omitted criteria string is flagged, including ones a schema 16 file had already dropped. Repair of a v16 file flags only criteria that are still stored. |
| ≤ v15 | **Create Database** |

---

## A. Eligibility criteria — what to show

One new column on `trial`:

```sql
eligibility_external INTEGER NOT NULL  -- 0 or 1
```

The criteria are `eligibility.inclusion_z`, `eligibility.exclusion_z`, and `eligibility.raw_text_z`.

| Those three blobs | `eligibility_external` | What it means |
|---|---|---|
| one or more blobs | 0 | The criteria are in the file. Show them, as today. |
| all NULL, or no `eligibility` row | 0 | The registry has no criteria text. Do not offer a download. Study population may still be present. |
| all NULL, or no `eligibility` row | 1 | The registry has criteria and this file left them out. Offer a fetch. |
| any blob | 1 | Does not occur. Show the blobs. |

The rule is the same one schema 16 uses for the detailed description. Inactive means `is_active = 0`. A study that is still running keeps its criteria. The cutoff is midnight UTC five calendar years before the UTC calendar date of `source_snapshot_date`. A start on that day is kept. Year-only and month-only starts use the end of that period.

Create also sets the flag when an older rule already dropped the text (inactive and started before the full-text year, default 2015, or no start year) and the registry record has criteria. Repair of a schema 16 file cannot see criteria that were already gone. Ship a Create.

You do not recompute the five years. The flag is the whole signal.

### How to fetch it

Read these once from `db_metadata` where `id = 1`:

```text
eligibility_url_template
https://clinicaltrials.gov/api/v2/studies/{nct_id}?fields=protocolSection.eligibilityModule

eligibility_json_path
protocolSection.eligibilityModule.eligibilityCriteria
```

Substitute `{nct_id}` with `trial.nct_id`. The body is the study object, not wrapped in `studies`. Walk the path by splitting on `.`. The value is the full criteria string, with inclusion and exclusion in one block. Split it with the same splitter you already use for a live study record.

Do not fetch until the user asks. The bundled sqlite stays read-only. Keep the text in the app's own store, keyed by `nct_id`, and drop it when `source_snapshot_date` changes.

Suggested line, only when the flag is 1:

> The eligibility criteria aren't in this copy. Load them from ClinicalTrials.gov.

If the request fails or the field is missing, say so and leave the saved trial as it is. Age, sex, and study population above that section are still in the file.

---

## B. What did not change

- The detailed-description flag, its URL template, and its JSON path.
- Search. The index is still the NCT id, both titles, conditions, interventions, and the brief summary. Criteria text was never in it.
- `study_population_z`, `sampling_method`, `min_age_*`, `max_age_*`, `gender_eligibility`, `healthy_volunteers`, `std_ages`.
- Blob framing and every dictionary from schema 16.
