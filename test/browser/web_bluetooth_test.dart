@TestOn('browser')
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_thermal_printer/flutter_thermal_printer.dart';
import 'package:flutter_thermal_printer/network/network_print_result.dart';

import '../mocks/fake_ble_platform.dart';

class _BrowserBle extends FakeBlePlatform {
  late String id;
  int chooserCalls = 0;
  int systemCalls = 0;
  int nativeScanCalls = 0;
  PickerPlatformConfig? chooserConfig;
  ScanFilter? chooserFilter;
  Completer<BleDevice>? pendingSelection;
  bool ambiguous = false;
  bool secondKnownPair = false;
  String profileService = FakeBlePlatform.serviceId;
  String profileCharacteristic = FakeBlePlatform.characteristicId;
  bool missingKnownPair = false;
  bool readOnly = false;
  bool discoveryDenied = false;
  bool rejectConnection = false;
  bool withoutResponse = false;
  bool failWrite = false;
  Completer<void>? firstWriteStarted;
  Completer<void>? firstWriteGate;
  final List<BleOutputProperty> modes = [];

  @override
  bool get hasAddressDeviceIds => false;

  @override
  Future<BleDevice> requestDevice({
    ScanFilter? scanFilter,
    PickerPlatformConfig? platformConfig,
  }) {
    chooserCalls++;
    chooserConfig = platformConfig;
    chooserFilter = scanFilter;
    return pendingSelection?.future ??
        Future.value(BleDevice(deviceId: id, name: 'Printer'));
  }

  @override
  Future<void> startScan({
    ScanFilter? scanFilter,
    PlatformConfig? platformConfig,
  }) async {
    nativeScanCalls++;
    throw StateError('No background browser scan');
  }

  @override
  Future<List<BleDevice>> getSystemDevices(List<String>? withServices) async {
    systemCalls++;
    throw StateError('No browser system device enumeration');
  }

  @override
  Future<void> connect(
    String deviceId, {
    Duration? connectionTimeout,
    bool autoConnect = false,
    ConnectionPlatformConfig? platformConfig,
  }) async {
    if (rejectConnection) {
      throw StateError('private-browser-device-id');
    }
    await super.connect(
      deviceId,
      connectionTimeout: connectionTimeout,
      autoConnect: autoConnect,
      platformConfig: platformConfig,
    );
  }

  @override
  Future<List<BleService>> discoverServices(
    String deviceId,
    bool withDescriptors, {
    DiscoverServicesPlatformConfig? platformConfig,
  }) async {
    discoverServicesCalls++;
    if (discoveryDenied) {
      throw StateError('Permission denied');
    }
    BleCharacteristic characteristic(String uuid, String service) =>
        BleCharacteristic.withMetaData(
          deviceId: deviceId,
          serviceId: service,
          uuid: uuid,
          properties: [
            if (readOnly)
              CharacteristicProperty.read
            else if (withoutResponse)
              CharacteristicProperty.writeWithoutResponse
            else
              CharacteristicProperty.write,
          ],
          descriptors: [],
        );
    const unrelated = '0000180f-0000-1000-8000-00805f9b34fb';
    return [
      BleService(unrelated, [
        characteristic('00002a19-0000-1000-8000-00805f9b34fb', unrelated),
      ]),
      BleService(profileService, [
        if (!missingKnownPair)
          characteristic(profileCharacteristic, profileService),
        if (ambiguous)
          characteristic(
            '0000ff03-0000-1000-8000-00805f9b34fb',
            profileService,
          ),
      ]),
      if (secondKnownPair)
        BleService('000018f0-0000-1000-8000-00805f9b34fb', [
          characteristic(
            '00002af1-0000-1000-8000-00805f9b34fb',
            '000018f0-0000-1000-8000-00805f9b34fb',
          ),
        ]),
    ];
  }

