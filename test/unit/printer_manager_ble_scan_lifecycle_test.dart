@TestOn('vm')
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_thermal_printer/printer_manager.dart';
import 'package:flutter_thermal_printer/utils/printer.dart';
import 'package:universal_ble/universal_ble.dart';

import '../mocks/fake_ble_platform.dart';

class _DelayedBle extends FakeBlePlatform {
  final systemEntered = Completer<void>();
  Completer<List<BleDevice>>? systemGate;
  final lookupEntered = Completer<void>();
  String? delayedAddress;
  Completer<BleConnectionState>? lookupGate;
  final startEntered = Completer<void>();
  Completer<void>? startGate;
  Completer<void>? _activeStartGate;
  String? advertiseOnStart;
  final scanOperations = <String>[];
  bool scanning = false;

  @override
  Future<List<BleDevice>> getSystemDevices(List<String>? withServices) {
    final gate = systemGate;
    systemGate = null;
    if (gate != null) {
      systemEntered.complete();
      return gate.future;
    }
    return Future.value([]);
  }

  @override
  Future<BleConnectionState> getConnectionState(String deviceId) {
    if (deviceId == delayedAddress && lookupGate != null) {
      final gate = lookupGate!;
      lookupGate = null;
      lookupEntered.complete();
      return gate.future;
    }
    return super.getConnectionState(deviceId);
  }

  @override
  Future<void> startScan({
    ScanFilter? scanFilter,
    PlatformConfig? platformConfig,
  }) async {
    scanOperations.add('start');
    final address = advertiseOnStart;
    if (address != null) {
      advertiseOnStart = null;
      advertise(address, 'Early printer');
    }
    final gate = startGate;
    startGate = null;
    if (gate != null) {
      _activeStartGate = gate;
      startEntered.complete();
      try {
        await gate.future;
      } finally {
        _activeStartGate = null;
      }
    }
    scanning = true;
  }

  void releasePendingStart() {
    for (final gate in [startGate, _activeStartGate]) {
      if (gate != null && !gate.isCompleted) {
        gate.complete();
      }
    }
  }

