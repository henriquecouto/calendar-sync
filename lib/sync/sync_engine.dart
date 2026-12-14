import 'dart:collection';

import 'package:crypto/crypto.dart';
import 'package:device_calendar_plus/device_calendar_plus.dart';
import '../calendar/calendar_service.dart';
import 'mapping_database.dart';

const _syncMarker = '\u{1F503} Automatically created by CalSync';

/// How far into the past the target sweep looks for unmapped sync-created
/// events (adapter-restored phantoms, failed update deletes, race losers).
const sweepLookback = Duration(days: 30);

String buildDescription(
  String originalTitle,
  String? sourceDescription,
  bool copyDescription, {
  bool omitSourceTitle = false,
}) {
  final titleLine = omitSourceTitle
      ? sha256.convert(originalTitle.codeUnits).toString()
      : originalTitle;
  String description = '$titleLine\n---\n$_syncMarker';
  if (copyDescription &&
      sourceDescription != null &&
      sourceDescription.isNotEmpty) {
    description = '$sourceDescription\n\n$description';
  }
  return description;
}

class SyncPlan {
  final List<ToCreateEntry> toCreate;
  final List<ToUpdateEntry> toUpdate;
  final List<Event> toSkip;
  final List<Map<String, Object?>> toDelete;
  final List<String> errors;

  const SyncPlan({
    required this.toCreate,
    required this.toUpdate,
    required this.toSkip,
    required this.toDelete,
    required this.errors,
  });
}

class ToCreateEntry {
  final Event sourceEvent;
  final String? sourceInstanceId;
  final String projectedTitle;
  final String projectedDescription;
  final DateTime projectedStart;
  final DateTime projectedEnd;
  final bool projectedAllDay;

  /// Set when this creation repairs a mapping whose target event no longer
  /// exists: the dead target's ID, removed from the created-events table
  /// after the replacement is created (the mapping row itself is replaced
  /// via the UNIQUE constraint).
  final String? staleCreatedEventId;

  /// The stale mapping row's id for a repair creation. Removed explicitly
  /// after the replacement is created, because a NULL instance id defeats
  /// the mapping table's UNIQUE constraint.
  final int? staleMappingId;

  /// When set, an existing target event at the same slot is reused: the
  /// execute phase records the mapping for it instead of creating a new
  /// event.
  final String? adoptedTargetId;

  const ToCreateEntry({
    required this.sourceEvent,
    this.sourceInstanceId,
    required this.projectedTitle,
    required this.projectedDescription,
    required this.projectedStart,
    required this.projectedEnd,
    this.projectedAllDay = false,
    this.staleCreatedEventId,
    this.staleMappingId,
    this.adoptedTargetId,
  });
}

class ToUpdateEntry {
  final Event sourceEvent;
  final Map<String, Object?> mapping;
  final String projectedTitle;

  const ToUpdateEntry({
    required this.sourceEvent,
    required this.mapping,
    required this.projectedTitle,
  });
}

class SyncEngine {
  final CalendarService _calendarService;
  final MappingDatabase _mappingDb;

  SyncEngine(this._calendarService, this._mappingDb);

