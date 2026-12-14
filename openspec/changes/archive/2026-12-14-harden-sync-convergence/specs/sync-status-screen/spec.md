# Spec Delta

## ADDED Requirements

### Requirement: Error details are persisted with the status row

The `sync_status` table SHALL include a nullable `error_details TEXT` column. When a sync cycle completes with errors, the inserted row SHALL store the error messages joined into that column, capped in length. Rows without errors SHALL store NULL. Rows written before this column existed SHALL read back as NULL.

#### Scenario: Error details are persisted with the row
- **WHEN** a sync cycle completes with errors
- **THEN** the row stores the joined error messages in `error_details`, capped in length
- **AND** `error_details` is null for rows without errors

#### Scenario: Oversized error list is capped
- **WHEN** the joined error messages exceed the cap
- **THEN** only the capped prefix is stored and the row insert still succeeds

### Requirement: Error details are viewable from a history row

For entries whose error count is greater than zero, the sync status screen SHALL make the stored error details viewable (for example, by expanding the row). Entries without errors SHALL not offer error details.

#### Scenario: Error details are viewable
- **WHEN** the user opens an entry whose error count is greater than zero
- **THEN** the stored error messages for that entry are displayed

#### Scenario: Clean entry has no error details
- **WHEN** an entry has no errors
- **THEN** no error-details affordance is shown for it
