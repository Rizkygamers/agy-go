import 'dart:async';
import 'dart:convert';
import 'package:flutter/services.dart';

class AgyStatus {
  final bool hasBinary;
  final bool hasToken;
  final String homeDir;
  final String defaultWorkspace;
  final List<String> tools;

  const AgyStatus({
    required this.hasBinary,
    required this.hasToken,
    required this.homeDir,
    required this.defaultWorkspace,
    this.tools = const [],
  });

  factory AgyStatus.fromMap(Map<dynamic, dynamic> map) => AgyStatus(
        hasBinary: map['hasBinary'] == true,
        hasToken: map['hasToken'] == true,
        homeDir: (map['homeDir'] as String?) ?? '',
        defaultWorkspace: (map['defaultWorkspace'] as String?) ?? '/sdcard',
        tools: ((map['tools'] as List?) ?? const []).map((e) => e.toString()).toList(),
      );
}

class AgyModel {
  final String id;
  final String label;

  const AgyModel(this.id, this.label);
}

class AgyConversation {
  final String id;
  final String modified;
  final String status;
  final String title;

  const AgyConversation({
    required this.id,
    required this.modified,
    required this.status,
    required this.title,
  });
}

class AgyPlugin {
  final String name;
  final bool enabled;
  final String description;

  const AgyPlugin({
    required this.name,
    required this.enabled,
    this.description = '',
  });
}

class AgyMcp {
  final String name;
  final String type;
  final String status;
  final String target;

  const AgyMcp({
    required this.name,
    required this.type,
    required this.status,
    required this.target,
  });

  bool get enabled => status.toLowerCase() == 'enabled';
}

/// Parses the fixed-width table from `agy mcp list`.
List<AgyMcp> parseMcpList(String raw) {
  final out = <AgyMcp>[];
  final re = RegExp(r'^(\S+)\s{2,}(\S+)\s{2,}(\S+)\s{2,}(.*)$');
  for (final line in raw.split('\n')) {
    final m = re.firstMatch(line.trimRight());
    if (m == null) continue;
    if (m.group(1)!.toUpperCase() == 'NAME') continue;
    out.add(AgyMcp(
      name: m.group(1)!,
      type: m.group(2)!,
      status: m.group(3)!,
      target: m.group(4)!.trim(),
    ));
  }
  return out;
}

class UsageBucket {
  final String name;
  final String window;
  final double remaining; // 0..1
  final String resetTime;
  final String description;

  const UsageBucket({
    required this.name,
    this.window = '',
    required this.remaining,
    this.resetTime = '',
    this.description = '',
  });
}

class UsageGroup {
  final String name;
  final String description;
  final List<UsageBucket> buckets;

  const UsageGroup({required this.name, this.description = '', required this.buckets});
}

/// Parses `agy usage --json` -> `command.data.groups[].buckets[]`.
List<UsageGroup> parseUsageGroups(String raw) {
  try {
    final decoded = jsonDecode(raw);
    final command = (decoded is Map) ? decoded['command'] : null;
    final data = (command is Map) ? command['data'] : null;
    final groups = (data is Map) ? data['groups'] : null;
    if (groups is! List) return [];
    return groups.map((g) {
      final gm = g as Map;
      final buckets = (gm['buckets'] as List? ?? []).map((b) {
        final bm = b as Map;
        return UsageBucket(
          name: (bm['name'] ?? '').toString(),
          window: (bm['window'] ?? '').toString(),
          remaining: ((bm['remaining_fraction'] as num?) ?? 0).toDouble(),
          resetTime: (bm['reset_time'] ?? '').toString(),
          description: (bm['description'] ?? '').toString(),
        );
      }).toList();
      return UsageGroup(
        name: (gm['name'] ?? '').toString(),
        description: (gm['description'] ?? '').toString(),
        buckets: buckets,
      );
    }).toList();
  } catch (_) {
    return [];
  }
}

List<AgyPlugin> parsePluginsOutput(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return [];
  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is! List) return [];
    return decoded.map((item) {
      if (item is Map<String, dynamic>) {
        return AgyPlugin(
          name: (item['name'] ?? item['id'] ?? 'unknown').toString(),
          enabled: item['enabled'] != false,
          description: (item['description'] ?? item['version'] ?? '').toString(),
        );
      }
      return AgyPlugin(name: item.toString(), enabled: true);
    }).toList();
  } catch (_) {
    return [];
  }
}

