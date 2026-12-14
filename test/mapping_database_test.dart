import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';
import 'package:calendar_sync/sync/mapping_database.dart';
import 'package:calendar_sync/sync/database_provider.dart';
import 'test_helpers.dart';

void main() {
  DatabaseProvider.setTestPath('test_mapping.db');
  initTestDb();  late MappingDatabase mappingDb;
  late Database db;

  setUp(() async {
    mappingDb = MappingDatabase();
    db = await mappingDb.database;

    await db.delete('sync_status');
    await db.delete('sync_mappings');
    await db.delete('sync_locks');
  });

  group('Status history', () {
    test('insertStatus with profileId persists correctly', () async {
      await mappingDb.insertStatus(
        profileId: 'prof-1',
        timestamp: '2026-06-17T10:00:00',
        synced: 3, deleted: 1, skipped: 2, updated: 0, errors: 0,
      );

      final history = await mappingDb.getStatusHistory();
      expect(history.length, 1);
      expect(history.first['profile_id'], 'prof-1');
      expect(history.first['synced'], 3);
      expect(history.first['deleted'], 1);
    });

    test('getStatusHistory filtered by profileId returns only that profile', () async {
      await mappingDb.insertStatus(
        profileId: 'prof-A', timestamp: '2026-06-17T10:00:00',
        synced: 1, deleted: 0, skipped: 0, updated: 0, errors: 0,
      );
      await mappingDb.insertStatus(
        profileId: 'prof-B', timestamp: '2026-06-17T11:00:00',
        synced: 5, deleted: 0, skipped: 0, updated: 0, errors: 0,
      );

      final filtered = await mappingDb.getStatusHistory(profileId: 'prof-A');
      expect(filtered.length, 1);
      expect(filtered.first['profile_id'], 'prof-A');
    });

    test('getStatusHistory without filter returns all profiles', () async {
      await mappingDb.insertStatus(
        profileId: 'prof-A', timestamp: '2026-06-17T10:00:00',
        synced: 1, deleted: 0, skipped: 0, updated: 0, errors: 0,
      );
      await mappingDb.insertStatus(
        profileId: 'prof-B', timestamp: '2026-06-17T11:00:00',
        synced: 2, deleted: 0, skipped: 0, updated: 0, errors: 0,
      );

      final all = await mappingDb.getStatusHistory();
      expect(all.length, 2);
    });

    test('status capped at 20 rows per profile', () async {
      for (int i = 0; i < 25; i++) {
        await mappingDb.insertStatus(
          profileId: 'prof-1', timestamp: '2026-06-17T$i:00:00',
          synced: 1, deleted: 0, skipped: 0, updated: 0, errors: 0,
        );
      }

      final history = await mappingDb.getStatusHistory(profileId: 'prof-1');
      expect(history.length, 20);
    });

    test('status cap is per-profile, not global', () async {
      for (int i = 0; i < 25; i++) {
        await mappingDb.insertStatus(
          profileId: 'prof-A', timestamp: '2026-06-17T${i}A:00:00',
          synced: 1, deleted: 0, skipped: 0, updated: 0, errors: 0,
        );
        await mappingDb.insertStatus(
          profileId: 'prof-B', timestamp: '2026-06-17T${i}B:00:00',
          synced: 1, deleted: 0, skipped: 0, updated: 0, errors: 0,
        );
      }

      final historyA = await mappingDb.getStatusHistory(profileId: 'prof-A');
      final historyB = await mappingDb.getStatusHistory(profileId: 'prof-B');

      expect(historyA.length, 20);
      expect(historyB.length, 20);
    });

    test('error messages persist in error_details', () async {
      await mappingDb.insertStatus(
        profileId: 'prof-1', timestamp: '2026-12-14T10:00:00',
        synced: 1, deleted: 0, skipped: 0, updated: 0, errors: 2,
        errorMessages: ['tgt-1: failed to delete', 'target sweep: boom'],
      );

      final history = await mappingDb.getStatusHistory(profileId: 'prof-1');
      expect(history.first['error_details'],
          'tgt-1: failed to delete\ntarget sweep: boom');
    });

    test('error_details is null when there are no errors', () async {
      await mappingDb.insertStatus(
        profileId: 'prof-1', timestamp: '2026-12-14T10:00:00',
        synced: 1, deleted: 0, skipped: 0, updated: 0, errors: 0,
      );

      final history = await mappingDb.getStatusHistory(profileId: 'prof-1');
      expect(history.first['error_details'], isNull);
    });

    test('oversized error details are capped', () async {
      await mappingDb.insertStatus(
        profileId: 'prof-1', timestamp: '2026-12-14T10:00:00',
        synced: 0, deleted: 0, skipped: 0, updated: 0, errors: 1,
        errorMessages: ['x' * 5000],
      );

      final history = await mappingDb.getStatusHistory(profileId: 'prof-1');
      final details = history.first['error_details'] as String;
      expect(details.length, MappingDatabase.maxErrorDetailsLength);
    });

    test('rows written without error_details read back null', () async {
      await db.insert('sync_status', {
        'profile_id': 'prof-1',
        'timestamp': '2026-12-14T09:00:00',
        'synced': 1, 'deleted': 0, 'skipped': 0, 'updated': 0, 'errors': 1,
      });

      final history = await mappingDb.getStatusHistory(profileId: 'prof-1');
      expect(history.first['error_details'], isNull);
    });
  });

  group('Per-instance mappings', () {
    Future<void> insert(String profileId, String sourceEventId,
        {String? sourceInstanceId, String? targetEventId}) async {
      await mappingDb.insertMapping(
        profileId: profileId,
        sourceCalendarId: 'cal-a',
        sourceEventId: sourceEventId,
        sourceInstanceId: sourceInstanceId,
        targetCalendarId: 'cal-b',
        targetEventId: targetEventId ?? 'tgt-$sourceEventId-${sourceInstanceId ?? 'x'}',
        syncedAt: '2026-06-17T10:00:00',
      );
    }

    test('insertMapping stores source_instance_id for occurrences', () async {
      await insert('prof-1', '100', sourceInstanceId: '100@t1');

      final rows = await mappingDb.listMappingsForCalendar('prof-1', 'cal-a');
      expect(rows, hasLength(1));
      expect(rows.first['source_event_id'], '100');
      expect(rows.first['source_instance_id'], '100@t1');
    });

    test('insertMapping stores null instance id for non-recurring events', () async {
      await insert('prof-1', 'src-1');

      final rows = await mappingDb.listMappingsForCalendar('prof-1', 'cal-a');
      expect(rows, hasLength(1));
      expect(rows.first['source_instance_id'], isNull);
    });

    test('two occurrences of the same series map independently', () async {
      await insert('prof-1', '100', sourceInstanceId: '100@t1');
      await insert('prof-1', '100', sourceInstanceId: '100@t2');

      final rows = await mappingDb.listMappingsForCalendar('prof-1', 'cal-a');
      expect(rows, hasLength(2));
    });

    test('non-recurring mapping keeps a single newest row', () async {
      await insert('prof-1', 'src-1', targetEventId: 'tgt-old');
      await insert('prof-1', 'src-1', targetEventId: 'tgt-new');

      final rows = await mappingDb.listMappingsForCalendar('prof-1', 'cal-a');
      expect(rows, hasLength(1));
      expect(rows.first['target_event_id'], 'tgt-new');
    });

    test('listMappingsForCalendar returns the newest row first', () async {
      await insert('prof-1', '100', sourceInstanceId: '100@t1');
      await insert('prof-1', '100', sourceInstanceId: '100@t2');

      final rows = await mappingDb.listMappingsForCalendar('prof-1', 'cal-a');
      expect(rows.map((r) => r['source_instance_id']), ['100@t2', '100@t1']);
    });

    test('same instance twice is prevented by the UNIQUE constraint', () async {
      await insert('prof-1', '100', sourceInstanceId: '100@t1');
      await insert('prof-1', '100', sourceInstanceId: '100@t1');

      final rows = await mappingDb.listMappingsForCalendar('prof-1', 'cal-a');
      expect(rows, hasLength(1));
    });

    test('isEventSynced distinguishes instances of the same series', () async {
      await insert('prof-1', '100', sourceInstanceId: '100@t1');

      expect(
        await mappingDb.isEventSynced('prof-1', 'cal-a', '100',
            sourceInstanceId: '100@t1'),
        isTrue,
      );
      expect(
        await mappingDb.isEventSynced('prof-1', 'cal-a', '100',
            sourceInstanceId: '100@t2'),
        isFalse,
      );
      expect(
        await mappingDb.isEventSynced('prof-1', 'cal-a', '100'),
        isFalse,
      );
    });

    test('non-recurring event is still found without instance id', () async {
      await insert('prof-1', 'src-1');

      expect(
        await mappingDb.isEventSynced('prof-1', 'cal-a', 'src-1'),
        isTrue,
      );
    });
  });

  group('Profile locks', () {
    test('fresh lock blocks a second acquire and release clears it', () async {
      expect(await mappingDb.acquireLock('prof-1'), isTrue);
      expect(await mappingDb.acquireLock('prof-1'), isFalse);

      await mappingDb.releaseLock('prof-1');
      expect(await mappingDb.acquireLock('prof-1'), isTrue);
    });

    test('locks are per-profile', () async {
      await mappingDb.acquireLock('prof-1');

      expect(await mappingDb.acquireLock('prof-2'), isTrue);
    });

    test('stale lock is treated as abandoned and forced', () async {
      await db.insert('sync_locks', {
        'profile_id': 'prof-1',
        'acquired_at': DateTime(2020, 1, 1).toIso8601String(),
      });

      expect(await mappingDb.acquireLock('prof-1'), isTrue);
    });

    test('unparseable timestamp is treated as stale and forced', () async {
      await db.insert('sync_locks', {
        'profile_id': 'prof-1',
        'acquired_at': 'not-a-date',
      });

      expect(await mappingDb.acquireLock('prof-1'), isTrue);
    });

    test('concurrent acquires yield exactly one winner', () async {
      final results = await Future.wait([
        mappingDb.acquireLock('prof-1'),
        mappingDb.acquireLock('prof-1'),
        mappingDb.acquireLock('prof-1'),
      ]);

      expect(results.where((r) => r).length, 1);
    });
  });

  group('Mappings by target calendar', () {
    Future<void> insertIntoTarget(String profileId, String targetEventId,
        {required String targetCalendarId}) async {
      await mappingDb.insertMapping(
        profileId: profileId,
        sourceCalendarId: 'cal-a',
        sourceEventId: 'src-$targetEventId',
        targetCalendarId: targetCalendarId,
        targetEventId: targetEventId,
        syncedAt: '2026-12-14T10:00:00',
      );
    }

    test('returns mapping rows from all profiles targeting the calendar',
        () async {
      await insertIntoTarget('prof-1', 'tgt-1', targetCalendarId: 'cal-b');
      await insertIntoTarget('prof-2', 'tgt-2', targetCalendarId: 'cal-b');
      await insertIntoTarget('prof-1', 'tgt-3', targetCalendarId: 'cal-c');

      final rows = await mappingDb.listMappingsForTarget('cal-b');
      expect(rows, hasLength(2));
      expect(
        rows.map((r) => r['profile_id']).toSet(),
        {'prof-1', 'prof-2'},
      );
    });

    test('empty result for a calendar with no mappings', () async {
      expect(await mappingDb.listMappingsForTarget('cal-none'), isEmpty);
    });
  });

  group('Non-recurring uniqueness migration (v12)', () {
    late Database raw;

    setUp(() async {
      raw = await databaseFactory.openDatabase(inMemoryDatabasePath);
      await raw.execute('''
        CREATE TABLE sync_mappings (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          profile_id TEXT NOT NULL DEFAULT '',
          source_calendar_id TEXT NOT NULL,
          source_event_id TEXT NOT NULL,
          source_instance_id TEXT,
          target_calendar_id TEXT NOT NULL,
          target_event_id TEXT NOT NULL,
          synced_at TEXT NOT NULL,
          canonical_time TEXT,
          UNIQUE(profile_id, source_calendar_id, source_event_id, source_instance_id)
        )
      ''');
    });

    tearDown(() async {
      await raw.close();
    });

    Future<void> insertRaw(String targetId, {String? instanceId}) async {
      await raw.insert('sync_mappings', {
        'profile_id': 'p1',
        'source_calendar_id': 'c1',
        'source_event_id': 'e1',
        'source_instance_id': instanceId,
        'target_calendar_id': 'c2',
        'target_event_id': targetId,
        'synced_at': 't',
      });
    }

    test('dedupe keeps the newest row and the index rejects a second NULL key',
        () async {
      await insertRaw('tgt-1');
      await insertRaw('tgt-2');
      await insertRaw('tgt-3');
      await insertRaw('occ-1', instanceId: 'e1@100');

      await raw.execute(DatabaseProvider.dedupeNonRecurringMappings);
      await raw.execute(DatabaseProvider.createNonRecurringUniqueIndex);

      final rows =
          await raw.query('sync_mappings', where: 'source_instance_id IS NULL');
      expect(rows, hasLength(1));
      expect(rows.first['target_event_id'], 'tgt-3');

      // Occurrence rows are untouched by the dedupe.
      final occ = await raw.query('sync_mappings',
          where: 'source_instance_id IS NOT NULL');
      expect(occ, hasLength(1));

      await expectLater(
        insertRaw('tgt-4'),
        throwsA(isA<DatabaseException>()),
      );
    });
  });

}
