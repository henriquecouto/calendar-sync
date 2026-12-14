# Tasks

## 1. Target lookup semantics

- [x] 1.1 Remove the `DeviceCalendarException` catch from `CalendarService.getEvent` so provider errors propagate, and verify with a `calendar_service_test.dart` test that a failing plugin lookup throws instead of returning null
- [x] 1.2 Verify the repair guard with engine tests: a target lookup that throws records a plan error and creates no replacement (the cycle aborts), while a successful lookup returning null still repairs; existing repair scenarios stay green

## 2. Liveness-aware target sweep

- [x] 2.1 Build live source key sets (instance IDs and event IDs) from `sourceEvents` after orphan resolution and use them for sweep protection, keeping the past-target exception and skipping target IDs already scheduled for deletion; verify with engine tests: dead mapping with a future target is swept exactly once, past target with a dead mapping is kept, non-recurring source resolved as existing protects its target, and all existing sweep scenarios stay green
- [x] 2.2 Update the `Mapped events are kept` engine test to use a live mapping, and verify that a marker-carrying target protected only by a dead mapping appears as `Untracked synced event` in the dry-run plan

## 3. Error details persistence and display

- [x] 3.1 Bump the DB to v11 with `ALTER TABLE sync_status ADD COLUMN error_details TEXT`, extend `insertStatus` with an optional `errorDetails` capped at 2000 characters, and verify with DB tests: details persist, null when absent, capped when oversized, and old rows read back null
- [x] 3.2 Pass the joined error messages at every sync entry point (`sync_task.dart`, `dashboard_screen.dart`) and verify with a unit test that the result's errors reach `insertStatus`
- [x] 3.3 Display the stored details for entries with errors in `sync_status_screen.dart` (expandable row), and verify with a widget test that an entry with details expands to show them while a clean entry has no expander

## 4. Atomic lock acquisition

- [x] 4.1 Replace the read-then-insert in `acquireLock` with `INSERT OR IGNORE` plus a compare-and-swap update on the stale path, and verify with DB tests: first acquire wins, second is refused while fresh, stale is forced, concurrent attempts yield exactly one winner, and release frees the lock

## 5. Integration

- [x] 5.1 Run `flutter analyze` and confirm zero new issues
- [x] 5.2 Run `flutter test` and confirm the whole suite is green
- [x] 5.3 Run `openspec validate harden-sync-convergence --strict` and confirm the change artifacts validate
- [ ] 5.4 Manual smoke when a device is available: with a duplicate target still referenced by a dead mapping, run the dry run and confirm the duplicate appears under Would Delete as "Untracked synced event" and the next sync removes it while mapped events stay

## Workflow follow-up

- Archive the change after review and smoke sign-off.