List<AgyConversation> parseConversationsOutput(String raw) {
  final list = <AgyConversation>[];
  final re = RegExp(
    r'^([0-9a-fA-F-]{36})\s+\S+\s+\S+\s+(\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2})\s+(\S+)\s+(.+)$',
  );
  for (final line in raw.split('\n')) {
    final m = re.firstMatch(line.trim());
    if (m != null) {
      list.add(AgyConversation(
        id: m.group(1)!,
        modified: m.group(2)!,
        status: m.group(3)!,
        title: m.group(4)!.trim(),
      ));
    }
  }
  return list;
}

const List<AgyModel> kDefaultModels = [
  AgyModel('gemini-4-hydrogen-high', 'Gemini 4 Hydrogen (High)'),
  AgyModel('gemini-4-hydrogen-xhigh', 'Gemini 4 Hydrogen (XHigh)'),
  AgyModel('gemini-4-hydrogen-medium', 'Gemini 4 Hydrogen (Medium)'),
  AgyModel('gemini-4-hydrogen-low', 'Gemini 4 Hydrogen (Low)'),
  AgyModel('gemini-3.8-flash-high', 'Gemini 3.8 Flash (High)'),
  AgyModel('gemini-3.8-flash-medium', 'Gemini 3.8 Flash (Medium)'),
  AgyModel('gemini-3.8-flash-low', 'Gemini 3.8 Flash (Low)'),
  AgyModel('claude-sonnet-4-6', 'Claude Sonnet 4.6 (Thinking)'),
  AgyModel('claude-opus-4-6-thinking', 'Claude Opus 4.6 (Thinking)'),
  AgyModel('gpt-oss-120b-medium', 'GPT-OSS 120B (Medium)'),
];

List<AgyModel> parseModelsOutput(String raw) {
  final models = <AgyModel>[];
  for (final line in raw.split('\n')) {
    final clean = line.replaceAll(RegExp(r'\x1B\[[0-9;]*[A-Za-z]'), '').trim();
    if (clean.isEmpty || clean.contains('Fetching available models')) continue;
    final match = RegExp(r'^([a-zA-Z0-9._-]+)\s{2,}(.+)$').firstMatch(clean);
    if (match != null) {
      models.add(AgyModel(match.group(1)!, match.group(2)!.trim()));
    }
  }
  return models.isEmpty ? kDefaultModels : models;
}

class AgyEvent {
  final String type;
  final String data;

  const AgyEvent(this.type, this.data);
}

class TokenUsage {
  final int input;
  final int output;
  final int thinking;
  final int cacheRead;
  final int total;
  final double seconds;
  final int turns;

  const TokenUsage({
    this.input = 0,
    this.output = 0,
    this.thinking = 0,
    this.cacheRead = 0,
    this.total = 0,
    this.seconds = 0,
    this.turns = 0,
  });

  static TokenUsage? fromMap(dynamic raw, {dynamic duration, dynamic turns}) {
    if (raw is! Map) return null;
    int i(String k) => ((raw[k] as num?) ?? 0).toInt();
    return TokenUsage(
      input: i('input_tokens'),
      output: i('output_tokens'),
      thinking: i('thinking_tokens'),
      cacheRead: i('cache_read_tokens'),
      total: i('total_tokens'),
      seconds: ((duration as num?) ?? (raw['duration_seconds'] as num?) ?? 0).toDouble(),
      turns: (turns as num?)?.toInt() ?? i('num_turns'),
    );
  }

  Map<String, dynamic> toJson() => {
        'input': input,
        'output': output,
        'thinking': thinking,
        'cacheRead': cacheRead,
        'total': total,
        'seconds': seconds,
        'turns': turns,
      };

