import 'package:calendar_sync/sync/sync_status_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, Object?> _entry({
  int synced = 0,
  int errors = 0,
  String? errorDetails,
}) {
  return {
    'profile_id': 'prof-1',
    'timestamp': '2026-12-14T10:30:00',
    'synced': synced,
    'deleted': 0,
    'skipped': 0,
    'updated': 0,
    'errors': errors,
    'error_details': errorDetails,
  };
}

Future<void> _pump(WidgetTester tester, Map<String, Object?> entry) async {
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SyncHistoryTile(entry: entry, profileName: 'Work Sync'),
    ),
  ));
}

void main() {
  testWidgets('entry with error details expands to show them', (tester) async {
    await _pump(
      tester,
      _entry(
        synced: 1,
        errors: 2,
        errorDetails: 'tgt-1: deleteEvent failed\ntarget sweep: boom',
      ),
    );

    expect(find.text('tgt-1: deleteEvent failed\ntarget sweep: boom'),
        findsNothing);

    await tester.tap(find.text('1 synced, 2 errors'));
    await tester.pumpAndSettle();

    expect(find.text('tgt-1: deleteEvent failed\ntarget sweep: boom'),
        findsOneWidget);
  });

  testWidgets('clean entry has no details affordance', (tester) async {
    await _pump(tester, _entry(synced: 3));

    expect(find.byType(ExpansionTile), findsNothing);
    expect(find.text('3 synced'), findsOneWidget);
  });

  testWidgets('errored entry without stored details stays a plain tile',
      (tester) async {
    await _pump(tester, _entry(errors: 1));

    expect(find.byType(ExpansionTile), findsNothing);
    expect(find.text('1 errors'), findsOneWidget);
  });
}
