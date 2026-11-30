import 'package:flutter_test/flutter_test.dart';
import 'package:agy_go/agy_bridge.dart';

void main() {
  test('parseStreamLine extracts delta and conversationId from JSON', () {
    final res = parseStreamLine('{"delta":"Halo ","conversation_id":"c-123"}');
    expect(res.textDelta, 'Halo ');
    expect(res.conversationId, 'c-123');
  });

  test('parseStreamLine extracts tool_use status', () {
    final res = parseStreamLine('{"type":"tool_use","name":"read_file"}');
    expect(res.toolStatus, 'Menjalankan read_file...');
  });

  test('parseStreamLine falls back to raw text on non-JSON', () {
    final res = parseStreamLine('plain output');
    expect(res.textDelta, 'plain output\n');
  });
}
