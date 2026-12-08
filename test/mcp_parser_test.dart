import 'package:flutter_test/flutter_test.dart';
import 'package:agy_go/agy_bridge.dart';

void main() {
  test('parseMcpList reads the fixed-width table', () {
    const raw = '''NAME       TYPE   STATUS    COMMAND/URL
dummyecho  stdio  enabled   echo hello
api        http   disabled  https://example.com/mcp
''';
    final list = parseMcpList(raw);
    expect(list.length, 2);
    expect(list[0].name, 'dummyecho');
    expect(list[0].type, 'stdio');
    expect(list[0].enabled, isTrue);
    expect(list[0].target, 'echo hello');
    expect(list[1].name, 'api');
    expect(list[1].enabled, isFalse);
    expect(list[1].target, 'https://example.com/mcp');
  });

  test('parseMcpList ignores the "no servers" message', () {
    expect(parseMcpList('No MCP servers configured.'), isEmpty);
  });
}
