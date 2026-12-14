# Design

## Context

See proposal.md - Why. The relevant current code:

- `_classify` lists source events, filters canceled ones, resolves orphans, classifies, then runs `_classifyTargetSweep` (`sync_engine.dart`).
- `_processOrphanMappings` treats a mapping as live when its source key is in the listing; it re-adds non-recurring sources found by ID to `sourceEvents` (the "source outside window but existing" path), and keeps future-target orphans scheduled for deletion.
- The sweep protects any target referenced by a mapping row, regardless of that mapping's state.
- `CalendarService.getEvent` catches `DeviceCalendarException` and returns `null`, conflating "absent" with "lookup failed".
- `sync_status` stores counts only; the status screen renders counts only.
- `acquireLock` reads the lock row, then inserts - two isolates can both observe "free".

## Goals / Non-Goals

**Goals:**

- A target duplicated by a failed orphan delete converges (the dead mapping stops protecting it).
- Repair never fires on a transient lookup error.
- The error text that motivated this change is visible next time.
- The per-profile lock has no read-then-insert window.

**Non-Goals:**

- Providers that list deleted exceptions without `STATUS_CANCELED` (needs device evidence; the 1.11.3 filter already covers the standard representation).
- Post-delete verification / retry against adapters that restore events (the liveness-aware sweep handles the restored-phantom case once mappings are dead).
- Widening the sweep's time range.
- Persisting errors for dry runs (they are displayed live, not stored).

## Decisions

### D1. `getEvent` propagates provider errors; callers defer

Remove the catch in `CalendarService.getEvent` so a provider error throws instead of returning `null`. Every engine call site already sits inside a try/catch that records a plan error:

- `_classifySingle` - repair is only planned when the lookup *succeeded* and returned nothing.
- `_processOrphanMappings` - the error is recorded and the mapping kept for retry.
- `_classifyTargetSweep` - the error is recorded.

`runSync` aborts execution when the plan has errors, so a lookup failure defers the whole cycle instead of writing anything - no duplicate repair, no partial deletes.

Alternative considered: a `LookupResult` sealed type (`found | absent | error`) threaded through callers. Rejected for now: it changes signatures across the engine for the same effect the existing try/catch already gives, and exceptions are how the plugin reports errors anyway.

### D2. Sweep protection: live mappings only, past targets excepted

After orphan resolution (which may extend `sourceEvents`), build two sets from `sourceEvents`: live instance IDs (`eventId != instanceId`) and live event IDs (non-recurring or master rows). A mapping targeting this calendar protects its target when:

- it is live (its `source_instance_id` is a live instance, or its `source_event_id` is a live event), OR
- the target event's end time is in the past (past occurrences are never touched - preserves `fix-past-instance-deletion` even for dead mappings).

Everything else follows the marker rule: marker-carrying and unprotected → delete. Marker-less → never.

Dedupe: orphan resolution already scheduled some of these targets for deletion; the sweep skips target IDs already present in the plan's delete list, so one event is never deleted twice in a cycle (a double delete would produce a spurious error on the second attempt).

Why this is safe: for recurring occurrences, a source missing from the listing already means the orphan path deletes the future target - the sweep only retries what the orphan path already decided. For non-recurring events, the orphan path re-fetches the source by ID and re-adds it to `sourceEvents`, which our liveness sets read *after* resolution - so the "outside window but still exists" case stays protected. Past targets are exempt from the liveness rule entirely.

Alternative considered: remove the mapping when the target delete fails, so the sweep can retry by marker. Rejected: it loses the exact target ID handle when the restored event has no marker, and changes mapping ownership semantics; the liveness rule achieves the retry without losing data.

### D3. Persist error details in `sync_status.error_details`

Nullable TEXT column (DB v10 → v11), written by `insertStatus` as `errors.join('\n')` capped at 2000 characters. All call sites pass the result's error list. The status screen renders the details for entries with errors (expandable row). Old rows stay NULL and render as before.

Why cap: a pathological cycle could produce hundreds of messages; the history is a diagnostic, not a log sink, and rows are capped at 20 per profile anyway.

### D4. Atomic lock acquisition

Replace read-then-insert with:

1. `INSERT OR IGNORE` the lock row. A non-zero rowid means acquired.
2. On conflict, read the existing row: if fresh → not acquired.
3. If stale, compare-and-swap: `UPDATE ... WHERE profile_id = ? AND acquired_at = ?` with the observed timestamp. Only a successful update acquires.

No spec delta: the observable contract ("a run that cannot acquire skips the cycle") is unchanged; this closes the implementation race the old code had. Alternative considered: a unique insert with a transaction - equivalent, but CAS keeps the staleness rule explicit.

### D5. Status screen details are opt-in per row

The history list stays scannable: error details expand from the row instead of always rendering. Long messages wrap in the expanded area.

## Risks / Trade-offs

- [Sweep deletes a target whose mapping is only temporarily dead] The liveness sets are built after orphan resolution, and past targets are exempt; the remaining exposure equals what the orphan path already deletes. Mitigation: dedupe and the marker requirement.
- [A failed source listing (returns []) makes every mapping dead] Pre-existing hazard: the orphan path already schedules all future targets for deletion in that state. This change does not widen it, but it does not fix it either - documented for a follow-up.
- [Removing the `getEvent` catch surfaces plugin errors as plan errors] Cycles abort instead of continuing; that is the intent (defer, retry), but error counts will rise while a provider is broken. `error_details` makes that visible.
- [Error details leak event titles/IDs into the history DB] Same data the target description already stores locally; capped and local-only.
- [CAS lock still has a window if a process dies between INSERT OR IGNORE and read] Staleness forces it after 10 minutes; worst case one skipped cycle.

## Migration Plan

- DB v10 → v11: `ALTER TABLE sync_status ADD COLUMN error_details TEXT`. No backfill.
- Rollback: older versions ignore the column.
- No changes to mappings or target events; the first post-upgrade cycle sweeps dead-mapping duplicates.

## Open Questions

- Whether to surface the raw provider exception class in `error_details` or a friendlier summary - deferrable to implementation.
