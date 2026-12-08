import 'package:flutter_test/flutter_test.dart';
import 'package:agy_go/agy_bridge.dart';

void main() {
  test('AgyStatus.fromMap parses installed tools', () {
    final s = AgyStatus.fromMap({
      'hasBinary': true,
      'hasToken': false,
      'homeDir': '/data',
      'defaultWorkspace': '/sdcard',
      'tools': ['node', 'python'],
    });
    expect(s.tools, ['node', 'python']);
  });

  test('AgyStatus.fromMap defaults tools to empty', () {
    final s = AgyStatus.fromMap({'hasBinary': true});
    expect(s.tools, isEmpty);
  });
}
