import 'dart:async';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';

final Guid kServiceUuid = Guid('6E400001-B5A3-F393-E0A9-E50E24DCCA9E');
final Guid kCharUuid    = Guid('6E400002-B5A3-F393-E0A9-E50E24DCCA9E');
const String kCarName   = 'RocketLeague_Car';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setPreferredOrientations([
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);
  runApp(const RocketCarApp());
}

class RocketCarApp extends StatelessWidget {
  const RocketCarApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'RocketLeague Car',
      theme: ThemeData.dark(),
      debugShowCheckedModeBanner: false,
      home: const ControllerScreen(),
    );
  }
}

class ControllerScreen extends StatefulWidget {
  const ControllerScreen({super.key});
  @override
  State<ControllerScreen> createState() => _ControllerScreenState();
}

class _ControllerScreenState extends State<ControllerScreen> {
  double knobX = 100;
  double knobY = 100;
  int speed = 0;
  int targetSpeed = 0;
  int boostFuel = 100;
  bool isBoosting = false;

  BluetoothDevice? connectedDevice;
  BluetoothCharacteristic? writeChar;
  bool isConnected = false;
  bool isScanning = false;
  final List<ScanResult> foundCars = [];
  StreamSubscription<List<ScanResult>>? _scanSub;
  StreamSubscription<BluetoothConnectionState>? _connSub;

  Timer? _loop;

  @override
  void initState() {
    super.initState();
    _requestPermissions();
  }

  @override
  void dispose() {
    _loop?.cancel();
    _scanSub?.cancel();
    _connSub?.cancel();
    connectedDevice?.disconnect();
    super.dispose();
  }

  Future<void> _requestPermissions() async {
    await [
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
      Permission.locationWhenInUse,
    ].request();
  }

  Future<void> _startScan() async {
    await FlutterBluePlus.adapterState.where((s) => s == BluetoothAdapterState.on).first;
    setState(() {
      foundCars.clear();
      isScanning = true;
    });
    _scanSub?.cancel();
    _scanSub = FlutterBluePlus.scanResults.listen((results) {
      for (final r in results) {
        final hasName = r.advertisementData.localName == kCarName || r.device.platformName == kCarName;
        final hasService = r.advertisementData.serviceUuids.contains(kServiceUuid);
        if (hasName || hasService) {
          if (!foundCars.any((x) => x.device.remoteId == r.device.remoteId)) {
            setState(() => foundCars.add(r));
          }
        }
      }
    });
    try {
      await FlutterBluePlus.startScan(timeout: const Duration(seconds: 10));
    } catch (e) {
      _toast("Scan Error: $e");
    }
    await Future.delayed(const Duration(seconds: 10));
    if (mounted) setState(() => isScanning = false);
  }

  Future<void> _connect(BluetoothDevice device) async {
    await FlutterBluePlus.stopScan();
    try {
      await device.connect(timeout: const Duration(seconds: 8));
    } catch (e) {
      _toast('Connect failed: $e');
      return;
    }
    _connSub?.cancel();
    _connSub = device.connectionState.listen((s) {
      final connected = s == BluetoothConnectionState.connected;
      if (mounted) setState(() => isConnected = connected);
      if (connected) {
        _loop?.cancel();
        _loop = Timer.periodic(const Duration(milliseconds: 50), (_) => _tick());
      } else {
        _loop?.cancel();
        _loop = null;
      }
    });
    final services = await device.discoverServices();
    for (final svc in services) {
      if (svc.uuid == kServiceUuid) {
        for (final c in svc.characteristics) {
          if (c.uuid == kCharUuid) {
            writeChar = c;
            break;
          }
        }
      }
    }
    if (writeChar == null) {
      _toast('Car control characteristic not found');
      await device.disconnect();
    }
  }

