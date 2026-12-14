# Tasks

## 1. Mapping DB foundation

- [x] 1.1 Add `sync_locks` table to `DatabaseProvider` (version 9 → 10, `CREATE TABLE IF NOT EXISTS`) and lock methods on `MappingDatabase` — `acquireLock(profileId)` (skip-if-fresh / force-if-stale-10-min semantics returning success), `releaseLock(profileId)` — and verify with a DB test: fresh lock blocks, stale lock is forced, release clears the row
- [x] 1.2 Add `listMappingsForTarget(targetCalendarId)` to `MappingDatabase` returning mapping rows from ALL profiles that reference the target calendar, and verify with a DB test covering two profiles mapping into the same target

## 2. Calendar service listing range

- [x] 2.1 Add an optional `start` parameter to `CalendarService.listEvents` (defaulting to `now`, preserving current call sites) and verify with a mock-based unit test that a custom start is passed through to the plugin listing

## 3. Target garbage collection sweep

- [x] 3.1 Implement sweep classification in `SyncEngine._classify`: list the target calendar from `now - 30 days` to the window end, build the referenced-target-ID set via `listMappingsForTarget`, and classify marker-carrying unreferenced events into the plan's delete list; verify with engine tests for each spec scenario — restored phantom under a fresh event ID is swept, mapped-by-any-profile event is kept, marker-less user event is kept, past unmapped junk is swept, same-cycle creations survive (listing taken before creations exist)
- [x] 3.2 Route sweep deletions through the existing delete execution (including removal of any stale `sync_created_events` row for the swept ID) and verify with engine tests: swept event deleted, mapping-independent, errors recorded on delete failure without aborting the cycle
- [x] 3.3 Make the sweep visible in `runDryRun` output (sweep entries appear in the plan's delete list) and verify with a dry-run engine test asserting sweep deletions are previewed before execution

## 4. Update transition and repair

- [x] 4.1 Reorder the `toUpdate` execution to delete the old target before creating the replacement, keeping the old mapping and deferring on failed deletion, and verify with engine tests: title change now converges delete-then-create; failed delete creates nothing and keeps the mapping for retry
- [x] 4.2 Implement missing-target repair in the already-synced classification path (`getEvent(target) == null` → repair-create with mapping replacement and created-events entry swap) and verify with engine tests: manually deleted target is recreated, adapter-replaced target is recreated, and existing orphan-rule tests (source gone) still pass unchanged
- [x] 4.3 Run the full existing `test/sync_engine_test.dart` suite and fix regressions in expectations that assumed create-before-delete or skip-on-missing-target, verifying every updated test documents the new behavior

## 5. Per-profile sync mutex

- [x] 5.1 Acquire the profile lock at the top of `runSync` (dry run excluded) and release it in a `finally` block, returning an empty result on contention, and verify with engine tests: concurrent second run skips while the lock is fresh, a stale lock is forced, the lock is released after completion and after errors
- [x] 5.2 Verify no call-site changes are needed (lock lives inside the engine) and that background/foreground status logging still records skipped cycles, checking `sync_task` behavior via existing tests

## 6. Integration and validation

- [x] 6.1 Run `flutter analyze` and confirm zero new issues
- [x] 6.2 Run `flutter test` and confirm the whole suite is green, including the new sweep, ordering, repair, and lock tests
- [x] 6.3 Run `openspec validate fix-duplicate-target-events --strict` and confirm the change artifacts validate
- [ ] 6.4 Manual smoke on a device/emulator with a DAVdroid-style calendar: move one occurrence of a recurring series, confirm old target deleted and new target created once, restore the old target via the provider, and confirm the next sync sweeps the phantom without touching mapped events (observed via dry-run preview and sync history)

## Workflow follow-up

- Archive the change after review and post-smoke sign-off.
- Verify the archived specs (`target-gc` new; `event-sync`, `background-sync` deltas applied).
