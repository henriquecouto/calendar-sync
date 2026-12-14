# Spec Delta

## MODIFIED Requirements

### Requirement: Background sync coexists with manual sync

Manual "Sync All", the periodic fallback task, and the reactive calendar-change task SHALL coexist without conflicts. Every sync entry point SHALL acquire a per-profile persisted lock before executing that profile's cycle; a run that cannot acquire it SHALL skip the cycle, a lock held longer than a staleness timeout SHALL be treated as abandoned and may be forced, and a completed run SHALL release its lock.

#### Scenario: Concurrent manual and background sync

- **WHEN** the user presses "Sync All" while a background sync cycle is in progress for the same profile
- **THEN** the later run skips that profile's cycle instead of executing concurrently, and the next cycle processes any missed changes

#### Scenario: Reactive and periodic runs contend

- **WHEN** the reactive task fires while the periodic fallback task is mid-cycle for the same profile
- **THEN** the later task skips that profile and the earlier run's committed mappings stand

#### Scenario: Stale lock after a killed run

- **WHEN** a run is killed before releasing its per-profile lock
- **THEN** the next run treats the lock as abandoned once its age exceeds the staleness timeout and proceeds with the cycle

#### Scenario: Lock released on completion

- **WHEN** a run finishes its cycle for a profile
- **THEN** the lock is released so subsequent runs can proceed immediately
