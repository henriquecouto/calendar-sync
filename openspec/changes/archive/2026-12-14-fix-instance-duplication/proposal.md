# Proposal

## Why

Two related identity bugs make sync results accumulate instead of converge.

First, after any recurrence instance is altered, target events accumulate as duplicates (intermittent, several instances at once). The engine's only identity for an occurrence is the plugin-derived `instanceId` (`eventId@beginMillis`), which the plugin documents as unstable: an edit can change the event ID, the start time, or both - for one instance (an exception) or for every instance (series DTSTART re-anchoring, DST recomputation). Each new identity is classified as unsynced and creates another target, and nothing in the engine ever reconciles a target by its slot.

Second, a non-recurring event syncs forever after being altered: `UNIQUE(..., source_instance_id)` does not constrain rows where the instance is NULL (SQLite treats each NULL as distinct), so every mapping insert for a non-recurring event adds a row instead of replacing it. The lookup picks the oldest row, which points at an already-deleted target, and the repair path recreates a target every cycle - silently, one new event per cycle.

## What Changes

- **Adopt existing targets**: before creating a target event for an unmapped source occurrence, the engine SHALL adopt an existing target that represents the same slot (sync marker, same start and end, source title fingerprint in the description, referenced by no mapping, not adopted earlier in the cycle) by recording the mapping instead of creating a duplicate.
- **Single target listing**: the target calendar listing SHALL be fetched once per cycle and shared between adoption and the sweep.
- **Non-recurring mapping identity**: a partial unique index SHALL enforce one mapping row per (profile, source calendar, source event) when the instance is NULL; migration SHALL collapse existing duplicates keeping the newest row; updates and repairs SHALL delete the previous row instead of leaving it behind; mapping lookups SHALL resolve the newest row.
- The dry-run plan SHALL show adoption distinctly from creation.

## Capabilities

### New Capabilities

(none)

### Modified Capabilities

- `event-sync`: two additions - an unmapped occurrence with a matching existing target is adopted instead of duplicated, and non-recurring mappings converge to a single row so the post-alteration sync loop terminates.

## Impact

- `lib/sync/sync_engine.dart` — `_classify` (single target listing), `_classifySingle` (adoption match, newest-row lookup), `ToCreateEntry` (adopted target / stale mapping ID), `_execute` (mapping-only path, explicit old-row delete), `_classifyTargetSweep` (reuse the listing).
- `lib/sync/mapping_database.dart` + `lib/sync/database_provider.dart` — partial unique index and dedupe migration (DB v11 -> v12), newest-first mapping query.
- `lib/sync/dry_run_screen.dart` — distinct label for adopted entries.
- `test/sync_engine_test.dart`, `test/mapping_database_test.dart` — adoption and mapping-identity scenarios.
- Known limitation documented: a target listing failure returns an empty list, so adoption simply does not happen that cycle (safe fallback; the listing-error propagation gap is tracked separately).
