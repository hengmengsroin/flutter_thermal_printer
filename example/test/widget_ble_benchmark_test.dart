@TestOn('browser')
library;

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_thermal_printer/flutter_thermal_printer.dart';
import 'package:flutter_thermal_printer_example/main.dart';

import '../../test/mocks/fake_ble_platform.dart';

/// Instrumented synthetic GATT stack: every completed write waits a fixed
/// 2ms mock acknowledgment. Actual transport times below are browser/mock
/// timings, not hardware throughput or physical print completion.
class _BenchmarkBle extends FakeBlePlatform {
  static const id = 'synthetic-widget-benchmark';
  @override
  bool get hasAddressDeviceIds => false;

  @override
  Future<BleDevice> requestDevice({
    ScanFilter? scanFilter,
    PickerPlatformConfig? platformConfig,
  }) async => BleDevice(deviceId: id, name: 'Synthetic printer');

  @override
  Future<void> writeValue(
    String deviceId,
    String service,
    String characteristic,
    Uint8List value,
    BleOutputProperty bleOutputProperty,
  ) async {
    expect(deviceId, id);
    expect(bleOutputProperty, BleOutputProperty.withResponse);
    await super.writeValue(deviceId, service, characteristic, value, bleOutputProperty);
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
}

void main() {
  testWidgets('real sample WidgetReceipt raster and explicit browser BLE pacing benchmark', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 600);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    late BuildContext capturedContext;
    await tester.pumpWidget(MaterialApp(
      home: Builder(builder: (context) {
        capturedContext = context;
        return const Scaffold(body: WidgetReceipt());
      }),
    ));
    await tester.pumpAndSettle();

    final result = await tester.runAsync(() async {
      final thermal = FlutterThermalPrinter.instance;
      final ble = _BenchmarkBle();
      UniversalBle.setInstance(ble);
      UniversalBle.queueType = QueueType.none;
      final printer = (await thermal.requestWebBluetoothPrinterAuto())!;
      try {
        final prepared = await thermal.prepareWidgetPrint(
          capturedContext,
          printer: printer,
          widget: const WidgetReceipt(),
          paperSize: PaperSize.mm58,
          cutAfterPrinted: false,
        );
        final unchanged = await thermal.screenShotWidget(
          capturedContext,
          widget: const WidgetReceipt(),
          paperSize: PaperSize.mm58,
          delay: const Duration(milliseconds: 10),
        );
        expect(prepared.bytes, unchanged, reason: 'legacy screenshot raster must be byte-identical');
        expect(prepared.bytes, isNotEmpty);
        expect(prepared.widthDots % 8, 0);
        expect(() => prepared.bytes.add(0), throwsUnsupportedError);
        // No print calls during capture or reference encoding.
        expect(ble.writes, isEmpty);
        expect(await thermal.connect(printer), isTrue);
        debugPrint('WIDGET_RASTER bytes=${prepared.bytes.length} dots=${prepared.widthDots}x${prepared.heightDots} capture_ms=${prepared.captureDuration.inMilliseconds} encode_ms=${prepared.encodeDuration.inMilliseconds} dpr=1 mock_ack_ms=2');
        for (final option in <WebBleTransferOptions?>[
          null,
          const WebBleTransferOptions(chunkSize: 20, interChunkDelay: Duration.zero),
          const WebBleTransferOptions(chunkSize: 64, interChunkDelay: Duration(milliseconds: 5)),
          const WebBleTransferOptions(chunkSize: 128, interChunkDelay: Duration(milliseconds: 5)),
        ]) {
          ble.writes.clear();
          final timer = Stopwatch()..start();
          expect(await thermal.printData(
            printer,
            prepared.bytes,
            longData: true,
            webBleTransferOptions: option,
          ), isTrue);
          timer.stop();
          final chunk = option?.chunkSize ?? 20;
          final delay = option?.interChunkDelay.inMilliseconds ?? 10;
          final expectedWrites = (prepared.bytes.length + chunk - 1) ~/ chunk;
          expect(ble.writes, hasLength(expectedWrites));
          expect(ble.writes.expand((part) => part), prepared.bytes);
          expect(ble.writes.every((part) => part.length <= chunk), isTrue);
          debugPrint('WIDGET_BLE_MOCK bytes=${prepared.bytes.length} chunk=$chunk delay_ms=$delay writes=${ble.writes.length} pacing_floor_ms=${ble.writes.length * delay} elapsed_ms=${timer.elapsedMilliseconds}');
        }
        return true;
      } finally {
        await thermal.disconnect(printer);
        await thermal.stopScan();
      }
    });
    expect(result, isTrue);
    expect(tester.takeException(), isNull);
  });
}
