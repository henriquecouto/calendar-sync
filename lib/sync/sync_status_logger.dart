import 'mapping_database.dart';
import 'sync_engine.dart';

/// Persists a completed sync cycle to the status history, including the
/// error messages so a failure can be diagnosed from the history screen.
Future<void> logSyncResult(
  MappingDatabase db,
  String profileId,
  SyncResult result,
) async {
  await db.insertStatus(
    profileId: profileId,
    timestamp: DateTime.now().toIso8601String(),
    synced: result.synced.length,
    deleted: result.deleted.length,
    skipped: result.skipped.length,
    updated: result.updated.length,
    errors: result.errors.length,
    errorMessages: result.errors,
  );
}
