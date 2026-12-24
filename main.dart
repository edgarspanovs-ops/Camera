import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:camera/camera.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:http/http.dart' as http;

const String kDoorbellDeviceId = 'EKDB_A795CEAB-B332-0F34-DB74-C502650289B7';
const String kDoorbellBleName = 'EKDBTR-a027507fd001';
const String kDoorbellBleMac = 'C6:0B:A5:3B:FA:DB';
const String kOssHost = 'de-iot-km-2.oss-eu-central-1.aliyuncs.com';
const String kTcpHost = '47.236.9.175';
const int kTcpPort = 29007;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await [
    Permission.camera,
    Permission.bluetoothScan,
    Permission.bluetoothConnect,
    Permission.locationWhenInUse,
  ].request();

  List<CameraDescription> cameras = [];
  try {
    cameras = await availableCameras();
  } catch (_) {}

  runApp(CameraApp(cameras: cameras));
}

class CameraApp extends StatefulWidget {
  final List<CameraDescription> cameras;
  const CameraApp({super.key, required this.cameras});

  @override
  State<CameraApp> createState() => _CameraAppState();
}

class _CameraAppState extends State<CameraApp> {
  int _tabIndex = 0;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      theme: ThemeData.dark(useMaterial3: true),
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        body: IndexedStack(
          index: _tabIndex,
          children: [
            const DoorbellTcpScreen(),
            const DoorbellFeedScreen(),
            const DoorbellBleScreen(),
            PhoneCameraScreen(cameras: widget.cameras),
          ],
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: _tabIndex,
          onDestinationSelected: (i) => setState(() => _tabIndex = i),
          destinations: const [
            NavigationDestination(
              icon: Icon(Icons.terminal),
              label: 'TCP Console',
            ),
            NavigationDestination(
              icon: Icon(Icons.doorbell),
              label: 'OSS Feed',
            ),
            NavigationDestination(
              icon: Icon(Icons.bluetooth),
              label: 'BLE',
            ),
            NavigationDestination(
              icon: Icon(Icons.phone_android),
              label: 'Phone Cam',
            ),
          ],
        ),
      ),
    );
  }
}

class _TcpLogEntry {
  final String text;
  final Color color;
  const _TcpLogEntry(this.text, this.color);
}

class DoorbellTcpScreen extends StatefulWidget {
  const DoorbellTcpScreen({super.key});

  @override
  State<DoorbellTcpScreen> createState() => _DoorbellTcpScreenState();
}

class _DoorbellTcpScreenState extends State<DoorbellTcpScreen> {
  final _hostCtrl = TextEditingController(text: kTcpHost);
  final _portCtrl = TextEditingController(text: '$kTcpPort');
  final _appNameCtrl = TextEditingController(text: 'camtro');
  final _tokenCtrl = TextEditingController();
  final _cmdCtrl = TextEditingController();

  Socket? _socket;
  StreamSubscription<List<int>>? _socketSub;
  bool _connecting = false;
  bool _connected = false;
  bool _appendNewline = true;
  final List<_TcpLogEntry> _logs = [];

  String _ts() {
    final now = DateTime.now();
    return '${now.hour.toString().padLeft(2, '0')}:'
        '${now.minute.toString().padLeft(2, '0')}:'
        '${now.second.toString().padLeft(2, '0')}';
  }

  void _log(String tag, String msg, Color color) {
    if (!mounted) return;
    setState(() {
      _logs.insert(0, _TcpLogEntry('[${_ts()}] [$tag] $msg', color));
      if (_logs.length > 300) _logs.removeLast();
    });
  }

  String _toHex(List<int> bytes) {
    return bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join(' ')
        .toUpperCase();
  }

