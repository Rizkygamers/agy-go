import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'agy_bridge.dart';

void main() {
  runApp(const AgyGoApp());
}

class AgyGoApp extends StatelessWidget {
  const AgyGoApp({super.key});

  @override
  Widget build(BuildContext context) {
    const bg = Color(0xFF141821);
    const surface = Color(0xFF1F2432);
    const accent = Color(0xFF5B8CFF);

    return MaterialApp(
      title: 'agy-go',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(useMaterial3: true).copyWith(
        scaffoldBackgroundColor: bg,
        colorScheme: ColorScheme.fromSeed(
          seedColor: accent,
          brightness: Brightness.dark,
          surface: surface,
        ),
        drawerTheme: const DrawerThemeData(backgroundColor: Color(0xFF12151D)),
        bottomSheetTheme: const BottomSheetThemeData(
          backgroundColor: surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
          ),
        ),
        cardTheme: CardTheme(
          color: surface,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: const BorderSide(color: Color(0xFF2E3546)),
          ),
        ),
      ),
      home: const HomeScreen(),
    );
  }
}

class ChatMessage {
  final bool isUser;
  String text;
  String? status;
  final List<String> attachments;
  final List<String> toolLogs;
  bool showLogs = false;

  ChatMessage({
    required this.isUser,
    required this.text,
    this.status,
    this.attachments = const [],
    List<String>? toolLogs,
  }) : toolLogs = toolLogs ?? [];

  Map<String, dynamic> toJson() => {
        'isUser': isUser,
        'text': text,
        'attachments': attachments,
        'toolLogs': toolLogs,
      };

  factory ChatMessage.fromJson(Map<String, dynamic> map) => ChatMessage(
        isUser: map['isUser'] == true,
        text: (map['text'] as String?) ?? '',
        attachments: (map['attachments'] as List?)?.map((e) => e.toString()).toList() ?? const [],
        toolLogs: (map['toolLogs'] as List?)?.map((e) => e.toString()).toList(),
      );
}

class _CodeBlockBuilder extends MarkdownElementBuilder {
  final BuildContext context;
  _CodeBlockBuilder(this.context);

