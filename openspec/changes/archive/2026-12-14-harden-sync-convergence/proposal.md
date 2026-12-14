# Proposal

## Why

Two reported incidents on 1.11.3 share one failure signature: an altered occurrence produces a new mapping while the old mapping's target deletion fails (the error only appears as a count in the history), and the old target is then protected from the target sweep forever because any mapping - even a dead one whose source occurrence no longer exists - exempts it. Code analysis also found that a provider error during a target lookup is swallowed as `null`, so the repair path can create a duplicate target on a transient error. And error messages are never persisted, which is why the reported error has no text to inspect.

## What Changes

- **Target sweep protection becomes liveness-aware**: a target event is protected only by a mapping whose source key is still live (listed this cycle, or resolved as still existing during orphan resolution), or by any mapping when the target already lies in the past (past occurrences stay untouched). Marker-carrying targets protected only by dead mappings are swept. Sweep entries already planned for deletion by orphan resolution are not duplicated.
- **Target lookup errors are no longer conflated with a missing target**: `CalendarService.getEvent` propagates provider errors; the repair path only recreates a target after a successful lookup that found nothing. An error records a plan error and retries on a later cycle.
- **Sync error details are persisted and shown**: `sync_status` gains a nullable `error_details` column with the joined error messages (capped), written by every sync entry point and displayed in the sync status screen for rows with errors.
- **Lock acquisition becomes atomic**: the per-profile lock is acquired with a single conditional DB operation (insert-if-absent, compare-and-swap on staleness) instead of read-then-insert, closing the window where two engines both proceed.

## Capabilities

### New Capabilities

(none)

### Modified Capabilities

- `target-gc`: the sweep's protection rule changes from "referenced by any mapping" to "referenced by a live mapping, or past".
- `event-sync`: the missing-target repair only applies to a confirmed-absent target; provider errors defer.
- `sync-status-screen`: history rows persist and display error details, not just error counts.

## Impact

- `lib/sync/sync_engine.dart` — sweep protection sets, dedupe with planned deletes, repair guard.
- `lib/calendar/calendar_service.dart` — `getEvent` error semantics.
- `lib/sync/mapping_database.dart` + `lib/sync/database_provider.dart` — atomic lock acquire, `error_details` column (DB v10 → v11), `insertStatus` signature.
- `lib/background/sync_task.dart`, `lib/screens/dashboard_screen.dart` — pass error details to the status insert.
- `lib/sync/sync_status_screen.dart` — display error details.
- `test/sync_engine_test.dart`, `test/mapping_database_test.dart` (new or existing DB tests), `test/calendar_service_test.dart`.
- Known limitation documented but not fixed here: a provider that lists deleted exceptions without `STATUS_CANCELED` (needs device evidence), sweep range bounds, and post-delete verification.
