import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../main.dart';
import '../services/ai_service.dart';
import '../services/shizuku_service.dart';
import '../services/screen_automation_service.dart';
import '../services/telegram_service.dart';
import '../services/kali_bridge_service.dart';
import 'task_history_screen.dart';
import 'package:flutter_overlay_window/flutter_overlay_window.dart';
import '../config/feature_flags.dart';
import '../config/voice_microphone_config.dart';
import '../services/location_agent_service.dart';
import '../services/self_source_service.dart';
import '../services/runtime_introspection_service.dart';
import '../services/self_awareness_service.dart';
import '../services/autopilot_service.dart';
import '../services/sync_service.dart';

class SettingsScreen extends StatefulWidget {
  final AiService aiService;
  final ShizukuService shizukuService;
  final ScreenAutomationService screenAutomationService;
  final TelegramService telegramService;
  final KaliBridgeService kaliBridge;

  const SettingsScreen({
    super.key,
    required this.aiService,
    required this.shizukuService,
    required this.screenAutomationService,
    required this.telegramService,
    required this.kaliBridge,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen>
    with WidgetsBindingObserver {
  late TextEditingController _apiKeyController;
  late TextEditingController _baseUrlController;
  late TextEditingController _modelController;
  late TextEditingController _telegramTokenController;
  late TextEditingController _kaliHostController;
  late TextEditingController _kaliPortController;
  late TextEditingController _kaliTokenController;
  late TextEditingController _termuxTokenController;
  bool _kaliOnline = false;
  bool _obscureKey = true;
  bool _telegramEnabled = false;
  double _maxSteps = 15;
  bool _disableMaxSteps = false;
  late TextEditingController _maxTokensController;
  double _temperature = 1.0;
  bool _useScreenCompression = true;
  bool _useSystemPrompt = true;
  bool _floatingIconEnabled = false;
  bool _isOverlayPermissionGranted = false;
  bool _locationTracking = false;
  double _dailyKm = 0.0;
  bool _exclusiveMicrophoneMode = false;
  MicrophoneOwner _exclusiveMicrophoneOwner = MicrophoneOwner.none;

  // Fase 3 — estado SELF.
  bool _selfSourceEnabled = true;
  bool _selfIntrospectionEnabled = true;
  bool _selfReflectionEnabled = false;
  int _selfObserverInt = 30;
  int _selfReflectInt = 600;
  int _selfNotesCount = 0;

  // Fase 2 — Autopiloto.
  bool _autopilotEnabled = false;

  // Fase 3 — sincronizacao com a GUI do PC.
  bool _syncEnabled = false;
  int _syncInterval = 5;
  String? _syncLast;
  String? _syncError;
  String? _guiUrl;

  final Map<String, PermissionStatus> _permissions = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _apiKeyController = TextEditingController(text: widget.aiService.apiKey);
    _baseUrlController = TextEditingController(text: widget.aiService.baseUrl);
    _modelController = TextEditingController(text: widget.aiService.model);
    _telegramTokenController = TextEditingController(
      text: widget.telegramService.botToken,
    );
    _telegramEnabled = widget.telegramService.isEnabled;
    _kaliHostController = TextEditingController(text: widget.kaliBridge.host);
    _kaliPortController = TextEditingController(
      text: widget.kaliBridge.port.toString(),
    );
    _kaliTokenController = TextEditingController(text: widget.kaliBridge.token);
    _termuxTokenController = TextEditingController();
    SharedPreferences.getInstance().then((prefs) {
      if (mounted) _termuxTokenController.text = prefs.getString('termux_server_token') ?? '';
    });
    _maxSteps = widget.aiService.rawMaxSteps.toDouble();
    _disableMaxSteps = widget.aiService.disableMaxSteps;
    _temperature = widget.aiService.temperature;
    _maxTokensController = TextEditingController(
      text: widget.aiService.maxTokens.toString(),
    );
    _useScreenCompression = widget.aiService.useScreenCompression;
    _useSystemPrompt = widget.aiService.useSystemPrompt;

    // Auto-save listeners
    _apiKeyController.addListener(_autoSave);
    _baseUrlController.addListener(_autoSave);
    _modelController.addListener(_autoSave);
    _telegramTokenController.addListener(_autoSave);
    _maxTokensController.addListener(_autoSave);
    _kaliHostController.addListener(_autoSave);
    _kaliPortController.addListener(_autoSave);
    _kaliTokenController.addListener(_autoSave);
    _termuxTokenController.addListener(_autoSave);

    _checkPermissions();
    _loadLocationStatus();
    VoiceMicrophoneConfig.instance.load().then((_) {
      if (mounted) {
        setState(() {
          _exclusiveMicrophoneMode = VoiceMicrophoneConfig.instance.enabled;
          _exclusiveMicrophoneOwner = VoiceMicrophoneConfig.instance.owner;
        });
      }
    });
    // O Autopiloto carrega a config de forma assíncrona antes de o painel SELF
    // ler o estado, para o toggle mostrar o valor certo logo à abertura.
    AutopilotService.instance.load().then((_) => _loadSelfState());
    _loadSelfState();
    if (FeatureFlags.floatingOverlayEnabled) {
      _checkOverlayStatus();
    }
  }

  Future<void> _loadSelfState() async {
    final sa = SelfAwarenessService.instance;
    if (mounted) {
      setState(() {
        _selfSourceEnabled = SelfSourceService.instance.enabled;
        _selfIntrospectionEnabled =
            RuntimeIntrospectionService.instance.enabled;
        _selfReflectionEnabled = sa.reflectionEnabled;
        _selfObserverInt = sa.observerIntervalS;
        _selfReflectInt = sa.reflectIntervalS;
        _selfNotesCount = sa.notes.length;
        _autopilotEnabled = AutopilotService.instance.enabled;
        _syncEnabled = SyncService.instance.enabled;
        _syncInterval = SyncService.instance.intervalS;
        _syncLast = SyncService.instance.lastSyncAt?.toIso8601String();
        _syncError = SyncService.instance.lastError;
        _guiUrl =
            '${widget.kaliBridge.baseUrl}/?token='
            '${widget.kaliBridge.token}';
      });
    }
  }

  /// O estado da GUI vive no mesmo painel SELF/Autopiloto.
  Future<void> _loadSyncState() => _loadSelfState();

  Future<void> _loadLocationStatus() async {
    final km = await LocationAgentService.instance.dailyDistanceKm();
    final permission = await Permission.locationWhenInUse.status;
    if (mounted) {
      setState(() {
        _locationTracking = LocationAgentService.instance.isTracking;
        _dailyKm = km;
        _permissions['Location'] = permission;
      });
    }
  }

  Future<void> _toggleLocationTracking(bool enable) async {
    String message;
    if (enable) {
      message = await LocationAgentService.instance.startTracking();
    } else {
      message = await LocationAgentService.instance.stopTracking();
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
      );
    }
    _loadLocationStatus();
  }

  Future<void> _showIntervalDialog({
    required String title,
    required int value,
    required int min,
    required int max,
    required int divisions,
    required Future<void> Function(int) onSet,
  }) async {
    var current = value;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text(title),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '$current s',
                style: Theme.of(dialogContext).textTheme.titleLarge,
              ),
              Slider(
                value: current.toDouble(),
                min: min.toDouble(),
                max: max.toDouble(),
                divisions: divisions,
                label: '$current s',
                onChanged: (v) => setDialogState(() => current = v.round()),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () async {
                Navigator.pop(dialogContext);
                await onSet(current);
              },
              child: const Text('Aplicar'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showSelfNotes() async {
    final text = SelfAwarenessService.instance.notesText(limit: 20);
    await _showSelfText('Diário interno da IA', text);
  }

  Future<void> _showSelfSnapshot() async {
    final text = await RuntimeIntrospectionService.instance.inspect(full: true);
    await _showSelfText('Snapshot de runtime', text);
  }

  Future<void> _showSelfText(String title, String text) async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(
          child: SizedBox(
            width: double.maxFinite,
            child: SelectableText(
              text,
              style: const TextStyle(fontSize: 12, height: 1.4),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Fechar'),
          ),
        ],
      ),
    );
  }

  Future<void> _checkOverlayStatus() async {
    bool isActive = await FlutterOverlayWindow.isActive();
    bool isGranted = await FlutterOverlayWindow.isPermissionGranted();
    if (mounted) {
      setState(() {
        _floatingIconEnabled = isActive;
        _isOverlayPermissionGranted = isGranted;
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _apiKeyController.removeListener(_autoSave);
    _baseUrlController.removeListener(_autoSave);
    _modelController.removeListener(_autoSave);
    _telegramTokenController.removeListener(_autoSave);
    _maxTokensController.removeListener(_autoSave);
    _kaliHostController.removeListener(_autoSave);
    _kaliPortController.removeListener(_autoSave);
    _kaliTokenController.removeListener(_autoSave);
    _termuxTokenController.removeListener(_autoSave);
    _apiKeyController.dispose();
    _baseUrlController.dispose();
    _modelController.dispose();
    _telegramTokenController.dispose();
    _maxTokensController.dispose();
    _kaliHostController.dispose();
    _kaliPortController.dispose();
    _kaliTokenController.dispose();
    _termuxTokenController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _checkPermissions();
      if (FeatureFlags.floatingOverlayEnabled) {
        _checkOverlayStatus();
      }
    }
  }

  Future<void> _checkPermissions() async {
    final perms = {
      'Microphone': Permission.microphone,
      'Contacts': Permission.contacts,
      'Phone': Permission.phone,
      'SMS': Permission.sms,
      'Notifications': Permission.notification,
      'Location': Permission.locationWhenInUse,
    };

    for (final entry in perms.entries) {
      _permissions[entry.key] = await entry.value.status;
    }
    final overlayGranted = FeatureFlags.floatingOverlayEnabled
        ? await FlutterOverlayWindow.isPermissionGranted()
        : false;
    if (mounted) {
      setState(() {
        _isOverlayPermissionGranted = overlayGranted;
      });
    }
  }

  Future<void> _requestPermission(String name, Permission permission) async {
    final status = await permission.request();
    setState(() => _permissions[name] = status);
  }

  void _autoSave() {
    widget.aiService.saveSettings(
      apiKey: _apiKeyController.text.trim(),
      baseUrl: _baseUrlController.text.trim(),
      model: _modelController.text.trim(),
    );

    widget.telegramService.saveSettings(
      botToken: _telegramTokenController.text.trim(),
      isEnabled: _telegramEnabled,
    );

    widget.aiService.saveMaxSteps(_maxSteps.toInt());
    widget.aiService.saveDisableMaxSteps(_disableMaxSteps);
    widget.aiService.saveAdvancedSettings(
      temperature: _temperature,
      maxTokens: int.tryParse(_maxTokensController.text) ?? 1024,
      useScreenCompression: _useScreenCompression,
      useSystemPrompt: _useSystemPrompt,
    );

    widget.kaliBridge.saveConfig(
      host: _kaliHostController.text,
      port: int.tryParse(_kaliPortController.text) ?? 8765,
      token: _kaliTokenController.text,
    );
    SharedPreferences.getInstance().then((prefs) =>
      prefs.setString('termux_server_token', _termuxTokenController.text.trim()));
  }

  Future<void> _fetchModels() async {
    final baseUrl = _baseUrlController.text.trim();
    final apiKey = _apiKeyController.text.trim();

    if (baseUrl.isEmpty || apiKey.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please enter Base URL and API Key first.'),
        ),
      );
      return;
    }

    // Show loading
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => const Center(child: CircularProgressIndicator()),
    );

    final models = await widget.aiService.fetchAvailableModels(baseUrl, apiKey);

    // Hide loading
    if (mounted) Navigator.pop(context);

    if (models.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('No models found or error fetching models.'),
          ),
        );
      }
      return;
    }

    if (mounted) {
      final isNvidia = AiService.isNvidiaBaseUrl(baseUrl);
      showDialog(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(
            isNvidia ? 'Select a Free NVIDIA Model' : 'Select a Model',
          ),
          content: SizedBox(
            width: double.maxFinite,
            height: 300,
            child: ListView.builder(
              itemCount: models.length,
              itemBuilder: (context, index) {
                return ListTile(
                  title: Text(models[index]),
                  onTap: () {
                    setState(() {
                      _modelController.text = models[index];
                    });
                    Navigator.pop(context);
                  },
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
          ],
        ),
      );
    }
  }

  Widget _buildSettingsCard({
    required IconData icon,
    required String title,
    String? subtitle,
    required List<Widget> children,
    required bool isDark,
  }) {
    return Card(
      margin: const EdgeInsets.only(bottom: 20),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Theme.of(context).primaryColor.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    icon,
                    color: Theme.of(context).primaryColor,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      if (subtitle != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          subtitle,
                          style: TextStyle(
                            fontSize: 12,
                            color: isDark
                                ? const Color(0xFF94A3B8)
                                : const Color(0xFF475569),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            ...children,
          ],
        ),
      ),
    );
  }

  InputDecoration _buildInputDecoration({
    required String labelText,
    required String hintText,
    Widget? prefixIcon,
    Widget? suffixIcon,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return InputDecoration(
      labelText: labelText,
      hintText: hintText,
      prefixIcon: prefixIcon,
      suffixIcon: suffixIcon,
      filled: true,
      fillColor: isFutureMode()
          ? FutureColors.surfaceHigh
          : (isDark ? const Color(0xFF0F172A) : const Color(0xFFF8FAFC)),
      labelStyle: TextStyle(
        color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
        fontSize: 13,
        fontWeight: FontWeight.w600,
      ),
      hintStyle: TextStyle(
        color: isDark ? const Color(0xFF475569) : const Color(0xFF94A3B8),
        fontSize: 13,
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(
          color: isFutureMode()
              ? FutureColors.border.withOpacity(0.4)
              : (isDark ? const Color(0xFF1E293B) : const Color(0xFFE2E8F0)),
          width: 1.2,
        ),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(
          color: isFutureMode()
              ? FutureColors.border.withOpacity(0.4)
              : (isDark ? const Color(0xFF1E293B) : const Color(0xFFE2E8F0)),
          width: 1.2,
        ),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(
          color: Theme.of(context).colorScheme.primary,
          width: 1.8,
        ),
      ),
      floatingLabelBehavior: FloatingLabelBehavior.auto,
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Settings',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 40),
        children: [
          // 1. Appearance Card
          _buildSettingsCard(
            icon: Icons.palette_outlined,
            title: 'Appearance',
            subtitle: 'Choose your preferred color theme',
            isDark: isDark,
            children: [
              ValueListenableBuilder<AgentTheme>(
                valueListenable: themeNotifier,
                builder: (context, currentMode, _) {
                  return SizedBox(
                    width: double.infinity,
                    child: SegmentedButton<AgentTheme>(
                      style: SegmentedButton.styleFrom(
                        selectedBackgroundColor: Theme.of(
                          context,
                        ).colorScheme.primary,
                        selectedForegroundColor: Colors.white,
                        backgroundColor: isFutureMode()
                            ? FutureColors.surface
                            : (isDark ? const Color(0xFF1E293B) : Colors.white),
                        foregroundColor: isDark ? Colors.white : Colors.black87,
                        side: BorderSide(
                          color: isFutureMode()
                              ? FutureColors.border.withOpacity(0.4)
                              : (isDark
                                    ? const Color(0xFF334155)
                                    : const Color(0xFFE2E8F0)),
                        ),
                      ),
                      segments: [
                        ButtonSegment(
                          value: AgentTheme.light,
                          label: const Text(
                            'Light',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 12,
                            ),
                          ),
                          icon: const Icon(Icons.light_mode, size: 16),
                        ),
                        ButtonSegment(
                          value: AgentTheme.dark,
                          label: const Text(
                            'Dark',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 12,
                            ),
                          ),
                          icon: const Icon(Icons.dark_mode, size: 16),
                        ),
                        ButtonSegment(
                          value: AgentTheme.future,
                          label: const Text(
                            'Future',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 12,
                            ),
                          ),
                          icon: const Icon(
                            Icons.auto_awesome_rounded,
                            size: 16,
                          ),
                        ),
                      ],
                      selected: {currentMode},
                      onSelectionChanged: (Set<AgentTheme> newSelection) async {
                        final mode = newSelection.first;
                        themeNotifier.value = mode;
                        final prefs = await SharedPreferences.getInstance();
                        await prefs.setString('themeMode', mode.name);
                      },
                    ),
                  );
                },
              ),
            ],
          ),

          // 2. AI Engine Config Card
          _buildSettingsCard(
            icon: Icons.psychology_outlined,
            title: 'AI Engine Configuration',
            subtitle: 'Supports any OpenAI-compatible API endpoint',
            isDark: isDark,
            children: [
              TextField(
                controller: _apiKeyController,
                decoration: _buildInputDecoration(
                  labelText: 'API Key',
                  hintText: 'sk-...',
                  prefixIcon: const Icon(Icons.key_rounded, size: 18),
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscureKey ? Icons.visibility_off : Icons.visibility,
                      size: 18,
                    ),
                    onPressed: () => setState(() => _obscureKey = !_obscureKey),
                  ),
                ),
                obscureText: _obscureKey,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _baseUrlController,
                decoration: _buildInputDecoration(
                  labelText: 'API Base URL',
                  hintText: 'https://api.deepseek.com',
                  prefixIcon: const Icon(Icons.dns_rounded, size: 18),
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  ActionChip(
                    label: const Text(
                      'Local Server',
                      style: TextStyle(fontSize: 11),
                    ),
                    tooltip: 'For local Llama.cpp or LM Studio',
                    onPressed: () =>
                        _baseUrlController.text = 'http://192.168.1.X:8080/v1',
                  ),
                  ActionChip(
                    label: const Text(
                      'Ollama Cloud',
                      style: TextStyle(fontSize: 11),
                    ),
                    onPressed: () {
                      _baseUrlController.text = 'https://ollama.com/v1';
                      _modelController.text = 'gemma3:4b';
                    },
                  ),
                  ActionChip(
                    label: const Text(
                      'DeepSeek',
                      style: TextStyle(fontSize: 11),
                    ),
                    onPressed: () =>
                        _baseUrlController.text = 'https://api.deepseek.com',
                  ),
                  ActionChip(
                    label: const Text('Groq', style: TextStyle(fontSize: 11)),
                    onPressed: () => _baseUrlController.text =
                        'https://api.groq.com/openai/v1',
                  ),
                  ActionChip(
                    avatar: const Icon(Icons.memory_rounded, size: 16),
                    label: const Text('NVIDIA', style: TextStyle(fontSize: 11)),
                    tooltip: 'NVIDIA NIM free endpoints',
                    onPressed: () {
                      _baseUrlController.text = AiService.nvidiaBaseUrl;
                      _modelController.text = AiService.nvidiaDefaultModel;
                    },
                  ),
                  ActionChip(
                    label: const Text('Custom', style: TextStyle(fontSize: 11)),
                    tooltip: 'Clear fields',
                    onPressed: () {
                      _baseUrlController.clear();
                      _apiKeyController.clear();
                      _modelController.clear();
                    },
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _modelController,
                      decoration: _buildInputDecoration(
                        labelText: 'Model',
                        hintText: 'deepseek-chat',
                        prefixIcon: const Icon(
                          Icons.smart_toy_rounded,
                          size: 18,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton.icon(
                    onPressed: _fetchModels,
                    icon: const Icon(
                      Icons.cloud_download,
                      size: 18,
                      color: Colors.white,
                    ),
                    label: const Text(
                      'Fetch',
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Theme.of(context).colorScheme.primary,
                      elevation: 0,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 14,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),

          // 3. Parameters & Tuning Card
          _buildSettingsCard(
            icon: Icons.tune_outlined,
            title: 'Tuning & Boundaries',
            subtitle: 'Configure LLM agent parameters',
            isDark: isDark,
            children: [
              SwitchListTile(
                title: const Text('Disable Maximum Steps'),
                subtitle: const Text(
                  '⚠️ Can cause infinite loops.',
                  style: TextStyle(color: Colors.orange, fontSize: 12),
                ),
                value: _disableMaxSteps,
                onChanged: (bool value) {
                  setState(() {
                    _disableMaxSteps = value;
                  });
                  _autoSave();
                },
                contentPadding: EdgeInsets.zero,
              ),
              if (!_disableMaxSteps) ...[
                const SizedBox(height: 8),
                Text(
                  'Maximum Steps Per Task: ${_maxSteps.toInt()}',
                  style: const TextStyle(
                    fontWeight: FontWeight.w500,
                    fontSize: 13,
                  ),
                ),
                Slider(
                  value: _maxSteps,
                  min: 5,
                  max: 50,
                  divisions: 45,
                  label: _maxSteps.toInt().toString(),
                  onChanged: (value) {
                    setState(() {
                      _maxSteps = value;
                    });
                  },
                  onChangeEnd: (value) {
                    _autoSave();
                  },
                ),
              ],
              const SizedBox(height: 12),
              TextField(
                controller: _maxTokensController,
                keyboardType: TextInputType.number,
                decoration: _buildInputDecoration(
                  labelText: 'Context Limit (Max Tokens)',
                  hintText: '1024',
                  prefixIcon: const Icon(Icons.token_rounded, size: 18),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'Temperature: ${_temperature.toStringAsFixed(2)}',
                style: const TextStyle(
                  fontWeight: FontWeight.w500,
                  fontSize: 13,
                ),
              ),
              Slider(
                value: _temperature,
                min: 0.0,
                max: 2.0,
                divisions: 20,
                label: _temperature.toStringAsFixed(2),
                onChanged: (value) {
                  setState(() {
                    _temperature = value;
                  });
                },
                onChangeEnd: (value) {
                  _autoSave();
                },
              ),
            ],
          ),

          // 4. Behavior & Extensions Card
          _buildSettingsCard(
            icon: Icons.extension_outlined,
            title: 'Behavior & Extensions',
            subtitle: 'Additional feature flags and overlay options',
            isDark: isDark,
            children: [
              SwitchListTile(
                title: const Text('Use Screen Compression'),
                subtitle: const Text(
                  'Removes duplicate elements to save tokens',
                ),
                value: _useScreenCompression,
                onChanged: (bool value) {
                  setState(() {
                    _useScreenCompression = value;
                  });
                  _autoSave();
                },
                contentPadding: EdgeInsets.zero,
              ),
              SwitchListTile(
                title: const Text('Send System Prompt'),
                subtitle: const Text('Turn off for custom LoRA fine-tunes'),
                value: _useSystemPrompt,
                onChanged: (bool value) {
                  setState(() {
                    _useSystemPrompt = value;
                  });
                  _autoSave();
                },
                contentPadding: EdgeInsets.zero,
              ),
              if (FeatureFlags.floatingOverlayEnabled)
                SwitchListTile(
                  title: const Text('Enable Floating Agent Icon'),
                  subtitle: const Text('Assign tasks without opening the app'),
                  value: _floatingIconEnabled,
                  onChanged: (val) async {
                    if (val) {
                      bool? isGranted =
                          await FlutterOverlayWindow.isPermissionGranted();
                      if (isGranted != true) {
                        bool? result =
                            await FlutterOverlayWindow.requestPermission();
                        if (result != true) {
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Permission to draw over other apps is required.',
                                ),
                              ),
                            );
                          }
                          return;
                        }
                      }
                      if (await FlutterOverlayWindow.isActive() == false) {
                        await FlutterOverlayWindow.showOverlay(
                          enableDrag: true,
                          overlayTitle: "PrivateAgent",
                          overlayContent: "Floating Assistant",
                          flag: OverlayFlag.focusPointer,
                          alignment: OverlayAlignment.centerRight,
                          visibility: NotificationVisibility.visibilitySecret,
                          positionGravity: PositionGravity.auto,
                          startPosition: const OverlayPosition(0, 200),
                          width: 56,
                          height: 56,
                        );
                      }
                    } else {
                      if (await FlutterOverlayWindow.isActive() == true) {
                        await FlutterOverlayWindow.closeOverlay();
                      }
                    }
                    setState(() => _floatingIconEnabled = val);
                    _autoSave();
                  },
                  contentPadding: EdgeInsets.zero,
                ),
            ],
          ),

          // 5. Telegram Remote Access Card
          _buildSettingsCard(
            icon: Icons.send_and_archive_outlined,
            title: 'Telegram Remote Access',
            subtitle: 'Control your agent remotely from anywhere',
            isDark: isDark,
            children: [
              TextField(
                controller: _telegramTokenController,
                decoration: _buildInputDecoration(
                  labelText: 'Telegram Bot Token',
                  hintText: '123456:ABC-DEF1234ghIkl-zyx57W2v1u123ew11',
                  prefixIcon: const Icon(Icons.send_rounded, size: 18),
                ),
              ),
              SwitchListTile(
                title: const Text('Enable Telegram Bot'),
                subtitle: const Text('Allows remote control via Telegram chat'),
                value: _telegramEnabled,
                onChanged: (val) {
                  setState(() => _telegramEnabled = val);
                  _autoSave();
                },
                contentPadding: EdgeInsets.zero,
              ),
            ],
          ),

          // Local Termux runtime authentication
          _buildSettingsCard(
            icon: Icons.terminal_rounded,
            title: 'Termux Agent Runtime',
            subtitle: 'Token de autenticação do servidor local SQLite/WebSocket',
            isDark: isDark,
            children: [
              TextField(
                controller: _termuxTokenController,
                obscureText: true,
                decoration: _buildInputDecoration(
                  labelText: 'Termux Runtime Token',
                  hintText: 'Token configurado em KALI_SERVER_TOKEN',
                  prefixIcon: const Icon(Icons.key_rounded, size: 18),
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'Usa o mesmo valor definido no Termux antes de iniciar agent_runtime.py. O token fica guardado nas definições da aplicação.',
                style: TextStyle(fontSize: 12),
              ),
            ],
          ),

          // 6. Kali Linux Remote PC Card
          _buildSettingsCard(
            icon: Icons.laptop_mac_outlined,
            title: 'Kali Linux Remote PC',
            subtitle: 'Control your Kali computer over WiFi',
            isDark: isDark,
            children: [
              TextField(
                controller: _kaliHostController,
                decoration: _buildInputDecoration(
                  labelText: 'Kali PC IP / URL',
                  hintText: 'https://seu-tunel.ngrok-free.app',
                  prefixIcon: const Icon(Icons.lan_outlined, size: 18),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _kaliPortController,
                keyboardType: TextInputType.number,
                decoration: _buildInputDecoration(
                  labelText: 'Port',
                  hintText: '8765',
                  prefixIcon: const Icon(Icons.numbers_rounded, size: 18),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _kaliTokenController,
                obscureText: true,
                decoration: _buildInputDecoration(
                  labelText: 'Auth Token',
                  hintText: 'kali-pa-9b01-c0de',
                  prefixIcon: const Icon(Icons.key_rounded, size: 18),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Icon(
                    _kaliOnline ? Icons.cloud_done : Icons.cloud_off,
                    color: _kaliOnline ? Colors.green : Colors.orange,
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _kaliOnline
                          ? 'Kali server online'
                          : 'Kali server offline',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: _kaliOnline
                            ? Colors.green
                            : Colors.orange.shade800,
                      ),
                    ),
                  ),
                  OutlinedButton(
                    onPressed: () async {
                      await widget.kaliBridge.saveConfig(
                        host: _kaliHostController.text,
                        port: int.tryParse(_kaliPortController.text) ?? 8765,
                        token: _kaliTokenController.text,
                      );
                      final online = await widget.kaliBridge.isServerRunning();
                      if (mounted) {
                        setState(() => _kaliOnline = online);
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              online
                                  ? 'Kali server conectado!'
                                  : 'Nao foi possivel contactar o servidor Kali.',
                            ),
                          ),
                        );
                      }
                    },
                    child: const Text('Test'),
                  ),
                ],
              ),
            ],
          ),

          // 6b. GUI do PC (hub de sincronizacao)
          _buildSettingsCard(
            icon: Icons.desktop_windows_outlined,
            title: 'GUI DO PC',
            subtitle:
                'Abre a consola web do PC que lê e controla este '
                'telemóvel (mesmo servidor e token do Kali)',
            isDark: isDark,
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(Icons.sync),
                title: const Text('Sincronizar com o PC'),
                subtitle: Text(
                  _syncEnabled
                      ? 'ON — a cada ${_syncInterval}s. Estado: '
                            '${_syncError == null ? "ligado" : _syncError}'
                      : 'OFF — o PC não vê este telemóvel',
                ),
                value: _syncEnabled,
                onChanged: (v) async {
                  await SyncService.instance.setEnabled(v);
                  await _loadSyncState();
                },
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.timer_outlined),
                title: const Text('Intervalo de sincronização'),
                subtitle: Text('A cada $_syncInterval segundos'),
                trailing: const Icon(Icons.arrow_forward_ios_rounded, size: 16),
                onTap: () => _showIntervalDialog(
                  title: 'Sincronização GUI (s)',
                  value: _syncInterval,
                  min: 2,
                  max: 120,
                  divisions: 118,
                  onSet: (v) async {
                    await SyncService.instance.setInterval(v);
                    await _loadSyncState();
                  },
                ),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.last_page),
                title: const Text('Última sincronização'),
                subtitle: Text(_syncLast ?? 'ainda não sincronizou'),
                onTap: () => _loadSyncState(),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.open_in_new),
                title: const Text('Abrir a GUI no PC'),
                subtitle: Text('${_guiUrl ?? '—'}'),
              ),
            ],
          ),

          // 7. Accessibility Screen Control Card
          _buildSettingsCard(
            icon: Icons.visibility_outlined,
            title: 'Screen Control (Accessibility)',
            subtitle: 'Required to read screen and perform automated clicks',
            isDark: isDark,
            children: [_buildAccessibilityCard()],
          ),

          // 8. System Permissions Card
          _buildSettingsCard(
            icon: Icons.security_outlined,
            title: 'App Permissions',
            subtitle: 'Required for automation, microphone, and contacts',
            isDark: isDark,
            children: _buildPermissionTiles(),
          ),

          // 8b. Location Card (Fase 2)
          _buildSettingsCard(
            icon: Icons.location_on_outlined,
            title: 'Location',
            subtitle:
                'Real-time location, places nearby (OpenStreetMap) and '
                'distance tracking',
            isDark: isDark,
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.straighten),
                title: const Text('Distance today'),
                subtitle: Text(
                  '${_dailyKm.toStringAsFixed(2)} km accumulated today',
                ),
                onTap: () => _loadLocationStatus(),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(Icons.track_changes),
                title: const Text('Movement monitor'),
                subtitle: Text(
                  _locationTracking ? 'Monitoring is ON' : 'Monitoring is OFF',
                ),
                value: _locationTracking,
                onChanged: (v) => _toggleLocationTracking(v),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.near_me),
                title: const Text('Places nearby'),
                subtitle: const Text(
                  'Ask the AI: “what is the nearest restaurant / café / '
                  'pharmacy around me?”',
                ),
              ),
            ],
          ),

          _buildSettingsCard(
            icon: Icons.mic_external_on_rounded,
            title: 'MICROFONE EXCLUSIVO',
            subtitle:
                'Quando está ligado, apenas um dos dois pode ter a posse do microfone: '
                'Gemini ou Kali Agent. A captura usa a fonte bruta do microfone (MIC/default) '
                'em vez de áudio processado, para manter a conversa estável.',
            isDark: isDark,
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(Icons.mic_none_rounded),
                title: const Text('Modo de posse exclusiva do microfone'),
                subtitle: Text(
                  _exclusiveMicrophoneMode
                      ? 'ON — ${_describeExclusiveMicrophoneOwner(_exclusiveMicrophoneOwner)}'
                      : 'OFF — o microfone pode ser compartilhado por ambos',
                ),
                value: _exclusiveMicrophoneMode,
                onChanged: (value) async {
                  await VoiceMicrophoneConfig.instance.setEnabled(value);
                  if (mounted) {
                    setState(() {
                      _exclusiveMicrophoneMode = value;
                      _exclusiveMicrophoneOwner =
                          VoiceMicrophoneConfig.instance.owner;
                    });
                  }
                },
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.priority_high_rounded),
                title: const Text('Regra ativa'),
                subtitle: const Text(
                  'Gemini fala -> Kali escuta e usa o microfone. '
                  'Kali fala -> Gemini fica com o microfone. '
                  'Nunca existe posse simultânea e a entrada é capturada em modo bruto (MIC/default).',
                ),
              ),
            ],
          ),

          // 8c. Self card (Fase 3 — a IA lê/sente-se)
          _buildSettingsCard(
            icon: Icons.psychology_outlined,
            title: 'SELF',
            subtitle:
                'A IA lê o próprio código e sente o runtime — loop '
                'sempre vivo com diário interno',
            isDark: isDark,
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(Icons.menu_book_outlined),
                title: const Text('Ler o próprio código'),
                subtitle: const Text(
                  'Deixa a IA ler/explorar o código empacotado (self_src)',
                ),
                value: _selfSourceEnabled,
                onChanged: (v) async {
                  await SelfSourceService.instance.setEnabled(v);
                  _loadSelfState();
                },
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(Icons.monitor_heart_outlined),
                title: const Text('Introspeção de runtime'),
                subtitle: const Text(
                  'Permite a IA inspecionar serviços/sistema em tempo real',
                ),
                value: _selfIntrospectionEnabled,
                onChanged: (v) async {
                  await RuntimeIntrospectionService.instance.setEnabled(v);
                  _loadSelfState();
                },
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(Icons.auto_awesome),
                title: const Text('Reflexão por IA (auto-pensar)'),
                subtitle: Text(
                  _selfReflectionEnabled
                      ? 'ON — a IA pensa por dentro a cada ${_selfReflectInt}s '
                            '(consome tokens)'
                      : 'OFF — o observador segue on sem custo de tokens',
                ),
                value: _selfReflectionEnabled,
                onChanged: (v) async {
                  await SelfAwarenessService.instance.setReflectionEnabled(v);
                  _loadSelfState();
                },
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.speed),
                title: const Text('Cadência do observador'),
                subtitle: Text('A cada $_selfObserverInt segundos'),
                trailing: const Icon(Icons.arrow_forward_ios_rounded, size: 16),
                onTap: () => _showIntervalDialog(
                  title: 'Observador determinístico (s)',
                  value: _selfObserverInt,
                  min: 5,
                  max: 600,
                  divisions: 119,
                  onSet: (v) async {
                    await SelfAwarenessService.instance.setObserverInterval(v);
                    _loadSelfState();
                  },
                ),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.psychology_outlined),
                title: const Text('Cadência da reflexão'),
                subtitle: Text('A cada $_selfReflectInt segundos'),
                trailing: const Icon(Icons.arrow_forward_ios_rounded, size: 16),
                onTap: () => _showIntervalDialog(
                  title: 'Reflexão por IA (s)',
                  value: _selfReflectInt,
                  min: 10,
                  max: 3600,
                  divisions: 359,
                  onSet: (v) async {
                    await SelfAwarenessService.instance.setReflectInterval(v);
                    _loadSelfState();
                  },
                ),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.assignment_outlined),
                title: const Text('Diário interno da IA'),
                subtitle: Text('$_selfNotesCount notas guardadas'),
                onTap: () => _showSelfNotes(),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.sensors),
                title: const Text('Ver snapshot agora'),
                subtitle: const Text('Como a IA se sente neste instante'),
                onTap: () => _showSelfSnapshot(),
              ),
            ],
          ),

          // 8d. Autopiloto — a IA age por conta própria (selado)
          _buildSettingsCard(
            icon: Icons.auto_awesome,
            title: 'AUTOPILOTO',
            subtitle:
                'A IA decide e age sozinha após um relatório final. '
                'Sem intervalo automático nem teto por hora.',
            isDark: isDark,
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: Icon(
                  _autopilotEnabled
                      ? Icons.flight_takeoff
                      : Icons.flight_takeoff_outlined,
                  color: _autopilotEnabled ? Colors.amber : null,
                ),
                title: const Text('Autopiloto'),
                subtitle: Text(
                  _autopilotEnabled
                      ? 'ON — a IA age sozinha após um relatório final'
                      : 'OFF — só age quando pedes',
                ),
                value: _autopilotEnabled,
                onChanged: (v) async {
                  await AutopilotService.instance.setEnabled(v);
                  _loadSelfState();
                },
              ),
              const ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.shield_outlined),
                title: Text('Proteções ativas'),
                subtitle: Text(
                  'Nunca age durante tarefa ou reflexão; só dispara após relatório final; '
                  'nunca repete a mesma ação duas vezes; ações destrutivas estão bloqueadas.',
                ),
              ),
            ],
          ),

          // 8. Task History Card
          _buildSettingsCard(
            icon: Icons.history_outlined,
            title: 'Execution logs',
            subtitle: 'View history of tasks and token analytics',
            isDark: isDark,
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('View Task History'),
                subtitle: const Text(
                  'Access complete trace of execution steps',
                ),
                trailing: const Icon(Icons.arrow_forward_ios_rounded, size: 16),
                onTap: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (context) => const TaskHistoryScreen(),
                    ),
                  );
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _describeExclusiveMicrophoneOwner(MicrophoneOwner owner) {
    switch (owner) {
      case MicrophoneOwner.gemini:
        return 'Gemini com posse do microfone';
      case MicrophoneOwner.kali:
        return 'Kali Agent com posse do microfone';
      case MicrophoneOwner.none:
        return 'sem operador ativo';
    }
  }

  List<Widget> _buildPermissionTiles() {
    final permissionMap = {
      'Microphone': Permission.microphone,
      'Contacts': Permission.contacts,
      'Phone': Permission.phone,
      'SMS': Permission.sms,
      'Notifications': Permission.notification,
      'Location': Permission.locationWhenInUse,
    };

    final icons = {
      'Microphone': Icons.mic,
      'Contacts': Icons.contacts,
      'Phone': Icons.phone,
      'SMS': Icons.sms,
      'Notifications': Icons.notifications,
      'Location': Icons.location_on,
    };

    final list = permissionMap.entries.map((entry) {
      final status = _permissions[entry.key];
      final isGranted = status?.isGranted ?? false;

      return ListTile(
        leading: Icon(icons[entry.key]),
        title: Text(entry.key),
        trailing: isGranted
            ? Icon(
                Icons.check_circle,
                color: Theme.of(context).colorScheme.primary,
              )
            : TextButton(
                onPressed: () => _requestPermission(entry.key, entry.value),
                child: const Text('Grant'),
              ),
        subtitle: Text(
          isGranted
              ? 'Granted'
              : (status?.isDenied ?? true
                    ? 'Not granted'
                    : 'Denied permanently'),
          style: TextStyle(
            color: isGranted
                ? Theme.of(context).colorScheme.primary
                : Colors.orange,
            fontSize: 12,
          ),
        ),
      );
    }).toList();

    if (FeatureFlags.floatingOverlayEnabled) {
      list.add(
        ListTile(
          leading: const Icon(Icons.layers),
          title: const Text('Display Over Other Apps (Floating Bubble)'),
          trailing: _isOverlayPermissionGranted
              ? Icon(
                  Icons.check_circle,
                  color: Theme.of(context).colorScheme.primary,
                )
              : TextButton(
                  onPressed: () async {
                    await FlutterOverlayWindow.requestPermission();
                    final granted =
                        await FlutterOverlayWindow.isPermissionGranted();
                    setState(() {
                      _isOverlayPermissionGranted = granted;
                    });
                  },
                  child: const Text('Grant'),
                ),
          subtitle: Text(
            _isOverlayPermissionGranted ? 'Granted' : 'Not granted',
            style: TextStyle(
              color: _isOverlayPermissionGranted
                  ? Theme.of(context).colorScheme.primary
                  : Colors.orange,
              fontSize: 12,
            ),
          ),
        ),
      );
    }

    return list;
  }

  Widget _buildShizukuCard() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  widget.shizukuService.isAvailable
                      ? Icons.link
                      : Icons.link_off,
                  color: widget.shizukuService.isAvailable
                      ? Colors.green
                      : Colors.grey,
                ),
                const SizedBox(width: 8),
                Text(
                  widget.shizukuService.isAvailable
                      ? 'Shizuku is running'
                      : 'Shizuku not detected',
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: widget.shizukuService.isAvailable
                        ? Colors.green
                        : Colors.grey,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (!widget.shizukuService.isAvailable) ...[
              const Text(
                '1. Install Shizuku from Play Store\n'
                '2. Open Shizuku and start it via Wireless Debugging\n'
                '3. Come back here and tap "Check Again"',
                style: TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 12),
              OutlinedButton(
                onPressed: () async {
                  await widget.shizukuService.checkAvailability();
                  if (mounted) setState(() {});
                },
                child: const Text('Check Again'),
              ),
            ] else if (!widget.shizukuService.hasPermission) ...[
              OutlinedButton(
                onPressed: () async {
                  await widget.shizukuService.requestPermission();
                  if (mounted) setState(() {});
                },
                child: const Text('Grant Shizuku Permission'),
              ),
            ] else ...[
              Row(
                children: [
                  const Icon(Icons.check_circle, color: Colors.green, size: 16),
                  const SizedBox(width: 4),
                  Text(
                    'Permission granted — ADB commands available',
                    style: TextStyle(color: Colors.green[700], fontSize: 13),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildAccessibilityCard() {
    return FutureBuilder<bool>(
      future: widget.screenAutomationService.isServiceRunning(),
      builder: (context, snapshot) {
        final isRunning = snapshot.data ?? false;

        return Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      isRunning ? Icons.visibility : Icons.visibility_off,
                      color: isRunning ? Colors.green : Colors.grey,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      isRunning
                          ? 'Screen Control is active'
                          : 'Screen Control is disabled',
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: isRunning ? Colors.green : Colors.grey,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                if (!isRunning) ...[
                  const Text(
                    'Tap below to open Accessibility Settings, then find "PrivateAgent Screen Control" and enable it.',
                    style: TextStyle(fontSize: 13),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: () async {
                      await widget.screenAutomationService
                          .openAccessibilitySettings();
                    },
                    icon: const Icon(Icons.settings),
                    label: const Text('Open Accessibility Settings'),
                  ),
                ] else ...[
                  Text(
                    'Can read screen, tap, scroll, and type in other apps',
                    style: TextStyle(color: Colors.green[700], fontSize: 13),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}
