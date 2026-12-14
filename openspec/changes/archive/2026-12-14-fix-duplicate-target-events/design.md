# Design

## Context

Three sync entry points run the engine in separate Flutter engines/isolates: the dashboard's manual "Sync Now"/"Sync All" (main isolate), the periodic WorkManager task, and the reactive task enqueued by `CalendarSyncJobService` after any calendar-content change (5 s coalesced). All cleanup paths in `SyncEngine` walk the mapping table, so any target event that loses its mapping row — adapter-restored under a fresh event ID, failed update delete, concurrent-run loser, mid-run process death — is permanently invisible to the app. See proposal.md for the failure chains that motivated this change.

Engine constraints that shape the design:

- `instanceId` is plugin-derived (`eventId@beginMillis`) and is unstable across time changes; moved occurrences must converge via delete-old + create-new.
- The Android Calendar Provider tombstones `ContentResolver.delete()` on synced calendars (`DELETED=1`, `DIRTY=1`) — sync adapters (DAVdroid) may propagate it, restore it, or reinsert it under a new event ID.
- `sync_created_events` keys tracked event IDs, so restored events (new IDs) can never be matched there; the description sync marker is the only signal that survives a restore.

## Goals / Non-Goals

**Goals:**

- Make every transient failure converge on the next sync cycle (self-healing) instead of leaving permanent duplicates.
- Serialize per-profile sync executions across all three entry points.
- Keep the dry-run preview honest: sweep deletions appear in the plan the user can inspect before executing.

**Non-Goals:**

- No changes to the standard-delete semantics (`ContentResolver.delete()` on plain `Events.CONTENT_URI` stays).
- No changes to orphan rules for mapped events — past-occurrence keep rules from `fix-past-instance-deletion` stand.
- No support for multiple devices syncing into the same target calendar (documented limitation).
- No re-introduction of the June-era 5-second post-delete verification — the sweep supersedes it.

## Decisions

### D1. Sweep detection: description marker only

Sweep candidates are target-calendar events whose description contains the sync marker and whose event ID is referenced by no mapping row of any profile. `sync_created_events` is deliberately NOT a sweep criterion: adapter restores arrive under new event IDs that the table cannot match, and rows for legitimately deleted events are already removed — the table can neither find phantoms nor protect anything the marker wouldn't.

Alternative considered: marker OR tracking-table match (would also sweep pre-marker legacy leftovers) — rejected: the marker has existed since v1.9.x; legacy events without markers still have mappings (handled by existing orphan paths), and mixing criteria weakens the safety argument.

### D2. Sweep is classified with the rest of the plan, not appended after execution

The sweep runs inside `_classify`: list the target calendar, mark unmapped marker events as plan-toDelete entries. This makes it visible in dry-run previews, reuses the single execute pipeline, and satisfies the same-cycle-survival requirement trivially: the target listing is taken before this cycle's creations exist, and same-cycle creations/repairs commit mappings before the plan executes.

Cross-profile safety requires a new mapping query over target identity: load all mappings referencing the target calendar (any profile) once per cycle and build a referenced-ID set — bidirectional and multi-profile setups are protected because a target event mapped by ANY profile is never swept.

### D3. Sweep range: 30-day lookback through the profile's sync window

`CalendarService.listEvents` currently hardcodes `start = now`. It gains a `start` parameter; the sweep passes `now - 30 days`. Mapped past events are safe (they have mappings), so the lookback only controls junk-discovery latency versus listing cost. 30 days covers recently-passed occurrences where restored phantoms and update leftovers actually appear; older junk is out of scope. A phantom restored at a past slot — the moved-occurrence + DAVdroid case — is caught.

### D4. Update transition: delete before create, defer on failure

`toUpdate` execution becomes: delete old target → on failure, keep mapping and error (retry next cycle), never create the replacement; on success, create the replacement, replace mapping (UNIQUE + REPLACE handles the row swap), swap the created-events entry. The crash window between delete and create is closed by the repair rule (D5). Worst case on crash is a temporarily missing target — self-healing, never a duplicate.

Alternative considered: keep create-before-delete but roll back the new event when delete fails — rejected: rollback itself can fail, leaving three copies; delete-first has a strictly smaller failure surface.

### D5. Missing target with live mapping → repair (recreate)

In the already-synced classification path, `getEvent(target) == null` currently skips. Instead: classify as a repair-create — create a fresh target for the source event, replace the mapping row (same unique key, `ConflictAlgorithm.replace`), and swap the created-events entry. This repairs the D4 crash window, the adapter-replaced-target case, and today's stale-mapping trap where manually cleaned duplicates never come back.

Trade-off accepted: a user who deletes a target event expecting the app to stop mirroring that occurrence will see it recreated. The app's contract is a mirror; excluding single events is not a supported gesture (users who want an event gone remove the source or disable the profile). Documented in risks.

### D6. Per-profile persisted lock in the mapping DB

New table `sync_locks (profile_id TEXT PRIMARY KEY, acquired_at TEXT NOT NULL)`. Acquire: if a fresh row exists → skip this profile's cycle; if absent or older than 10 minutes → `INSERT OR REPLACE` with now. Release: delete the row. The DB is the one store both isolates already share via `MappingDatabase` (SharedPreferences would also work but adds a second coordination surface; file locks lack staleness handling; routing manual sync through WorkManager would be a larger refactor).

The acquire-check window between two isolates is milliseconds wide; if it ever loses, the resulting duplicate is swept by D2. Defense in depth, not a hard guarantee.

### D7. Sweep deletions use the existing delete path

No new native code. Sweep entries go through the same `CalendarService.deleteEvent` → `SoftDeletePlugin` channel, letting the Provider decide tombstone-vs-physical per calendar and letting DAVdroid propagate.

## Risks / Trade-offs

- [Sweep deletes a user's intentional duplicate] A user who duplicates a target event in the calendar app (copy carries the marker in its description) has the copy swept. → Accepted: the copy is indistinguishable from engine-made junk; documented as expected behavior.
- [Repair fights intentional user deletes] → Accepted per D5; the mirror contract wins. The dry-run screen lets users preview repairs before executing.
- [Eternal churn against a misbehaving adapter] An adapter that keeps restoring swept/deleted events makes each cycle delete again. → Bounded to one delete per cycle per phantom; the sweep's own deletes re-trigger the reactive sync, so convergence is checked promptly. No mapping-retention retry (June's approach) — it would pin mappings to events the app no longer owns.
- [Multi-device same-target setups] A second device's engine-created events carry the marker but no mapping in this device's DB → they get swept. → Out of scope, documented in the proposal; single-device-per-target is the assumed deployment.
- [Lock staleness too generous/short] 10-minute timeout vs killed Workmanager runs. → Tunable constant; a stuck lock costs at most skipped cycles until it goes stale; no deadlock is possible.
- [Extra listing per cycle] One more provider query per cycle (target calendar, 30d + window). → Local provider queries; negligible next to the existing source listing.

## Migration Plan

- DB version 9 → 10: `CREATE TABLE IF NOT EXISTS sync_locks (profile_id TEXT PRIMARY KEY, acquired_at TEXT NOT NULL)`. No data migration; the table starts empty.
- No target-calendar backfill: pre-existing unmapped junk is swept naturally on the first post-upgrade cycle.
- Rollback: revert to previous app version — `sync_locks` is ignored by old code (harmless residue); behaviors revert; swept events were already junk.

## Open Questions

- Should the repair path (D5) respect a user opt-out ("don't re-create events I deleted")? Deferrable: the behavior is previewable in dry-run, and feedback after release can drive a follow-up change.