  Future<SyncResult> runSync({
    required String profileId,
    required String sourceCalendarId,
    required String targetCalendarId,
    required String syncEventName,
    int syncWindowDays = 30,
    bool copyDescription = false,
    bool copyLocation = false,
    bool omitSourceTitle = false,
  }) async {
    // Serialize per-profile cycles across all entry points (manual,
    // periodic, reactive). A contended run skips the cycle; a stale lock
    // (killed run) is forced by the lock itself.
    final lockAcquired = await _mappingDb.acquireLock(profileId);
    if (!lockAcquired) {
      return SyncResult(
        synced: UnmodifiableListView([]),
        skipped: UnmodifiableListView([]),
        deleted: UnmodifiableListView([]),
        updated: UnmodifiableListView([]),
        errors: UnmodifiableListView([]),
      );
    }

    try {
      final plan = await _classify(
        profileId: profileId,
        sourceCalendarId: sourceCalendarId,
        targetCalendarId: targetCalendarId,
        syncEventName: syncEventName,
        syncWindowDays: syncWindowDays,
        copyDescription: copyDescription,
        omitSourceTitle: omitSourceTitle,
      );

      if (plan.errors.isNotEmpty) {
        return SyncResult(
          synced: UnmodifiableListView([]),
          skipped: UnmodifiableListView([]),
          deleted: UnmodifiableListView([]),
          updated: UnmodifiableListView([]),
          errors: UnmodifiableListView(plan.errors),
        );
      }

      final result = await _execute(
        plan: plan,
        profileId: profileId,
        sourceCalendarId: sourceCalendarId,
        targetCalendarId: targetCalendarId,
        syncEventName: syncEventName,
        copyDescription: copyDescription,
        copyLocation: copyLocation,
        omitSourceTitle: omitSourceTitle,
      );

      return result;
    } finally {
      await _mappingDb.releaseLock(profileId);
    }
  }

  Future<SyncPlan> runDryRun({
    required String profileId,
    required String sourceCalendarId,
    required String targetCalendarId,
    required String syncEventName,
    int syncWindowDays = 30,
    bool copyDescription = false,
    bool omitSourceTitle = false,
  }) async {
    return _classify(
      profileId: profileId,
      sourceCalendarId: sourceCalendarId,
      targetCalendarId: targetCalendarId,
      syncEventName: syncEventName,
      syncWindowDays: syncWindowDays,
      copyDescription: copyDescription,
      omitSourceTitle: omitSourceTitle,
    );
  }

  Future<void> _processOrphanMappings({
    required Set<String> sourceInstanceIds,
    required List<Map<String, Object?>> mappings,
    required List<Event> sourceEvents,
    required List<Map<String, Object?>> toDelete,
    required List<String> errors,
  }) async {
    for (final mapping in mappings) {
      final sourceEventId = mapping['source_event_id'] as String;
      final sourceInstanceId = mapping['source_instance_id'] as String?;

      // A mapping is live when its (event_id, instance_id) pair is listed.
      // For non-recurring events instance_id is NULL and the listing key is
      // the event id itself (instanceId == eventId).
      if (sourceInstanceIds.contains(sourceInstanceId ?? sourceEventId)) {
        continue;
      }

      final targetEventId = mapping['target_event_id'] as String;
      try {
        final targetEvent = await _calendarService.getEvent(
          targetEventId,
        );

        if (targetEvent == null) {
          final mappingId = mapping['id'] as int;
          await _mappingDb.deleteMapping(mappingId);
          await _mappingDb.deleteCreatedEvent(
            mapping['target_calendar_id'] as String,
            targetEventId,
          );
          continue;
        }

        if (sourceInstanceId != null) {
          // Occurrence orphan: a target event whose time has already passed
          // is never touched — the occurrence simply aged out of the listing
          // (which starts at now). Only future slots are resolved against
          // the master: a moved or deleted occurrence (master exists) and a
          // deleted series (master gone) both delete the target event for
          // this slot; the fetch also surfaces provider errors here,
          // deferring deletion.
          if (targetEvent.endDate.isBefore(DateTime.now())) {
            continue;
          }
          await _calendarService.getEvent(sourceEventId);
          toDelete.add(mapping);
          continue;
        }

        final threshold = DateTime.now().subtract(const Duration(days: 7));
        if (targetEvent.endDate.isBefore(threshold)) {
          continue;
        }

        final sourceEvent = await _calendarService.getEvent(
          sourceEventId,
        );

        if (sourceEvent != null) {
          sourceEvents.add(sourceEvent);
        } else {
          toDelete.add(mapping);
        }
      } catch (e) {
        errors.add('$sourceEventId: $e');
      }
    }
  }