  @override
  Future<void> stopScan() async {
    scanOperations.add('stop');
    scanning = false;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final manager = PrinterManager.instance;
  late _DelayedBle ble;
  late String id;
  late List<List<Printer>> emissions;
  late StreamSubscription<List<Printer>> listener;
  var index = 0;

  List<Printer> getLatest() =>
      emissions.isEmpty ? const [] : emissions.last;
  bool hasPrinter() => getLatest().any((p) => p.address == id);
  Printer selectedPrinter() =>
      getLatest().singleWhere((p) => p.address == id);
  Future<void> start() =>
      manager.getPrinters(connectionTypes: [ConnectionType.BLE]);

  setUp(() {
    ble = _DelayedBle();
    UniversalBle.setInstance(ble);
    UniversalBle.queueType = QueueType.none;
    id = 'ba:00:00:00:00:${(index++).toRadixString(16).padLeft(2, '0')}';
    emissions = [];
    listener = manager.devicesStream.listen(emissions.add);
  });

  tearDown(() async {
    // Failed assertions must not leave the controlled native start unresolved.
    ble.releasePendingStart();
    await manager.stopScan();
    await listener.cancel();
  });

  test('stopped system-device lookup cannot recreate monitoring', () async {
    final gate = Completer<List<BleDevice>>();
    ble.systemGate = gate;
    final pending = start();
    await ble.systemEntered.future.timeout(const Duration(seconds: 5));
    await manager.stopScan();
    gate.complete([BleDevice(deviceId: id, name: 'Stale system printer')]);
    await pending;
    await pumpEventQueue();
    expect(ble.scanOperations, ['stop']);
    expect(hasPrinter(), isFalse);
    final count = emissions.length;
    ble.updateConnection(id, true);
    await pumpEventQueue();
    expect(emissions.length, count);
    expect(hasPrinter(), isFalse);
  });

  test('a new generation does not wait for stale system-device lookup', () async {
    final gate = Completer<List<BleDevice>>();
    ble.systemGate = gate;
    final oldScan = start();
    await ble.systemEntered.future.timeout(const Duration(seconds: 5));
    await start().timeout(const Duration(seconds: 5));
    expect(ble.scanOperations, ['stop', 'start']);
    expect(ble.scanning, isTrue);
    gate.complete([BleDevice(deviceId: id, name: 'Old generation')]);
    await oldScan;
    await pumpEventQueue();
    expect(hasPrinter(), isFalse);
    expect(ble.scanOperations, ['stop', 'start']);
    ble.advertise(id, 'Fresh generation');
    await pumpEventQueue();
    expect(selectedPrinter().name, 'Fresh generation');
  });

  test('stopped advertisement lookup cannot add or monitor old printer', () async {
    await start();
    final gate = Completer<BleConnectionState>();
    ble
      ..delayedAddress = id
      ..lookupGate = gate
      ..advertise(id, 'Stale advertisement');
    await ble.lookupEntered.future.timeout(const Duration(seconds: 5));
    await manager.stopScan();
    gate.complete(BleConnectionState.connected);
    await pumpEventQueue();
    expect(hasPrinter(), isFalse);
    final count = emissions.length;
    ble.updateConnection(id, true);
    await pumpEventQueue();
    expect(emissions.length, count);
  });

  test('stop waits behind an in-flight native start, then disables scan', () async {
    final gate = Completer<void>();
    ble.startGate = gate;
    final starting = start();
    await ble.startEntered.future.timeout(const Duration(seconds: 5));
    final stopping = manager.stopScan();
    await pumpEventQueue();
    expect(ble.scanOperations, ['stop', 'start']);
    gate.complete();
    await Future.wait<void>([starting, stopping]);
    expect(ble.scanOperations, ['stop', 'start', 'stop']);
    expect(ble.scanning, isFalse);
    ble.advertise(id, 'Late printer');
    await pumpEventQueue();
    expect(hasPrinter(), isFalse);
  });

  test('new scan is serialized after older start and receives one update', () async {
    final gate = Completer<void>();
    ble.startGate = gate;
    final first = start();
    await ble.startEntered.future.timeout(const Duration(seconds: 5));
    final second = start();
    await pumpEventQueue();
    expect(ble.scanOperations, ['stop', 'start']);
    gate.complete();
    await Future.wait<void>([first, second]);
    expect(ble.scanOperations, ['stop', 'start', 'stop', 'start']);
    expect(ble.scanning, isTrue);
    final before = ble.getConnectionStateCalls;
    ble.advertise(id, 'Replacement scan printer');
    await pumpEventQueue();
    expect(hasPrinter(), isTrue);
    expect(getLatest().where((p) => p.address == id), hasLength(1));
    expect(ble.getConnectionStateCalls - before, 1);
    final count = emissions.length;
    ble
      ..advertise(id, 'Replacement scan printer')
      ..advertise(id, 'Replacement scan printer');
    await pumpEventQueue();
    expect(emissions.length, count);
  });

  test('advertisement during start is not missed', () async {
    ble.advertiseOnStart = id;
    await start();
    await pumpEventQueue();
    expect(hasPrinter(), isTrue);
    expect(selectedPrinter().name, 'Early printer');
  });

  test('disconnected printer stays available to reconnect, stop ends monitoring', () async {
    await start();
    ble.advertise(id, 'Reconnectable printer');
    await pumpEventQueue();
    final printer = selectedPrinter();
    expect(await manager.connect(printer), isTrue);
    await pumpEventQueue();
    expect(selectedPrinter().isConnected, isTrue);
    await manager.disconnect(printer);
    await pumpEventQueue();
    expect(selectedPrinter().isConnected, isFalse);
    await manager.stopScan();
    await pumpEventQueue();
    final count = emissions.length;
    ble.updateConnection(id, true);
    await pumpEventQueue();
    expect(emissions.length, count);
    // Explicit connect remains available even when discovery is stopped.
    expect(await manager.connect(printer), isTrue);
    await pumpEventQueue();
    expect(selectedPrinter().isConnected, isTrue);
  });
}
