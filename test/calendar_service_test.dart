import 'package:calendar_sync/calendar/calendar_service.dart';
import 'package:device_calendar_plus/device_calendar_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockDeviceCalendar extends Mock implements DeviceCalendar {}

void main() {
  late MockDeviceCalendar plugin;
  late CalendarService service;

  setUp(() {
    plugin = MockDeviceCalendar();
    service = CalendarService(plugin: plugin);
  });

  test('custom start is passed through to the plugin listing', () async {
    final start = DateTime(2026, 11, 14, 9, 0);
    final end = DateTime(2026, 12, 14, 9, 0);
    when(() => plugin.listEvents(start, end, calendarIds: ['tgt-cal']))
        .thenAnswer((_) async => <Event>[]);

    await service.listEvents('tgt-cal', start: start, end: end);

    verify(() => plugin.listEvents(start, end, calendarIds: ['tgt-cal']))
        .called(1);
  });

  test('omitted start defaults to now', () async {
    final before = DateTime.now();
    when(() => plugin.listEvents(any(), any(), calendarIds: ['tgt-cal']))
        .thenAnswer((_) async => <Event>[]);

    await service.listEvents('tgt-cal');

    final captured = verify(
      () => plugin.listEvents(captureAny(), any(), calendarIds: ['tgt-cal']),
    ).captured;
    final passedStart = captured.first as DateTime;
    final after = DateTime.now();
    expect(passedStart.isBefore(before.add(const Duration(seconds: 1))), isTrue);
    expect(passedStart.isAfter(after.subtract(const Duration(seconds: 1))), isTrue);
  });

  test('plugin errors surface as an empty list', () async {
    when(() => plugin.listEvents(any(), any(), calendarIds: ['tgt-cal']))
        .thenThrow(const DeviceCalendarException(
      errorCode: DeviceCalendarError.permissionDenied,
      message: 'denied',
    ));

    final events = await service.listEvents('tgt-cal');

    expect(events, isEmpty);
  });

  test('getEvent propagates provider errors instead of returning null',
      () async {
    when(() => plugin.getEvent('evt-1')).thenThrow(
      const DeviceCalendarException(
        errorCode: DeviceCalendarError.unknown,
        message: 'provider failed',
      ),
    );

    await expectLater(service.getEvent('evt-1'), throwsA(anything));
  });

  test('getEvent returns null for a genuinely absent event', () async {
    when(() => plugin.getEvent('evt-missing')).thenAnswer((_) async => null);

    expect(await service.getEvent('evt-missing'), isNull);
  });
}
