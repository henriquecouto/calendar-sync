import 'package:sqflite/sqflite.dart';
import 'database_provider.dart';

class MappingDatabase {
  static const _tableName = 'sync_mappings';
  static const _columnId = 'id';
  static const _columnProfileId = 'profile_id';
  static const _columnSourceCalendarId = 'source_calendar_id';
  static const _columnSourceEventId = 'source_event_id';
  static const _columnSourceInstanceId = 'source_instance_id';
  static const _columnTargetCalendarId = 'target_calendar_id';
  static const _columnTargetEventId = 'target_event_id';
  static const _columnSyncedAt = 'synced_at';
  static const _columnCanonicalTime = 'canonical_time';

  static const _statusTable = 'sync_status';
  static const _statusId = 'id';
  static const _statusProfileId = 'profile_id';
  static const _statusTimestamp = 'timestamp';
  static const _statusSynced = 'synced';
  static const _statusDeleted = 'deleted';
  static const _statusSkipped = 'skipped';
  static const _statusErrors = 'errors';
  static const _statusUpdated = 'updated';
  static const _statusErrorDetails = 'error_details';

  /// Diagnostics are capped so a pathological cycle cannot bloat a history
  /// row; the history keeps 20 rows per profile.
  static const maxErrorDetailsLength = 2000;

  static const _createdEventsTable = 'sync_created_events';
  static const _ceCalendarId = 'calendar_id';
  static const _ceEventId = 'event_id';

  static const _locksTable = 'sync_locks';
  static const _lockProfileId = 'profile_id';
  static const _lockAcquiredAt = 'acquired_at';

  /// A lock older than this is treated as abandoned (killed run) and may
  /// be forced by the next sync run.
  static const lockStaleness = Duration(minutes: 10);

  final DatabaseProvider _dbProvider;

  MappingDatabase() : _dbProvider = DatabaseProvider();

  Future<Database> get database => _dbProvider.database;

  Future<bool> isEventSynced(
    String profileId,
    String sourceCalendarId,
    String sourceEventId, {
    String? sourceInstanceId,
  }) async {
    final db = await database;
    final instanceClause = sourceInstanceId != null
        ? '$_columnSourceInstanceId = ?'
        : '$_columnSourceInstanceId IS NULL';
    final instanceArgs =
        sourceInstanceId != null ? [sourceInstanceId] : const <Object?>[];
    final result = await db.query(
      _tableName,
      where:
          '$_columnProfileId = ? AND $_columnSourceCalendarId = ? AND $_columnSourceEventId = ? AND $instanceClause',
      whereArgs: [
        profileId,
        sourceCalendarId,
        sourceEventId,
        ...instanceArgs,
      ],
      limit: 1,
    );
    final synced = result.isNotEmpty;
    return synced;
  }