  Future<void> _connect() async {
    final host = _hostCtrl.text.trim();
    final port = int.tryParse(_portCtrl.text.trim());
    if (host.isEmpty || port == null || port <= 0 || port > 65535) {
      _log('ERR', 'Invalid host or port.', Colors.redAccent);
      return;
    }

    await _disconnect(silent: true);
    setState(() => _connecting = true);
    _log('SYS', 'Connecting to $host:$port...', Colors.white70);

    try {
      final sock = await Socket.connect(
        host,
        port,
        timeout: const Duration(seconds: 10),
      );
      if (!mounted) {
        sock.destroy();
        return;
      }

      _socket = sock;
      setState(() {
        _connecting = false;
        _connected = true;
      });
      _log('SYS', 'Connected to ${sock.remoteAddress.address}:${sock.remotePort}',
          Colors.greenAccent);

      _socketSub = sock.listen(
        (data) {
          final decoded = utf8.decode(data, allowMalformed: true);
          final hasBinary = data.any((b) => b < 9 || (b > 13 && b < 32));
          if (hasBinary) {
            _log('RX', '$decoded\nHEX: ${_toHex(data)}', Colors.greenAccent);
          } else {
            final lines = decoded
                .split(RegExp(r'\r?\n'))
                .where((line) => line.isNotEmpty);
            for (final line in lines) {
              _log('RX', line, Colors.greenAccent);
            }
          }
        },
        onError: (Object e) {
          _log('ERR', 'Socket error: $e', Colors.redAccent);
          _cleanupSocket();
        },
        onDone: () {
          _log('SYS', 'Server closed connection.', Colors.amberAccent);
          _cleanupSocket();
        },
        cancelOnError: false,
      );
    } catch (e) {
      _log('ERR', 'Connect failed: $e', Colors.redAccent);
      if (mounted) {
        setState(() {
          _connecting = false;
          _connected = false;
        });
      }
    }
  }

  void _cleanupSocket() {
    _socketSub?.cancel();
    _socketSub = null;
    _socket?.destroy();
    _socket = null;
    if (mounted) {
      setState(() {
        _connecting = false;
        _connected = false;
      });
    }
  }

  Future<void> _disconnect({bool silent = false}) async {
    if (_socket != null) {
      _cleanupSocket();
      if (!silent) {
        _log('SYS', 'Disconnected.', Colors.white54);
      }
    }
  }

  Future<void> _sendPayload(String raw) async {
    if (_socket == null || !_connected) {
      _log('ERR', 'Not connected. Tap Connect first.', Colors.redAccent);
      return;
    }
    if (raw.isEmpty) return;

    final payload = _appendNewline && !raw.endsWith('\n') ? '$raw\n' : raw;
    try {
      _socket!.add(utf8.encode(payload));
      await _socket!.flush();
      _log('TX', raw, Colors.cyanAccent);
    } catch (e) {
      _log('ERR', 'Send failed: $e', Colors.redAccent);
      _cleanupSocket();
    }
  }

