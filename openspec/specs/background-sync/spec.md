# Background Sync

## Purpose

Automatically synchronize calendar events in the background using reactive ContentObserver (primary) and periodic WorkManager fallback, iterating over all enabled profiles.

## Requirements

### Requirement: React to calendar changes via ContentObserver
The system SHALL declare a native Android `JobService` with a `TriggerContentUri` on `CalendarContract.Events.CONTENT_URI` that triggers a one-off WorkManager sync task when calendar content changes. The triggered sync SHALL iterate over all enabled profiles and sync each one. The JobService SHALL be managed by the Android system and SHALL NOT require app process to be alive to detect changes. The JobService SHALL use a 5-second trigger content update delay to coalesce rapid changes.

#### Scenario: Observer survives process death
- **WHEN** Android kills the app process and a calendar change occurs on any source calendar
- **THEN** the JobService is triggered by the system and enqueues a sync task within 5 seconds, without requiring the user to open the app

#### Scenario: New event triggers sync for relevant profile
- **WHEN** a new event is added to a source calendar that belongs to an enabled profile
- **THEN** the JobService fires within 5 seconds, and the sync engine creates a corresponding event in the profile's target calendar

#### Scenario: Rapid changes batched
- **WHEN** 5 events are added to source calendars in quick succession
- **THEN** the JobService's 5-second trigger content update delay coalesces them, and only one sync cycle executes, processing all events for all enabled profiles together

### Requirement: Propagate deletions to target calendar
When a previously synced source event no longer appears in the source calendar, the system SHALL delete the corresponding target event and remove the mapping record. This SHALL be scoped to the correct profile via profile ID on the mapping.

#### Scenario: Source event deleted, target cleaned up for correct profile
- **WHEN** a source event that was previously synced for profile "P1" is deleted from the source calendar and a sync cycle runs for profile "P1"
- **THEN** the target event is deleted and the mapping row for profile "P1" is removed
- **AND** mappings for the same event under different profiles are unaffected

### Requirement: Periodic fallback sync
The system SHALL maintain a single periodic background task as a safety net. When the task fires, it SHALL first refresh the subscription entitlement from Play Store if more than 24 hours have elapsed since the last check, then iterate over all enabled profiles and run the sync engine for each, provided each profile has the required configuration and permissions. The task interval SHALL be the minimum interval among all enabled AND entitled profiles. When no profiles are enabled and entitled, the periodic task SHALL be cancelled. This catches any changes missed by the ContentObserver.

#### Scenario: Fallback syncs all enabled profiles
- **WHEN** the periodic task fires and 3 profiles are enabled
- **THEN** all 3 profiles SHALL be synced sequentially

#### Scenario: Fallback skips disabled profiles
- **WHEN** the periodic task fires and 1 of 3 profiles is disabled
- **THEN** only the 2 enabled profiles SHALL be synced

#### Scenario: Fallback exits when all profiles disabled
- **WHEN** the periodic fallback task fires and no profiles are enabled
- **THEN** the callback exits immediately without invoking the sync engine

#### Scenario: Fallback skips profile with missing configuration
- **WHEN** the periodic task fires and a profile has no source calendar configured
- **THEN** that profile SHALL be skipped without error and remaining profiles SHALL still be synced

#### Scenario: Fallback skips profile whose calendar was deleted
- **WHEN** the periodic task fires and a profile's source or target calendar no longer exists on the device (account removed, app uninstalled)
- **THEN** that profile SHALL be skipped silently without error
- **AND** the status table SHALL NOT log an error for that profile
- **AND** remaining profiles SHALL still be synced

#### Scenario: Entitlement refreshed on 24-hour TTL before sync

- **WHEN** the periodic task fires and more than 24 hours have elapsed since the last entitlement check
- **THEN** `queryBackgroundEntitlement()` is called before iterating profiles
- **AND** the result is persisted to SharedPreferences
- **AND** the `last_entitlement_check` timestamp is updated

### Requirement: Background task is resilient
The system SHALL handle errors during any background sync path gracefully. An error in one profile's sync SHALL NOT prevent other profiles from syncing. Missing permissions, unconfigured settings, deleted calendars, or plugin errors for a specific profile SHALL cause that profile to be skipped silently without affecting other profiles or future runs.

#### Scenario: One profile fails, others succeed
- **WHEN** the background task syncs 3 profiles and profile 2 throws an unexpected error
- **THEN** profiles 1 and 3 SHALL complete their sync normally
- **AND** profile 2's error SHALL be logged to the status table with the appropriate profile ID and error count

#### Scenario: Permissions revoked between syncs
- **WHEN** calendar permissions are revoked after the ContentObserver was registered but before the worker executes
- **THEN** the sync callback returns immediately without crashing or retrying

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

### Requirement: Show notification on sync activity
The system SHALL display a local Android "Syncing calendars..." ongoing notification when a reactive background sync is triggered by a calendar change. The notification SHALL be dismissed when the sync completes for all profiles. Sync results SHALL NOT appear in the notification — users view results in the sync history screen. Periodic fallback syncs SHALL NOT display a notification. The progress notification SHALL NOT appear for sync skipped due to all profiles disabled, missing permissions, or all profiles unconfigured.

#### Scenario: Reactive sync shows progress notification
- **WHEN** the CalendarSyncJobService detects a calendar change
- **THEN** an ongoing "Syncing calendars..." notification appears immediately

#### Scenario: Notification dismissed on sync completion
- **WHEN** the background sync completes for all profiles (signal written to SharedPreferences)
- **THEN** the progress notification is dismissed

#### Scenario: No notification for skipped sync
- **WHEN** the background task skips because all profiles are disabled, permissions denied, or all profiles unconfigured
- **THEN** no notification is shown

### Requirement: Background sync respects subscription entitlement

The background sync task (both the reactive ContentObserver-triggered path and the periodic fallback) SHALL read the persisted subscription state from SharedPreferences and SHALL skip any profile that is not entitled to sync based on subscription status. The first profile (index 0) SHALL always be synced regardless of subscription state. Extra profiles (index >= 1) SHALL only be synced when `subscription_entitled` is `true`. Skipped profiles SHALL NOT generate error entries in the status table.

#### Scenario: Background reactive sync skips extra profiles when unsubscribed

- **WHEN** the ContentObserver triggers a sync, the persisted `subscription_entitled` is `false`, and there are 3 enabled profiles
- **THEN** only profile at index 0 is synced; profiles at index 1 and 2 are skipped
- **AND** no error entries are logged for the skipped profiles

#### Scenario: Background periodic sync skips extra profiles when unsubscribed

- **WHEN** the periodic fallback task fires, the persisted `subscription_entitled` is `false`, and there are 3 enabled profiles
- **THEN** only profile at index 0 is synced; profiles at index 1 and 2 are skipped
- **AND** no error entries are logged for the skipped profiles

#### Scenario: Background sync runs all profiles when subscribed

- **WHEN** the background task fires, the persisted `subscription_entitled` is `true`, and there are 3 enabled profiles
- **THEN** all 3 profiles are synced

#### Scenario: Background sync runs all profiles on fdroid

- **WHEN** the background task fires on the fdroid flavor and there are 3 enabled profiles
- **THEN** all 3 profiles are synced (fdroid always sets `subscription_entitled` to `true`)
