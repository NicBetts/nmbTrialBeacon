# iOS changes — schema v16 (held-back descriptions, compressed publication text)

**Schema version:** `16` (`PRAGMA user_version = 16` == `db_metadata.schema_version`)  
**Generator:** `ArtifactBuilder.schemaVersion = 16`  
**Builds on:** schema 15  
**Full contract:** `TRIALBEACON_DATABASE.md` §3.1, §3.8.1, §3.12, §4

The compressor did not change. Blobs are still a 4-byte little-endian length plus raw DEFLATE, decoded with the column's dictionary from `db_dictionary`. Same `decompressText` you already have. No Zstandard.

| From | Action |
|------|--------|
| v15 | **Create Database** so every omitted description is flagged, including ones a schema 15 file had already dropped. Repair of a v15 file flags only descriptions that are still stored, and it does compress publication text. |
| ≤ v14 | **Create Database** |

---

## A. Detailed description — what to show

One new column on `trial`:

```sql
detailed_description_external INTEGER NOT NULL  -- 0 or 1
```

| `detailed_description_z` | `detailed_description_external` | What it means |
|---|---|---|
| blob | 0 | The full description is in the file. Show it, as today. |
| NULL | 0 | The registry has no detailed description. Hide the section. Do not offer a download. |
| NULL | 1 | The registry has a detailed description and this file left it out. Offer the user a fetch. |
| blob | 1 | Does not occur. Treat it as a broken row and show the blob. |

Brief summary, summary snippet, eligibility, results, sites, contacts and search are unchanged. The long description was never in the search index.

### Which studies are left out

Inactive means `is_active = 0` (not recruiting, not yet recruiting, not enrolling by invitation, not active but not recruiting). A study that is still running keeps its description, however long ago it started.

The generator compares the start to five calendar years before the UTC calendar date of `db_metadata.source_snapshot_date`. The cutoff is midnight at the start of that day, so a snapshot later the same day does not drop a study that started on the cutoff date. A start on that day is kept. Year-only and month-only starts use the **end** of that period, so a coarse date is kept when it might still be inside the five years.

Worked example, snapshot 30 Nov 2026, cutoff 30 Nov 2021:

| Start as published | In the file? |
|---|---|
| 29 Nov 2021 | no, flag 1 if a description exists |
| 30 Nov 2021 | yes |
| October 2021 | no, flag 1 if a description exists |
| November 2021 | yes |
| 2020 | no, flag 1 if a description exists |
| 2021 | yes |

Create also sets the flag when an older rule already dropped the text (inactive and started before 2015, or no start year) **and** the registry record actually has a description. Repair of a schema 15 file cannot see those: the text is already gone, so the flag stays 0 and the section stays hidden, which is what the app does today. Ship a Create.

You do not recompute the five years. The flag is the whole signal.

### How to fetch it

There is no per-trial URL and no stored prefix. Read these two strings once from `db_metadata` (id = 1):

```text
detailed_description_url_template
detailed_description_json_path
```

On a schema 16 file they are exactly:

```text
https://clinicaltrials.gov/api/v2/studies/{nct_id}?fields=protocolSection.descriptionModule
protocolSection.descriptionModule.detailedDescription
```

Replace `{nct_id}` with `trial.nct_id` (it is `NCT` plus digits; no escaping). GET that URL. The body is the study object, not wrapped in `studies`. Walk the JSON path by splitting on `.`. The value is a string.

```swift
func detailedDescriptionURL(nctId: String, template: String) -> URL? {
    let concrete = template.replacingOccurrences(of: "{nct_id}", with: nctId)
    return URL(string: concrete)
}

func string(at path: String, in json: Any) -> String? {
    var node: Any = json
    for key in path.split(separator: ".").map(String.init) {
        guard let object = node as? [String: Any], let next = object[key] else { return nil }
        node = next
    }
    guard let text = node as? String else { return nil }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
}
```

Confirmed live: that URL for `NCT00000102` returns `protocolSection.descriptionModule.detailedDescription`.

Do not fetch until the user asks. The bundled sqlite stays read-only. If you keep the text, put it in the app's own store keyed by `nct_id`, and drop those rows when `source_snapshot_date` changes. The study page you already link, `https://clinicaltrials.gov/study/{nctId}`, is the human page. The template above is the call that returns the description text.

Suggested line, only when the flag is 1:

> The full description isn't in this copy. Load it from ClinicalTrials.gov.

If the request fails or the field is missing, say so and leave the saved trial as it is. The summary above that section is still in the file.

---

## B. Publication text is compressed

Four columns were renamed. A schema 15 reader that selects `title` will fail, which is what we want: the bytes are no longer text.

| Schema 15 (plain text) | Schema 16 (blob) | `db_dictionary.column_name` |
|---|---|---|
| `title` | `title_z` | `title_z` |
| `journal_name` | `journal_name_z` | `journal_name_z` |
| `landing_page_url` | `landing_page_url_z` | `landing_page_url_z` |
| `open_access_url` | `open_access_url_z` | `open_access_url_z` |

`pmid`, `doi`, `openalex_id`, `citation_fingerprint`, dates, counts and status columns are still plain. `trial_publication.source_citation` is still plain. There is still no abstract.

Decode with the same function as `official_title_z`. NULL means that field was empty. A paper list is one trial's rows, so decompressing a handful of titles when the trial opens is the same cost as the summary snippet on a list row.

```swift
let title = decompressText(blob(stmt, titleCol), dictionary: dictionaries["title_z"])
let journal = decompressText(blob(stmt, journalCol), dictionary: dictionaries["journal_name_z"])
let landing = decompressText(blob(stmt, landingCol), dictionary: dictionaries["landing_page_url_z"])
let openAccess = decompressText(blob(stmt, oaCol), dictionary: dictionaries["open_access_url_z"])
```

Do not call `sqlite3_column_text` on these four. Set the dictionary immediately after `inflateInit2` with window bits `-15`, before the first `inflate`. A missing dictionary comes back as text that looks almost right.

`db_metadata.publication_text_sealed = 1` on a finished file. You can ignore that column; it is for the generator.

---

## C. Version gate

```text
PRAGMA user_version >= 16
```

Accept 16. A schema 15 file has no `detailed_description_external`, no fetch columns, and plain `publication.title`. Keep opening 13…15 only if you still branch: those files have no flag (treat every NULL description as "not in the registry") and text publication columns.

Columns to read once at open, from `db_metadata`:

- `detailed_description_url_template`
- `detailed_description_json_path`
- `source_snapshot_date` (you already read this)

New dictionaries, same table:

- `title_z`
- `journal_name_z`
- `landing_page_url_z`
- `open_access_url_z`

---

## D. What did not change

- Blob framing, zlib, and the dictionaries for trial text, eligibility and `detail_z`.
- `detail_z` contacts from schema 15.
- Eligibility text. The five-year rule does not remove inclusion or exclusion.
- Brief summary and the list snippet.
- Search, filters, sites, organisations, FDA.
- `pmid`, `doi`, `openalex_id`.
