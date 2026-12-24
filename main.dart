import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:camera/camera.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

const String kDoorbellName = 'EKDBTR-a027507fd001';
const String kDoorbellMac = 'C6:0B:A5:3B:FA:DB';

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
      home: Scaffold(
        body: IndexedStack(
          index: _tabIndex,
          children: [
            const DoorbellBleScreen(),
            PhoneCameraScreen(cameras: widget.cameras),
          ],
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: _tabIndex,
          onDestinationSelected: (i) => setState(() => _tabIndex = i),
          destinations: const [
            NavigationDestination(
              icon: Icon(Icons.bluetooth_searching),
              label: 'Doorbell BLE',
            ),
            NavigationDestination(
              icon: Icon(Icons.camera_alt),
              label: 'Phone Cam',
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
    final device = BluetoothDevice.fromId(kDoorbellMac);
    await _connectToDevice(device);
  }

  Future<void> _scanAndConnect() async {
    if (!await _ensurePermissions()) return;
    setState(() => _busy = true);
    _log('Scanning 10s for $kDoorbellName / $kDoorbellMac...');
    bool found = false;

    try {
      await _scanSub?.cancel();
      _scanSub = FlutterBluePlus.scanResults.listen((results) async {
        for (final r in results) {
          final id = r.device.remoteId.str.toUpperCase();
          final name = r.advertisementData.advName.isNotEmpty
              ? r.advertisementData.advName
              : r.device.platformName;

          if (id == kDoorbellMac || name.contains('EKDBTR')) {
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
                              kDoorbellName,
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 16,
                              ),
                            ),
                            Text(
                              '$kDoorbellMac • ${_connState.name.toUpperCase()}',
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
