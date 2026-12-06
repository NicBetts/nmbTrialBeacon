# iOS changes — schema v18

**Schema version:** `18` (`PRAGMA user_version = 18` == `db_metadata.schema_version`)
**Generator:** `ArtifactBuilder.schemaVersion = 18`
**Builds on:** schema 17 (`IOS_CHANGES_schema_v17.md`)
**Ship from:** **Create Database.** Repair of a schema 17 file does not pack arms, does not move hospitals, and does not stamp version 18. The registry copy already on this Mac is enough. Download All only if that copy is stale.

Accept 18. A version 17 reader must refuse the file: hospital names are no longer in the trial blob.

---

## 1. Hospitals — one copy of the name

The trial screen used to read facility name, city, state, country, postal code, coordinates, status, and contacts from `detail_z` key `l`.

Schema 18 keeps the name and the place on `site` only. The visit's own status is `trial_site.status`. Phone and email, when the registry has them, are `trial_site_contact`.

```sql
SELECT s.site_id, s.display_name, s.city, s.state, s.country,
       s.postal_code, s.latitude, s.longitude, ts.status
  FROM trial_site ts
  JOIN site s ON s.site_id = ts.site_id
 WHERE ts.trial_id = ?;

SELECT name, role, phone, phone_ext, email
  FROM trial_site_contact
 WHERE trial_id = ? AND site_id = ?
 ORDER BY ordinal;
```

`idx_trial_site_site` is `(site_id, trial_id)`. The trial-page query is `trial_id` first, which is the primary key of `trial_site`, so it is one indexed lookup for that trial. List rows do not run it. Discover is unchanged and still reads `site`.

`detail_z` key `l` remains only for a visit that never became a site (no real facility name). Decode those rows with the schema 15 layout and show them after the joined hospitals. A normal hospital is not in `l`.

`trial.location_count` is still the number of visits, including ones that moved onto `site`.

## 2. Arms

ClinicalTrials.gov has a treatment group (an arm) as well as an intervention. The arm paragraph is where the regimen is usually written. It was not stored before schema 18.

`detail_z` key `a`. Each row is positional:

| Index | Field |
|---|---|
| 0 | label (registry label, or the arm type, or `Arm` when the registry sent only a description) |
| 1 | type (`EXPERIMENTAL`, `PLACEBO_COMPARATOR`, …) or null |
| 2 | description or null |
| 3 | array of intervention name strings |

Show each arm on the trial screen next to the interventions. The words are the registry's.

Search already finds them. The arm label and description are copied into the existing `trial_fts` interventions field. `trial_fts MATCH ?` does not need a new column.

## 2a. Acronym

```sql
trial.acronym TEXT   -- null when the registry has none
```

Show it with the title. There is no index on this column. A search finds it because the acronym is copied into the existing `trial_fts` official-title field. Do not add an index, and do not add an FTS column. `official_title_z` is still only the official title.

An acronym longer than 32 characters is not stored. The registry's acronyms are shorter than 16.

## 2b. Intervention other names

`detail_z` key `i`. Each row is `type`, `type_display`, `name`, `description`, and, only when this intervention has one, an array of other names.

Show those names under the intervention. They are the sponsor's brands and codes (Keytruda, MK-3475). A name is left out when it is already the intervention name, or when it is longer than 60 characters. The long ones are chemical formulas and sentences.

Search finds the kept names through the existing interventions field. There is no other-name table and no other-name index.

## 3. Outcome paragraphs — same five-year rule

One new column on `trial`:

```sql
outcome_description_external INTEGER NOT NULL  -- 0 or 1
```

The Study Outcomes card reads `detail_z` key `o`: type, measure, time frame, description.

| Description in `o` | Flag | What to show |
|---|---|---|
| present | 0 | Show the paragraph, as today. |
| null | 0 | The registry has no paragraph. Show the measure and the time frame. Do not offer a download. |
| null | 1 | The registry has a paragraph and this file left it out. Show the measure and the time frame immediately. Load the paragraph when the trial is opened. |
| present | 1 | Does not occur. Show the paragraph. |

The rule matches the detailed description and the eligibility criteria. Inactive and certainly older than five years, and any outcome paragraph an older full-text rule already drops. Active studies keep the paragraph. Search does not read outcomes.

### How to fetch it

```text
db_metadata.outcome_description_url_template
https://clinicaltrials.gov/api/v2/studies/{nct_id}?fields=protocolSection.outcomesModule

db_metadata.outcome_description_json_path
protocolSection.outcomesModule
```

Substitute `{nct_id}`. The body is the study object, not wrapped in `studies`. Read `protocolSection.outcomesModule`.

That object has `primaryOutcomes`, `secondaryOutcomes`, and `otherOutcomes`. Each item has `measure`, `timeFrame`, and `description`. Copy `description` onto the packed outcome of the same type in the same order (`PRIMARY`, then `SECONDARY`, then `OTHER`). Keep the measure and time frame that are already in the file. Cache the paragraphs in the app's own store, keyed by `nct_id`, and drop them when `source_snapshot_date` changes. Do not write the bundled database.

## 4. Site page lists — compute on open

`site_condition` and `site_lead_organisation` are not in the file. The lists are the same. Run them when that one hospital is opened.

Top conditions (the old table kept rank ≤ 10):

```sql
SELECT condition, trial_count
FROM (
    SELECT c.name AS condition,
           COUNT(DISTINCT ts.trial_id) AS trial_count,
           ROW_NUMBER() OVER (
               PARTITION BY ts.site_id
               ORDER BY COUNT(DISTINCT ts.trial_id) DESC, c.name COLLATE NOCASE
           ) AS rank
      FROM trial_site ts
      JOIN condition c ON c.trial_id = ts.trial_id
     WHERE ts.site_id = ?
     GROUP BY c.name
)
WHERE rank <= 10;
```

Top lead sponsors (the old table kept rank ≤ 12):

```sql
SELECT o.organisation_id, o.canonical_name, COALESCE(o.organisation_class, ''),
       COUNT(DISTINCT ts.trial_id) AS trial_count
  FROM trial_site ts
  JOIN trial_organisation tor
    ON tor.trial_id = ts.trial_id AND tor.role = 'lead_sponsor'
  JOIN organisation o ON o.organisation_id = tor.organisation_id
 WHERE ts.site_id = ? AND o.canonical_name != ''
 GROUP BY o.organisation_id
 ORDER BY COUNT(DISTINCT ts.trial_id) DESC, o.canonical_name COLLATE NOCASE
 LIMIT 12;
```

`idx_trial_site_site (site_id, trial_id)` and `idx_condition_trial (trial_id)` cover the condition query. A hospital with thousands of trials does this once, at open, not while the list scrolls.

## 5. Publication indexes the phone does not use

These indexes are not in the shipped file. The columns are still there, and the trial-to-paper link is unchanged:

- `idx_publication_pmid`
- `idx_publication_doi`
- `idx_publication_openalex`
- `idx_publication_citation_fingerprint`

Keep reading `pmid`, `doi`, `openalex_id`, `title_z`, `journal_name_z`, `landing_page_url_z`, and `open_access_url_z` from the trial's papers. Do not look a paper up with `WHERE doi = ?` or `WHERE openalex_id = ?`. The year and open-access indexes are still there.

## What did not change

Brief summary, summary snippet, detailed description, eligibility, central contacts, Discover's site rows, site search, and the map. The long description and the eligibility criteria keep the schema 16 and 17 fetch templates. Enrollment is still the registry's number, without a separate actual-or-estimated flag.