  @override
  Widget? visitElementAfter(md.Element element, TextStyle? preferredStyle) {
    final codeText = element.textContent.trimRight();
    String lang = 'code';
    if (element.children != null && element.children!.isNotEmpty) {
      final first = element.children!.first;
      if (first is md.Element && first.attributes['class'] != null) {
        final cls = first.attributes['class']!;
        if (cls.startsWith('language-')) {
          lang = cls.substring('language-'.length);
        }
      }
    }

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFF141821),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFF2E3546)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: const BoxDecoration(
              color: Color(0xFF1A202E),
              borderRadius: BorderRadius.vertical(top: Radius.circular(9)),
              border: Border(bottom: BorderSide(color: Color(0xFF2E3546))),
            ),
            child: Row(
              children: [
                Text(lang, style: const TextStyle(fontSize: 11, color: Color(0xFF9AA3B2), fontFamily: 'monospace')),
                const Spacer(),
                InkWell(
                  onTap: () {
                    HapticFeedback.selectionClick();
                    Clipboard.setData(ClipboardData(text: codeText));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Kode disalin'), duration: Duration(seconds: 1)),
                    );
                  },
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.copy, size: 13, color: Color(0xFF8AB4FF)),
                      SizedBox(width: 4),
                      Text('Copy', style: TextStyle(fontSize: 11, color: Color(0xFF8AB4FF))),
                    ],
                  ),
                ),
              ],
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.all(12),
            child: SelectableText(
              codeText,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5, color: Color(0xFFE2E8F0), height: 1.45),
            ),
          ),
        ],
      ),
    );
  }
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  final _bridge = AgyBridge();
  final _promptCtrl = TextEditingController();
  final _searchCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();

  AgyStatus? _status;
  bool _showSetup = false;
  bool _isRunning = false;
  bool _loadingModels = false;
  String _workspace = '/sdcard';
  String _mode = 'auto';
  String _model = 'gemini-4-hydrogen-medium';
  String _effort = 'auto';
  bool _skipPermissions = false;
  String? _conversationId;
  String? _conversationTitle;
  List<AgyModel> _models = kDefaultModels;
  List<AgyConversation> _conversations = [];
  String _searchQuery = '';
  String _promptText = '';
  List<String> _customSkills = [];
  bool _hasStoragePerm = false;
  final List<PlatformFile> _attachments = [];
  final List<ChatMessage> _messages = [];
  StreamSubscription<AgyEvent>? _sub;

  static const _efforts = ['auto', 'low', 'medium', 'high', 'xhigh', 'max'];
  static const _slashCommands = [
    ('/plan', 'Rencana langkah demi langkah sebelum eksekusi'),
    ('/compact', 'Ringkas konteks agar hemat token'),
    ('/goal', 'Mode fokus sampai target tercapai'),
    ('/grill-me', 'Interview interaktif buat matengin desain'),
    ('/boost', 'Deep thinking & verifikasi ketat'),
    ('/learn', 'Simpan pola atau aturan ke memory'),
    ('/model', 'Buka pilihan Model & Effort'),
    ('/new', 'Mulai sesi chat baru'),
  ];

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final prefs = await SharedPreferences.getInstance();
    final status = await _bridge.checkStatus();
    final savedModel = prefs.getString('model');
    final validSavedModel =
        (savedModel != null && savedModel.isNotEmpty && savedModel != 'flash' && savedModel != 'pro')
            ? savedModel
            : 'gemini-4-hydrogen-medium';

    final hasStorage = await Permission.manageExternalStorage.isGranted || await Permission.storage.isGranted;

    setState(() {
      _status = status;
      _hasStoragePerm = hasStorage;
      _workspace = prefs.getString('workspace') ?? status.defaultWorkspace;
      _mode = prefs.getString('mode') ?? 'auto';
      _model = validSavedModel;
      _effort = prefs.getString('effort') ?? 'auto';
      _skipPermissions = prefs.getBool('skipPermissions') ?? false;
      _showSetup = !status.hasBinary;
      _customSkills = _listCustomSkills();
    });

    _sub = _bridge.events.listen(_handleEvent);
    if (status.hasBinary) {
      _loadConversations();
      _refreshModels();
    }
  }

  String? _authUrl;
  String _authLogText = '';
  bool _authInProgress = false;
  bool _downloadingBinary = false;
  int? _downloadPct;

  void _handleEvent(AgyEvent event) {
    if (!mounted) return;
    if (event.type == 'dl_progress') {
      setState(() => _downloadPct = int.tryParse(event.data));
      return;
    }
    if (event.type == 'dl_done') {
      setState(() {
        _downloadingBinary = false;
        _downloadPct = null;
      });
      _bridge.checkStatus().then((st) {
        if (!mounted) return;
        setState(() => _status = st);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(event.data == 'ok' ? 'Binary agy berhasil didownload!' : 'Download gagal: ${event.data}')),
        );
      });
      return;
    }
    if (event.type == 'auth_url') {
      setState(() => _authUrl = event.data);
      launchUrl(Uri.parse(event.data), mode: LaunchMode.externalApplication);
      return;
    }
    if (event.type == 'auth_log') {
      if (event.data.trim().isNotEmpty) {
        setState(() => _authLogText = event.data.trim());
      }
      return;
    }
    if (event.type == 'auth_done') {
      setState(() => _authInProgress = false);
      _bridge.checkStatus().then((st) {
        if (!mounted) return;
        setState(() => _status = st);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              event.data == 'ok'
                  ? 'Login Google berhasil!'
                  : 'Login gagal: ${_authLogText.isNotEmpty ? _authLogText : event.data}',
            ),
          ),
        );
      });
      return;
    }
    if (event.type == 'stdout') {
      final chunk = parseStreamLine(event.data);
      setState(() {
        if (chunk.conversationId != null) {
          _conversationId = chunk.conversationId;
        }
        final last = _messages.isNotEmpty && !_messages.last.isUser ? _messages.last : null;
        if (last != null) {
          if (chunk.textDelta != null) last.text += chunk.textDelta!;
          if (chunk.finalResponse != null && last.text.isEmpty) {
            last.text = chunk.finalResponse!;
          }
          if (chunk.toolStatus != null) {
            last.status = chunk.toolStatus!.isEmpty ? null : chunk.toolStatus;
            if (chunk.toolStatus!.isNotEmpty &&
                (last.toolLogs.isEmpty || last.toolLogs.last != chunk.toolStatus)) {
              last.toolLogs.add(chunk.toolStatus!);
            }
          }
        }
      });
      _scrollToBottom();
    } else if (event.type == 'stderr') {
      final err = event.data.trim();
      if (err.isNotEmpty && !err.startsWith('warning:')) {
        setState(() {
          if (_messages.isNotEmpty && !_messages.last.isUser) {
            _messages.last.status = err;
            _messages.last.toolLogs.add('stderr: $err');
          }
        });
      }
    } else if (event.type == 'done' || event.type == 'error') {
      setState(() {
        _isRunning = false;
        if (_messages.isNotEmpty && !_messages.last.isUser) {
          _messages.last.status = null;
          if (event.type == 'error') {
            _messages.last.text += '\n\n> **Error:** ${event.data}';
          } else if (_messages.last.text.isEmpty) {
            final logs = _messages.last.toolLogs.take(5).join('\n');
            _messages.last.text = logs.isNotEmpty
                ? '_Selesai tanpa output teks (exit ${event.data})._\n\n```\n$logs\n```'
                : '_Selesai tanpa output teks (exit ${event.data})._';
          }
        }
      });
      _saveChatHistory();
    }
  }

  Future<void> _saveChatHistory() async {
    final id = _conversationId;
    final home = _status?.homeDir;
    if (id == null || id.isEmpty || home == null || home.isEmpty || _messages.isEmpty) return;
    try {
      final dir = Directory('$home/chat_history');
      if (!dir.existsSync()) await dir.create(recursive: true);
      final data = _messages.map((m) => m.toJson()).toList();
      await File('${dir.path}/$id.json').writeAsString(jsonEncode(data));
    } catch (_) {}
  }

  Future<void> _loadChatHistory(String id) async {
    final home = _status?.homeDir;
    if (home == null || home.isEmpty) return;
    try {
      final file = File('$home/chat_history/$id.json');
      if (!file.existsSync()) return;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is List && mounted) {
        setState(() {
          _messages
            ..clear()
            ..addAll(decoded.whereType<Map<String, dynamic>>().map(ChatMessage.fromJson));
        });
        _scrollToBottom();
      }
    } catch (_) {}
  }

  Future<void> _deleteSession(AgyConversation s) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Hapus Sesi?'),
        content: Text('Hapus "${s.title}" dari riwayat?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Hapus')),
        ],
      ),
    );
    if (confirm != true) return;

    final home = _status?.homeDir;
    if (home != null && home.isNotEmpty) {
      final f = File('$home/chat_history/${s.id}.json');
      if (f.existsSync()) await f.delete();
    }
    await _bridge.deleteConversation(s.id, cwd: _workspace);
    if (s.id == _conversationId && mounted) {
      setState(() {
        _conversationId = null;
        _conversationTitle = null;
        _messages.clear();
      });
    }
    await _loadConversations();
  }

  Future<void> _exportChatMarkdown() async {
    if (_messages.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Belum ada pesan untuk diexport')),
      );
      return;
    }
    final buf = StringBuffer('# ${_conversationTitle ?? 'agy-go chat'}\n\n');
    for (final m in _messages) {
      buf.writeln(m.isUser ? '## User\n' : '## Antigravity\n');
      if (m.attachments.isNotEmpty) {
        buf.writeln('Attachments: ${m.attachments.join(', ')}\n');
      }
      buf.writeln('${m.text}\n');
    }
    final content = buf.toString();
    final ts = DateTime.now().millisecondsSinceEpoch;
    final outPath = '/sdcard/Download/agy-chat-$ts.md';
    try {
      await File(outPath).writeAsString(content);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Disimpan ke $outPath')),
        );
      }
    } catch (_) {
      await Clipboard.setData(ClipboardData(text: content));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Izin tulis Download ditolak; chat disalin ke clipboard')),
        );
      }
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(
          _scrollCtrl.position.maxScrollExtent,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  Future<void> _loadConversations() async {
    final list = await _bridge.fetchConversations(cwd: _workspace);
    if (mounted) setState(() => _conversations = list);
  }

  Future<void> _refreshModels() async {
    if (_loadingModels) return;
    setState(() => _loadingModels = true);
    final list = await _bridge.fetchModels(cwd: _workspace);
    if (mounted) {
      setState(() {
        _models = list;
        _loadingModels = false;
      });
    }
  }

  Future<void> _pickAttachments() async {
    final res = await FilePicker.platform.pickFiles(allowMultiple: true);
    if (res == null || res.files.isEmpty) return;
    setState(() {
      for (final f in res.files) {
        if (f.path != null && !_attachments.any((e) => e.path == f.path)) {
          _attachments.add(f);
        }
      }
    });
  }

  Future<void> _sendPrompt([String? preset]) async {
    final rawText = (preset ?? _promptCtrl.text).trim();
    final attached = preset == null ? List<PlatformFile>.from(_attachments) : <PlatformFile>[];
    if ((rawText.isEmpty && attached.isEmpty) || _isRunning) return;

    final displayText = rawText.isEmpty ? 'Tolong cek file terlampir.' : rawText;
    final attachPaths = attached.map((f) => f.path!).toList();
    final fullPrompt = attachPaths.isEmpty
        ? displayText
        : '[Attached files:\n${attachPaths.map((p) => '- $p').join('\n')}\n]\n\n$displayText';

    HapticFeedback.lightImpact();
    if (preset == null) {
      _promptCtrl.clear();
      _promptText = '';
      _attachments.clear();
    }
    setState(() {
      _isRunning = true;
      _messages.add(ChatMessage(
        isUser: true,
        text: displayText,
        attachments: attached.map((f) => f.name).toList(),
      ));
      _messages.add(ChatMessage(isUser: false, text: '', status: 'Menghubungkan agy...'));
    });
    _scrollToBottom();

    final hasBuiltInEffort = RegExp(r'-(low|medium|high|xhigh)$').hasMatch(_model);
    await _bridge.startTurn(
      prompt: fullPrompt,
      cwd: _workspace,
      model: _model,
      effort: hasBuiltInEffort ? 'auto' : _effort,
      mode: _mode,
      conversationId: _conversationId,
      skipPermissions: _skipPermissions,
    );
  }

  Future<void> _showDownloadBinaryDialog() async {
    final urlCtrl = TextEditingController(
      text: 'https://github.com/Rizkygamers/agy-go/releases/download/v0.1.0/agy.gz',
    );
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Download Binary agy'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Masukkan URL file agy atau agy.gz (otomatis extract):',
              style: TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: urlCtrl,
              decoration: const InputDecoration(
                labelText: 'Download URL',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Batal')),
          FilledButton(
            onPressed: () async {
              final url = urlCtrl.text.trim();
              if (url.isEmpty) return;
              Navigator.pop(ctx);
              setState(() {
                _downloadingBinary = true;
                _downloadPct = null;
              });
              await _bridge.downloadBinary(url);
            },
            child: const Text('Download'),
          ),
        ],
      ),
    );
  }

  Future<void> _startGoogleLogin() async {
    if (_status?.hasBinary != true) return;
    setState(() {
      _authUrl = null;
      _authInProgress = true;
    });
    await _bridge.startLogin();
    if (!mounted) return;

    final codeCtrl = TextEditingController();
    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Login Google AI Pro'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Browser akan terbuka otomatis untuk login Google. Setelah selesai, copy-paste authorization code ke sini:',
              style: TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: codeCtrl,
              decoration: const InputDecoration(
                labelText: 'Authorization code',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              if (_authUrl != null) {
                launchUrl(Uri.parse(_authUrl!), mode: LaunchMode.externalApplication);
              }
            },
            child: const Text('Buka Browser'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Tutup'),
          ),
          FilledButton(
            onPressed: () async {
              var code = codeCtrl.text.trim();
              if (code.isEmpty) return;
              if (code.startsWith('http')) {
                final extracted = Uri.tryParse(code)?.queryParameters['code'];
                if (extracted != null && extracted.isNotEmpty) code = extracted;
              }
              await _bridge.submitAuthCode(code);
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('Kirim Kode'),
          ),
        ],
      ),
    );
  }

  Future<void> _pickAndImport({required bool isBinary}) async {
    final res = await FilePicker.platform.pickFiles();
    final path = res?.files.single.path;
    if (path == null) return;

    if (isBinary) {
      await _bridge.importBinary(path);
    } else {
      await _bridge.importToken(path);
    }
    final status = await _bridge.checkStatus();
    if (mounted) {
      setState(() => _status = status);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(isBinary ? 'Binary agy siap' : 'OAuth token siap')),
      );
    }
  }

  Future<void> _requestStorage() async {
    await Permission.manageExternalStorage.request();
    await Permission.storage.request();
    final granted = await Permission.manageExternalStorage.isGranted || await Permission.storage.isGranted;
    if (mounted) {
      setState(() => _hasStoragePerm = granted);
    }
  }

  Future<void> _pickWorkspace() async {
    final dir = await FilePicker.platform.getDirectoryPath();
    if (dir == null) return;
    await _savePref('workspace', dir);
    setState(() => _workspace = dir);
  }

  Future<void> _savePref(String key, String value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, value);
  }

  String _modelLabel(String id) {
    return _models.where((m) => m.id == id).firstOrNull?.label ?? id;
  }

  String _shortModelPill() {
    final full = _modelLabel(_model);
    final base = full.replaceAll(RegExp(r'\s*\([^)]*\)$'), '');
    return '$base · $_effort';
  }

  String _greeting() {
    final h = DateTime.now().hour;
    if (h < 12) return 'Good morning';
    if (h < 17) return 'Good afternoon';
    return 'Good evening';
  }

  Directory _skillsDir() => Directory('${_status!.homeDir}/.gemini/antigravity-cli/skills');

  List<String> _listCustomSkills() {
    final dir = _skillsDir();
    if (!dir.existsSync()) return [];
    return dir
        .listSync()
        .whereType<Directory>()
        .where((d) => File('${d.path}/SKILL.md').existsSync())
        .map((d) => d.path.split('/').last)
        .toList()
      ..sort();
  }

  Future<void> _showCreateSkillDialog(VoidCallback onSaved) async {
    final nameCtrl = TextEditingController();
    final descCtrl = TextEditingController();
    final bodyCtrl = TextEditingController();

    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Buat Skill Baru'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                decoration: const InputDecoration(labelText: 'Nama skill (huruf-kecil-strip)'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: descCtrl,
                decoration: const InputDecoration(labelText: 'Deskripsi singkat'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: bodyCtrl,
                minLines: 3,
                maxLines: 6,
                decoration: const InputDecoration(labelText: 'Instruksi SKILL.md'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Batal')),
          FilledButton(
            onPressed: () async {
              final slug = nameCtrl.text.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9_-]'), '-');
              if (slug.isEmpty || bodyCtrl.text.trim().isEmpty) return;
              final skillDir = Directory('${_skillsDir().path}/$slug');
              await skillDir.create(recursive: true);
              final content = '---\nname: $slug\ndescription: ${descCtrl.text.trim()}\n---\n\n${bodyCtrl.text.trim()}\n';
              await File('${skillDir.path}/SKILL.md').writeAsString(content);
              if (ctx.mounted) Navigator.pop(ctx);
              onSaved();
            },
            child: const Text('Simpan'),
          ),
        ],
      ),
    );
  }

  Future<void> _showSkillsAndPluginsSheet() async {
    var plugins = await _bridge.fetchPlugins(cwd: _workspace);
    var skills = _listCustomSkills();
    var busy = false;
    final installCtrl = TextEditingController();

    if (!mounted) return;
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          Future<void> reload() async {
            setSheetState(() => busy = true);
            final p = await _bridge.fetchPlugins(cwd: _workspace);
            final s = _listCustomSkills();
            if (ctx.mounted) {
              setSheetState(() {
                plugins = p;
                skills = s;
                busy = false;
              });
            }
            if (mounted) {
              setState(() => _customSkills = s);
            }
          }

          return SafeArea(
            child: Padding(
              padding: EdgeInsets.fromLTRB(16, 12, 16, MediaQuery.of(ctx).viewInsets.bottom + 16),
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.78),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Center(
                      child: Container(
                        width: 36,
                        height: 4,
                        decoration: BoxDecoration(color: Colors.grey[700], borderRadius: BorderRadius.circular(2)),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        const Text('Skills & Plugins', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                        const Spacer(),
                        if (busy)
                          const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                        else
                          IconButton(icon: const Icon(Icons.refresh, size: 20), onPressed: reload),
                      ],
                    ),
                    Expanded(
                      child: ListView(
                        children: [
                          Row(
                            children: [
                              const Text('Custom Skills (SKILL.md)', style: TextStyle(fontSize: 12.5, color: Colors.grey, fontWeight: FontWeight.w600)),
                              const Spacer(),
                              TextButton.icon(
                                icon: const Icon(Icons.upload_file, size: 16),
                                label: const Text('Import'),
                                onPressed: () async {
                                  final res = await FilePicker.platform.pickFiles();
                                  final path = res?.files.single.path;
                                  if (path == null) return;
                                  final fileName = res!.files.single.name.replaceAll('.md', '').toLowerCase();
                                  final slug = fileName == 'skill' ? 'custom-skill-${DateTime.now().millisecondsSinceEpoch}' : fileName;
                                  final dstDir = Directory('${_skillsDir().path}/$slug');
                                  await dstDir.create(recursive: true);
                                  await File(path).copy('${dstDir.path}/SKILL.md');
                                  await reload();
                                },
                              ),
                              TextButton.icon(
                                icon: const Icon(Icons.add, size: 16),
                                label: const Text('Buat'),
                                onPressed: () => _showCreateSkillDialog(reload),
                              ),
                            ],
                          ),
                          if (skills.isEmpty)
                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 6),
                              child: Text('Belum ada custom skill.', style: TextStyle(fontSize: 12, color: Colors.grey)),
                            )
                          else
                            ...skills.map(
                              (s) => ListTile(
                                dense: true,
                                leading: const Icon(Icons.bolt, size: 18, color: Color(0xFF8AB4FF)),
                                title: Text('/$s', style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500)),
                                trailing: IconButton(
                                  icon: const Icon(Icons.delete_outline, size: 18, color: Colors.grey),
                                  onPressed: () async {
                                    await Directory('${_skillsDir().path}/$s').delete(recursive: true);
                                    await reload();
                                  },
                                ),
                                onTap: () {
                                  Navigator.pop(ctx);
                                  _applySlashCommand('/$s');
                                },
                              ),
                            ),
                          const Divider(height: 24),
                          const Text('Plugins (agy plugin)', style: TextStyle(fontSize: 12.5, color: Colors.grey, fontWeight: FontWeight.w600)),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: installCtrl,
                                  decoration: InputDecoration(
                                    hintText: 'plugin[@marketplace] atau URL/.zip',
                                    isDense: true,
                                    filled: true,
                                    fillColor: const Color(0xFF141821),
                                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              FilledButton(
                                onPressed: busy
                                    ? null
                                    : () async {
                                        final target = installCtrl.text.trim();
                                        if (target.isEmpty) return;
                                        setSheetState(() => busy = true);
                                        final out = await _bridge.installPlugin(target, cwd: _workspace);
                                        installCtrl.clear();
                                        await reload();
                                        if (mounted) {
                                          ScaffoldMessenger.of(context).showSnackBar(
                                            SnackBar(content: Text(out.trim().isEmpty ? 'Plugin diproses' : out.trim())),
                                          );
                                        }
                                      },
                                child: const Text('Install'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          if (plugins.isEmpty)
                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 6),
                              child: Text('Belum ada plugin terpasang.', style: TextStyle(fontSize: 12, color: Colors.grey)),
                            )
                          else
                            ...plugins.map(
                              (p) => ListTile(
                                dense: true,
                                leading: const Icon(Icons.extension_outlined, size: 18, color: Color(0xFF4ADE80)),
                                title: Text(p.name, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500)),
                                subtitle: p.description.isNotEmpty ? Text(p.description, style: const TextStyle(fontSize: 11, color: Colors.grey)) : null,
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Switch(
                                      value: p.enabled,
                                      onChanged: (v) async {
                                        await _bridge.setPluginEnabled(p.name, v, cwd: _workspace);
                                        await reload();
                                      },
                                    ),
                                    IconButton(
                                      icon: const Icon(Icons.delete_outline, size: 18, color: Colors.grey),
                                      onPressed: () async {
                                        await _bridge.uninstallPlugin(p.name, cwd: _workspace);
                                        await reload();
                                      },
                                    ),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  void _showModelAndEffortPicker() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(color: Colors.grey[700], borderRadius: BorderRadius.circular(2)),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    const Text('Choose Model & Effort', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                    const Spacer(),
                    IconButton(
                      icon: _loadingModels
                          ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.refresh, size: 20),
                      onPressed: () async {
                        await _refreshModels();
                        setSheetState(() {});
                      },
                      tooltip: 'Refresh dari agy models',
                    ),
                  ],
                ),
                const Text('Reasoning Effort', style: TextStyle(fontSize: 12, color: Colors.grey)),
                const SizedBox(height: 6),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: _efforts.map((e) {
                      final selected = e == _effort;
                      return Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: Text(e, style: const TextStyle(fontSize: 12)),
                          selected: selected,
                          onSelected: (_) async {
                            await _savePref('effort', e);
                            setState(() => _effort = e);
                            setSheetState(() {});
                          },
                        ),
                      );
                    }).toList(),
                  ),
                ),
                const SizedBox(height: 10),
                ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.45),
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: _models.length,
                    itemBuilder: (_, i) {
                      final m = _models[i];
                      final selected = m.id == _model;
                      return ListTile(
                        dense: true,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        selected: selected,
                        selectedTileColor: const Color(0xFF5B8CFF).withOpacity(0.16),
                        leading: Icon(
                          selected ? Icons.check_circle : Icons.auto_awesome_outlined,
                          color: selected ? const Color(0xFF5B8CFF) : Colors.grey,
                          size: 19,
                        ),
                        title: Text(m.label, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500)),
                        subtitle: Text(m.id, style: const TextStyle(fontSize: 11, color: Colors.grey)),
                        onTap: () async {
                          await _savePref('model', m.id);
                          setState(() => _model = m.id);
                          if (ctx.mounted) Navigator.pop(ctx);
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _sub?.cancel();
    _promptCtrl.dispose();
    _searchCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_status == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 220),
      child: _showSetup ? _buildSetupScreen() : _buildChatScreen(),
    );
  }

  Widget _buildSetupScreen() {
    final s = _status!;
    return Scaffold(
      key: const ValueKey('setup'),
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF1A1F2B), Color(0xFF12151D)],
          ),
        ),
        child: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 24),
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    decoration: BoxDecoration(
                      color: const Color(0xFF232836),
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(color: const Color(0xFF343B4D)),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.bolt, size: 17, color: Color(0xFF5B8CFF)),
                        SizedBox(width: 6),
                        Text('agy-go setup', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                      ],
                    ),
                  ),
                  const Spacer(),
                  if (s.hasBinary)
                    _glassCircleButton(
                      icon: Icons.close,
                      onTap: () => setState(() => _showSetup = false),
                    ),
                ],
              ),
              const SizedBox(height: 22),
              const Text(
                'Siapkan Antigravity',
                style: TextStyle(fontSize: 25, fontWeight: FontWeight.w500, letterSpacing: -0.3),
              ),
              const SizedBox(height: 6),
              const Text(
                'Jalanin agy langsung di HP pakai akun Google AI Pro, tanpa Termux.',
                style: TextStyle(fontSize: 13.5, color: Color(0xFF9AA3B2), height: 1.4),
              ),
              const SizedBox(height: 20),
              _glassSetupCard(
                done: s.hasBinary,
                icon: Icons.memory,
                iconColor: const Color(0xFF60A5FA),
                title: '1. Binary agy',
                subtitle: 'Download dari Release/URL atau import file lokal',
                extra: _downloadingBinary
                    ? Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(6),
                              child: LinearProgressIndicator(
                                value: _downloadPct != null ? _downloadPct! / 100.0 : null,
                                minHeight: 6,
                              ),
                            ),
                            const SizedBox(height: 5),
                            Text(
                              _downloadPct != null ? 'Mendownload... $_downloadPct%' : 'Mendownload...',
                              style: const TextStyle(fontSize: 11.5, color: Color(0xFF9AA3B2)),
                            ),
                          ],
                        ),
                      )
                    : null,
                actions: [
                  _pillActionBtn(
                    label: 'Import',
                    onTap: _downloadingBinary ? null : () => _pickAndImport(isBinary: true),
                  ),
                  const SizedBox(width: 8),
                  _pillActionBtn(
                    label: _downloadingBinary ? 'Downloading...' : 'Download',
                    primary: true,
                    onTap: _downloadingBinary ? null : _showDownloadBinaryDialog,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              _glassSetupCard(
                done: s.hasToken,
                icon: Icons.verified_user_outlined,
                iconColor: const Color(0xFF4ADE80),
                title: '2. Login Google AI Pro',
                subtitle: 'Login langsung via browser atau import token',
                actions: [
                  _pillActionBtn(
                    label: 'Import',
                    onTap: () => _pickAndImport(isBinary: false),
                  ),
                  const SizedBox(width: 8),
                  _pillActionBtn(
                    label: _authInProgress ? 'Menunggu...' : 'Login Google',
                    primary: true,
                    onTap: (s.hasBinary && !_authInProgress) ? _startGoogleLogin : null,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              _glassSetupCard(
                done: _hasStoragePerm,
                icon: Icons.folder_outlined,
                iconColor: const Color(0xFFFBBF24),
                title: '3. Izin Storage HP',
                subtitle: 'Akses folder project di /sdcard',
                actions: [
                  _pillActionBtn(label: 'Izinkan', onTap: _requestStorage),
                ],
              ),
              const SizedBox(height: 24),
              FilledButton.icon(
                onPressed: s.hasBinary
                    ? () {
                        setState(() => _showSetup = false);
                        _loadConversations();
                        _refreshModels();
                      }
                    : null,
                icon: const Icon(Icons.arrow_forward),
                label: const Text('Mulai Pakai agy-go', style: TextStyle(fontWeight: FontWeight.w600)),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(50),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(26)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _glassSetupCard({
    required bool done,
    required IconData icon,
    required Color iconColor,
    required String title,
    required String subtitle,
    required List<Widget> actions,
    Widget? extra,
  }) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF202533),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: done ? iconColor.withOpacity(0.45) : const Color(0xFF32394A)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: iconColor.withOpacity(0.14),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(done ? Icons.check_circle : icon, size: 19, color: iconColor),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14.5)),
                    const SizedBox(height: 2),
                    Text(subtitle, style: const TextStyle(fontSize: 12, color: Color(0xFF9AA3B2))),
                  ],
                ),
              ),
            ],
          ),
          if (extra != null) extra,
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: actions,
          ),
        ],
      ),
    );
  }

  Widget _pillActionBtn({
    required String label,
    required VoidCallback? onTap,
    bool primary = false,
  }) {
    return Material(
      color: primary ? const Color(0xFF5B8CFF).withOpacity(0.2) : const Color(0xFF161A24),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: primary ? const Color(0xFF5B8CFF) : const Color(0xFF343B4D)),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w500,
              color: onTap == null
                  ? Colors.grey
                  : (primary ? const Color(0xFF8AB4FF) : Colors.white),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildChatScreen() {
    final wsName = _workspace.split('/').where((e) => e.isNotEmpty).lastOrNull ?? 'sdcard';
    final filteredSessions = _conversations
        .where((c) =>
            _searchQuery.isEmpty ||
            c.title.toLowerCase().contains(_searchQuery.toLowerCase()) ||
            c.id.toLowerCase().contains(_searchQuery.toLowerCase()))
        .toList();

    return Scaffold(
      key: _scaffoldKey,
      drawer: _buildDrawer(filteredSessions),
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF1A1F2B), Color(0xFF12151D)],
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              _buildFloatingTopBar(wsName),
              Expanded(
                child: _messages.isEmpty
                    ? _buildDshEmptyState(wsName)
                    : ListView.builder(
                        controller: _scrollCtrl,
                        padding: const EdgeInsets.fromLTRB(14, 6, 14, 14),
                        itemCount: _messages.length,
                        itemBuilder: (context, idx) => _buildMessageItem(_messages[idx]),
                      ),
              ),
              _buildFloatingComposer(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFloatingTopBar(String wsName) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: Row(
        children: [
          _glassCircleButton(
            icon: Icons.menu,
            onTap: () => _scaffoldKey.currentState?.openDrawer(),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 5,
            child: _glassPill(
              onTap: _pickWorkspace,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _conversationTitle ?? 'New chat',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                  Row(
                    children: [
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: _isRunning ? Colors.amberAccent : const Color(0xFF4ADE80),
                        ),
                      ),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          wsName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 10.5, color: Color(0xFF9AA3B2)),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 6,
            child: _glassPill(
              onTap: _showModelAndEffortPicker,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Flexible(
                    child: Text(
                      _shortModelPill(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
                    ),
                  ),
                  const SizedBox(width: 3),
                  const Icon(Icons.keyboard_arrow_down, size: 16, color: Color(0xFF9AA3B2)),
                ],
              ),
            ),
          ),
          const SizedBox(width: 8),
          _glassCircleButton(
            icon: Icons.add_comment_outlined,
            onTap: () {
              HapticFeedback.selectionClick();
              setState(() {
                _conversationId = null;
                _conversationTitle = null;
                _messages.clear();
              });
            },
          ),
        ],
      ),
    );
  }

  Widget _glassCircleButton({required IconData icon, required VoidCallback onTap}) {
    return Material(
      color: const Color(0xFF232836),
      shape: const CircleBorder(side: BorderSide(color: Color(0xFF343B4D))),
      child: InkWell(
        onTap: onTap,
        customBorder: const CircleBorder(),
        child: SizedBox(
          width: 42,
          height: 42,
          child: Icon(icon, size: 20, color: Colors.white),
        ),
      ),
    );
  }

  Widget _glassPill({required Widget child, required VoidCallback onTap}) {
    return Material(
      color: const Color(0xFF232836),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: const BorderSide(color: Color(0xFF343B4D)),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(24),
        child: Container(
          height: 42,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          alignment: Alignment.center,
          child: child,
        ),
      ),
    );
  }

  Widget _buildDrawer(List<AgyConversation> filteredSessions) {
    return Drawer(
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
              child: Column(
                children: [
                  Row(
                    children: [
                      const Text('agy-go', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                      const Spacer(),
                      IconButton(
                        icon: const Icon(Icons.settings_outlined, size: 20),
                        onPressed: () {
                          Navigator.pop(context);
                          setState(() => _showSetup = true);
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _searchCtrl,
                    onChanged: (v) => setState(() => _searchQuery = v),
                    decoration: InputDecoration(
                      hintText: 'Cari riwayat sesi...',
                      prefixIcon: const Icon(Icons.search, size: 18),
                      isDense: true,
                      filled: true,
                      fillColor: const Color(0xFF1F2432),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            ListTile(
              dense: true,
              leading: const Icon(Icons.folder_outlined, size: 20),
              title: const Text('Workspace'),
              subtitle: Text(_workspace, maxLines: 1, overflow: TextOverflow.ellipsis),
              onTap: _pickWorkspace,
            ),
            ListTile(
              dense: true,
              leading: const Icon(Icons.extension_outlined, size: 20),
              title: const Text('Skills & Plugins'),
              subtitle: const Text('Tambah skill SKILL.md & plugin agy'),
              onTap: () {
                Navigator.pop(context);
                _showSkillsAndPluginsSheet();
              },
            ),
            ListTile(
              dense: true,
              leading: const Icon(Icons.download_outlined, size: 20),
              title: const Text('Export Chat (.md)'),
              subtitle: const Text('Simpan percakapan ke folder Download'),
              onTap: () {
                Navigator.pop(context);
                _exportChatMarkdown();
              },
            ),
            const Divider(height: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Row(
                children: [
                  const Text('Riwayat Sesi', style: TextStyle(fontSize: 12, color: Colors.grey, fontWeight: FontWeight.w600)),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(Icons.refresh, size: 18),
                    onPressed: _loadConversations,
                  ),
                ],
              ),
            ),
            Expanded(
              child: filteredSessions.isEmpty
                  ? const Center(child: Text('Belum ada sesi', style: TextStyle(color: Colors.grey, fontSize: 12)))
                  : ListView.builder(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      itemCount: filteredSessions.length,
                      itemBuilder: (_, i) {
                        final s = filteredSessions[i];
                        final active = s.id == _conversationId;
                        return ListTile(
                          dense: true,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                          selected: active,
                          selectedTileColor: const Color(0xFF5B8CFF).withOpacity(0.16),
                          leading: Icon(
                            Icons.chat_bubble_outline,
                            size: 16,
                            color: active ? const Color(0xFF5B8CFF) : Colors.grey,
                          ),
                          title: Text(
                            s.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                          ),
                          subtitle: Text(
                            s.modified,
                            style: const TextStyle(fontSize: 11, color: Colors.grey),
                          ),
                          trailing: IconButton(
                            icon: const Icon(Icons.delete_outline, size: 17, color: Colors.grey),
                            visualDensity: VisualDensity.compact,
                            onPressed: () => _deleteSession(s),
                          ),
                          onTap: () {
                            HapticFeedback.selectionClick();
                            Navigator.pop(context);
                            setState(() {
                              _conversationId = s.id;
                              _conversationTitle = s.title;
                              _messages.clear();
                            });
                            _loadChatHistory(s.id);
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text('Melanjutkan sesi: ${s.title}'),
                                duration: const Duration(seconds: 2),
                              ),
                            );
                          },
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDshEmptyState(String wsName) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _greeting(),
              style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w400, letterSpacing: -0.3),
            ),
            const SizedBox(height: 6),
            const Text(
              'What would you like to do today?',
              style: TextStyle(fontSize: 15, color: Color(0xFF9AA3B2)),
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                InkWell(
                  onTap: () async {
                    const modes = ['auto', 'accept-edits', 'plan'];
                    final next = modes[(modes.indexOf(_mode) + 1) % modes.length];
                    await _savePref('mode', next);
                    setState(() => _mode = next);
                  },
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    child: Row(
                      children: [
                        const Icon(Icons.build_outlined, size: 14, color: Color(0xFF9AA3B2)),
                        const SizedBox(width: 6),
                        Text('Mode: $_mode', style: const TextStyle(fontSize: 13, color: Color(0xFFD0D6E0))),
                        const Icon(Icons.keyboard_arrow_down, size: 16, color: Color(0xFF9AA3B2)),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                InkWell(
                  onTap: () async {
                    final next = !_skipPermissions;
                    final prefs = await SharedPreferences.getInstance();
                    await prefs.setBool('skipPermissions', next);
                    setState(() => _skipPermissions = next);
                  },
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    child: Row(
                      children: [
                        Icon(
                          _skipPermissions ? Icons.verified_user_outlined : Icons.shield_outlined,
                          size: 14,
                          color: _skipPermissions ? const Color(0xFF4ADE80) : const Color(0xFF9AA3B2),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          _skipPermissions ? 'Auto-approve' : 'Workspace write',
                          style: const TextStyle(fontSize: 13, color: Color(0xFFD0D6E0)),
                        ),
                        const Icon(Icons.keyboard_arrow_down, size: 16, color: Color(0xFF9AA3B2)),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 22),
            Row(
              children: [
                Expanded(
                  child: _actionGridCard(
                    icon: Icons.folder_outlined,
                    iconColor: const Color(0xFF4ADE80),
                    label: 'Explore\nworkspace',
                    onTap: () => _sendPrompt('Jelaskan struktur dan isi utama workspace $wsName.'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _actionGridCard(
                    icon: Icons.code,
                    iconColor: const Color(0xFFA78BFA),
                    label: 'Write a script',
                    onTap: () => _sendPrompt('Bantu buatkan script utilitas yang berguna di workspace ini.'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: _actionGridCard(
                    icon: Icons.terminal,
                    iconColor: const Color(0xFFFBBF24),
                    label: 'New project',
                    onTap: () => _sendPrompt('Bantu setup struktur project baru di workspace ini.'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _actionGridCard(
                    icon: Icons.lightbulb_outline,
                    iconColor: const Color(0xFF60A5FA),
                    label: 'Explain Git',
                    onTap: () => _sendPrompt('Jalankan git status & log singkat lalu jelaskan kondisi repo ini.'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
            const Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.lightbulb_outline, size: 15, color: Color(0xFFFBBF24)),
                SizedBox(width: 8),
                Flexible(
                  child: Text(
                    'Tap + di bawah untuk lampirkan file, atau buka menu kiri buat lanjut sesi.',
                    style: TextStyle(fontSize: 12.5, color: Color(0xFF9AA3B2)),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _actionGridCard({
    required IconData icon,
    required Color iconColor,
    required String label,
    required VoidCallback onTap,
  }) {
    return Material(
      color: const Color(0xFF202533),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: Color(0xFF2E3546)),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          height: 70,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: iconColor.withOpacity(0.14),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, size: 18, color: iconColor),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  label,
                  style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500, height: 1.25),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMessageItem(ChatMessage m) {
    if (m.isUser) {
      return Align(
        alignment: Alignment.centerRight,
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 6),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.82),
          decoration: const BoxDecoration(
            color: Color(0xFF2A4A80),
            borderRadius: BorderRadius.only(
              topLeft: Radius.circular(16),
              topRight: Radius.circular(16),
              bottomLeft: Radius.circular(16),
              bottomRight: Radius.circular(4),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (m.attachments.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: m.attachments
                        .map(
                          (name) => Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: Colors.black26,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.insert_drive_file, size: 12, color: Colors.white70),
                                const SizedBox(width: 4),
                                Text(name, style: const TextStyle(fontSize: 11, color: Colors.white70)),
                              ],
                            ),
                          ),
                        )
                        .toList(),
                  ),
                ),
              SelectableText(m.text, style: const TextStyle(fontSize: 14, height: 1.4)),
            ],
          ),
        ),
      );
    }

    return AnimatedSize(
      duration: const Duration(milliseconds: 160),
      alignment: Alignment.topCenter,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 6),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: const Color(0xFF1F2432),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: const Color(0xFF2E3546)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if ((m.status != null && m.status!.isNotEmpty) || m.toolLogs.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    InkWell(
                      onTap: m.toolLogs.isNotEmpty
                          ? () => setState(() => m.showLogs = !m.showLogs)
                          : null,
                      borderRadius: BorderRadius.circular(8),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: const Color(0xFF272D3E),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (m.status != null && m.status!.isNotEmpty) ...[
                              const SizedBox(
                                width: 12,
                                height: 12,
                                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.amberAccent),
                              ),
                              const SizedBox(width: 8),
                            ] else ...[
                              const Icon(Icons.check_circle_outline, size: 14, color: Color(0xFF4ADE80)),
                              const SizedBox(width: 6),
                            ],
                            Flexible(
                              child: Text(
                                (m.status != null && m.status!.isNotEmpty)
                                    ? m.status!
                                    : '${m.toolLogs.length} langkah',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: (m.status != null && m.status!.isNotEmpty)
                                      ? Colors.amberAccent
                                      : Colors.grey[300],
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (m.toolLogs.isNotEmpty) ...[
                              const SizedBox(width: 4),
                              Icon(
                                m.showLogs ? Icons.expand_less : Icons.expand_more,
                                size: 15,
                                color: Colors.grey,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    if (m.showLogs && m.toolLogs.isNotEmpty)
                      Container(
                        margin: const EdgeInsets.only(top: 6),
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: const Color(0xFF141821),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: const Color(0xFF2E3546)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: m.toolLogs
                              .map((l) => Text('• $l', style: const TextStyle(fontSize: 11, color: Colors.grey)))
                              .toList(),
                        ),
                      ),
                  ],
                ),
              ),
            MarkdownBody(
              data: m.text.isEmpty ? '_Menunggu respons..._' : m.text,
              selectable: true,
              builders: {'pre': _CodeBlockBuilder(context)},
              styleSheet: MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
                p: const TextStyle(fontSize: 14, height: 1.45),
                code: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 12.5,
                  backgroundColor: Color(0xFF141821),
                  color: Color(0xFF8AB4FF),
                ),
                codeblockPadding: const EdgeInsets.all(12),
                codeblockDecoration: BoxDecoration(
                  color: const Color(0xFF141821),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFF2E3546)),
                ),
              ),
            ),
            if (m.text.isNotEmpty)
              Align(
                alignment: Alignment.centerRight,
                child: IconButton(
                  icon: const Icon(Icons.copy, size: 15, color: Colors.grey),
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Salin',
                  onPressed: () {
                    HapticFeedback.selectionClick();
                    Clipboard.setData(ClipboardData(text: m.text));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Disalin ke clipboard'), duration: Duration(seconds: 1)),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  void _applySlashCommand(String cmd) {
    HapticFeedback.selectionClick();
    if (cmd == '/model') {
      _promptCtrl.clear();
      setState(() => _promptText = '');
      _showModelAndEffortPicker();
      return;
    }
    if (cmd == '/new') {
      _promptCtrl.clear();
      setState(() {
        _promptText = '';
        _conversationId = null;
        _conversationTitle = null;
        _messages.clear();
      });
      return;
    }
    final text = '$cmd ';
    _promptCtrl.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    setState(() => _promptText = text);
  }

  Widget _buildFloatingComposer() {
    final showSlash = _promptText.startsWith('/') && !_promptText.contains(' ');
    final allSlash = <(String, String)>[
      ..._slashCommands,
      ..._customSkills.map((s) => ('/$s', 'Custom skill')),
    ];
    final slashMatches = showSlash
        ? allSlash
            .where((c) => c.$1.toLowerCase().contains(_promptText.toLowerCase()))
            .toList()
        : const <(String, String)>[];

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (slashMatches.isNotEmpty)
            Container(
              margin: const EdgeInsets.only(bottom: 8),
              constraints: const BoxConstraints(maxHeight: 220),
              decoration: BoxDecoration(
                color: const Color(0xFF202533),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: const Color(0xFF343B4D)),
              ),
              child: ListView.separated(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(vertical: 6),
                itemCount: slashMatches.length,
                separatorBuilder: (_, __) => const Divider(height: 1, color: Color(0xFF2B3142)),
                itemBuilder: (_, i) {
                  final item = slashMatches[i];
                  return ListTile(
                    dense: true,
                    visualDensity: VisualDensity.compact,
                    leading: const Icon(Icons.bolt, size: 16, color: Color(0xFF8AB4FF)),
                    title: Text(item.$1, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Color(0xFF8AB4FF))),
                    subtitle: Text(item.$2, style: const TextStyle(fontSize: 11.5, color: Color(0xFF9AA3B2))),
                    onTap: () => _applySlashCommand(item.$1),
                  );
                },
              ),
            ),
          if (_attachments.isNotEmpty)
            Container(
              height: 34,
              margin: const EdgeInsets.only(bottom: 8),
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: _attachments.length,
                separatorBuilder: (_, __) => const SizedBox(width: 6),
                itemBuilder: (_, i) {
                  final f = _attachments[i];
                  return InputChip(
                    label: Text(f.name, style: const TextStyle(fontSize: 11.5)),
                    avatar: const Icon(Icons.insert_drive_file, size: 14),
                    onDeleted: () => setState(() => _attachments.removeAt(i)),
                    visualDensity: VisualDensity.compact,
                    backgroundColor: const Color(0xFF202533),
                    side: const BorderSide(color: Color(0xFF32394A)),
                  );
                },
              ),
            ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            decoration: BoxDecoration(
              color: const Color(0xFF202533),
              borderRadius: BorderRadius.circular(28),
              border: Border.all(color: const Color(0xFF343B4D)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                IconButton(
                  onPressed: _isRunning ? null : _pickAttachments,
                  icon: const Icon(Icons.add, color: Colors.white),
                  tooltip: 'Lampirkan file',
                ),
                Expanded(
                  child: TextField(
                    controller: _promptCtrl,
                    onChanged: (v) => setState(() => _promptText = v),
                    minLines: 1,
                    maxLines: 5,
                    textInputAction: TextInputAction.newline,
                    decoration: const InputDecoration(
                      hintText: 'Message Antigravity...',
                      hintStyle: TextStyle(color: Color(0xFF8A94A6)),
                      border: InputBorder.none,
                      contentPadding: EdgeInsets.symmetric(horizontal: 4, vertical: 11),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 180),
                  child: IconButton.filled(
                    key: ValueKey(_isRunning),
                    onPressed: _isRunning ? _bridge.stopTurn : () => _sendPrompt(),
                    style: IconButton.styleFrom(
                      backgroundColor: _isRunning ? Colors.redAccent : const Color(0xFF343B4D),
                      minimumSize: const Size(40, 40),
                    ),
                    icon: Icon(_isRunning ? Icons.stop : Icons.arrow_upward, size: 20),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