  factory TokenUsage.fromJson(Map<String, dynamic> m) => TokenUsage(
        input: (m['input'] as num?)?.toInt() ?? 0,
        output: (m['output'] as num?)?.toInt() ?? 0,
        thinking: (m['thinking'] as num?)?.toInt() ?? 0,
        cacheRead: (m['cacheRead'] as num?)?.toInt() ?? 0,
        total: (m['total'] as num?)?.toInt() ?? 0,
        seconds: (m['seconds'] as num?)?.toDouble() ?? 0,
        turns: (m['turns'] as num?)?.toInt() ?? 0,
      );
}

class ParsedStreamChunk {
  final String? textDelta;
  final String? finalResponse;
  final String? toolStatus;
  final String? conversationId;
  final TokenUsage? usage;

  const ParsedStreamChunk({
    this.textDelta,
    this.finalResponse,
    this.toolStatus,
    this.conversationId,
    this.usage,
  });
}

/// Parses a single NDJSON line from `agy -p --output-format stream-json`.
ParsedStreamChunk parseStreamLine(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return const ParsedStreamChunk();

  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is! Map<String, dynamic>) {
      return ParsedStreamChunk(textDelta: '$trimmed\n');
    }

    final event = (decoded['event'] as String?) ?? '';
    String? convId = (decoded['conversation_id'] ?? decoded['conversationId']) as String?;

    if (event == 'init') {
      return ParsedStreamChunk(
        toolStatus: 'Sesi siap...',
        conversationId: convId,
      );
    }

    if (event == 'step_update' && decoded['step_update'] is Map<String, dynamic>) {
      final step = decoded['step_update'] as Map<String, dynamic>;
      convId ??= step['conversation_id'] as String?;
      final stepType = (step['step_type'] as String?) ?? '';
      final state = (step['state'] as String?) ?? '';
      final delta = step['text_delta'] as String?;

      if (stepType == 'agent_response') {
        return ParsedStreamChunk(
          textDelta: (delta != null && delta.isNotEmpty) ? delta : null,
          toolStatus: state == 'DONE' ? '' : 'Menulis jawaban...',
          conversationId: convId,
        );
      }

      if (stepType.isNotEmpty && stepType != 'user_input') {
        return ParsedStreamChunk(
          toolStatus: '$stepType ($state)',
          conversationId: convId,
        );
      }
      return ParsedStreamChunk(conversationId: convId);
    }

    if (event == 'result' && decoded['result'] is Map<String, dynamic>) {
      final res = decoded['result'] as Map<String, dynamic>;
      convId ??= res['conversation_id'] as String?;
      final status = (res['status'] as String?) ?? '';
      final response = res['response'] as String?;
      final error = res['error'] as String?;

      if (status == 'ERROR' && error != null && error.isNotEmpty) {
        return ParsedStreamChunk(
          finalResponse: '> **Error:** $error',
          toolStatus: '',
          conversationId: convId,
          usage: TokenUsage.fromMap(res['usage'], duration: res['duration_seconds'], turns: res['num_turns']),
        );
      }

      return ParsedStreamChunk(
        finalResponse: (response != null && response.isNotEmpty) ? response : null,
        toolStatus: status == 'SUCCESS' ? '' : 'Status: $status',
        conversationId: convId,
        usage: TokenUsage.fromMap(res['usage'], duration: res['duration_seconds'], turns: res['num_turns']),
      );
    }

    if (decoded['type'] == 'error' || event == 'error') {
      final msg = decoded['message'] ?? decoded['error'] ?? trimmed;
      return ParsedStreamChunk(toolStatus: 'Error: $msg', conversationId: convId);
    }

    final directText = decoded['delta'] ?? decoded['text'] ?? decoded['result'];
    if (directText is String && directText.isNotEmpty) {
      return ParsedStreamChunk(textDelta: directText, conversationId: convId);
    }

    return ParsedStreamChunk(conversationId: convId);
  } catch (_) {
    return ParsedStreamChunk(textDelta: '$trimmed\n');
  }
}

class AgyBridge {
  static const _methods = MethodChannel('com.agygo.agy_go/methods');
  static const _events = EventChannel('com.agygo.agy_go/events');

  Stream<AgyEvent> get events => _events.receiveBroadcastStream().map((e) {
        final map = e as Map<dynamic, dynamic>;
        return AgyEvent(
          (map['type'] as String?) ?? 'unknown',
          (map['data'] as String?) ?? '',
        );
      });

