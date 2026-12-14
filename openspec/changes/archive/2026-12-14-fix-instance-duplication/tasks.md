# Tasks

## 1. Mapping identity (non-recurring loop)

- [x] 1.1 Bump the DB to v12: dedupe `sync_mappings` keeping the newest row per (profile, source calendar, source event) where the instance is NULL, then create the partial unique index; verify with DB tests that duplicates collapse to the newest row and a second NULL-key insert is rejected
- [x] 1.2 Delete the previous mapping row explicitly in the update path (by id) and in the repair path (carry the mapping id on the create entry, delete after a successful create); verify with engine tests that after an alteration exactly one row points at the new target and a repair removes the stale row
- [x] 1.3 Order `listMappingsForCalendar` newest-first and verify with an engine test that a lookup with pre-migration duplicate rows resolves the newest mapping
- [x] 1.4 Verify the loop is closed end-to-end with an engine test: alter a non-recurring event, run two consecutive cycles, and assert no second target is created on the second cycle

## 2. Target adoption (recurring duplicates)

- [x] 2.1 Fetch the target calendar listing once in `_classify` and share it between adoption and the sweep; verify with engine tests that the sweep scenarios stay green and the target calendar is listed once per cycle
- [x] 2.2 Implement adoption matching in the create path (marker, exact start/end, title fingerprint, referenced by no mapping, per-cycle claimed set) with `ToCreateEntry.adoptedTargetId`, and make `_execute` insert the mapping without calling the create API; verify with engine tests for every spec scenario: adopt an orphaned twin, referenced candidate not adopted, marker-less not adopted, different title not adopted, identical twins adopt one each, restored duplicate stops growing
- [x] 2.3 Show adopted entries distinctly in the dry-run plan ("Adopt existing target" instead of a create) and verify with an engine test asserting the entry carries the adopted target ID plus `flutter analyze`

## 3. Integration

- [x] 3.1 Run `flutter analyze` and confirm zero new issues
- [x] 3.2 Run `flutter test` and confirm the whole suite is green
- [x] 3.3 Run `openspec validate fix-instance-duplication --strict` and confirm the change artifacts validate
- [ ] 3.4 Manual smoke when a device is available: alter one occurrence and confirm the target count stays stable across cycles, and alter a non-recurring event and confirm the target is replaced exactly once

## Workflow follow-up

- Archive the change after review and smoke sign-off.
