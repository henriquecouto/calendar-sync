import 'dart:collection';

import 'package:calendar_sync/sync/mapping_database.dart';
import 'package:calendar_sync/sync/sync_engine.dart';
import 'package:calendar_sync/sync/sync_status_logger.dart';
import 'package:calendar_sync/sync/database_provider.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_helpers.dart';

void main() {
  DatabaseProvider.setTestPath('test_sync_status_logger.db');
  initTestDb();
  late MappingDatabase mappingDb;

  setUp(() async {
    mappingDb = MappingDatabase();
    final db = await mappingDb.database;
    await db.delete('sync_status');
  });

  test('error messages from the result reach the status row', () async {
    final result = SyncResult(
      synced: UnmodifiableListView(['evt-1']),
      skipped: UnmodifiableListView([]),
      deleted: UnmodifiableListView(['tgt-2']),
      updated: UnmodifiableListView([]),
      errors: UnmodifiableListView(
        ['tgt-1: deleteEvent failed', 'target sweep: boom'],
      ),
    );

    await logSyncResult(mappingDb, 'prof-1', result);

    final history = await mappingDb.getStatusHistory(profileId: 'prof-1');
    expect(history, hasLength(1));
    expect(history.first['synced'], 1);
    expect(history.first['deleted'], 1);
    expect(history.first['errors'], 2);
    expect(history.first['error_details'],
        'tgt-1: deleteEvent failed\ntarget sweep: boom');
  });

  test('a clean result stores no details', () async {
    final result = SyncResult(
      synced: UnmodifiableListView([]),
      skipped: UnmodifiableListView([]),
      deleted: UnmodifiableListView([]),
      updated: UnmodifiableListView([]),
      errors: UnmodifiableListView([]),
    );

    await logSyncResult(mappingDb, 'prof-1', result);

    final history = await mappingDb.getStatusHistory(profileId: 'prof-1');
    expect(history.first['error_details'], isNull);
  });
}
