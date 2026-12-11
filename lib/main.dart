import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fedex_api.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'PUP 체크',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF4D148C)),
        useMaterial3: true,
      ),
      home: const HomePage(),
    );
  }
}

enum ItemState { checking, ok, missing, error }

class ScanItem {
  final String number;
  final DateTime scannedAt;
  ItemState state = ItemState.checking;
  TrackResult? result;
  String? error;
  ScanItem(this.number) : scannedAt = DateTime.now();
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  final MobileScannerController _scanner = MobileScannerController(
    detectionSpeed: DetectionSpeed.normal,
    autoStart: false,
  );
  bool _cameraBusy = false;
  final FlutterTts _tts = FlutterTts();
  final List<ScanItem> _items = [];
  final Set<String> _pending = {};
  Timer? _batchTimer;
  FedexApi? _api;
  bool _voiceOn = true;
  bool _onlyMissing = false;
  bool _settingsShown = false;
  String _lastRaw = '';
  DateTime _lastRawAt = DateTime(2000);

  @override
  void initState() {
    super.initState();
    _tts.setLanguage('ko-KR');
    _tts.setSpeechRate(0.55);
    WidgetsBinding.instance.addObserver(this);
    _loadSettings();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _startCamera();
    } else if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      _stopCamera();
    }
  }

  Future<void> _startCamera() async {
    if (_cameraBusy || !mounted) return;
    _cameraBusy = true;
    try {
      await _scanner.start();
    } catch (_) {
      // 이미 켜져 있거나 권한이 없으면 화면의 안내(errorBuilder)로 보여 줌
    } finally {
      _cameraBusy = false;
    }
  }

  Future<void> _stopCamera() async {
    try {
      await _scanner.stop();
    } catch (_) {}
  }

  Future<void> _restartCamera() async {
    await _stopCamera();
    await Future.delayed(const Duration(milliseconds: 300));
    await _startCamera();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _batchTimer?.cancel();
    _scanner.dispose();
    _tts.stop();
    super.dispose();
  }

  Future<void> _loadSettings() async {
    final p = await SharedPreferences.getInstance();
    final key = p.getString('apiKey') ?? '';
    final secret = p.getString('secretKey') ?? '';
    final sandbox = p.getBool('sandbox') ?? false;
    setState(() {
      _voiceOn = p.getBool('voice') ?? true;
      _api = (key.isEmpty || secret.isEmpty) ? null : FedexApi(apiKey: key, secretKey: secret, sandbox: sandbox);
    });
    if (_api == null && !_settingsShown && mounted) {
      _settingsShown = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _openSettings());
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => _startCamera());
    }
  }

  Future<void> _say(String text) async {
    if (!_voiceOn) return;
    await _tts.stop();
    await _tts.speak(text);
  }

  void _onDetect(BarcodeCapture capture) {
    for (final b in capture.barcodes) {
      final raw = b.rawValue;
      if (raw == null || raw.isEmpty) continue;
      // 같은 바코드가 연속으로 잡히는 것 막기
      final now = DateTime.now();
      if (raw == _lastRaw && now.difference(_lastRawAt).inMilliseconds < 2500) return;
      _lastRaw = raw;
      _lastRawAt = now;

      final number = extractTrackingNumber(raw);
      if (number == null) continue;
      _addNumber(number);
      return;
    }
  }

  void _addNumber(String number) {
    final existing = _items.where((e) => e.number == number);
    if (existing.isNotEmpty) {
      HapticFeedback.heavyImpact();
      _say('이미 스캔함');
      _snack('이미 스캔한 번호: $number');
      return;
    }
    HapticFeedback.mediumImpact();
    setState(() => _items.insert(0, ScanItem(number)));
    _queue(number);
  }

  void _queue(String number) {
    _pending.add(number);
    _batchTimer?.cancel();
    _batchTimer = Timer(const Duration(milliseconds: 500), _runBatch);
  }

  Future<void> _runBatch() async {
    if (_pending.isEmpty) return;
    final api = _api;
    final numbers = _pending.toList();
    _pending.clear();

    if (api == null) {
      setState(() {
        for (final it in _items.where((e) => numbers.contains(e.number))) {
          it.state = ItemState.error;
          it.error = '설정에서 FedEx API 키를 먼저 넣어 주세요';
        }
      });
      _say('API 키 없음');
      return;
    }

    try {
      final results = await api.track(numbers);
      if (!mounted) return;
      ItemState? lastState;
      setState(() {
        for (final r in results) {
          final it = _items.firstWhere((e) => e.number == r.trackingNumber, orElse: () => ScanItem(''));
          if (it.number.isEmpty) continue;
          it.result = r;
          if (r.errorMessage != null) {
            it.state = ItemState.error;
            it.error = r.errorMessage;
          } else {
            it.state = r.pickedUp ? ItemState.ok : ItemState.missing;
          }
          lastState = it.state;
        }
      });
      if (numbers.length == 1) {
        if (lastState == ItemState.ok) {
          _say('픽업 확인');
        } else if (lastState == ItemState.missing) {
          HapticFeedback.vibrate();
          _say('픽업 없음');
        } else {
          _say('조회 안 됨');
        }
      } else {
        final miss = results.where((r) => r.errorMessage == null && !r.pickedUp).length;
        _say(miss == 0 ? '모두 픽업 확인' : '픽업 없음 $miss건');
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        for (final it in _items.where((e) => numbers.contains(e.number))) {
          it.state = ItemState.error;
          it.error = e.toString().replaceFirst('Exception: ', '');
        }
      });
      _say('조회 오류');
    }
  }

  void _retry(ScanItem it) {
    setState(() {
      it.state = ItemState.checking;
      it.error = null;
    });
    _queue(it.number);
  }

  void _retryAllErrors() {
    for (final it in _items.where((e) => e.state == ItemState.error)) {
      _retry(it);
    }
  }

  void _snack(String msg) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 2)));
  }

  Future<void> _manualInput() async {
    final ctrl = TextEditingController();
    final number = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('운송장 번호 직접 입력'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: TextInputType.number,
          maxLength: 12,
          decoration: const InputDecoration(hintText: '12자리 숫자'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('취소')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('조회')),
        ],
      ),
    );
    if (number == null || number.isEmpty) return;
    if (!RegExp(r'^\d{12}$').hasMatch(number)) {
      _snack('12자리 숫자를 입력하세요');
      return;
    }
    _addNumber(number);
  }

  Future<void> _copyMissing() async {
    final miss = _items.where((e) => e.state == ItemState.missing || e.state == ItemState.error).toList();
    if (miss.isEmpty) {
      _snack('PUP 없는 운송장이 없어요');
      return;
    }
    final text = miss.map((e) => '${e.number}\t${e.state == ItemState.missing ? 'PUP 없음' : '조회 안 됨'}').join('\n');
    await Clipboard.setData(ClipboardData(text: text));
    _snack('${miss.length}건 복사했어요 (엑셀·카톡에 붙여넣기)');
  }

  Future<void> _clearAll() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('목록을 모두 지울까요?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('취소')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('지우기')),
        ],
      ),
    );
    if (ok == true) setState(() => _items.clear());
  }

  Future<void> _openSettings() async {
    await _stopCamera();
    if (!mounted) return;
    await Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsPage()));
    await _loadSettings();
    await _restartCamera();
  }

  @override
  Widget build(BuildContext context) {
    final okCount = _items.where((e) => e.state == ItemState.ok).length;
    final missCount = _items.where((e) => e.state == ItemState.missing).length;
    final errCount = _items.where((e) => e.state == ItemState.error).length;
    final shown = _onlyMissing
        ? _items.where((e) => e.state == ItemState.missing || e.state == ItemState.error).toList()
        : _items;

    return Scaffold(
      appBar: AppBar(
        title: const Text('PUP 체크'),
        actions: [
          IconButton(
            tooltip: '음성',
            icon: Icon(_voiceOn ? Icons.volume_up : Icons.volume_off),
            onPressed: () async {
              setState(() => _voiceOn = !_voiceOn);
              final p = await SharedPreferences.getInstance();
              await p.setBool('voice', _voiceOn);
            },
          ),
          IconButton(tooltip: '카메라 다시 켜기', icon: const Icon(Icons.cameraswitch), onPressed: _restartCamera),
          IconButton(tooltip: '플래시', icon: const Icon(Icons.flashlight_on), onPressed: () => _scanner.toggleTorch()),
          PopupMenuButton<String>(
            onSelected: (v) {
              if (v == 'manual') _manualInput();
              if (v == 'copy') _copyMissing();
              if (v == 'retry') _retryAllErrors();
              if (v == 'clear') _clearAll();
              if (v == 'settings') _openSettings();
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'manual', child: Text('번호 직접 입력')),
              PopupMenuItem(value: 'copy', child: Text('PUP 없는 번호 복사')),
              PopupMenuItem(value: 'retry', child: Text('오류 난 것 다시 조회')),
              PopupMenuItem(value: 'clear', child: Text('목록 지우기')),
              PopupMenuItem(value: 'settings', child: Text('설정 (API 키)')),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          SizedBox(
            height: 220,
            child: Stack(
              fit: StackFit.expand,
              children: [
                MobileScanner(
                  controller: _scanner,
                  onDetect: _onDetect,
                  errorBuilder: (context, error, child) => _cameraError(error),
                ),
                Center(
                  child: Container(
                    width: 280,
                    height: 110,
                    decoration: BoxDecoration(
                      border: Border.all(color: Colors.white, width: 2),
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
                const Positioned(
                  bottom: 6,
                  left: 0,
                  right: 0,
                  child: Text(
                    '운송장 바코드를 네모 안에 맞춰 주세요',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white, shadows: [Shadow(blurRadius: 4)]),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
            child: Row(
              children: [
                _countChip('전체', _items.length, Colors.blueGrey),
                _countChip('OK', okCount, Colors.green),
                _countChip('없음', missCount, Colors.red),
                if (errCount > 0) _countChip('오류', errCount, Colors.orange),
                const Spacer(),
                FilterChip(
                  label: const Text('없음만'),
                  selected: _onlyMissing,
                  onSelected: (v) => setState(() => _onlyMissing = v),
                ),
              ],
            ),
          ),
          Expanded(
            child: shown.isEmpty
                ? const Center(child: Text('스캔한 운송장이 여기에 표시돼요'))
                : ListView.builder(
                    itemCount: shown.length,
                    itemBuilder: (_, i) => _tile(shown[i]),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _cameraError(MobileScannerException error) {
    final denied = error.errorCode == MobileScannerErrorCode.permissionDenied;
    return Container(
      color: Colors.black,
      padding: const EdgeInsets.all(16),
      alignment: Alignment.center,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.no_photography, color: Colors.white, size: 40),
          const SizedBox(height: 8),
          Text(
            denied
                ? '카메라 권한이 꺼져 있어요.\n폰 설정 → 애플리케이션 → PUP 체크 → 권한 → 카메라 허용'
                : '카메라를 켜지 못했어요. (${error.errorCode.name})',
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white),
          ),
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: _restartCamera,
            icon: const Icon(Icons.refresh),
            label: const Text('카메라 다시 켜기'),
          ),
        ],
      ),
    );
  }

  Widget _countChip(String label, int n, Color c) => Padding(
        padding: const EdgeInsets.only(right: 6),
        child: Chip(
          label: Text('$label $n', style: TextStyle(color: c, fontWeight: FontWeight.bold)),
          visualDensity: VisualDensity.compact,
          side: BorderSide(color: c.withOpacity(0.5)),
        ),
      );

  Widget _tile(ScanItem it) {
    late Color color;
    late IconData icon;
    late String title;
    String sub = '';
    switch (it.state) {
      case ItemState.checking:
        color = Colors.blueGrey;
        icon = Icons.hourglass_top;
        title = '조회 중…';
        break;
      case ItemState.ok:
        color = Colors.green;
        icon = Icons.check_circle;
        title = 'PUP OK';
        final r = it.result!;
        sub = [
          if (r.pickupTime != null) _fmt(r.pickupTime!),
          if (r.pickupPlace != null) r.pickupPlace!,
        ].join(' · ');
        break;
      case ItemState.missing:
        color = Colors.red;
        icon = Icons.cancel;
        title = 'PUP 없음';
        sub = it.result?.latestStatus ?? '';
        break;
      case ItemState.error:
        color = Colors.orange;
        icon = Icons.error;
        title = '조회 안 됨';
        sub = it.error ?? '';
        break;
    }
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      color: color.withOpacity(0.08),
      child: ListTile(
        leading: Icon(icon, color: color, size: 34),
        title: Text(
          it.number,
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold, letterSpacing: 1),
        ),
        subtitle: Text(sub.isEmpty ? title : '$title — $sub'),
        trailing: it.state == ItemState.error
            ? IconButton(icon: const Icon(Icons.refresh), onPressed: () => _retry(it))
            : Text(_fmt(it.scannedAt, timeOnly: true), style: const TextStyle(fontSize: 12)),
        onLongPress: () async {
          await Clipboard.setData(ClipboardData(text: it.number));
          _snack('${it.number} 복사함');
        },
      ),
    );
  }

  String _fmt(DateTime d, {bool timeOnly = false}) {
    String two(int n) => n.toString().padLeft(2, '0');
    final t = '${two(d.hour)}:${two(d.minute)}';
    return timeOnly ? t : '${two(d.month)}/${two(d.day)} $t';
  }
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final _key = TextEditingController();
  final _secret = TextEditingController();
  bool _sandbox = false;
  bool _hide = true;
  String? _testMsg;
  bool _testing = false;

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) {
      setState(() {
        _key.text = p.getString('apiKey') ?? '';
        _secret.text = p.getString('secretKey') ?? '';
        _sandbox = p.getBool('sandbox') ?? false;
      });
    });
  }

  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('apiKey', _key.text.trim());
    await p.setString('secretKey', _secret.text.trim());
    await p.setBool('sandbox', _sandbox);
  }

  Future<void> _test() async {
    setState(() {
      _testing = true;
      _testMsg = null;
    });
    await _save();
    try {
      final api = FedexApi(apiKey: _key.text.trim(), secretKey: _secret.text.trim(), sandbox: _sandbox);
      await api.track(['123456789012']);
      setState(() => _testMsg = '연결 성공! 이제 스캔하시면 돼요.');
    } catch (e) {
      setState(() => _testMsg = '연결 실패: ${e.toString().replaceFirst('Exception: ', '')}');
    } finally {
      setState(() => _testing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('설정')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'developer.fedex.com 에서 만든 프로젝트의 API Key와 Secret Key를 넣어 주세요. '
            '키는 이 폰에만 저장돼요.',
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _key,
            decoration: const InputDecoration(labelText: 'API Key', border: OutlineInputBorder()),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _secret,
            obscureText: _hide,
            decoration: InputDecoration(
              labelText: 'Secret Key',
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                icon: Icon(_hide ? Icons.visibility : Icons.visibility_off),
                onPressed: () => setState(() => _hide = !_hide),
              ),
            ),
          ),
          const SizedBox(height: 8),
          SwitchListTile(
            title: const Text('테스트 서버(Sandbox) 사용'),
            subtitle: const Text('처음 발급받은 테스트 키라면 켜 주세요. 실제 운송장은 운영 키로 꺼야 조회돼요.'),
            value: _sandbox,
            onChanged: (v) => setState(() => _sandbox = v),
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: () async {
              await _save();
              if (context.mounted) Navigator.pop(context);
            },
            child: const Text('저장'),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: _testing ? null : _test,
            child: Text(_testing ? '확인 중…' : '연결 테스트'),
          ),
          if (_testMsg != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(_testMsg!, style: const TextStyle(fontWeight: FontWeight.bold)),
            ),
        ],
      ),
    );
  }
}
