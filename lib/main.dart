import 'dart:async';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'agy_bridge.dart';

void main() {
  runApp(const AgyGoApp());
}

class AgyGoApp extends StatelessWidget {
  const AgyGoApp({super.key});

  @override
  Widget build(BuildContext context) {
    const bg = Color(0xFF0D1117);
    const surface = Color(0xFF161B22);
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
        appBarTheme: const AppBarTheme(
          backgroundColor: bg,
          elevation: 0,
          scrolledUnderElevation: 0,
        ),
        drawerTheme: const DrawerThemeData(backgroundColor: bg),
        bottomSheetTheme: const BottomSheetThemeData(
          backgroundColor: surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
          ),
        ),
        cardTheme: CardTheme(
          color: surface,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: const BorderSide(color: Color(0xFF262C36)),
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
  final List<String> toolLogs = [];
  bool showLogs = false;

  ChatMessage({required this.isUser, required this.text, this.status});
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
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
  List<AgyModel> _models = kDefaultModels;
  List<AgyConversation> _conversations = [];
  String _searchQuery = '';
  final List<ChatMessage> _messages = [];
  StreamSubscription<AgyEvent>? _sub;

  static const _efforts = ['auto', 'low', 'medium', 'high', 'xhigh', 'max'];
  static const _quickPrompts = [
    ('Jelaskan project', 'Jelaskan struktur dan fungsi utama project di workspace ini secara singkat.'),
    ('Cek git status', 'Jalankan git status dan ringkas perubahan yang ada.'),
    ('Cari bug', 'Review file utama di workspace ini dan cari potensi bug atau edge case.'),
    ('Rapikan kode', 'Cek apakah ada kode duplikat atau yang bisa disederhanakan di workspace ini.'),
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

    setState(() {
      _status = status;
      _workspace = prefs.getString('workspace') ?? status.defaultWorkspace;
      _mode = prefs.getString('mode') ?? 'auto';
      _model = validSavedModel;
      _effort = prefs.getString('effort') ?? 'auto';
      _skipPermissions = prefs.getBool('skipPermissions') ?? false;
      _showSetup = !status.hasBinary;
    });

    _sub = _bridge.events.listen(_handleEvent);
    if (status.hasBinary) {
      _loadConversations();
      _refreshModels();
    }
  }

  void _handleEvent(AgyEvent event) {
    if (!mounted) return;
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
            _messages.last.text = '_Selesai tanpa output teks._';
          }
        }
      });
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(
          _scrollCtrl.position.maxScrollExtent,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  Future<void> _loadConversations() async {
    final list = await _bridge.fetchConversations(cwd: _workspace);
    if (mounted) {
      setState(() => _conversations = list);
    }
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

  Future<void> _sendPrompt([String? preset]) async {
    final prompt = (preset ?? _promptCtrl.text).trim();
    if (prompt.isEmpty || _isRunning) return;

    HapticFeedback.lightImpact();
    if (preset == null) _promptCtrl.clear();
    setState(() {
      _isRunning = true;
      _messages.add(ChatMessage(isUser: true, text: prompt));
      _messages.add(ChatMessage(isUser: false, text: '', status: 'Menghubungkan agy...'));
    });
    _scrollToBottom();

    await _bridge.startTurn(
      prompt: prompt,
      cwd: _workspace,
      model: _model,
      effort: _effort,
      mode: _mode,
      conversationId: _conversationId,
      skipPermissions: _skipPermissions,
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

  void _showModelPicker() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(color: Colors.grey[700], borderRadius: BorderRadius.circular(2)),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    const Text('Pilih Model', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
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
                const SizedBox(height: 6),
                ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.55),
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: _models.length,
                    itemBuilder: (_, i) {
                      final m = _models[i];
                      final selected = m.id == _model;
                      return ListTile(
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        selected: selected,
                        selectedTileColor: const Color(0xFF5B8CFF).withOpacity(0.14),
                        leading: Icon(
                          selected ? Icons.check_circle : Icons.auto_awesome_outlined,
                          color: selected ? const Color(0xFF5B8CFF) : Colors.grey,
                          size: 20,
                        ),
                        title: Text(m.label, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
                        subtitle: Text(m.id, style: const TextStyle(fontSize: 11.5, color: Colors.grey)),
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

  void _showEffortPicker() {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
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
              const SizedBox(height: 14),
              const Text('Reasoning Effort', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              const Text(
                'Pilih "auto" untuk model yang levelnya sudah bawaan (mis. Hydrogen/Flash).',
                style: TextStyle(fontSize: 12, color: Colors.grey),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: _efforts.map((e) {
                  final selected = e == _effort;
                  return ChoiceChip(
                    label: Text(e),
                    selected: selected,
                    onSelected: (_) async {
                      await _savePref('effort', e);
                      setState(() => _effort = e);
                      if (ctx.mounted) Navigator.pop(ctx);
                    },
                  );
                }).toList(),
              ),
            ],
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
      appBar: AppBar(
        title: const Text('Setup agy-go', style: TextStyle(fontWeight: FontWeight.w600)),
        actions: [
          if (s.hasBinary)
            TextButton(
              onPressed: () => setState(() => _showSetup = false),
              child: const Text('Tutup'),
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFF5B8CFF).withOpacity(0.15),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(Icons.bolt, color: Color(0xFF5B8CFF)),
                  ),
                  const SizedBox(width: 14),
                  const Expanded(
                    child: Text(
                      'Antigravity CLI (agy) langsung di Android dengan akun Google AI Pro — tanpa Termux.',
                      style: TextStyle(fontSize: 13.5, height: 1.4),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          _setupStepCard(
            done: s.hasBinary,
            title: '1. Binary agy',
            subtitle: 'Import agy / agy.va39 dari folder Download',
            actionLabel: s.hasBinary ? 'Ganti' : 'Import',
            onTap: () => _pickAndImport(isBinary: true),
          ),
          const SizedBox(height: 10),
          _setupStepCard(
            done: s.hasToken,
            title: '2. OAuth Token (Google AI Pro)',
            subtitle: 'Import file antigravity-oauth-token',
            actionLabel: s.hasToken ? 'Ganti' : 'Import',
            onTap: () => _pickAndImport(isBinary: false),
          ),
          const SizedBox(height: 10),
          _setupStepCard(
            done: true,
            iconOverride: Icons.folder_open,
            title: '3. Izin Storage HP',
            subtitle: 'Akses folder project di /sdcard',
            actionLabel: 'Izinkan',
            onTap: _requestStorage,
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
            label: const Text('Mulai Pakai agy-go'),
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
          ),
        ],
      ),
    );
  }

  Widget _setupStepCard({
    required bool done,
    required String title,
    required String subtitle,
    required String actionLabel,
    required VoidCallback onTap,
    IconData? iconOverride,
  }) {
    return Card(
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        leading: Icon(
          iconOverride ?? (done ? Icons.check_circle : Icons.radio_button_unchecked),
          color: iconOverride != null
              ? const Color(0xFF5B8CFF)
              : (done ? Colors.greenAccent : Colors.grey),
        ),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14.5)),
        subtitle: Text(subtitle, style: const TextStyle(fontSize: 12.5, color: Colors.grey)),
        trailing: OutlinedButton(onPressed: onTap, child: Text(actionLabel)),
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
      key: const ValueKey('chat'),
      appBar: AppBar(
        titleSpacing: 0,
        title: InkWell(
          onTap: _pickWorkspace,
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: _isRunning ? Colors.amberAccent : Colors.greenAccent,
                      ),
                    ),
                    const SizedBox(width: 8),
                    const Text('agy-go', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                    const SizedBox(width: 8),
                    Flexible(
                      child: GestureDetector(
                        onTap: _showModelPicker,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: const Color(0xFF1F2733),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: const Color(0xFF2D3646)),
                          ),
                          child: Text(
                            _modelLabel(_model),
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 10.5, color: Color(0xFF8AB4FF)),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  '$wsName  •  $_mode  •  effort: $_effort',
                  style: const TextStyle(fontSize: 11.5, color: Colors.grey),
                ),
              ],
            ),
          ),
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.add_comment_outlined, size: 20),
            onPressed: () {
              HapticFeedback.selectionClick();
              setState(() {
                _conversationId = null;
                _messages.clear();
              });
            },
            tooltip: 'Chat Baru',
          ),
        ],
      ),
      drawer: Drawer(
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
                        fillColor: const Color(0xFF161B22),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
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
                leading: const Icon(Icons.auto_awesome_outlined, size: 20),
                title: const Text('Model'),
                subtitle: Text(_modelLabel(_model), maxLines: 1, overflow: TextOverflow.ellipsis),
                onTap: () {
                  Navigator.pop(context);
                  _showModelPicker();
                },
              ),
              ListTile(
                dense: true,
                leading: const Icon(Icons.psychology_outlined, size: 20),
                title: const Text('Reasoning Effort'),
                subtitle: Text(_effort),
                onTap: () {
                  Navigator.pop(context);
                  _showEffortPicker();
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
                            selectedTileColor: const Color(0xFF5B8CFF).withOpacity(0.14),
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
                            onTap: () {
                              HapticFeedback.selectionClick();
                              Navigator.pop(context);
                              setState(() {
                                _conversationId = s.id;
                                _messages.clear();
                              });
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
      ),
      body: Column(
        children: [
          Expanded(
            child: _messages.isEmpty
                ? _buildEmptyState(wsName)
                : ListView.builder(
                    controller: _scrollCtrl,
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                    itemCount: _messages.length,
                    itemBuilder: (context, idx) => _buildMessageItem(_messages[idx]),
                  ),
          ),
          _buildComposer(),
        ],
      ),
    );
  }

  Widget _buildEmptyState(String wsName) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFF161B22),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: const Color(0xFF262C36)),
              ),
              child: const Icon(Icons.terminal, size: 32, color: Color(0xFF5B8CFF)),
            ),
            const SizedBox(height: 14),
            Text('Siap di $wsName', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            Text(
              'Model: ${_modelLabel(_model)}',
              style: const TextStyle(fontSize: 12.5, color: Color(0xFF8AB4FF)),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 6),
            const Text(
              'Pilih aksi cepat atau langsung ketik perintah di bawah.',
              style: TextStyle(fontSize: 13, color: Colors.grey),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 18),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: _quickPrompts
                  .map(
                    (q) => ActionChip(
                      backgroundColor: const Color(0xFF161B22),
                      side: const BorderSide(color: Color(0xFF262C36)),
                      label: Text(q.$1, style: const TextStyle(fontSize: 12.5)),
                      onPressed: () => _sendPrompt(q.$2),
                    ),
                  )
                  .toList(),
            ),
          ],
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
            color: Color(0xFF254B8A),
            borderRadius: BorderRadius.only(
              topLeft: Radius.circular(16),
              topRight: Radius.circular(16),
              bottomLeft: Radius.circular(16),
              bottomRight: Radius.circular(4),
            ),
          ),
          child: SelectableText(m.text, style: const TextStyle(fontSize: 14, height: 1.4)),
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
          color: const Color(0xFF161B22),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0xFF262C36)),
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
                          color: const Color(0xFF1F2733),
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
                              const Icon(Icons.check_circle_outline, size: 14, color: Colors.greenAccent),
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
                          color: const Color(0xFF0D1117),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: const Color(0xFF262C36)),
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
              styleSheet: MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
                p: const TextStyle(fontSize: 14, height: 1.45),
                code: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 12.5,
                  backgroundColor: Color(0xFF0D1117),
                  color: Color(0xFF8AB4FF),
                ),
                codeblockPadding: const EdgeInsets.all(12),
                codeblockDecoration: BoxDecoration(
                  color: const Color(0xFF0D1117),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFF262C36)),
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

  Widget _buildComposer() {
    return Container(
      decoration: const BoxDecoration(
        color: Color(0xFF161B22),
        border: Border(top: BorderSide(color: Color(0xFF262C36))),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    _miniChip(
                      label: _modelLabel(_model),
                      icon: Icons.auto_awesome,
                      active: true,
                      onTap: _showModelPicker,
                    ),
                    const SizedBox(width: 8),
                    _miniChip(
                      label: 'effort: $_effort',
                      icon: Icons.psychology_outlined,
                      active: _effort != 'auto',
                      onTap: _showEffortPicker,
                    ),
                    const SizedBox(width: 8),
                    _miniChip(
                      label: _mode,
                      icon: Icons.tune,
                      onTap: () async {
                        const modes = ['auto', 'accept-edits', 'plan'];
                        final next = modes[(modes.indexOf(_mode) + 1) % modes.length];
                        await _savePref('mode', next);
                        setState(() => _mode = next);
                      },
                    ),
                    const SizedBox(width: 8),
                    _miniChip(
                      label: _skipPermissions ? 'auto-approve' : 'ask perm',
                      icon: _skipPermissions ? Icons.verified_user : Icons.shield_outlined,
                      active: _skipPermissions,
                      onTap: () async {
                        final next = !_skipPermissions;
                        final prefs = await SharedPreferences.getInstance();
                        await prefs.setBool('skipPermissions', next);
                        setState(() => _skipPermissions = next);
                      },
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _promptCtrl,
                      minLines: 1,
                      maxLines: 5,
                      textInputAction: TextInputAction.newline,
                      decoration: InputDecoration(
                        hintText: 'Suruh agy ngapain...',
                        filled: true,
                        fillColor: const Color(0xFF0D1117),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: const BorderSide(color: Color(0xFF262C36)),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: const BorderSide(color: Color(0xFF262C36)),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 180),
                    child: IconButton.filled(
                      key: ValueKey(_isRunning),
                      onPressed: _isRunning ? _bridge.stopTurn : () => _sendPrompt(),
                      style: IconButton.styleFrom(
                        backgroundColor: _isRunning ? Colors.redAccent : const Color(0xFF5B8CFF),
                        minimumSize: const Size(46, 46),
                      ),
                      icon: Icon(_isRunning ? Icons.stop : Icons.arrow_upward),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _miniChip({
    required String label,
    required IconData icon,
    required VoidCallback onTap,
    bool active = false,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
          color: active ? const Color(0xFF5B8CFF).withOpacity(0.18) : const Color(0xFF0D1117),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: active ? const Color(0xFF5B8CFF) : const Color(0xFF262C36)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: active ? const Color(0xFF8AB4FF) : Colors.grey),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(fontSize: 11.5, color: active ? const Color(0xFF8AB4FF) : Colors.grey[300]),
            ),
          ],
        ),
      ),
    );
  }
}