  Future<void> insertMapping({
    required String profileId,
    required String sourceCalendarId,
    required String sourceEventId,
    String? sourceInstanceId,
    required String targetCalendarId,
    required String targetEventId,
    required String syncedAt,
    String? canonicalTime,
  }) async {
    final db = await database;
    await db.insert(
      _tableName,
      {
        _columnProfileId: profileId,
        _columnSourceCalendarId: sourceCalendarId,
        _columnSourceEventId: sourceEventId,
        _columnSourceInstanceId: ?sourceInstanceId,
        _columnTargetCalendarId: targetCalendarId,
        _columnTargetEventId: targetEventId,
        _columnSyncedAt: syncedAt,
        _columnCanonicalTime: ?canonicalTime,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<Map<String, Object?>>> listMappingsForCalendar(
    String profileId,
    String sourceCalendarId,
  ) async {
    final db = await database;
    final result = await db.query(
      _tableName,
      where:
          '$_columnProfileId = ? AND $_columnSourceCalendarId = ?',
      whereArgs: [profileId, sourceCalendarId],
      orderBy: '$_columnId DESC',
    );
    return result;
  }

  Future<void> deleteMapping(int id) async {
    final db = await database;
    await db.delete(
      _tableName,
      where: '$_columnId = ?',
      whereArgs: [id],
    );
  }

  Future<void> insertStatus({
    required String profileId,
    required String timestamp,
    required int synced,
    required int deleted,
    required int skipped,
    required int updated,
    required int errors,
    List<String> errorMessages = const [],
  }) async {
    final db = await database;
    final details = errorMessages.isEmpty
        ? null
        : errorMessages.join('\n');
    await db.insert(_statusTable, {
      _statusProfileId: profileId,
      _statusTimestamp: timestamp,
      _statusSynced: synced,
      _statusDeleted: deleted,
      _statusSkipped: skipped,
      _statusUpdated: updated,
      _statusErrors: errors,
      _statusErrorDetails: details == null
          ? null
          : (details.length > maxErrorDetailsLength
              ? details.substring(0, maxErrorDetailsLength)
              : details),
    });
    final count = (await db.rawQuery(
            'SELECT COUNT(*) AS cnt FROM $_statusTable WHERE $_statusProfileId = ?',
            [profileId]))
        .first['cnt'] as int;
    if (count > 20) {
      final oldest = await db.query(
        _statusTable,
        columns: [_statusId],
        where: '$_statusProfileId = ?',
        whereArgs: [profileId],
        orderBy: '$_statusId ASC',
        limit: count - 20,
      );
      for (final row in oldest) {
        await db.delete(
          _statusTable,
          where: '$_statusId = ?',
          whereArgs: [row[_statusId]],
        );
      }
    }
  }

  Future<List<Map<String, Object?>>> getStatusHistory({
    int limit = 20,
    String? profileId,
  }) async {
    final db = await database;
    if (profileId != null) {
      return db.query(
        _statusTable,
        where: '$_statusProfileId = ?',
        whereArgs: [profileId],
        orderBy: '$_statusId DESC',
        limit: limit,
      );
    }
    return db.query(
      _statusTable,
      orderBy: '$_statusId DESC',
      limit: limit,
    );
  }

  Future<bool> isEventCreatedBySync(
    String calendarId,
    String eventId,
  ) async {
    final db = await database;
    final result = await db.query(
      _createdEventsTable,
      where: '$_ceCalendarId = ? AND $_ceEventId = ?',
      whereArgs: [calendarId, eventId],
      limit: 1,
    );
    final created = result.isNotEmpty;
    return created;
  }

  Future<void> insertCreatedEvent(
    String calendarId,
    String eventId,
  ) async {
    final db = await database;
    await db.insert(
      _createdEventsTable,
      {
        _ceCalendarId: calendarId,
        _ceEventId: eventId,
      },
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
  }

  Future<void> deleteCreatedEvent(
    String calendarId,
    String eventId,
  ) async {
    final db = await database;
    await db.delete(
      _createdEventsTable,
      where: '$_ceCalendarId = ? AND $_ceEventId = ?',
      whereArgs: [calendarId, eventId],
    );
  }

  Future<List<Map<String, Object?>>> listMappingsForProfile(
    String profileId,
  ) async {
    final db = await database;
    return db.query(
      _tableName,
      where: '$_columnProfileId = ?',
      whereArgs: [profileId],
    );
  }

  /// Tries to take the sync lock for [profileId]. Returns true when the
  /// caller may run the profile's sync cycle, false when a fresh lock is
  /// held by another run (foreground, periodic, or reactive). A lock older
  /// than [lockStaleness] is treated as abandoned and is forced.
  ///
  /// Atomic: the insert only wins when no row exists, and the stale path is
  /// a compare-and-swap on the observed timestamp, so two runs racing on
  /// the same profile cannot both proceed.
  Future<bool> acquireLock(String profileId) async {
    final db = await database;
    final now = DateTime.now();
    final nowIso = now.toIso8601String();

    final inserted = await db.insert(
      _locksTable,
      {_lockProfileId: profileId, _lockAcquiredAt: nowIso},
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
    if (inserted != 0) return true;

    final existing = await db.query(
      _locksTable,
      where: '$_lockProfileId = ?',
      whereArgs: [profileId],
      limit: 1,
    );
    if (existing.isEmpty) {
      // Released between the insert attempt and this read: retry once.
      final retried = await db.insert(
        _locksTable,
        {_lockProfileId: profileId, _lockAcquiredAt: nowIso},
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
      return retried != 0;
    }

    final acquiredAtRaw =
        existing.first[_lockAcquiredAt] as String? ?? '';
    final acquiredAt = DateTime.tryParse(acquiredAtRaw);
    final fresh =
        acquiredAt != null && now.difference(acquiredAt) < lockStaleness;
    if (fresh) return false;

    final forced = await db.update(
      _locksTable,
      {_lockAcquiredAt: nowIso},
      where: '$_lockProfileId = ? AND $_lockAcquiredAt = ?',
      whereArgs: [profileId, acquiredAtRaw],
    );
    return forced > 0;
  }

  /// Releases the sync lock for [profileId] after a run completes (or
  /// fails) so subsequent runs can proceed immediately.
  Future<void> releaseLock(String profileId) async {
    final db = await database;
    await db.delete(
      _locksTable,
      where: '$_lockProfileId = ?',
      whereArgs: [profileId],
    );
  }

  /// All mapping rows — across every profile — whose target calendar is
  /// [targetCalendarId]. The target sweep uses this to keep any event that
  /// any profile still maps, including bidirectional setups.
  Future<List<Map<String, Object?>>> listMappingsForTarget(
    String targetCalendarId,
  ) async {
    final db = await database;
    return db.query(
      _tableName,
      where: '$_columnTargetCalendarId = ?',
      whereArgs: [targetCalendarId],
    );
  }
}