  Future<SyncPlan> _classify({
    required String profileId,
    required String sourceCalendarId,
    required String targetCalendarId,
    required String syncEventName,
    required int syncWindowDays,
    bool copyDescription = false,
    bool omitSourceTitle = false,
  }) async {
    final toCreate = <ToCreateEntry>[];
    final toUpdate = <ToUpdateEntry>[];
    final toSkip = <Event>[];
    final toDelete = <Map<String, Object?>>[];
    final errors = <String>[];
    final processedIds = <String>{};

    // Canceled instances are deleted-occurrence exceptions. The Android
    // provider still lists them (same instanceId as the original slot), so
    // they must be treated as absent: a canceled occurrence is neither
    // classified nor counted as live when resolving mappings. Otherwise its
    // mapping looks alive, the occurrence is skipped, and the target event
    // is never removed. Tentative/confirmed/none remain real occurrences.
    final sourceEvents = (await _calendarService.listEvents(
      sourceCalendarId,
      end: DateTime.now().add(Duration(days: syncWindowDays)),
    ))
        .where((e) => e.status != EventStatus.canceled)
        .toList();

    final mappings = await _mappingDb.listMappingsForCalendar(
      profileId,
      sourceCalendarId,
    );

    // Legacy migration: mapping rows without source_instance_id whose source
    // event id is a recurring series in the listing point at a recurring
    // target series created before this change. Delete that target event so
    // the occurrences are re-created as independent events (design D4).
    final recurringSeriesIds = sourceEvents
        .where((e) => e.eventId != e.instanceId)
        .map((e) => e.eventId)
        .toSet();
    final activeMappings = <Map<String, Object?>>[];
    for (final mapping in mappings) {
      final isLegacySeries = mapping['source_instance_id'] == null &&
          recurringSeriesIds.contains(mapping['source_event_id']);
      if (isLegacySeries) {
        final targetEventId = mapping['target_event_id'] as String;
        try {
          final targetEvent = await _calendarService.getEvent(targetEventId);
          if (targetEvent == null) {
            final mappingId = mapping['id'] as int;
            await _mappingDb.deleteMapping(mappingId);
            await _mappingDb.deleteCreatedEvent(
              mapping['target_calendar_id'] as String,
              targetEventId,
            );
            continue;
          }
          toDelete.add(mapping);
        } catch (e) {
          errors.add('${mapping['source_event_id']}: $e');
        }
      } else {
        activeMappings.add(mapping);
      }
    }

    final sourceInstanceIds = sourceEvents.map((e) => e.instanceId).toSet();

    await _processOrphanMappings(
      sourceInstanceIds: sourceInstanceIds,
      mappings: activeMappings,
      sourceEvents: sourceEvents,
      toDelete: toDelete,
      errors: errors,
    );

    // One target listing and one mapping read per cycle, shared by adoption
    // (during classification) and the sweep (after it). The listing range is a
    // superset of every source occurrence's slot.
    var targetEvents = <Event>[];
    var targetMappings = <Map<String, Object?>>[];
    try {
      targetEvents = await _calendarService.listEvents(
        targetCalendarId,
        start: DateTime.now().subtract(sweepLookback),
        end: DateTime.now().add(Duration(days: syncWindowDays)),
      );
      targetMappings = await _mappingDb.listMappingsForTarget(
        targetCalendarId,
      );
    } catch (e) {
      errors.add('target listing: $e');
    }
    final referencedTargetIds = targetMappings
        .map((m) => m['target_event_id'] as String?)
        .whereType<String>()
        .toSet();

    final claimedTargetIds = <String>{};

    for (final event in sourceEvents) {
      final eventId = event.eventId;
      final instanceId = event.instanceId;
      final isInstance = eventId != instanceId;

      if (processedIds.contains(instanceId)) {
        continue;
      }
      processedIds.add(instanceId);
      await _classifySingle(
        event: event,
        sourceInstanceId: isInstance ? instanceId : null,
        toCreate: toCreate,
        toUpdate: toUpdate,
        toSkip: toSkip,
        errors: errors,
        profileId: profileId,
        sourceCalendarId: sourceCalendarId,
        targetCalendarId: targetCalendarId,
        syncEventName: syncEventName,
        mappings: mappings,
        copyDescription: copyDescription,
        omitSourceTitle: omitSourceTitle,
        targetEvents: targetEvents,
        referencedTargetIds: referencedTargetIds,
        claimedTargetIds: claimedTargetIds,
      );
    }

    await _classifyTargetSweep(
      targetCalendarId: targetCalendarId,
      targetEvents: targetEvents,
      targetMappings: targetMappings,
      sourceEvents: sourceEvents,
      toDelete: toDelete,
      errors: errors,
    );

    return SyncPlan(
      toCreate: toCreate,
      toUpdate: toUpdate,
      toSkip: toSkip,
      toDelete: toDelete,
      errors: errors,
    );
  }

