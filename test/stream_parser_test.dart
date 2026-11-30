import 'package:flutter_test/flutter_test.dart';
import 'package:agy_go/agy_bridge.dart';

void main() {
  test('parseStreamLine parses agy init event', () {
    final res = parseStreamLine('{"event":"init","conversation_id":"c-123"}');
    expect(res.conversationId, 'c-123');
    expect(res.toolStatus, 'Sesi siap...');
  });

  test('parseStreamLine parses agy step_update agent_response text_delta', () {
    final res = parseStreamLine(
      '{"event":"step_update","step_update":{"conversation_id":"c-123","state":"ACTIVE","step_type":"agent_response","text_delta":"ok"}}',
    );
    expect(res.textDelta, 'ok');
    expect(res.conversationId, 'c-123');
  });

  test('parseStreamLine parses agy result event', () {
    final res = parseStreamLine(
      '{"event":"result","result":{"conversation_id":"c-123","status":"SUCCESS","response":"ok\\n"}}',
    );
    expect(res.finalResponse, 'ok\n');
    expect(res.toolStatus, '');
  });

  test('parseStreamLine falls back to raw text on non-JSON', () {
    final res = parseStreamLine('plain output');
    expect(res.textDelta, 'plain output\n');
  });
}
