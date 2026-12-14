# Tasks

## 1. Engine fix

- [x] 1.1 Exclude `EventStatus.canceled` events from the source listing in `_classify` (before the legacy-migration set, the liveness set, and the classification loop) and verify with engine tests: canceled future occurrence with a mapping → target scheduled for deletion and mapping removed; canceled occurrence without a mapping → no target created; canceled past occurrence → target kept; `tentative`/`confirmed`/`none` still classified normally
- [x] 1.2 Re-run the existing occurrence tests (deleted-occurrence exception, moved occurrence, past-occurrence keep) unchanged and confirm no regressions from the filter

## 2. Integration

- [x] 2.1 Run `flutter analyze` and confirm zero new issues
- [x] 2.2 Run `flutter test` and confirm the whole suite is green
- [x] 2.3 Run `openspec validate fix-canceled-instance-skip --strict` and confirm the change artifacts validate
- [ ] 2.4 Manual smoke on a device: delete one future occurrence in the source → the dry run no longer lists it as "Would Skip" → a real sync removes the target instance; deleting the whole series still behaves as before

## Workflow follow-up

- Archive the change after review and smoke sign-off.