  /// Target garbage collection: lists the target calendar (sweep lookback
  /// through the sync window) and classifies events that carry the sync
  /// marker but are referenced by no mapping row of any profile. These are
  /// leftovers of transient failures — adapter-restored phantoms under
  /// fresh event IDs, failed update deletions, concurrent-run losers —
  /// and are swept so every failure converges on the next cycle. The
  /// listing happens before this cycle's own creations exist, so
  /// same-cycle creations are never swept.
  Future<void> _classifyTargetSweep({
    required String targetCalendarId,
    required List<Event> targetEvents,
    required List<Map<String, Object?>> targetMappings,
    required List<Event> sourceEvents,
    required List<Map<String, Object?>> toDelete,
    required List<String> errors,
  }) async {
    try {
      // Live source keys after orphan resolution: occurrences are keyed by
      // instanceId, non-recurring events (and masters) by eventId. A
      // mapping whose key is not here points at a source that no longer
      // exists, so it must not protect its target.
      final liveInstanceIds = <String>{};
      final liveEventIds = <String>{};
      for (final e in sourceEvents) {
        if (e.eventId != e.instanceId) {
          liveInstanceIds.add(e.instanceId);
        } else {
          liveEventIds.add(e.eventId);
        }
      }

      final protectedIds = <String>{};
      final anyMappedIds = <String>{};
      for (final m in targetMappings) {
        final targetId = m['target_event_id'] as String?;
        if (targetId == null) continue;
        anyMappedIds.add(targetId);
        final instanceId = m['source_instance_id'] as String?;
        final live = instanceId != null
            ? liveInstanceIds.contains(instanceId)
            : liveEventIds.contains(m['source_event_id']);
        if (live) protectedIds.add(targetId);
      }

      final plannedTargetIds = toDelete
          .map((e) => e['target_event_id'] as String?)
          .whereType<String>()
          .toSet();

      for (final event in targetEvents) {
        // Orphan resolution already planned this target: never delete twice.
        if (plannedTargetIds.contains(event.eventId)) {
          continue;
        }
        if (protectedIds.contains(event.eventId)) {
          continue;
        }
        // Past occurrences are never touched, even behind a dead mapping.
        if (anyMappedIds.contains(event.eventId) &&
            event.endDate.isBefore(DateTime.now())) {
          continue;
        }
        final description = event.description;
        if (description == null || !description.contains(_syncMarker)) {
          continue;
        }
        toDelete.add({
          'sweep': true,
          'source_event_id': event.eventId,
          'target_event_id': event.eventId,
          'target_calendar_id': targetCalendarId,
        });
      }
    } catch (e) {
      errors.add('target sweep: $e');
    }
  }

  String _titleFingerprint(Event event, bool omitSourceTitle) {
    return omitSourceTitle
        ? sha256.convert(event.title.codeUnits).toString()
        : event.title;
  }

