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

  test('parseStreamLine parses token usage from result event', () {
    final res = parseStreamLine(
      '{"event":"result","result":{"status":"SUCCESS","response":"hi","duration_seconds":9.5,'
      '"num_turns":1,"usage":{"input_tokens":15112,"output_tokens":770,'
      '"thinking_tokens":445,"cache_read_tokens":10383,"total_tokens":15882}}}',
    );
    expect(res.usage, isNotNull);
    expect(res.usage!.input, 15112);
    expect(res.usage!.output, 770);
    expect(res.usage!.thinking, 445);
    expect(res.usage!.total, 15882);
    expect(res.usage!.seconds, 9.5);
  });

  test('parseModelsOutput parses agy models table', () {
    final models = parseModelsOutput(
      'gemini-4-hydrogen-medium  Gemini 4 Hydrogen (Medium)\nclaude-sonnet-4-6  Claude Sonnet 4.6 (Thinking)\n',
    );
    expect(models.length, 2);
    expect(models.first.id, 'gemini-4-hydrogen-medium');
    expect(models.first.label, 'Gemini 4 Hydrogen (Medium)');
  });

  test('parseConversationsOutput parses agy conversations list table', () {
    final convs = parseConversationsOutput(
      'ID                                    SIZE      MODIFIED          STATUS  TITLE\n'
      'a9bc66b7-3afc-423e-b14d-307d431e51d6  384.0 KB  2026-11-09 01:49  idle    Read PRD\n',
    );
    expect(convs.length, 1);
    expect(convs.first.id, 'a9bc66b7-3afc-423e-b14d-307d431e51d6');
    expect(convs.first.title, 'Read PRD');
    expect(convs.first.modified, '2026-11-09 01:49');
  });
}
