import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';
import '../settings/profile_service.dart';
import '../sync/mapping_database.dart';
import '../sync/sync_engine.dart';
import '../sync/sync_status_logger.dart';
import '../calendar/calendar_service.dart';
import '../permissions/permission_service.dart';
import '../subscriptions/entitlement.dart';
import '../subscriptions/subscription_service.dart';

@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((taskName, inputData) async {
    try {
      final profileService = ProfileService();
      final profiles = await profileService.listEnabledProfiles();

      if (profiles.isEmpty) {
        await _signalDone();
        return true;
      }

      final permService = PermissionService();
      if (!await permService.areCalendarPermissionsGranted) {
        await _signalDone();
        return true;
      }

      final prefs = await SharedPreferences.getInstance();

      final lastCheckStr = prefs.getString(lastEntitlementCheckKey);
      final lastCheck = lastCheckStr != null ? DateTime.tryParse(lastCheckStr) : null;
      final shouldRefresh = lastCheck == null ||
          DateTime.now().difference(lastCheck).inHours >= 24;

      bool isSubscribed;
      if (shouldRefresh) {
        isSubscribed = await queryBackgroundEntitlement();
        await prefs.setBool(subscriptionEntitledKey, isSubscribed);
        await prefs.setString(
            lastEntitlementCheckKey, DateTime.now().toIso8601String());
      } else {
        isSubscribed = prefs.getBool(subscriptionEntitledKey) ?? true;
      }

      final engine = SyncEngine(CalendarService(), MappingDatabase());

      for (int i = 0; i < profiles.length; i++) {
        final profile = profiles[i];

        if (!canProfileSync(isSubscribed, i)) {
          continue;
        }

        final sourceId = profile.sourceCalendarId;
        final targetId = profile.targetCalendarId;
        final syncName = profile.eventName.trim();

        if (sourceId == null || targetId == null || profile.intervalMinutes <= 0) {
          continue;
        }

        try {
          final result = await engine.runSync(
            profileId: profile.id,
            sourceCalendarId: sourceId,
            targetCalendarId: targetId,
            syncEventName: syncName,
            syncWindowDays: profile.syncWindowDays,
            copyDescription: profile.copyDescription,
            copyLocation: profile.copyLocation,
            omitSourceTitle: profile.omitSourceTitle,
          );

          await logSyncResult(MappingDatabase(), profile.id, result);
        } catch (e) {
          await MappingDatabase().insertStatus(
            profileId: profile.id,
            timestamp: DateTime.now().toIso8601String(),
            synced: 0,
            deleted: 0,
            skipped: 0,
            updated: 0,
            errors: 1,
            errorMessages: ['sync failed: $e'],
          );
        }
      }

      await _signalDone();
    } catch (_) {}

    return true;
  });
}

Future<void> _signalDone() async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString('pending_sync_notification', '1');
}
