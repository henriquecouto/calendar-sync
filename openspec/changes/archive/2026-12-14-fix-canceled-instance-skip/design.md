# Design

## Context

See proposal.md - Why. The chain confirmed on 1.11.2: deleting one occurrence creates a canceled exception row; the plugin's `Instances` query still returns it with the original `instanceId` (`eventId@beginMillis`) and `status: canceled`; the engine's liveness is pure `instanceId` membership (`sourceInstanceIds` in `_classify`, `contains` in `_processOrphanMappings`); `_classifySingle` never reads `Event.status`; and the target sweep spares mapped events. Deleting the whole series works because the instances leave the listing entirely.

`EventStatus` is `none | confirmed | tentative | canceled`, parsed by the plugin from the provider's STATUS column (NULL maps to `none`, never invented).

## Goals / Non-Goals

**Goals:**

- A deleted occurrence (canceled exception) converges: future target deleted, mapping removed.
- No target is ever created for a canceled occurrence.
- No behavior change for real occurrences (confirmed/tentative/none) or for the past-occurrence keep rule.

**Non-Goals:**

- Detecting instances that providers list as normal after a deletion (status not set) - out of reach with the current plugin API; a separate investigation if it ever shows up.
- Changing the sweep, the past guard, or the 7-day non-recurring threshold.
- Attendee-level declined invitations (that is attendee status, not event status).

## Decisions

### D1. Filter in `_classify` right after the source listing

`sourceEvents` is the single list that feeds everything downstream: the legacy-migration set (`recurringSeriesIds`), the liveness set (`sourceInstanceIds`), the classification loop, and the orphan re-classification path (events added back to `sourceEvents`). One filter there covers all of them:

```dart
final sourceEvents = (await _calendarService.listEvents(...))
    .where((e) => e.status != EventStatus.canceled)
    .toList();
```

Alternative considered: filter inside `_classifySingle` - rejected, because the orphan resolution runs before classification and would still treat the mapping as live (`sourceInstanceIds.contains`), so the target would never be scheduled for deletion. The liveness set is the actual bug site.

Alternative considered: filter in `CalendarService.listEvents` - rejected: it would hide canceled rows from the target sweep and any future consumer, and it puts sync semantics in the thin provider wrapper.

### D2. Keep the past-occurrence guard

A canceled occurrence whose mapped target already ended stays kept, exactly like a moved/aged-out past occurrence (`fix-past-instance-deletion`). This preserves the "never touch the past" invariant instead of making cancellation a special case that deletes history.

### D3. Only `canceled` is excluded

`tentative` is a real occurrence (maybe-going), `confirmed` and `none` are normal. Excluding anything else would silently drop legitimate events on providers with sparse status columns.

### D4. Sweep stays as safety net

After this fix the mapping disappears before the target delete; if the delete fails or a sync adapter restores the event, the sweep cleans the now-unmapped phantom on the next cycle. No interaction needed.

## Risks / Trade-offs

- [Provider does not set STATUS_CANCELED for deleted exceptions] The fix would not help for that provider. Mitigation: the dry-run evidence (`Would Skip`) distinguishes the canceled-row case; if it persists after the fix, inspect the provider row directly (spike).
- [Event-level canceled used as "declined" by some app] We would delete the target for an event the user only declined. Mitigation: past targets are kept; cancellation of a whole event legitimately means it is gone, and the source event still exists for future occurrences (a declined single occurrence is canceled as an exception with a canceled status - deleting the target is the desired mirror behavior for a future occurrence anyway).
- [Filtering also hides canceled instances from legacy migration] Desired: a canceled-only remainder of a series should not keep a legacy series mapping alive.

## Migration Plan

No data migration. Pure Dart logic change; rollback is reverting the commit.

## Open Questions

- Should the dry-run skip card surface `event.status` for future debugging? Deferrable; not needed to fix the bug.
