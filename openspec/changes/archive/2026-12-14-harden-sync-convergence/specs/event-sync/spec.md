# Spec Delta

## MODIFIED Requirements

### Requirement: Repair mapping whose target event is missing

When a listed source event has a mapping whose target event is confirmed absent - a successful lookup returned no event - the system SHALL create a new target event for the source event and replace the mapping to reference it, instead of skipping the source event. A provider error during the lookup SHALL NOT be treated as a missing target: the system SHALL record the error and retry on a later cycle. This repair applies to occurrences and non-recurring events alike.

#### Scenario: Manually removed target is recreated

- **WHEN** the user deletes a synced target event from the calendar app while the source event still exists and remains listed
- **THEN** the next sync cycle recreates the target event and updates the mapping to the new target event ID

#### Scenario: Adapter-replaced target is recreated

- **WHEN** a sync adapter replaces the target event under a new event ID so the mapping's target ID no longer resolves
- **THEN** the next sync cycle recreates the target event and updates the mapping

#### Scenario: Repair does not touch orphan mappings

- **WHEN** a mapping's target event is missing but its source event is no longer listed in the sync window
- **THEN** the mapping is resolved by the existing orphan rules, not by the repair path

#### Scenario: Provider error does not trigger repair

- **WHEN** the lookup of a mapped target event fails with a provider error instead of returning no event
- **THEN** no replacement target is created, the error is recorded, and the mapping is retried on a later cycle
