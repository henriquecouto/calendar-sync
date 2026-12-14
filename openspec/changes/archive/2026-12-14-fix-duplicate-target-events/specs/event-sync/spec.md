# Spec Delta

## ADDED Requirements

### Requirement: Update transition deletes the old target before creating the replacement

When an update is planned for a synced source event, the system SHALL delete the existing target event first and create the replacement only after that deletion succeeds. If the deletion fails, the system SHALL keep the old mapping, create nothing, and retry on a later cycle. A run interrupted between deletion and creation SHALL be repaired on the next cycle by the missing-target requirement.

#### Scenario: Title change converges via delete-then-create

- **WHEN** a mapped source event's title changes while its slot is unchanged
- **THEN** the old target event is deleted, then the replacement is created, and the mapping row is replaced to reference the replacement

#### Scenario: Failed deletion defers the replacement

- **WHEN** the deletion of the old target event fails
- **THEN** no replacement is created in that cycle and the old mapping is kept for retry on the next cycle

#### Scenario: Crash between deletion and creation self-heals

- **WHEN** a run dies after deleting the old target event but before creating the replacement
- **THEN** the next cycle recreates the missing target event via the missing-target repair instead of skipping the occurrence

### Requirement: Repair mapping whose target event is missing

When a listed source event has a mapping whose target event no longer exists in the target calendar, the system SHALL create a new target event for the source event and replace the mapping to reference it, instead of skipping the source event. This repair applies to occurrences and non-recurring events alike.

#### Scenario: Manually removed target is recreated

- **WHEN** the user deletes a synced target event from the calendar app while the source event still exists and remains listed
- **THEN** the next sync cycle recreates the target event and updates the mapping to the new target event ID

#### Scenario: Adapter-replaced target is recreated

- **WHEN** a sync adapter replaces the target event under a new event ID so the mapping's target ID no longer resolves
- **THEN** the next sync cycle recreates the target event and updates the mapping

#### Scenario: Repair does not touch orphan mappings

- **WHEN** a mapping's target event is missing but its source event is no longer listed in the sync window
- **THEN** the mapping is resolved by the existing orphan rules, not by the repair path