  void _disconnect() async {
    _loop?.cancel();
    await connectedDevice?.disconnect();
    setState(() {
      isConnected = false;
      writeChar = null;
    });
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  void _tick() {
    if (isBoosting && boostFuel > 0) {
      targetSpeed = 255;
      boostFuel -= 4; 
      if (boostFuel <= 0) {
        boostFuel = 0;
        isBoosting = false;
      }
    } else {
      double verticalInput = 100 - knobY; 
      if (verticalInput > 5) {
        targetSpeed = verticalInput.round().clamp(0, 100);
      } else if (verticalInput < -5) {
        targetSpeed = -50;
      } else {
        targetSpeed = 0;
      }
      if (boostFuel < 100) boostFuel += 1;
    }

    if (speed < targetSpeed) {
      speed = min(speed + 10, targetSpeed);
    } else if (speed > targetSpeed) {
      speed = max(speed - 4, targetSpeed); 
    }

    if (isConnected && writeChar != null) {
      // UPDATED MATH: Centers at 100 instead of 90
      // When knobX is 100 (center), angle = 130 - 30 = 100
      final angle = (130 - (knobX * 0.3)).round().clamp(70, 130);
      final cmd = 'V${speed}|A${angle}\n';
      writeChar!.write(cmd.codeUnits, withoutResponse: true).catchError((e) => print(e));
    }
    setState(() {});
  }

  void _onBoostDown() {
    if (boostFuel > 20) setState(() => isBoosting = true);
  }
  void _onBoostUp() => setState(() => isBoosting = false);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Row(
          children: [
            Expanded(child: _buildJoystick()),
            SizedBox(width: 220, child: _buildConnectColumn()),
            Expanded(child: _buildRightColumn()),
          ],
        ),
      ),
    );
  }

  Widget _buildJoystick() {
    return Center(
      child: Container(
        width: 200, height: 200,
        decoration: BoxDecoration(
          color: Colors.white10,
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white24),
        ),
        child: Stack(
          children: [
            Positioned(
              left: knobX - 40, top: knobY - 40,
              child: GestureDetector(
                onPanUpdate: (d) {
                  setState(() {
                    knobX = (knobX + d.delta.dx).clamp(0, 200);
                    knobY = (knobY + d.delta.dy).clamp(0, 200);
                  });
                },
                onPanEnd: (_) => setState(() { knobX = 100; knobY = 100; }),
                child: Container(
                  width: 80, height: 80,
                  decoration: const BoxDecoration(
                    color: Colors.cyan, 
                    shape: BoxShape.circle,
                    boxShadow: [BoxShadow(color: Colors.black45, blurRadius: 10)],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildConnectColumn() {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (!isConnected) ...[
          ElevatedButton(
            onPressed: isScanning ? null : _startScan,
            child: Text(isScanning ? 'SCANNING...' : 'LINK START'),
          ),
          const SizedBox(height: 10),
          Expanded(
            child: ListView(
              children: foundCars.map((r) => ListTile(
                title: Text(r.device.platformName.isEmpty ? "Unknown" : r.device.platformName),
                subtitle: Text(r.device.remoteId.str),
                onTap: () => _connect(r.device),
              )).toList(),
            ),
          ),
        ] else ...[
          const Icon(Icons.bluetooth_connected, color: Colors.cyan, size: 40),
          const Text("CONNECTED", style: TextStyle(color: Colors.cyan)),
          const SizedBox(height: 20),
          ElevatedButton(onPressed: _disconnect, child: const Text("DISCONNECT")),
        ],
      ],
    );
  }

  Widget _buildRightColumn() {
    return Container(
      color: Colors.white10,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Text("VELOCITY"),
          Text("$speed", style: const TextStyle(fontSize: 40, fontWeight: FontWeight.bold)),
          const SizedBox(height: 30),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              Container(
                width: 20, height: 100,
                color: Colors.black,
                alignment: Alignment.bottomCenter,
                child: Container(
                  width: 20, 
                  height: boostFuel.toDouble(), 
                  color: Colors.orange
                ),
              ),
              GestureDetector(
                onTapDown: (_) => _onBoostDown(),
                onTapUp: (_) => _onBoostUp(),
                child: Container(
                  width: 80, height: 80,
                  decoration: const BoxDecoration(color: Colors.orange, shape: BoxShape.circle),
                  child: const Center(child: Text("BOOST", style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold))),
                ),
              ),
            ],
          )
        ],
      ),
    );
  }
}