  Future<void> _classifySingle({
    required Event event,
    String? sourceInstanceId,
    required List<ToCreateEntry> toCreate,
    required List<ToUpdateEntry> toUpdate,
    required List<Event> toSkip,
    required List<String> errors,
    required String profileId,
    required String sourceCalendarId,
    required String targetCalendarId,
    required String syncEventName,
    required List<Map<String, Object?>> mappings,
    required List<Event> targetEvents,
    required Set<String> referencedTargetIds,
    required Set<String> claimedTargetIds,
    bool copyDescription = false,
    bool omitSourceTitle = false,
  }) async {
    final eventId = event.eventId;

    try {
      final description = event.description;
      if (description != null && description.contains(_syncMarker)) {
        toSkip.add(event);
        return;
      }

      final createdBySync = await _mappingDb.isEventCreatedBySync(
        sourceCalendarId,
        eventId,
      );
      if (createdBySync) {
        toSkip.add(event);
        return;
      }

      final alreadySynced = await _mappingDb.isEventSynced(
        profileId,
        sourceCalendarId,
        eventId,
        sourceInstanceId: sourceInstanceId,
      );

      if (alreadySynced) {
        final mapping = mappings.cast<Map<String, Object?>>().firstWhere(
          (m) =>
              m['source_event_id'] == eventId &&
              m['source_instance_id'] == sourceInstanceId,
          orElse: () => <String, Object?>{},
        );
        if (mapping.isEmpty) {
          toSkip.add(event);
          return;
        }
        final targetEventId = mapping['target_event_id'] as String;

        final targetEvent = await _calendarService.getEvent(
          targetEventId,
        );

        if (targetEvent == null) {
          // Repair: the mapped target event is gone — deleted manually,
          // replaced by an adapter under a new event ID, or lost to a run
          // that died between deleting and recreating. Re-create the
          // target so the mirror converges instead of silently skipping.
          // The mapping row is swapped by the insert's UNIQUE conflict
          // resolution in the execute phase.
          toCreate.add(ToCreateEntry(
            sourceEvent: event,
            sourceInstanceId: sourceInstanceId,
            projectedTitle: syncEventName.isEmpty ? event.title : syncEventName,
            projectedDescription: event.title,
            projectedStart: event.startDate,
            projectedEnd: event.endDate,
            projectedAllDay: event.isAllDay,
            staleCreatedEventId: targetEventId,
            staleMappingId: mapping['id'] as int?,
          ));
          return;
        }

        final timeChanged =
            event.startDate.millisecondsSinceEpoch !=
                    targetEvent.startDate.millisecondsSinceEpoch ||
                event.endDate.millisecondsSinceEpoch !=
                    targetEvent.endDate.millisecondsSinceEpoch;
        final titleFingerprint = _titleFingerprint(event, omitSourceTitle);
        final titleChanged =
            !(targetEvent.description?.contains(titleFingerprint) ?? false);

        if (!timeChanged && !titleChanged) {
          toSkip.add(event);
          return;
        }

        toUpdate.add(ToUpdateEntry(
          sourceEvent: event,
          mapping: Map<String, Object?>.from(mapping),
          projectedTitle: syncEventName.isEmpty ? event.title : syncEventName,
        ));
        return;
      }

      // Adopt an existing target for the same slot before creating a new
      // one: instance identities are unstable, so a target created for this
      // occurrence may already exist under a different source instance ID.
      final fingerprint = _titleFingerprint(event, omitSourceTitle);
      Event? adopted;
      for (final candidate in targetEvents) {
        if (claimedTargetIds.contains(candidate.eventId)) continue;
        if (referencedTargetIds.contains(candidate.eventId)) continue;
        if (candidate.startDate.millisecondsSinceEpoch !=
            event.startDate.millisecondsSinceEpoch) {
          continue;
        }
        if (candidate.endDate.millisecondsSinceEpoch !=
            event.endDate.millisecondsSinceEpoch) {
          continue;
        }
        final candidateDescription = candidate.description;
        if (candidateDescription == null ||
            !candidateDescription.contains(_syncMarker)) {
          continue;
        }
        if (!candidateDescription.contains(fingerprint)) continue;
        adopted = candidate;
        break;
      }
      if (adopted != null) {
        claimedTargetIds.add(adopted.eventId);
      }

      toCreate.add(ToCreateEntry(
        sourceEvent: event,
        sourceInstanceId: sourceInstanceId,
        projectedTitle: syncEventName.isEmpty ? event.title : syncEventName,
        projectedDescription: event.title,
        projectedStart: event.startDate,
        projectedEnd: event.endDate,
        projectedAllDay: event.isAllDay,
        adoptedTargetId: adopted?.eventId,
      ));
    } catch (e) {
      errors.add('$eventId: $e');
    }
  }