  Future<void> _sendLogin() async {
    final token = _tokenCtrl.text.trim();
    final appName = _appNameCtrl.text.trim().isEmpty
        ? 'camtro'
        : _appNameCtrl.text.trim();
    if (token.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Paste your token first')),
      );
      return;
    }
    final jsonCmd = jsonEncode({
      'cmd': 'login',
      'lang': 'en',
      'AppName': appName,
      'token': token,
    });
    await _sendPayload(jsonCmd);
  }

  void _fillCommand(String cmd) {
    _cmdCtrl.text = cmd;
    _cmdCtrl.selection = TextSelection.fromPosition(
      TextPosition(offset: _cmdCtrl.text.length),
    );
  }

  Future<void> _copyLog() async {
    if (_logs.isEmpty) return;
    final fullText = _logs.reversed.map((e) => e.text).join('\n');
    await Clipboard.setData(ClipboardData(text: fullText));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('TCP log copied to clipboard')),
    );
  }

  @override
  void dispose() {
    _cleanupSocket();
    _hostCtrl.dispose();
    _portCtrl.dispose();
    _appNameCtrl.dispose();
    _tokenCtrl.dispose();
    _cmdCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final statusColor = _connected
        ? Colors.greenAccent
        : _connecting
            ? Colors.amberAccent
            : Colors.grey;
    final statusText = _connected
        ? 'CONNECTED'
        : _connecting
            ? 'CONNECTING'
            : 'DISCONNECTED';

    return SafeArea(
      child: Column(
        children: [
          ExpansionTile(
            initiallyExpanded: true,
            tilePadding: const EdgeInsets.symmetric(horizontal: 12),
            childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
            leading: Icon(Icons.circle, size: 12, color: statusColor),
            title: Text(
              '${_hostCtrl.text}:${_portCtrl.text}',
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
            ),
            subtitle: Text(
              statusText,
              style: TextStyle(fontSize: 11, color: statusColor),
            ),
            children: [
              Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: TextField(
                      controller: _hostCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Host',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 1,
                    child: TextField(
                      controller: _portCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Port',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    flex: 1,
                    child: TextField(
                      controller: _appNameCtrl,
                      decoration: const InputDecoration(
                        labelText: 'AppName',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 2,
                    child: TextField(
                      controller: _tokenCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Token (from PCAPdroid)',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  FilledButton.icon(
                    onPressed: _connecting || _connected ? null : _connect,
                    icon: const Icon(Icons.power, size: 18),
                    label: const Text('Connect'),
                  ),
                  if (_connected)
                    FilledButton.tonalIcon(
                      onPressed: _disconnect,
                      icon: const Icon(Icons.close, size: 18),
                      label: const Text('Disconnect'),
                    ),
                  OutlinedButton.icon(
                    onPressed: _connected ? _sendLogin : null,
                    icon: const Icon(Icons.login, size: 18),
                    label: const Text('Send Login'),
                  ),
                ],
              ),
            ],
          ),
          SizedBox(
            height: 40,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                ActionChip(
                  label: const Text('Heartbeat', style: TextStyle(fontSize: 12)),
                  onPressed: () => _fillCommand('{"cmd":"heartbeat"}'),
                ),
                const SizedBox(width: 6),
                ActionChip(
                  label: const Text('Ping', style: TextStyle(fontSize: 12)),
                  onPressed: () => _fillCommand('{"cmd":"ping"}'),
                ),
                const SizedBox(width: 6),
                ActionChip(
                  label: const Text('Wakeup', style: TextStyle(fontSize: 12)),
                  onPressed: () => _fillCommand(
                    '{"cmd":"wakeup","did":"$kDoorbellDeviceId"}',
                  ),
                ),
                const SizedBox(width: 6),
                ActionChip(
                  label: const Text('Live Probe', style: TextStyle(fontSize: 12)),
                  onPressed: () => _fillCommand(
                    '{"cmd":"live","did":"$kDoorbellDeviceId"}',
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
            child: Row(
              children: [
                const Text(
                  'Live TCP Stream',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                ),
                const Spacer(),
                TextButton(
                  onPressed: _copyLog,
                  child: const Text('Copy'),
                ),
                TextButton(
                  onPressed: () => setState(() => _logs.clear()),
                  child: const Text('Clear'),
                ),
              ],
            ),
          ),
          Expanded(
            child: Container(
              width: double.infinity,
              color: Colors.black,
              padding: const EdgeInsets.all(8),
              child: _logs.isEmpty
                  ? const Center(
                      child: Text(
                        'Connect, send Login, then ring the doorbell\nto watch incoming JSON events live.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.white38, fontSize: 12),
                      ),
                    )
                  : ListView.builder(
                      reverse: true,
                      itemCount: _logs.length,
                      itemBuilder: (_, i) => Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Text(
                          _logs[i].text,
                          style: TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 11,
                            color: _logs[i].color,
                          ),
                        ),
                      ),
                    ),
            ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.all(8),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _cmdCtrl,
                    style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                    decoration: const InputDecoration(
                      hintText: '{"cmd":"..."}',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onSubmitted: (val) {
                      final text = val.trim();
                      if (text.isNotEmpty) {
                        _sendPayload(text);
                        _cmdCtrl.clear();
                      }
                    },
                  ),
                ),
                const SizedBox(width: 6),
                InkWell(
                  onTap: () => setState(() => _appendNewline = !_appendNewline),
                  borderRadius: BorderRadius.circular(6),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: _appendNewline
                          ? Colors.blueAccent.withValues(alpha: 0.25)
                          : Colors.white10,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: _appendNewline
                            ? Colors.blueAccent
                            : Colors.white24,
                      ),
                    ),
                    child: const Text(
                      r'\n',
                      style: TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                IconButton.filled(
                  onPressed: _connected
                      ? () {
                          final text = _cmdCtrl.text.trim();
                          if (text.isNotEmpty) {
                            _sendPayload(text);
                            _cmdCtrl.clear();
                          }
                        }
                      : null,
                  icon: const Icon(Icons.send, size: 18),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class DoorbellFeedScreen extends StatefulWidget {
  const DoorbellFeedScreen({super.key});

  @override
  State<DoorbellFeedScreen> createState() => _DoorbellFeedScreenState();
}

class _DoorbellFeedScreenState extends State<DoorbellFeedScreen> {
  String _statusMessage = 'Paste captured OSS path & headers to test fetch.';
  ImageProvider? _latestSnapshot;
  bool _loading = false;
  final List<String> _eventLog = [];

  final _pathCtrl = TextEditingController(
    text: '/$kDoorbellDeviceId/20261224/20261224095705.jpg',
  );
  final _dateCtrl = TextEditingController();
  final _authCtrl = TextEditingController();
  final _stsCtrl = TextEditingController();

  void _appendLog(String msg) {
    final ts = DateTime.now().toIso8601String().substring(11, 19);
    _eventLog.insert(0, '[$ts] $msg');
    if (_eventLog.length > 100) _eventLog.removeLast();
  }

  Future<void> _fetchSnapshot() async {
    final path = _pathCtrl.text.trim();
    final auth = _authCtrl.text.trim();
    final sts = _stsCtrl.text.trim();
    final dateHeader = _dateCtrl.text.trim();

    if (path.isEmpty || auth.isEmpty || sts.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Enter Path, Authorization, and x-oss-security-token'),
        ),
      );
      return;
    }

    final normalizedPath = path.startsWith('/') ? path : '/$path';
    final url = Uri.parse('https://$kOssHost$normalizedPath');

    setState(() {
      _loading = true;
      _statusMessage = 'Requesting $normalizedPath...';
      _appendLog('GET $url');
    });

    final headers = <String, String>{
      'Authorization': auth,
      'x-oss-security-token': sts,
      'User-Agent': 'aliyun-sdk-android/2.9.5',
    };
    if (dateHeader.isNotEmpty) {
      headers['Date'] = dateHeader;
    }

    try {
      final res = await http
          .get(url, headers: headers)
          .timeout(const Duration(seconds: 8));

      if (!mounted) return;

      if (res.statusCode == 200) {
        setState(() {
          _latestSnapshot = MemoryImage(res.bodyBytes);
          _statusMessage = 'Loaded ${res.bodyBytes.length} bytes';
          _appendLog('200 OK (${res.bodyBytes.length} bytes)');
        });
      } else {
        final preview = res.body.length > 160
            ? '${res.body.substring(0, 160)}...'
            : res.body;
        setState(() {
          _statusMessage = 'HTTP ${res.statusCode}';
          _appendLog('HTTP ${res.statusCode}: $preview');
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _statusMessage = 'Request error';
        _appendLog('Error: $e');
      });
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  void dispose() {
    _pathCtrl.dispose();
    _dateCtrl.dispose();
    _authCtrl.dispose();
    _stsCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Doorbell Device Feed'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _loading ? null : _fetchSnapshot,
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Card(
              color: Colors.blueGrey.shade900,
              child: const Padding(
                padding: EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'DEVICE REGISTERED',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                        color: Colors.blueAccent,
                      ),
                    ),
                    SizedBox(height: 4),
                    Text(
                      kDoorbellDeviceId,
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                      ),
                    ),
                    SizedBox(height: 4),
                    Text(
                      'Vendor: EKEN / Camtro Cloud (Alibaba OSS DE)',
                      style: TextStyle(fontSize: 12, color: Colors.white70),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Container(
              height: 240,
              decoration: BoxDecoration(
                color: Colors.black,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.white12),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : _latestSnapshot != null
                        ? Image(image: _latestSnapshot!, fit: BoxFit.contain)
                        : const Center(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  Icons.photo_camera,
                                  size: 48,
                                  color: Colors.white30,
                                ),
                                SizedBox(height: 8),
                                Text(
                                  'No snapshot loaded yet',
                                  style: TextStyle(color: Colors.white54),
                                ),
                              ],
                            ),
                          ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                _statusMessage,
                style: const TextStyle(fontSize: 12, color: Colors.white60),
                textAlign: TextAlign.center,
              ),
            ),
            const Divider(),
            const Text(
              'Captured OSS Request (from PCAPdroid):',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _pathCtrl,
              decoration: const InputDecoration(
                labelText: 'Object Path (/EKDB_.../*.jpg)',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _dateCtrl,
              decoration: const InputDecoration(
                labelText: 'Date Header (if present in request)',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _authCtrl,
              decoration: const InputDecoration(
                labelText: 'Authorization (OSS STS...)',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _stsCtrl,
              decoration: const InputDecoration(
                labelText: 'x-oss-security-token',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _loading ? null : _fetchSnapshot,
              icon: const Icon(Icons.cloud_download),
              label: const Text('Fetch Snapshot'),
            ),
            const SizedBox(height: 16),
            const Text(
              'Event Log:',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 6),
            Container(
              height: 120,
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.black,
                borderRadius: BorderRadius.circular(6),
              ),
              child: ListView.builder(
                itemCount: _eventLog.length,
                itemBuilder: (_, i) => Text(
                  _eventLog[i],
                  style: const TextStyle(
                    fontSize: 11,
                    fontFamily: 'monospace',
                    color: Colors.greenAccent,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class DoorbellBleScreen extends StatefulWidget {
  const DoorbellBleScreen({super.key});

  @override
  State<DoorbellBleScreen> createState() => _DoorbellBleScreenState();
}

class _DoorbellBleScreenState extends State<DoorbellBleScreen> {
  BluetoothDevice? _device;
  BluetoothConnectionState _connState = BluetoothConnectionState.disconnected;
  List<BluetoothService> _services = [];
  final List<String> _logs = [];
  bool _busy = false;

  StreamSubscription<BluetoothConnectionState>? _connSub;
  StreamSubscription<List<ScanResult>>? _scanSub;
  final List<StreamSubscription<List<int>>> _notifySubs = [];

  void _log(String msg) {
    final now = DateTime.now();
    final ts =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';
    if (!mounted) return;
    setState(() {
      _logs.insert(0, '[$ts] $msg');
      if (_logs.length > 150) _logs.removeLast();
    });
  }

  String _formatBytes(List<int> bytes) {
    if (bytes.isEmpty) return '(empty)';
    final hex = bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join(' ')
        .toUpperCase();
    final ascii = utf8
        .decode(bytes, allowMalformed: true)
        .replaceAll(RegExp(r'[^\x20-\x7E]'), '.');
    return 'HEX: $hex | TXT: $ascii';
  }

  Future<bool> _ensurePermissions() async {
    final statuses = await [
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
      Permission.locationWhenInUse,
    ].request();
    final ok = statuses[Permission.bluetoothConnect]?.isGranted == true &&
        statuses[Permission.bluetoothScan]?.isGranted == true;
    if (!ok) {
      _log('Missing Bluetooth permissions. Allow Nearby Devices in Settings.');
    }
    return ok;
  }

  Future<void> _connectToDevice(BluetoothDevice device) async {
    setState(() => _busy = true);
    try {
      _connSub?.cancel();
      _device = device;
      _connSub = device.connectionState.listen((state) {
        if (!mounted) return;
        setState(() => _connState = state);
        _log('State: ${state.name}');
        if (state == BluetoothConnectionState.disconnected) {
          for (final s in _notifySubs) {
            s.cancel();
          }
          _notifySubs.clear();
          setState(() => _services = []);
        }
      });

      _log('Connecting to ${device.remoteId.str}...');
      await device.connect(
        license: License.free,
        timeout: const Duration(seconds: 15),
      );

      _log('Connected! Discovering GATT services...');
      final services = await device.discoverServices();
      if (!mounted) return;
      setState(() => _services = services);
      _log('Found ${services.length} services.');
      for (final s in services) {
        _log('SVC ${s.uuid.str} (${s.characteristics.length} chars)');
      }
    } catch (e) {
      _log('Connect error: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _directConnect() async {
    if (!await _ensurePermissions()) return;
    final device = BluetoothDevice.fromId(kDoorbellBleMac);
    await _connectToDevice(device);
  }

  Future<void> _scanAndConnect() async {
    if (!await _ensurePermissions()) return;
    setState(() => _busy = true);
    _log('Scanning 10s for $kDoorbellBleName / $kDoorbellBleMac...');
    bool found = false;

    try {
      await _scanSub?.cancel();
      _scanSub = FlutterBluePlus.scanResults.listen((results) async {
        for (final r in results) {
          final id = r.device.remoteId.str.toUpperCase();
          final name = r.advertisementData.advName.isNotEmpty
              ? r.advertisementData.advName
              : r.device.platformName;

          if (id == kDoorbellBleMac || name.contains('EKDBTR')) {
            if (!found) {
              found = true;
              _log('Found "$name" ($id) RSSI=${r.rssi}');
              if (r.advertisementData.manufacturerData.isNotEmpty) {
                r.advertisementData.manufacturerData.forEach((k, v) {
                  _log('Mfg 0x${k.toRadixString(16)}: ${_formatBytes(v)}');
                });
              }
              await FlutterBluePlus.stopScan();
              await _connectToDevice(r.device);
            }
          }
        }
      });

      await FlutterBluePlus.startScan(timeout: const Duration(seconds: 10));
      if (!found) {
        _log('Not found. Wake the doorbell or hold its button for pairing mode.');
      }
    } catch (e) {
      _log('Scan error: $e');
    } finally {
      if (mounted && !found) setState(() => _busy = false);
    }
  }

  Future<void> _disconnect() async {
    try {
      await _device?.disconnect();
      _log('Disconnected.');
    } catch (e) {
      _log('Disconnect error: $e');
    }
  }

  Future<void> _readChar(BluetoothCharacteristic c) async {
    try {
      final val = await c.read();
      _log('READ ${c.uuid.str} -> ${_formatBytes(val)}');
    } catch (e) {
      _log('READ error (${c.uuid.str}): $e');
    }
  }

  Future<void> _subscribeChar(BluetoothCharacteristic c) async {
    try {
      await c.setNotifyValue(true);
      final sub = c.lastValueStream.listen((val) {
        if (val.isNotEmpty) {
          _log('NOTIFY ${c.uuid.str} -> ${_formatBytes(val)}');
        }
      });
      _notifySubs.add(sub);
      _log('Subscribed to ${c.uuid.str}');
    } catch (e) {
      _log('NOTIFY error (${c.uuid.str}): $e');
    }
  }

  Future<void> _showWriteDialog(BluetoothCharacteristic c) async {
    final textCtrl = TextEditingController();
    bool asHex = true;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text('Write ${c.uuid.str}', style: const TextStyle(fontSize: 14)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: textCtrl,
                decoration: InputDecoration(
                  hintText: asHex ? 'e.g. 01 02 FF' : 'e.g. hello',
                ),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Send as Hex bytes'),
                value: asHex,
                onChanged: (v) => setDialogState(() => asHex = v),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () async {
                final input = textCtrl.text.trim();
                Navigator.pop(ctx);
                if (input.isEmpty) return;
                try {
                  final bytes = asHex
                      ? input
                          .split(RegExp(r'[\s,:]+'))
                          .where((s) => s.isNotEmpty)
                          .map((s) => int.parse(s, radix: 16))
                          .toList()
                      : utf8.encode(input);
                  final noResp =
                      !c.properties.write && c.properties.writeWithoutResponse;
                  await c.write(bytes, withoutResponse: noResp);
                  _log('WRITE ${c.uuid.str} <- ${_formatBytes(bytes)}');
                } catch (e) {
                  _log('WRITE error: $e');
                }
              },
              child: const Text('Send'),
            ),
          ],
        ),
      ),
    );
    textCtrl.dispose();
  }

  @override
  void dispose() {
    _connSub?.cancel();
    _scanSub?.cancel();
    for (final s in _notifySubs) {
      s.cancel();
    }
    _device?.disconnect();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final connected = _connState == BluetoothConnectionState.connected;

    return SafeArea(
      child: Column(
        children: [
          Card(
            margin: const EdgeInsets.all(12),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        connected
                            ? Icons.bluetooth_connected
                            : Icons.bluetooth_disabled,
                        color: connected ? Colors.greenAccent : Colors.grey,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              kDoorbellBleName,
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 16,
                              ),
                            ),
                            Text(
                              '$kDoorbellBleMac • ${_connState.name.toUpperCase()}',
                              style: const TextStyle(
                                fontSize: 12,
                                color: Colors.white70,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        onPressed: _busy || connected ? null : _directConnect,
                        icon: const Icon(Icons.link, size: 18),
                        label: const Text('Direct Connect'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _busy || connected ? null : _scanAndConnect,
                        icon: const Icon(Icons.radar, size: 18),
                        label: const Text('Scan & Connect'),
                      ),
                      if (connected)
                        FilledButton.tonalIcon(
                          onPressed: _disconnect,
                          icon: const Icon(Icons.close, size: 18),
                          label: const Text('Disconnect'),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            flex: 3,
            child: _services.isEmpty
                ? const Center(
                    child: Text(
                      'Connect to dump GATT services & characteristics.\nIf it times out, wake the doorbell first.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.white54),
                    ),
                  )
                : ListView.builder(
                    itemCount: _services.length,
                    itemBuilder: (_, i) {
                      final svc = _services[i];
                      return ExpansionTile(
                        title: Text(
                          'Service: ${svc.uuid.str}',
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        children: svc.characteristics.map((c) {
                          final props = <String>[
                            if (c.properties.read) 'R',
                            if (c.properties.write) 'W',
                            if (c.properties.writeWithoutResponse) 'WNR',
                            if (c.properties.notify) 'N',
                            if (c.properties.indicate) 'I',
                          ].join('/');
                          return ListTile(
                            dense: true,
                            title: Text(
                              c.uuid.str,
                              style: const TextStyle(fontSize: 12),
                            ),
                            subtitle: Text('Props: $props'),
                            trailing: Wrap(
                              spacing: 4,
                              children: [
                                if (c.properties.read)
                                  TextButton(
                                    onPressed: () => _readChar(c),
                                    child: const Text('Read'),
                                  ),
                                if (c.properties.notify ||
                                    c.properties.indicate)
                                  TextButton(
                                    onPressed: () => _subscribeChar(c),
                                    child: const Text('Notify'),
                                  ),
                                if (c.properties.write ||
                                    c.properties.writeWithoutResponse)
                                  TextButton(
                                    onPressed: () => _showWriteDialog(c),
                                    child: const Text('Write'),
                                  ),
                              ],
                            ),
                          );
                        }).toList(),
                      );
                    },
                  ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  'BLE Log',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                ),
                TextButton(
                  onPressed: () => setState(() => _logs.clear()),
                  child: const Text('Clear'),
                ),
              ],
            ),
          ),
          Expanded(
            flex: 2,
            child: Container(
              width: double.infinity,
              color: Colors.black,
              padding: const EdgeInsets.all(8),
              child: ListView.builder(
                itemCount: _logs.length,
                itemBuilder: (_, i) => Text(
                  _logs[i],
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 11,
                    color: Colors.greenAccent,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class PhoneCameraScreen extends StatefulWidget {
  final List<CameraDescription> cameras;
  const PhoneCameraScreen({super.key, required this.cameras});

  @override
  State<PhoneCameraScreen> createState() => _PhoneCameraScreenState();
}

class _PhoneCameraScreenState extends State<PhoneCameraScreen> {
  CameraController? _controller;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.cameras.isEmpty) {
      _error = 'No cameras found.';
      return;
    }
    _controller = CameraController(
      widget.cameras.first,
      ResolutionPreset.medium,
    );
    _controller!.initialize().then((_) {
      if (mounted) setState(() {});
    }).catchError((e) {
      if (mounted) setState(() => _error = 'Camera error: $e');
    });
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return Center(child: Text(_error!));
    }
    if (_controller == null || !_controller!.value.isInitialized) {
      return const Center(child: CircularProgressIndicator());
    }
    return Container(
      color: Colors.black,
      alignment: Alignment.center,
      child: CameraPreview(_controller!),
    );
  }
}