  Future<AgyStatus> checkStatus() async {
    final res = await _methods.invokeMethod<Map<dynamic, dynamic>>('checkStatus');
    return AgyStatus.fromMap(res ?? {});
  }

  Future<void> importBinary(String path) async {
    await _methods.invokeMethod('importBinary', {'path': path});
  }

  Future<void> importToken(String path) async {
    await _methods.invokeMethod('importToken', {'path': path});
  }

  Future<String> runOnce(List<String> args, {String? cwd}) async {
    final res = await _methods.invokeMethod<Map<dynamic, dynamic>>('runOnce', {
      'args': args,
      if (cwd != null) 'cwd': cwd,
    });
    return (res?['output'] as String?) ?? '';
  }

  Future<List<AgyModel>> fetchModels({String? cwd}) async {
    try {
      final out = await runOnce(['models'], cwd: cwd);
      return parseModelsOutput(out);
    } catch (_) {
      return kDefaultModels;
    }
  }

  Future<List<AgyConversation>> fetchConversations({String? cwd}) async {
    try {
      final out = await runOnce(
        ['conversations', 'list', '--sort', 'age', '--limit', '30'],
        cwd: cwd,
      );
      return parseConversationsOutput(out);
    } catch (_) {
      return [];
    }
  }

  Future<String> deleteConversation(String id, {String? cwd}) =>
      runOnce(['conversations', 'clean', '--yes', id], cwd: cwd);

  Future<List<AgyPlugin>> fetchPlugins({String? cwd}) async {
    try {
      final out = await runOnce(['plugin', 'list', '--json'], cwd: cwd);
      return parsePluginsOutput(out);
    } catch (_) {
      return [];
    }
  }

  Future<String> installPlugin(String target, {String? cwd}) =>
      runOnce(['plugin', 'install', target], cwd: cwd);

  Future<String> setPluginEnabled(String name, bool enable, {String? cwd}) =>
      runOnce(['plugin', enable ? 'enable' : 'disable', name], cwd: cwd);

  Future<String> uninstallPlugin(String name, {String? cwd}) =>
      runOnce(['plugin', 'uninstall', name], cwd: cwd);

  Future<void> startTurn({
    required String prompt,
    required String cwd,
    String? model,
    String? effort,
    String mode = 'auto',
    String? conversationId,
    bool skipPermissions = false,
  }) async {
    await _methods.invokeMethod('startTurn', {
      'prompt': prompt,
      'cwd': cwd,
      if (model != null && model.isNotEmpty) 'model': model,
      if (effort != null && effort.isNotEmpty) 'effort': effort,
      'mode': mode,
      if (conversationId != null && conversationId.isNotEmpty) 'conversationId': conversationId,
      'skipPermissions': skipPermissions,
    });
  }

  Future<void> stopTurn() async {
    await _methods.invokeMethod('stopTurn');
  }

  Future<void> startLogin() async {
    await _methods.invokeMethod('startLogin');
  }

  Future<void> submitAuthCode(String code) async {
    await _methods.invokeMethod('submitAuthCode', {'code': code});
  }

  Future<void> downloadBinary(String url) async {
    await _methods.invokeMethod('downloadBinary', {'url': url});
  }

  Future<void> installTool(String tool, String url, String entry) async {
    await _methods.invokeMethod('installTool', {
      'tool': tool,
      'url': url,
      'entry': entry,
    });
  }

  Future<String?> getInitialShare() =>
      _methods.invokeMethod<String>('getInitialShare');

  Future<String> fetchUsage() => runOnce(['usage', '--json']);

  Future<String> fetchMcpList() => runOnce(['mcp', 'list']);

  Future<String> addMcp({required String name, required String target, String type = 'auto'}) {
    final cmd = ['mcp', 'add'];
    if (type == 'http' || type == 'stdio') cmd.addAll(['--type', type]);
    cmd.addAll([name, target]);
    return runOnce(cmd);
  }

  Future<String> removeMcp(String name) => runOnce(['mcp', 'remove', name]);

  Future<String> setMcpEnabled(String name, bool enable) =>
      runOnce(['mcp', enable ? 'enable' : 'disable', name]);
}
