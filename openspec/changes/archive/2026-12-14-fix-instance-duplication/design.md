# Design

## Context

See proposal.md - Why. Grounded facts from the current code:

- Occurrence identity is `(eventId, instanceId)`; `instanceId` is `eventId@beginMillis` on Android and the plugin documents it as unstable across time changes.
- `sync_mappings` declares `UNIQUE(profile_id, source_calendar_id, source_event_id, source_instance_id)`; SQLite treats NULLs as distinct, so non-recurring rows never conflict (verified in an in-memory SQLite: three `INSERT OR REPLACE` for the same non-recurring key leave three rows).
- `insertMapping` uses `ConflictAlgorithm.replace`; the update and repair paths never delete the previous mapping row.
- `_classifySingle` resolves mappings with `firstWhere` over `listMappingsForCalendar`, which has no `ORDER BY` (rowid order - oldest first).
- The target sweep already lists the target calendar but only collects garbage.

## Goals / Non-Goals

**Goals:**

- Duplicated targets stop growing after any alteration, regardless of how the provider mutates instance IDs.
- A non-recurring event converges after an alteration: one mapping row, one target, no repeated sync.
- Existing duplicates become collectable by the liveness-aware sweep.

**Non-Goals:**

- Re-pointing orphan mappings to new instances by start time (reduces churn but does not heal existing duplicates).
- Propagating listing errors (a failed listing returns `[]`; tracked separately).
- Providers that misreport exception status.
- Post-delete verification.

## Decisions

### D1. Adoption criteria: same slot, same title fingerprint, unclaimed, unmapped

A create-path occurrence adopts a listed target event when all hold:

1. its description contains the sync marker;
2. `startDate` and `endDate` equal the source occurrence's exactly (millisecond comparison, same rule as change detection);
3. the description contains the source title fingerprint (plain title, or its SHA256 when `omitSourceTitle` is on - same computation as `titleChanged`);
4. no mapping row of any profile references it (`listMappingsForTarget`);
5. it was not adopted earlier in the same cycle (a per-cycle claimed set).

Criterion 4 is what keeps the mapping table authoritative: a target referenced by any mapping is resolved by that mapping (or the sweep), never stolen. Criterion 5 makes identical twins deterministic: each target is adopted at most once.

### D2. One target listing per cycle, shared by adoption and sweep

The listing (lookback 30 days through the sync window) is a superset of the adoption range (the source occurrence's slot is always within now..window), so `_classify` fetches it once after the source listing and passes it to both consumers. This avoids a second provider query and keeps adoption and sweep consistent within a cycle. A failed listing yields `[]` (current `CalendarService` behavior) and both simply do nothing - safe.

### D3. Adoption is a plan entry, executed without the create API

`ToCreateEntry` gains `adoptedTargetId`. The execute loop, when it is set, inserts the mapping and the created-events row for that target and skips `createEvent`. This keeps adoption visible in the dry-run plan ("Adopt existing target" instead of "Would Sync") and reuses the single execute pipeline.

Alternative considered: adopt directly during `_execute` by re-listing the target - rejected: two listings, a different plan than what the user previewed, and no dry-run visibility.

### D4. Mapping identity: partial unique index, dedupe keeps the newest

Schema (DB v12):

```sql
CREATE UNIQUE INDEX sync_mappings_nonrecurring
  ON sync_mappings(profile_id, source_calendar_id, source_event_id)
  WHERE source_instance_id IS NULL;
```

Migration order matters: collapse duplicates first, then create the index (creation fails while duplicates exist):

```sql
DELETE FROM sync_mappings
WHERE source_instance_id IS NULL
  AND id NOT IN (
    SELECT MAX(id) FROM sync_mappings
    WHERE source_instance_id IS NULL
    GROUP BY profile_id, source_calendar_id, source_event_id
  );
```

Keep the newest row because the newest mapping points at the most recently created target - the one the engine currently believes in. The older targets lose their mappings and the liveness-aware sweep collects them.

Alternative considered: a unique index on `COALESCE(source_instance_id, '')` - works, but mixes an expression index with the plain UNIQUE and obscures which rule governs which rows. The partial index states the non-recurring rule directly.

### D5. Explicit old-row deletion instead of relying on REPLACE

Even with the index, REPLACE depends on a conflict existing. The update path deletes the old mapping row (known by `id`) right before inserting the new one; the repair path carries `staleMappingId` on the create entry and deletes it after the replacement is created. This is correct on databases that have not yet run the v12 migration, and it makes the intent explicit.

### D6. Newest-first mapping lookup

`listMappingsForCalendar` orders by `id DESC`, so `firstWhere` resolves the newest row even on pre-migration data with duplicates. `isEventSynced` stays `LIMIT 1` - existence only.

## Risks / Trade-offs

- [Adoption cross-wires identical twins] Both twins have the same visible content, so the mapping swap is invisible to the user and stabilizes next cycle. Mitigation: claimed set + exact title/time match.
- [A failed target listing silently disables adoption] Safe direction (no adoption, no deletion). Documented.
- [Dedupe deletes rows whose targets the sweep may not reach] Sweep range is 30 days back through the window; older targets stay. Documented limitation.
- [Index creation fails on a partially-migrated DB] Mitigation: dedupe runs in the same `onUpgrade` step immediately before the index.
- [Repair deletes the only mapping row and then the insert fails] The target was created first; the orphaned target is sweepable and the cycle retries. Mitigation: delete the row only after a successful create.

## Migration Plan

- DB v11 -> v12: dedupe (keep newest), then create the partial unique index. No backfill.
- Rollback: older versions ignore the extra index; duplicate rows cannot reappear because the engine now deletes the old row explicitly.

## Open Questions

- Whether to re-point orphan occurrence mappings to a new instance with the same start time (would cut churn further) - deferrable, the adoption already bounds growth.