  Future<SyncResult> _execute({
    required SyncPlan plan,
    required String profileId,
    required String sourceCalendarId,
    required String targetCalendarId,
    required String syncEventName,
    required bool copyDescription,
    required bool copyLocation,
    required bool omitSourceTitle,
  }) async {
    final synced = <String>[];
    final skipped = <String>[];
    final deleted = <String>[];
    final updated = <String>[];
    final errors = <String>[];

    for (final entry in plan.toDelete) {
      // Mapping orphans carry a mapping row id; sweep entries have none —
      // there is no mapping to remove, only the event and any stale
      // created-events row.
      final mappingId = entry['id'] as int?;
      final sourceEventId = entry['source_event_id'] as String;
      final targetEventId = entry['target_event_id'] as String;
      final targetCalId = entry['target_calendar_id'] as String;

      try {
        final deleteResult = await _calendarService.deleteEvent(targetEventId);

        if (!deleteResult.success) {
          errors.add('$sourceEventId: deleteEvent failed');
          continue;
        }

        if (mappingId != null) {
          await _mappingDb.deleteMapping(mappingId);
        }
        await _mappingDb.deleteCreatedEvent(targetCalId, targetEventId);
        deleted.add(sourceEventId);
      } catch (e) {
        errors.add('$sourceEventId: delete failed: $e');
      }
    }

    for (final entry in plan.toCreate) {
      final event = entry.sourceEvent;
      final eventId = event.eventId;

      try {
        // Adoption reuses an existing target: only the mapping and the
        // created-events row are recorded, no event is created.
        if (entry.adoptedTargetId != null) {
          await _mappingDb.insertMapping(
            profileId: profileId,
            sourceCalendarId: sourceCalendarId,
            sourceEventId: eventId,
            sourceInstanceId: entry.sourceInstanceId,
            targetCalendarId: targetCalendarId,
            targetEventId: entry.adoptedTargetId!,
            syncedAt: DateTime.now().toIso8601String(),
          );
          await _mappingDb.insertCreatedEvent(
            targetCalendarId,
            entry.adoptedTargetId!,
          );
          synced.add(eventId);
          continue;
        }

        final targetEventId = await _calendarService.createEvent(
          targetCalendarId,
          entry.projectedTitle,
          entry.projectedStart,
          entry.projectedEnd,
          description: buildDescription(
            event.title,
            event.description,
            copyDescription,
            omitSourceTitle: omitSourceTitle,
          ),
          isAllDay: entry.projectedAllDay,
          location: copyLocation ? event.location : null,
        );

        if (targetEventId == null) {
          errors.add('$eventId: failed to create');
          continue;
        }

        // Repair creations swap a stale created-events entry for the dead
        // target; plain creations have no stale ID. The stale mapping row is
        // removed explicitly for the same NULL-uniqueness reason as updates.
        if (entry.staleMappingId != null) {
          await _mappingDb.deleteMapping(entry.staleMappingId!);
        }
        if (entry.staleCreatedEventId != null) {
          await _mappingDb.deleteCreatedEvent(
            targetCalendarId,
            entry.staleCreatedEventId!,
          );
        }

        await _mappingDb.insertMapping(
          profileId: profileId,
          sourceCalendarId: sourceCalendarId,
          sourceEventId: eventId,
          sourceInstanceId: entry.sourceInstanceId,
          targetCalendarId: targetCalendarId,
          targetEventId: targetEventId,
          syncedAt: DateTime.now().toIso8601String(),
        );

        await _mappingDb.insertCreatedEvent(
          targetCalendarId,
          targetEventId,
        );

        synced.add(eventId);
      } catch (e) {
        errors.add('$eventId: $e');
      }
    }

    for (final entry in plan.toUpdate) {
      final event = entry.sourceEvent;
      final eventId = event.eventId;
      final mapping = entry.mapping;
      final targetEventId = mapping['target_event_id'] as String;
      final targetCalId = mapping['target_calendar_id'] as String;
      final sourceInstanceId = mapping['source_instance_id'] as String?;

      try {
        // Delete the old target first: a failed deletion defers the
        // replacement to the next cycle (the old mapping stands, nothing
        // is duplicated), and a crash between the two steps is repaired by
        // the missing-target path on the next cycle.
        final deleteResult =
            await _calendarService.deleteEvent(targetEventId);

        if (!deleteResult.success) {
          errors.add('$eventId: failed to delete old target event');
          continue;
        }

        await _mappingDb.deleteCreatedEvent(targetCalId, targetEventId);

        final newTargetEventId = await _calendarService.createEvent(
          targetCalId,
          entry.projectedTitle,
          event.startDate,
          event.endDate,
          description: buildDescription(
            event.title,
            event.description,
            copyDescription,
            omitSourceTitle: omitSourceTitle,
          ),
          isAllDay: event.isAllDay,
          location: copyLocation ? event.location : null,
        );

        if (newTargetEventId == null) {
          errors.add('$eventId: failed to create replacement');
          continue;
        }

        // Remove the old mapping row explicitly: for non-recurring events the
        // NULL instance id makes the UNIQUE constraint (and thus REPLACE)
        // ineffective, so relying on the insert alone would leave the stale
        // row pointing at the deleted target - the row the next lookup finds.
        final oldMappingId = mapping['id'] as int?;
        if (oldMappingId != null) {
          await _mappingDb.deleteMapping(oldMappingId);
        }

        await _mappingDb.insertMapping(
          profileId: profileId,
          sourceCalendarId: sourceCalendarId,
          sourceEventId: eventId,
          sourceInstanceId: sourceInstanceId,
          targetCalendarId: targetCalId,
          targetEventId: newTargetEventId,
          syncedAt: DateTime.now().toIso8601String(),
        );

        await _mappingDb.insertCreatedEvent(
          targetCalId,
          newTargetEventId,
        );

        updated.add(eventId);
      } catch (e) {
        errors.add('$eventId: $e');
      }
    }

    for (final event in plan.toSkip) {
      skipped.add(event.eventId);
    }

    errors.addAll(plan.errors);

    return SyncResult(
      synced: UnmodifiableListView(synced),
      skipped: UnmodifiableListView(skipped),
      deleted: UnmodifiableListView(deleted),
      updated: UnmodifiableListView(updated),
      errors: UnmodifiableListView(errors),
    );
  }
}

class SyncResult {
  final UnmodifiableListView<String> synced;
  final UnmodifiableListView<String> skipped;
  final UnmodifiableListView<String> deleted;
  final UnmodifiableListView<String> updated;
  final UnmodifiableListView<String> errors;

  const SyncResult({
    required this.synced,
    required this.skipped,
    required this.deleted,
    required this.updated,
    required this.errors,
  });
}