  @override
  Future<void> writeValue(
    String deviceId,
    String service,
    String characteristic,
    Uint8List value,
    BleOutputProperty bleOutputProperty,
  ) async {
    expect(deviceId, id);
    expect(service, profileService);
    expect(characteristic, profileCharacteristic);
    modes.add(bleOutputProperty);
    writes.add(value);
    if (firstWriteGate != null && !firstWriteStarted!.isCompleted) {
      firstWriteStarted!.complete();
      await firstWriteGate!.future;
    }
    if (failWrite) {
      throw StateError('Lost browser transfer acknowledgment');
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final thermal = FlutterThermalPrinter.instance;
  late _BrowserBle ble;
  var index = 0;

  setUp(() {
    ble = _BrowserBle()..id = 'CaseSensitive/Token${index++}=';
    UniversalBle.setInstance(ble);
    UniversalBle.queueType = QueueType.none;
  });
  tearDown(thermal.stopScan);

  Future<Printer> select({String? characteristic}) async =>
      (await thermal.requestWebBluetoothPrinter(
        serviceUuid: 'ff00',
        writeCharacteristicUuid: characteristic,
      ))!;

  test('automatic chooser grants known transports and never writes', () async {
    final pending = thermal.requestWebBluetoothPrinterAuto();
    expect(ble.chooserCalls, 1);
    final printer = (await pending)!;
    expect(ble.chooserConfig!.web!.optionalServices, [
      '000018f0-0000-1000-8000-00805f9b34fb',
      FakeBlePlatform.serviceId,
      'e7810a71-73ae-499d-8c15-faa9aef0c3f2',
    ]);
    expect(ble.chooserFilter, isNull);
    expect(await thermal.printData(printer, [5]), isFalse);
    expect(await thermal.connect(printer), isTrue);
    expect(ble.writes, isEmpty);
    expect(await thermal.printData(printer, [5]), isTrue);
    expect(ble.writes, [
      [5],
    ]);
    await thermal.getPrinters();
    expect(ble.chooserCalls, 1);
    expect(ble.systemCalls, 0);
    await thermal.disconnect(printer);
  });

  for (final pair in [
    (
      '000018f0-0000-1000-8000-00805f9b34fb',
      '00002af1-0000-1000-8000-00805f9b34fb',
    ),
    (
      'e7810a71-73ae-499d-8c15-faa9aef0c3f2',
      'bef8d6c9-9c21-4c9e-b632-bd58c1009f9f',
    ),
  ]) {
    test('auto validates known pair ${pair.$1} without probing', () async {
      ble
        ..profileService = pair.$1
        ..profileCharacteristic = pair.$2;
      final printer = (await thermal.requestWebBluetoothPrinterAuto())!;
      expect(await thermal.connect(printer), isTrue);
      expect(ble.writes, isEmpty);
      expect(await thermal.printData(printer, [42]), isTrue);
      expect(ble.writes, [
        [42],
      ]);
      await thermal.disconnect(printer);
    });
  }

  for (final problem in ['ambiguous', 'missing', 'read-only', 'permission']) {
    test('auto rejects $problem without writing', () async {
      switch (problem) {
        case 'ambiguous':
          ble.secondKnownPair = true;
        case 'missing':
          ble.missingKnownPair = true;
        case 'read-only':
          ble.readOnly = true;
        case 'permission':
          ble.discoveryDenied = true;
      }
      final printer = (await thermal.requestWebBluetoothPrinterAuto())!;
      expect(await thermal.connect(printer), isFalse);
      expect(await thermal.printData(printer, [6]), isFalse);
      expect(ble.writes, isEmpty);
    });
  }

  test('auto chooser cancellation never connects or prints', () async {
    final selection = Completer<BleDevice>();
    ble.pendingSelection = selection;
    final pending = thermal.requestWebBluetoothPrinterAuto();
    final assertion = expectLater(pending, throwsStateError);
    selection.completeError(StateError('User cancelled'));
    await assertion;
    expect(ble.writes, isEmpty);
    expect(ble.discoverServicesCalls, 0);
  });

  test(
    'stale failed write cannot clear a newer validated auto target',
    () async {
      final printer = (await thermal.requestWebBluetoothPrinterAuto())!;
      expect(await thermal.connect(printer), isTrue);
      ble
        ..firstWriteStarted = Completer<void>()
        ..firstWriteGate = Completer<void>()
        ..failWrite = true;
      final old = thermal.printData(printer, [9]);
      await ble.firstWriteStarted!.future;
      await thermal.disconnect(printer);
      expect(await thermal.connect(printer), isTrue);
      ble.firstWriteGate!.complete();
      expect(await old, isFalse);
      ble.failWrite = false;
      expect(await thermal.printData(printer, [10]), isTrue);
      expect(ble.writes.last, [10]);
    },
  );

  test(
    'explicit diagnostic distinguishes link failure without exposing ID',
    () async {
      ble.rejectConnection = true;
      final printer = (await thermal.requestWebBluetoothPrinterAuto())!;
      final report = await thermal.connectWebBluetoothPrinter(printer);
      expect(report.stage, WebBluetoothConnectionStage.gattConnectionFailed);
      expect(report.observedServices, isEmpty);
      expect(report.message, isNot(contains('private-browser-device-id')));
      expect(ble.discoverServicesCalls, 0);
      expect(ble.writes, isEmpty);
    },
  );

  test(
    'diagnostic identifies GATT property ambiguity with UUIDs only',
    () async {
      ble.secondKnownPair = true;
      final printer = (await thermal.requestWebBluetoothPrinterAuto())!;
      final report = await thermal.connectWebBluetoothPrinter(printer);
      expect(report.stage, WebBluetoothConnectionStage.ambiguousWritableTarget);
      expect(report.observedServices, contains(FakeBlePlatform.serviceId));
      expect(
        report.observedWritableTargets,
        contains(
          '${FakeBlePlatform.serviceId} / ${FakeBlePlatform.characteristicId}',
        ),
      );
      expect(report.requestedServices, hasLength(3));
      expect(report.observedWritableTargets.join(' '), isNot(contains(ble.id)));
      expect(ble.writes, isEmpty);
    },
  );

  test(
    'diagnostic distinguishes missing pair and service permission failure',
    () async {
      ble.missingKnownPair = true;
      final printer = (await thermal.requestWebBluetoothPrinterAuto())!;
      final missing = await thermal.connectWebBluetoothPrinter(printer);
      expect(missing.stage, WebBluetoothConnectionStage.noWritableTarget);
      expect(missing.observedServices, contains(FakeBlePlatform.serviceId));
      ble.discoveryDenied = true;
      final denied = await thermal.connectWebBluetoothPrinter(printer);
      expect(denied.stage, WebBluetoothConnectionStage.gattDiscoveryFailed);
      expect(denied.observedServices, isEmpty);
      expect(ble.writes, isEmpty);
    },
  );

  test(
    'explicit manual diagnostic validates documented target without writing',
    () async {
      ble.ambiguous = true;
      final printer = await select(characteristic: 'ff02');
      final report = await thermal.connectWebBluetoothPrinter(printer);
      expect(report.ready, isTrue);
      expect(
        report.observedWritableTargets,
        contains(
          '${FakeBlePlatform.serviceId} / ${FakeBlePlatform.characteristicId}',
        ),
      );
      expect(ble.writes, isEmpty);
      await thermal.disconnect(printer);
    },
  );

  test(
    'repeated diagnostic preserves observations for current cached target',
    () async {
      final printer = (await thermal.requestWebBluetoothPrinterAuto())!;
      final first = await thermal.connectWebBluetoothPrinter(printer);
      expect(first.ready, isTrue);
      expect(first.observedServices, isNotEmpty);
      expect(first.observedWritableTargets, isNotEmpty);
      final second = await thermal.connectWebBluetoothPrinter(printer);
      expect(second.ready, isTrue);
      expect(second.observedServices, first.observedServices);
      expect(second.observedWritableTargets, first.observedWritableTargets);
      expect(ble.writes, isEmpty);
      await thermal.disconnect(printer);
    },
  );

  test(
    'XP-P326B two observed pairs require explicit profile choice and no re-prompt',
    () async {
      ble
        ..profileService = 'e7810a71-73ae-499d-8c15-faa9aef0c3f2'
        ..profileCharacteristic = 'bef8d6c9-9c21-4c9e-b632-bd58c1009f9f'
        ..secondKnownPair = true;
      final printer = (await thermal.requestWebBluetoothPrinterAuto())!;
      final ambiguous = await thermal.connectWebBluetoothPrinter(printer);
      expect(
        ambiguous.stage,
        WebBluetoothConnectionStage.ambiguousWritableTarget,
      );
      expect(ambiguous.matchedTargets, hasLength(2));
      expect(
        ambiguous.matchedTargets.map((p) => p.serviceUuid),
        containsAll([
          ble.profileService,
          '000018f0-0000-1000-8000-00805f9b34fb',
        ]),
      );
      expect(ble.writes, isEmpty);
      final rejected = await thermal.selectWebBluetoothPrinterProfile(
        printer,
        const WebBluetoothGattTarget(
          '0000ff00-0000-1000-8000-00805f9b34fb',
          '0000ff02-0000-1000-8000-00805f9b34fb',
        ),
      );
      expect(rejected.stage, WebBluetoothConnectionStage.profileNotAvailable);
      final chosen = ambiguous.matchedTargets.singleWhere(
        (p) => p.serviceUuid == ble.profileService,
      );
      final ready = await thermal.selectWebBluetoothPrinterProfile(
        printer,
        chosen,
      );
      expect(ready.ready, isTrue);
      expect(ready.matchedTargets.single.serviceUuid, chosen.serviceUuid);
      expect(ble.chooserCalls, 1);
      expect(ble.writes, isEmpty);
      expect(await thermal.printData(printer, [42]), isTrue);
      expect(ble.writes, [
        [42],
      ]);
      await thermal.disconnect(printer);
    },
  );

  test(
    'fresh picker selection invalidates previously observed profile choice',
    () async {
      ble.secondKnownPair = true;
      final printer = (await thermal.requestWebBluetoothPrinterAuto())!;
      final ambiguous = await thermal.connectWebBluetoothPrinter(printer);
      final oldPair = ambiguous.matchedTargets.first;
      final refreshed = (await thermal.requestWebBluetoothPrinterAuto())!;
      final rejected = await thermal.selectWebBluetoothPrinterProfile(
        refreshed,
        oldPair,
      );
      expect(rejected.stage, WebBluetoothConnectionStage.profileNotAvailable);
      expect(ble.writes, isEmpty);
      expect(ble.chooserCalls, 2);
    },
  );

  test('refresh never prompts or invokes unavailable native scan', () async {
    await thermal.getPrinters();
    expect(ble.chooserCalls, 0);
    expect(ble.nativeScanCalls, 0);
    expect(ble.systemCalls, 0);
  });

  test(
    'chooser grants explicit service and preserves opaque browser ID',
    () async {
      final printer = await select();
      expect(printer.address, ble.id);
      expect(ble.chooserFilter, isNull);
      expect(ble.chooserConfig!.web!.optionalServices, [
        FakeBlePlatform.serviceId,
      ]);
      expect(await thermal.connect(printer), isTrue);
      expect(await thermal.printData(printer, List.filled(45, 1)), isTrue);
      expect(ble.writes.map((value) => value.length), [20, 20, 5]);
      expect(ble.requestMtuCalls, 0);
      expect(ble.modes, everyElement(BleOutputProperty.withResponse));
    },
  );

  test(
    'ambiguous write target fails closed, explicit UUID selects one',
    () async {
      ble.ambiguous = true;
      final printer = await select();
      expect(await thermal.connect(printer), isTrue);
      expect(await thermal.printData(printer, [1]), isFalse);
      expect(ble.writes, isEmpty);
      await thermal.disconnect(printer);
      final configured = await select(characteristic: 'ff02');
      expect(await thermal.connect(configured), isTrue);
      expect(await thermal.printData(configured, [2]), isTrue);
      expect(ble.writes, [
        [2],
      ]);
    },
  );

  test('without-response device writes using its advertised mode', () async {
    ble.withoutResponse = true;
    final printer = await select();
    expect(await thermal.connect(printer), isTrue);
    expect(await thermal.printData(printer, [7]), isTrue);
    expect(ble.modes, [BleOutputProperty.withoutResponse]);
  });

  test(
    'lost acknowledgment quarantines old session until explicit reconnect',
    () async {
      final printer = await select();
      expect(await thermal.connect(printer), isTrue);
      ble
        ..firstWriteStarted = Completer<void>()
        ..firstWriteGate = Completer<void>()
        ..failWrite = true;
      final uncertain = thermal.printData(printer, List.filled(45, 9));
      await ble.firstWriteStarted!.future;
      final queued = thermal.printData(printer, [7]);
      ble.firstWriteGate!.complete();
      expect(await uncertain, isFalse);
      expect(await queued, isFalse);
      expect(ble.writes.map((value) => value.length), [20]);
      ble.failWrite = false;
      expect(await thermal.printData(printer, [8]), isFalse);
      expect(ble.writes, hasLength(1));
      expect(await thermal.connect(printer), isTrue);
      expect(await thermal.printData(printer, [8]), isTrue);
      expect(ble.writes.last, [8]);
    },
  );

  test(
    'overlapping chooser rejected and stopped chooser result ignored',
    () async {
      final selection = Completer<BleDevice>();
      ble.pendingSelection = selection;
      final first = thermal.requestWebBluetoothPrinter(serviceUuid: 'ff00');
      // Use nullable API directly because stopScan invalidates pending selection.
      final second = thermal.requestWebBluetoothPrinter(serviceUuid: 'ff00');
      await expectLater(second, throwsStateError);
      await thermal.stopScan();
      selection.complete(BleDevice(deviceId: ble.id, name: 'Late'));
      expect(await first, isNull);
      expect(ble.chooserCalls, 1);
    },
  );

  test(
    'queued bytes are immutable and old jobs never cross reconnect',
    () async {
      final printer = await select();
      expect(await thermal.connect(printer), isTrue);
      ble
        ..firstWriteStarted = Completer<void>()
        ..firstWriteGate = Completer<void>();
      final first = thermal.printData(printer, List.filled(45, 1));
      await ble.firstWriteStarted!.future;
      final bytes = [2, 3];
      final queued = thermal.printData(printer, bytes);
      bytes[0] = 9;
      ble.firstWriteGate!.complete();
      expect(await first, isTrue);
      expect(await queued, isTrue);
      expect(ble.writes.last, [2, 3]);

      ble
        ..firstWriteStarted = Completer<void>()
        ..firstWriteGate = Completer<void>();
      final stale = thermal.printData(printer, List.filled(45, 4));
      await ble.firstWriteStarted!.future;
      final staleQueued = thermal.printData(printer, [5]);
      await thermal.disconnect(printer);
      expect(await thermal.connect(printer), isTrue);
      ble.firstWriteGate!.complete();
      expect(await stale, isFalse);
      expect(await staleQueued, isFalse);
      expect(ble.writes.last, List.filled(20, 4));
      expect(await thermal.printData(printer, [6]), isTrue);
      expect(ble.writes.last, [6]);
    },
  );

  test('unselected identity and raw TCP fail without native access', () async {
    final unselected = Printer(
      address: 'not-selected',
      connectionType: ConnectionType.BLE,
    );
    expect(await thermal.connect(unselected), isFalse);
    expect(await thermal.printData(unselected, [1]), isFalse);
    final lan = Printer(
      address: '192.0.2.1',
      connectionType: ConnectionType.NETWORK,
    );
    expect(await thermal.connect(lan), isFalse);
    expect(await thermal.printData(lan, [1]), isFalse);
    final direct = FlutterThermalPrinterNetwork('192.0.2.1');
    expect(await direct.connect(), NetworkPrintResult.unsupported);
    expect(await direct.printTicket([1]), NetworkPrintResult.unsupported);
  });
}
