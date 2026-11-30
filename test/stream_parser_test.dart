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

  test('parseStreamLine parses agy result error', () {
    final res = parseStreamLine(
      '{"event":"result","result":{"status":"ERROR","response":"","error":"bad model"}}',
    );
    expect(res.finalResponse, '> **Error:** bad model');
    expect(res.toolStatus, '');
  });

  test('parseModelsOutput parses agy models table', () {
    final models = parseModelsOutput(
      'gemini-4-hydrogen-medium  Gemini 4 Hydrogen (Medium)\nclaude-sonnet-4-6  Claude Sonnet 4.6 (Thinking)\n',
    );
    expect(models.length, 2);
    expect(models.first.id, 'gemini-4-hydrogen-medium');
    expect(models.first.label, 'Gemini 4 Hydrogen (Medium)');
  });
}
