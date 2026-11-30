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
  String _workspace = '/sdcard';
  String _mode = 'auto';
  String _model = 'flash';
  bool _skipPermissions = false;
  String? _conversationId;
  List<String> _conversationLines = [];
  String _searchQuery = '';
  final List<ChatMessage> _messages = [];
  StreamSubscription<AgyEvent>? _sub;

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
    setState(() {
      _status = status;
      _workspace = prefs.getString('workspace') ?? status.defaultWorkspace;
      _mode = prefs.getString('mode') ?? 'auto';
      _model = prefs.getString('model') ?? 'flash';
      _skipPermissions = prefs.getBool('skipPermissions') ?? false;
      _showSetup = !status.hasBinary;
    });

    _sub = _bridge.events.listen(_handleEvent);
    if (status.hasBinary) {
      _loadConversations();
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
            if (chunk.toolStatus!.isNotEmpty) {
              last.toolLogs.add(chunk.toolStatus!);
            }
          }
        }
      });
      _scrollToBottom();
    } else if (event.type == 'stderr') {
      setState(() {
        if (_messages.isNotEmpty && !_messages.last.isUser && event.data.trim().isNotEmpty) {
          _messages.last.status = event.data.trim();
        }
      });
    } else if (event.type == 'done' || event.type == 'error') {
      setState(() {
        _isRunning = false;
        if (_messages.isNotEmpty && !_messages.last.isUser) {
          _messages.last.status = event.type == 'error' ? 'Error' : null;
          if (event.type == 'error') {
            _messages.last.text += '\n\n> **Error:** ${event.data}';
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
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _loadConversations() async {
    try {
      final out = await _bridge.runOnce(['conversations', 'list'], cwd: _workspace);
      if (mounted) {
        setState(() {
          _conversationLines = out
              .split('\n')
              .map((e) => e.trim())
              .where((e) => e.isNotEmpty)
              .toList();
        });
      }
    } catch (_) {}
  }

  Future<void> _sendPrompt([String? preset]) async {
    final prompt = (preset ?? _promptCtrl.text).trim();
    if (prompt.isEmpty || _isRunning) return;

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
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('workspace', dir);
    setState(() => _workspace = dir);
  }

  Future<void> _savePref(String key, String value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, value);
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
    return _showSetup ? _buildSetupScreen() : _buildChatScreen();
  }

  Widget _buildSetupScreen() {
    final s = _status!;
    return Scaffold(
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
            subtitle: 'Import agy / agy.va39 dari storage HP',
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
    final filteredSessions = _conversationLines
        .where((l) => _searchQuery.isEmpty || l.toLowerCase().contains(_searchQuery.toLowerCase()))
        .toList();

    return Scaffold(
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
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: const Color(0xFF1F2733),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(_model, style: const TextStyle(fontSize: 10.5, color: Color(0xFF8AB4FF))),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  '$wsName  •  $_mode${_skipPermissions ? ' • auto-approve' : ''}',
                  style: const TextStyle(fontSize: 11.5, color: Colors.grey),
                ),
              ],
            ),
          ),
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.add_comment_outlined, size: 20),
            onPressed: () => setState(() {
              _conversationId = null;
              _messages.clear();
            }),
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
                trailing: DropdownButton<String>(
                  value: ['flash_lite', 'flash', 'pro'].contains(_model) ? _model : 'flash',
                  underline: const SizedBox.shrink(),
                  items: const [
                    DropdownMenuItem(value: 'flash_lite', child: Text('flash_lite')),
                    DropdownMenuItem(value: 'flash', child: Text('flash')),
                    DropdownMenuItem(value: 'pro', child: Text('pro')),
                  ],
                  onChanged: (v) {
                    if (v == null) return;
                    _savePref('model', v);
                    setState(() => _model = v);
                  },
                ),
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
                        itemBuilder: (_, i) => ListTile(
                          dense: true,
                          leading: const Icon(Icons.chat_bubble_outline, size: 16, color: Colors.grey),
                          title: Text(
                            filteredSessions[i],
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12.5),
                          ),
                        ),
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
            const Text(
              'Pilih aksi cepat di bawah atau ketik perintah langsung.',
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

    return Container(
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
          if (m.status != null && m.status!.isNotEmpty)
            Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: const Color(0xFF1F2733),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.amberAccent),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      m.status!,
                      style: const TextStyle(fontSize: 11.5, color: Colors.amberAccent),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          MarkdownBody(
            data: m.text.isEmpty ? '_Menunggu respons..._' : m.text,
            selectable: true,
          ),
          if (m.text.isNotEmpty)
            Align(
              alignment: Alignment.centerRight,
              child: IconButton(
                icon: const Icon(Icons.copy, size: 15, color: Colors.grey),
                visualDensity: VisualDensity.compact,
                tooltip: 'Salin',
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: m.text));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Disalin ke clipboard'), duration: Duration(seconds: 1)),
                  );
                },
              ),
            ),
        ],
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
              Row(
                children: [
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
                    label: _skipPermissions ? 'auto-approve ON' : 'ask permissions',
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
                  IconButton.filled(
                    onPressed: _isRunning ? _bridge.stopTurn : () => _sendPrompt(),
                    style: IconButton.styleFrom(
                      backgroundColor: _isRunning ? Colors.redAccent : const Color(0xFF5B8CFF),
                      minimumSize: const Size(46, 46),
                    ),
                    icon: Icon(_isRunning ? Icons.stop : Icons.arrow_upward),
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
