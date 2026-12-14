# target-gc Specification

## Purpose

Garbage-collects target calendar events the sync engine created but no longer tracks, so that transient provider failures — sync adapters restoring deleted events, failed deletions, concurrent runs, mid-run process death — converge on the following sync cycle instead of accumulating permanent duplicate events.

## Requirements

### Requirement: Sweep unmapped sync-created target events

At the end of every sync cycle, the system SHALL list the profile's target calendar (lookback through the sync window) and delete any event that carries the sync marker and is protected by no mapping. A mapping SHALL protect its target only while it is live - its source key appeared in this cycle's source listing or was resolved as still existing during orphan resolution - or when the target event already lies in the past. Marker-less events SHALL never be deleted.

#### Scenario: Sync-adapter-restored phantom is swept

- **WHEN** a sync adapter restores a previously deleted target event under a new event ID, with the sync marker intact in its description and no mapping row referencing it
- **THEN** the next sync cycle deletes the restored event from the target calendar

#### Scenario: Update-path leftover is swept

- **WHEN** an update transition has left both the old and new target events in the target calendar, the old one carrying the marker but no longer referenced by any mapping
- **THEN** the next sync cycle deletes the leftover old target event

#### Scenario: Concurrent-run loser is swept

- **WHEN** two overlapping sync runs created a target event for the same source occurrence and only one mapping row remains, referencing one of the copies
- **THEN** the next sync cycle deletes the unreferenced copy

#### Scenario: Mapped events are kept

- **WHEN** a target event carries the sync marker and a live mapping row of any profile references it
- **THEN** the sweep does not delete it

#### Scenario: User-created events are never deleted

- **WHEN** a user-created event in the target calendar has no sync marker in its description
- **THEN** the sweep does not delete it, even though it may overlap a synced occurrence's slot

#### Scenario: Past unmapped junk is swept

- **WHEN** a marker-carrying event in the lookback period lies in the past and no mapping row references it
- **THEN** the sweep deletes it, while past events that still have mappings are untouched

#### Scenario: Same-cycle creations survive the sweep

- **WHEN** the cycle created or replaced a target event earlier in the same run and committed its mapping
- **THEN** the sweep at the end of that same cycle does not delete it


#### Scenario: Dead mapping does not protect a future target

- **WHEN** a mapping references a future target event but its source occurrence no longer exists in the source listing
- **THEN** the sweep deletes the target event, and the deletion is planned once even when orphan resolution already scheduled the same target

#### Scenario: Past target with a dead mapping is kept

- **WHEN** a mapping references a target event that has already ended, even if the mapping's source occurrence no longer exists
- **THEN** the sweep does not delete it - past occurrences are never touched

#### Scenario: Non-recurring source outside the window protects its target

- **WHEN** a non-recurring source event is outside the listing window but is found by ID during orphan resolution and re-classified
- **THEN** its target event is protected from the sweep by the live mapping
### Requirement: Sweep identification uses the description marker

The sweep SHALL identify sync-created events solely by the sync marker in the event's description. The created-events tracking table SHALL NOT be used as a sweep criterion, because sync adapters may restore events under new event IDs, which the tracking table cannot match. The absence of a tracking-table row SHALL NOT protect an event from the sweep.

#### Scenario: Restored event with fresh ID is detected

- **WHEN** a target event was deleted and its tracking-table row removed, and a sync adapter restores the event content under a new event ID
- **THEN** the sweep detects the restored event via its description marker and deletes it, despite the tracking table having no row for the new ID
