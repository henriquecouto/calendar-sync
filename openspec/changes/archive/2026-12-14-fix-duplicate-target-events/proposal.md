# Proposal

## Why

When an occurrence of a recurring source event is moved (rescheduled), the sync engine converges via delete-old-target + create-new-target — the only possible transition, since the plugin-derived `instanceId` is time-based and changes with the move. On calendars managed by sync adapters (DAVdroid/Outlook), that delete doesn't always stick: the provider tombstones the row, the adapter fails to propagate (or restores it from the server), and the restored target event comes back with a new event ID and no mapping row pointing at it. Because every cleanup path in the engine walks the mapping table, that resurrected event is invisible to the app forever — the user sees permanent duplicate copies of the same occurrence in the target calendar. Two more structural flaws turn transient failures into permanent duplicates: the update path creates the replacement target *before* deleting the old one (a failed delete logs an error and moves on, leaving both events), and the three sync entry points (manual foreground button, periodic WorkManager task, reactive JobService task) run in separate Flutter engines with no mutual exclusion, so overlapping runs can both classify the same occurrence as unsynced and both create a target for it.

## What Changes

- **Target garbage collection sweep**: each sync cycle shall list the target calendar and delete events that carry the sync marker in their description but are referenced by no mapping row (any profile). This self-heals every known duplicate source — DAVdroid-restore phantoms, failed update deletes, race-created losers, crash leftovers — on the following cycle.
- **Update path ordering**: the replacement target event shall be created only after the old target event is successfully deleted. A failed delete keeps the old mapping and defers the replacement to the next cycle, instead of leaving both events in the calendar.
- **Repair missing targets**: a live mapping whose target event no longer exists shall re-create the target instead of skipping — closing both the crash window of the reordering above and the current trap where manually cleaned duplicates leave stale mappings that never repair.
- **Per-profile sync mutex**: a persisted lock shall guarantee only one sync execution per profile at a time across all three entry points (manual, periodic, reactive); a contended run skips that profile for that cycle.

## Capabilities

### New Capabilities

- `target-gc`: Garbage-collect target calendar events that were created by the sync engine (sync marker in description) but are no longer referenced by any mapping row, so that any transient failure (adapter restores, failed deletes, concurrent runs, process death mid-run) converges on the next sync cycle instead of accumulating permanent duplicates.

### Modified Capabilities

- `event-sync`: the update-transition requirement changes — replacement creation is gated on successful deletion of the old target, and a mapping whose target event is missing now triggers repair (re-create) instead of skip. The "Run full sync cycle" requirement gains the sweep step.
- `background-sync`: the "Background sync coexists with manual sync" requirement gains a concrete guarantee — a per-profile persisted mutex makes coexistence serial instead of relying on engine idempotence that does not hold for concurrent runs in separate Flutter engines.

## Impact

- `lib/sync/sync_engine.dart` — `_execute` update path (delete-before-create), missing-target repair in `_classifySingle`, sweep step in the sync cycle.
- `lib/sync/mapping_database.dart` — query for mappings referencing a target event across all profiles; lock acquisition/release.
- `lib/calendar/calendar_service.dart` — sweep listing of the target calendar (may need a start-date lookback parameter).
- `lib/background/sync_task.dart`, `lib/screens/dashboard_screen.dart` — mutex acquisition around `runSync`.
- `test/sync_engine_test.dart` — regression tests for sweep, update ordering, repair, and lock contention.
- Known limitation to document: the marker-based sweep assumes a single device syncing into a given target calendar; a second device's app-created events (same marker, no local mapping) would be swept. Multi-device same-target setups are out of scope.
