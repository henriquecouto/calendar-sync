# Spec Delta

## MODIFIED Requirements

### Requirement: Database schema includes source_instance_id
The `sync_mappings` table SHALL include a nullable `source_instance_id TEXT` column. The uniqueness constraint SHALL be `UNIQUE(profile_id, source_calendar_id, source_event_id, source_instance_id)` for rows with a non-null instance id, and a partial unique index SHALL enforce uniqueness on (profile, source calendar, source event) where it is NULL. The `sync_profiles` table SHALL include a `sync_window_days INTEGER NOT NULL DEFAULT 30` column.

#### Scenario: source_instance_id stored for occurrences
- **WHEN** a target is created for a recurring occurrence with instanceId "100@1750000000000"
- **THEN** the mapping row stores source_instance_id="100@1750000000000"

#### Scenario: source_instance_id is null for non-recurring events
- **WHEN** a target is created for a non-recurring source event
- **THEN** the mapping row has source_instance_id=null

#### Scenario: sync_window_days stored per profile
- **WHEN** a profile is created with a 3-month window
- **THEN** the profile row stores sync_window_days=90

#### Scenario: non-recurring mapping is unique

- **WHEN** two mapping inserts happen for the same non-recurring source event
- **THEN** the table keeps a single row for it, the newest


## ADDED Requirements

### Requirement: Adopt an existing synced target before creating

When an unmapped source occurrence would be created and the target calendar already contains an event for the same slot, the system SHALL adopt it: the event carries the sync marker, has the same start and end times, its description contains the source title fingerprint, no mapping row of any profile references it, and it was not adopted earlier in the cycle. Adoption SHALL insert the mapping (and created-events row) for the existing target and SHALL NOT create a new event.

#### Scenario: Unmapped occurrence adopts an orphaned twin

- **WHEN** an occurrence has no mapping and a marker-carrying target with the same start and end times and the source title fingerprint exists, referenced by no mapping
- **THEN** a mapping to that target is recorded and no target event is created

#### Scenario: Candidate referenced by a mapping is not adopted

- **WHEN** the matching target event is referenced by any mapping row
- **THEN** it is not adopted and a new target is created for the occurrence (the referenced one is resolved by its own mapping)

#### Scenario: Marker-less event is not adopted

- **WHEN** a target event at the same slot has no sync marker in its description
- **THEN** it is never adopted

#### Scenario: Different title is not adopted

- **WHEN** the target event at the same slot carries a different title fingerprint
- **THEN** it is not adopted - distinct events may share a slot

#### Scenario: Identical twins adopt one target each

- **WHEN** two unmapped source occurrences with identical titles and times exist alongside two matching targets
- **THEN** each target is adopted at most once, one per occurrence

#### Scenario: Restored duplicate stops growing

- **WHEN** a previously deleted target was restored under a new event ID and the occurrence's identity changed
- **THEN** the next cycle adopts the restored target instead of creating a third copy

### Requirement: Non-recurring mappings converge to a single row

For a non-recurring source event the system SHALL keep at most one mapping row per (profile, source calendar, source event). Updates and repairs SHALL remove the previous row instead of leaving it behind, and lookups SHALL resolve the newest row. Migration SHALL collapse existing duplicates to the newest row.

#### Scenario: Alteration replaces the mapping

- **WHEN** a synced non-recurring event is altered and its target is replaced
- **THEN** exactly one mapping row remains, pointing at the new target

#### Scenario: Repair resolves the newest row

- **WHEN** a mapping lookup finds several rows for the same key (pre-migration data)
- **THEN** the newest row is used

#### Scenario: Migration collapses duplicates

- **WHEN** the database upgrades with several rows for one non-recurring mapping
- **THEN** only the newest remains and the older targets become sweepable

#### Scenario: No repeated sync after convergence

- **WHEN** the cycle runs again with no source changes
- **THEN** no new target is created
