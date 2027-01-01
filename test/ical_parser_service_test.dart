import 'package:flutter_test/flutter_test.dart';
import 'package:carpool_coordinator/services/ical_parser_service.dart';

void main() {
  group('IcalParserService Tests', () {
    test('Parses single non-recurring VEVENT without fabricating repeats', () {
      const icalSample = '''
BEGIN:VCALENDAR
VERSION:2.0
BEGIN:VEVENT
UID:evt_101
SUMMARY:U10 Soccer Practice
DTSTART:20231027T163000Z
DTEND:20231027T180000Z
END:VEVENT
END:VCALENDAR
''';

      final events = IcalParserService.parseIcalContent(icalSample, 'sched_soccer');

      expect(events.length, equals(1));
      expect(events.first.id, equals('evt_101'));
      expect(events.first.title, equals('U10 Soccer Practice'));
      expect(events.first.scheduleId, equals('sched_soccer'));
      expect(events.first.startTime, equals(DateTime.utc(2023, 10, 27, 16, 30).millisecondsSinceEpoch));
      expect(events.first.endTime, equals(DateTime.utc(2023, 10, 27, 18, 0).millisecondsSinceEpoch));
    });

    test('Expands RRULE:FREQ=WEEKLY with COUNT accurately', () {
      const icalSample = '''
BEGIN:VCALENDAR
VERSION:2.0
BEGIN:VEVENT
UID:evt_weekly
SUMMARY:Weekly Practice
DTSTART:20231027T163000Z
DTEND:20231027T180000Z
RRULE:FREQ=WEEKLY;COUNT=3
END:VEVENT
END:VCALENDAR
''';

      final events = IcalParserService.parseIcalContent(icalSample, 'sched_soccer');

      expect(events.length, equals(3));
      expect(events[0].startTime, equals(DateTime.utc(2023, 10, 27, 16, 30).millisecondsSinceEpoch));
      expect(events[1].startTime, equals(DateTime.utc(2023, 11, 3, 16, 30).millisecondsSinceEpoch));
      expect(events[2].startTime, equals(DateTime.utc(2023, 11, 10, 16, 30).millisecondsSinceEpoch));
    });

    test('Caps unbounded RRULE:FREQ=WEEKLY to 4 occurrences', () {
      const icalSample = '''
BEGIN:VCALENDAR
VERSION:2.0
BEGIN:VEVENT
UID:evt_unbounded
SUMMARY:Open Practice
DTSTART:20231027T163000Z
DTEND:20231027T180000Z
RRULE:FREQ=WEEKLY
END:VEVENT
END:VCALENDAR
''';

      final events = IcalParserService.parseIcalContent(icalSample, 'sched_soccer');
      expect(events.length, equals(4));
    });
  });
}
