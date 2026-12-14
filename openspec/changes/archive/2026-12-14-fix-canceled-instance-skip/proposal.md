# Proposal

## Why

Deleting a single occurrence of a recurring source event does not propagate to the target calendar: the occurrence stays synced forever. On Android, deleting one occurrence creates a canceled exception row, which the Calendar Provider still returns from the `Instances` query. The engine never inspects `Event.status`, so the canceled occurrence looks live: its `instanceId` is in the listing, its mapping is found, nothing changed, and it is classified as skipped. Because the target event is still referenced by a mapping, the target sweep correctly spares it too. Reproduced on 1.11.2: dry run shows "Would Skip" for the deleted occurrence, while deleting the whole series works (the instances leave the listing and their mappings resolve as orphans).

## What Changes

- Canceled source instances SHALL be treated as absent from the source listing during classification: they SHALL NOT count as live for mapping liveness (so their mapping resolves as an orphan and the future target event is deleted), and they SHALL NOT be classified (so no target is ever created for a canceled occurrence).
- `EventStatus.tentative`, `confirmed`, and `none` keep their current behavior (real occurrences).
- The existing past-occurrence guard stays: a canceled occurrence whose target already ended is kept, as before.
- The target sweep stays as the safety net for a failed or restored target deletion.

## Capabilities

### New Capabilities

(none)

### Modified Capabilities

- `event-sync`: the "Run full sync cycle" requirement gains the rule that canceled instances are excluded from the listing before liveness and classification.

## Impact

- `lib/sync/sync_engine.dart` — `_classify`: filter `EventStatus.canceled` events from `sourceEvents` right after the source listing (before the legacy-migration set, the orphan liveness set, and the classification loop all read it).
- `test/sync_engine_test.dart` — regression tests: canceled future occurrence with a mapping → target deleted and mapping removed; canceled occurrence with no mapping → no target created; canceled past occurrence → kept; tentative/confirmed → unchanged.
- No DB, plugin, or native changes.
