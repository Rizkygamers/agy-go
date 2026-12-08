import 'package:flutter_test/flutter_test.dart';
import 'package:agy_go/agy_bridge.dart';

void main() {
  test('parseUsageGroups reads groups and buckets', () {
    const raw =
        '{"command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","description":"d","buckets":[{"id":"gemini-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":0.23487477004528046,"reset_time":"2026-12-13T01:51:18Z"},{"id":"gemini-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":1,"reset_time":"2026-12-08T15:27:29Z"}]}]}}}';
    final groups = parseUsageGroups(raw);
    expect(groups.length, 1);
    expect(groups[0].name, 'Gemini Models');
    expect(groups[0].buckets.length, 2);
    expect(groups[0].buckets[0].name, 'Weekly Limit Remaining');
    expect(groups[0].buckets[0].remaining, closeTo(0.2349, 0.001));
    expect(groups[0].buckets[1].remaining, 1.0);
    expect(groups[0].buckets[0].resetTime, '2026-12-13T01:51:18Z');
  });

  test('parseUsageGroups returns empty on non-usage output', () {
    expect(parseUsageGroups('Error: Please sign in'), isEmpty);
  });
}
