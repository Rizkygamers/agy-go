import 'dart:async';
import 'dart:convert';
import 'package:flutter/services.dart';

class AgyStatus {
  final bool hasBinary;
  final bool hasToken;
  final String homeDir;
  final String defaultWorkspace;

  const AgyStatus({
    required this.hasBinary,
    required this.hasToken,
    required this.homeDir,
    required this.defaultWorkspace,
  });

  factory AgyStatus.fromMap(Map<dynamic, dynamic> map) => AgyStatus(
        hasBinary: map['hasBinary'] == true,
        hasToken: map['hasToken'] == true,
        homeDir: (map['homeDir'] as String?) ?? '',
        defaultWorkspace: (map['defaultWorkspace'] as String?) ?? '/sdcard',
      );
}

class AgyEvent {
  final String type;
  final String data;

  const AgyEvent(this.type, this.data);
}

class ParsedStreamChunk {
  final String? textDelta;
  final String? toolStatus;
  final String? conversationId;

  const ParsedStreamChunk({
    this.textDelta,
    this.toolStatus,
    this.conversationId,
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

    final convId = (decoded['conversation_id'] ?? decoded['conversationId']) as String?;
    final type = (decoded['type'] as String?) ?? '';

    if (type == 'error') {
      final msg = decoded['message'] ?? decoded['error'] ?? trimmed;
      return ParsedStreamChunk(toolStatus: 'Error: $msg', conversationId: convId);
    }

    if (type == 'tool_use' || type == 'tool_call') {
      final name = decoded['name'] ?? decoded['tool'] ?? 'tool';
      return ParsedStreamChunk(toolStatus: 'Menjalankan $name...', conversationId: convId);
    }

    // Handle common stream-json text fields (content/delta/text/result)
    final directText = decoded['delta'] ?? decoded['text'] ?? decoded['result'];
    if (directText is String && directText.isNotEmpty) {
      return ParsedStreamChunk(textDelta: directText, conversationId: convId);
    }

    final message = decoded['message'];
    if (message is Map<String, dynamic>) {
      final content = message['content'];
      if (content is String && content.isNotEmpty) {
        return ParsedStreamChunk(textDelta: content, conversationId: convId);
      }
      if (content is List) {
        final buf = StringBuffer();
        for (final item in content) {
          if (item is Map<String, dynamic> && item['text'] is String) {
            buf.write(item['text']);
          }
        }
        if (buf.isNotEmpty) {
          return ParsedStreamChunk(textDelta: buf.toString(), conversationId: convId);
        }
      }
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

  Future<void> startTurn({
    required String prompt,
    required String cwd,
    String? model,
    String mode = 'auto',
    String? conversationId,
    bool skipPermissions = false,
  }) async {
    await _methods.invokeMethod('startTurn', {
      'prompt': prompt,
      'cwd': cwd,
      if (model != null && model.isNotEmpty) 'model': model,
      'mode': mode,
      if (conversationId != null && conversationId.isNotEmpty) 'conversationId': conversationId,
      'skipPermissions': skipPermissions,
    });
  }

  Future<void> stopTurn() async {
    await _methods.invokeMethod('stopTurn');
  }
}
