// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_thermal_printer/flutter_thermal_printer.dart';
import 'package:flutter_thermal_printer_example/main.dart';
import 'package:flutter_thermal_printer_example/lab_job.dart';

class FakeTransport implements LabTransport {
  FakeTransport({
    this.accepted = true,
    this.webBleStage = WebBluetoothConnectionStage.ready,
    this.remembered = false,
    this.rejectRemembered = false,
    ConnectionType type = ConnectionType.USB,
  }) : printer = Printer(
         address: 'synthetic',
         name: 'Demo printer',
         connectionType: type,
       );
  final bool accepted;
  bool remembered;
  final bool rejectRemembered;
  int remembers = 0;
  int forgets = 0;
  final WebBluetoothConnectionStage webBleStage;
  final Printer printer;
  int choices = 0;
  int connections = 0;
  int sends = 0;
  int widgetSends = 0;
  WebBleTransferOptions? lastOptions;
  int profileSelections = 0;
  WebBluetoothGattTarget? selectedProfile;
  int discoveries = 0;
  LabJob? sent;
  @override
  Stream<List<Printer>> get devices => const Stream<List<Printer>>.empty();
  @override
  bool get usbAvailable => true;
  @override
  Future<Printer?> chooseUsb() async {
    choices++;
    return printer;
  }

  @override
  Future<Printer?> chooseBluetooth() => chooseUsb();
  @override
  Future<Printer?> chooseManual(String service, String? characteristic) =>
      chooseUsb();
  @override
  Future<void> discover(List<ConnectionType> types) async {
    discoveries++;
  }

  @override
  Future<void> stop() async {}
  @override
  Future<bool> connect(Printer printer) async {
    connections++;
    return true;
  }

  @override
  Future<WebBluetoothConnectionDiagnostic> connectWebBluetooth(
    Printer printer,
  ) async {
    connections++;
    if (rejectRemembered) remembered = false;
    return WebBluetoothConnectionDiagnostic(
      rejectRemembered
          ? WebBluetoothConnectionStage.profileNotAvailable
          : webBleStage,
      rememberedProfileRejected: rejectRemembered,
      requestedServices: ['0000ff00-0000-1000-8000-00805f9b34fb'],
      matchedTargets: rejectRemembered
          ? const [
              WebBluetoothGattTarget(
                '000018f0-0000-1000-8000-00805f9b34fb',
                '00002af1-0000-1000-8000-00805f9b34fb',
              ),
            ]
          : webBleStage == WebBluetoothConnectionStage.ambiguousWritableTarget
          ? const [
              WebBluetoothGattTarget(
                '000018f0-0000-1000-8000-00805f9b34fb',
                '00002af1-0000-1000-8000-00805f9b34fb',
              ),
              WebBluetoothGattTarget(
                'e7810a71-73ae-499d-8c15-faa9aef0c3f2',
                'bef8d6c9-9c21-4c9e-b632-bd58c1009f9f',
              ),
            ]
          : const [],
    );
  }

  @override
  Future<WebBluetoothConnectionDiagnostic> selectWebBluetoothProfile(
    Printer printer,
    WebBluetoothGattTarget target,
  ) async {
    profileSelections++;
    selectedProfile = target;
    return WebBluetoothConnectionDiagnostic(WebBluetoothConnectionStage.ready);
  }

  @override
  bool hasRememberedBluetoothProfile(Printer printer) => remembered;
  @override
  ProfileSaveResult rememberBluetoothProfile(Printer printer) {
    remembers++;
    remembered = true;
    return ProfileSaveResult.saved;
  }

  @override
  bool forgetBluetoothProfile(Printer printer) {
    forgets++;
    remembered = false;
    return true;
  }

  @override
  Future<void> disconnect(Printer printer) async {}
  @override
  Future<bool> send(
    Printer printer,
    LabJob job, {
    WebBleTransferOptions? options,
  }) async {
    sends++;
    lastOptions = options;
    sent = job;
    return accepted;
  }

  @override
  Future<LabWidgetResult> sendWidget(
    BuildContext context,
    Printer printer,
    PaperSize paper,
    bool cut, {
    WebBleTransferOptions? options,
    int? maxWidthDots,
    required bool Function() canTransfer,
  }) async {
    widgetSends++;
    lastOptions = options;
    final attempted = canTransfer();
    return LabWidgetResult(
      accepted: accepted && attempted,
      byteCount: 1234,
      widthDots: 384,
      heightDots: 80,
      captureDuration: const Duration(milliseconds: 12),
      encodeDuration: const Duration(milliseconds: 34),
      transferDuration: const Duration(milliseconds: 56),
      transferAttempted: attempted,
    );
  }
}

Future<void> tap(WidgetTester tester, String text) async {
  final finder = find.text(text);
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('web chooser is explicit and sends one prepared job', (
    tester,
  ) async {
    // The bundled capability JSON is real asset I/O, not fake frame time.
    // Preload it outside the widget test's fake-async zone.
    await tester.runAsync(CapabilityProfile.load);
    final fake = FakeTransport();
    await tester.binding.setSurfaceSize(const Size(1100, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MyApp(transport: fake, web: true));
    await tester.pumpAndSettle();
    expect(fake.choices, 0);
    expect(fake.discoveries, 0);
    expect(fake.sends, 0);
    expect(find.text('Native TCP printer'), findsNothing);
    expect(find.text('Scan Bluetooth'), findsOneWidget);
    await tap(tester, 'Choose USB');
    expect(fake.choices, 1);
    expect(fake.connections, 0);
    await tap(tester, 'Connect');
    expect(fake.connections, 1);
    final confirmation = find.byType(CheckboxListTile);
    await tester.ensureVisible(confirmation);
    await tester.tap(confirmation);
    await tester.pumpAndSettle();
    await tap(tester, 'Send prepared bytes');
    expect(fake.sends, 1);
    final expected = await buildLabJob(LabProtocol.escPos, LabSample.receipt);
    expect(fake.sent!.bytes, expected.bytes);
    expect(
      find.textContaining('Transfer accepted; inspect the paper'),
      findsWidgets,
    );
    final button = tester.widget<FilledButton>(
      find.ancestor(
        of: find.text('Send prepared bytes'),
        matching: find.byWidgetPredicate((widget) => widget is FilledButton),
      ),
    );
    expect(button.onPressed, isNull);
    expect(fake.widgetSends, 0);
    expect(fake.lastOptions, isNull);
    expect(find.text('Browser BLE transfer tuning'), findsNothing);
    expect(find.text('Remember working profile'), findsNothing);
    expect(fake.remembers, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('uncertain transfer never retries, reconnect is required', (
    tester,
  ) async {
    // The bundled capability JSON is real asset I/O, not fake frame time.
    // Preload it outside the widget test's fake-async zone.
    await tester.runAsync(CapabilityProfile.load);
    final fake = FakeTransport(accepted: false);
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MyApp(transport: fake, web: true));
    await tester.pumpAndSettle();
    await tap(tester, 'Scan Bluetooth');
    await tap(tester, 'Connect');
    final confirmation = find.byType(CheckboxListTile);
    await tester.ensureVisible(confirmation);
    await tester.tap(confirmation);
    await tester.pumpAndSettle();
    await tap(tester, 'Send prepared bytes');
    expect(fake.sends, 1);
    expect(fake.connections, 1);
    expect(find.textContaining('No automatic retry'), findsWidgets);
    final button = tester.widget<FilledButton>(
      find.ancestor(
        of: find.text('Send prepared bytes'),
        matching: find.byWidgetPredicate((widget) => widget is FilledButton),
      ),
    );
    expect(button.onPressed, isNull);
    await tester.pump(const Duration(seconds: 3));
    expect(fake.sends, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'failed BLE target shows actionable diagnostics and cannot print',
    (tester) async {
      await tester.runAsync(CapabilityProfile.load);
      final fake = FakeTransport(
        type: ConnectionType.BLE,
        webBleStage: WebBluetoothConnectionStage.noWritableTarget,
      );
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(MyApp(transport: fake, web: true));
      await tester.pumpAndSettle();
      await tap(tester, 'Scan Bluetooth');
      await tap(tester, 'Connect');
      expect(
        find.textContaining('no supported writable printer target'),
        findsOneWidget,
      );
      expect(find.text('Last Bluetooth GATT diagnostics'), findsOneWidget);
      expect(find.text('None observed'), findsNWidgets(2));
      expect(fake.sends, 0);
      final button = tester.widget<FilledButton>(
        find.ancestor(
          of: find.text('Send prepared bytes'),
          matching: find.byWidgetPredicate((widget) => widget is FilledButton),
        ),
      );
      expect(button.onPressed, isNull);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'ambiguous BLE profile requires explicit choice and confirmation',
    (tester) async {
      await tester.runAsync(CapabilityProfile.load);
      final fake = FakeTransport(
        type: ConnectionType.BLE,
        webBleStage: WebBluetoothConnectionStage.ambiguousWritableTarget,
      );
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(MyApp(transport: fake, web: true));
      await tester.pumpAndSettle();
      await tap(tester, 'Scan Bluetooth');
      await tap(tester, 'Connect');
      expect(find.text('Choose Bluetooth print profile'), findsOneWidget);
      expect(fake.profileSelections, 0);
      await tap(tester, '000018f0 / 00002af1');
      expect(find.text('Use this Bluetooth print profile?'), findsOneWidget);
      await tap(tester, 'Cancel');
      expect(fake.profileSelections, 0);
      await tap(tester, '000018f0 / 00002af1');
      await tap(tester, 'Use profile');
      expect(fake.profileSelections, 1);
      expect(
        fake.selectedProfile!.serviceUuid,
        '000018f0-0000-1000-8000-00805f9b34fb',
      );
      expect(fake.choices, 1);
      expect(fake.sends, 0);
      expect(
        find.textContaining('Writable Bluetooth transport validated'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('remember requires physical confirmation and supports forget', (
    tester,
  ) async {
    await tester.runAsync(CapabilityProfile.load);
    final fake = FakeTransport(type: ConnectionType.BLE);
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MyApp(transport: fake, web: true));
    await tester.pumpAndSettle();
    await tap(tester, 'Scan Bluetooth');
    await tap(tester, 'Connect');
    expect(find.text('Remember working profile'), findsNothing);
    final confirmation = find.byType(CheckboxListTile);
    await tester.ensureVisible(confirmation);
    await tester.tap(confirmation);
    await tester.pumpAndSettle();
    await tap(tester, 'Send prepared bytes');
    expect(fake.sends, 1);
    await tap(tester, 'Remember working profile');
    expect(find.text('Did the printer print correctly?'), findsOneWidget);
    await tap(tester, 'Cancel');
    expect(fake.remembers, 0);
    await tap(tester, 'Remember working profile');
    await tap(tester, 'Yes, remember profile');
    expect(fake.remembers, 1);
    expect(fake.sends, 1);
    expect(find.text('Remembered Bluetooth profile'), findsOneWidget);
    await tap(tester, 'Forget profile');
    expect(fake.forgets, 1);
    expect(find.text('Remembered Bluetooth profile'), findsNothing);
    expect(fake.sends, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('failed BLE transfer never offers remember', (tester) async {
    await tester.runAsync(CapabilityProfile.load);
    final fake = FakeTransport(type: ConnectionType.BLE, accepted: false);
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MyApp(transport: fake, web: true));
    await tester.pumpAndSettle();
    await tap(tester, 'Scan Bluetooth');
    await tap(tester, 'Connect');
    final confirmation = find.byType(CheckboxListTile);
    await tester.ensureVisible(confirmation);
    await tester.tap(confirmation);
    await tester.pumpAndSettle();
    await tap(tester, 'Send prepared bytes');
    expect(fake.sends, 1);
    expect(find.text('Remember working profile'), findsNothing);
    expect(fake.remembers, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('rejected remembered target requires explicit alternative', (
    tester,
  ) async {
    await tester.runAsync(CapabilityProfile.load);
    final fake = FakeTransport(
      type: ConnectionType.BLE,
      remembered: true,
      rejectRemembered: true,
    );
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MyApp(transport: fake, web: true));
    await tester.pumpAndSettle();
    await tap(tester, 'Scan Bluetooth');
    expect(find.text('Remembered Bluetooth profile'), findsOneWidget);
    await tap(tester, 'Connect');
    expect(find.text('Remembered Bluetooth profile'), findsNothing);
    expect(find.text('Choose Bluetooth print profile'), findsOneWidget);
    expect(fake.profileSelections, 0);
    expect(fake.sends, 0);
    await tap(tester, '000018f0 / 00002af1');
    await tap(tester, 'Use profile');
    expect(fake.profileSelections, 1);
    expect(fake.sends, 0);
    expect(find.text('Remember working profile'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('BLE tuning is opt-in and changing it consumes approval', (
    tester,
  ) async {
    await tester.runAsync(CapabilityProfile.load);
    final fake = FakeTransport(type: ConnectionType.BLE);
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MyApp(transport: fake, web: true));
    await tester.pumpAndSettle();
    await tap(tester, 'Scan Bluetooth');
    await tap(tester, 'Connect');
    expect(find.text('Conservative (default)'), findsOneWidget);
    final confirmation = find.byType(CheckboxListTile);
    await tester.ensureVisible(confirmation);
    await tester.tap(confirmation);
    await tester.pumpAndSettle();
    final dropdown = find.byKey(const ValueKey(LabBleTuning.conservative));
    await tester.ensureVisible(dropdown);
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Trial: 64 bytes, 5 ms delay').last);
    await tester.pumpAndSettle();
    expect(fake.sends, 0);
    expect(fake.widgetSends, 0);
    expect(tester.widget<CheckboxListTile>(confirmation).value, isFalse);
    final send = tester.widget<FilledButton>(
      find.ancestor(
        of: find.text('Send prepared bytes'),
        matching: find.byWidgetPredicate((widget) => widget is FilledButton),
      ),
    );
    expect(send.onPressed, isNull);
    await tester.ensureVisible(confirmation);
    await tester.tap(confirmation);
    await tester.pumpAndSettle();
    await tap(tester, 'Send prepared bytes');
    expect(fake.sends, 1);
    expect(fake.lastOptions!.chunkSize, 64);
    expect(fake.lastOptions!.interChunkDelay, const Duration(milliseconds: 5));
    expect(find.textContaining('BLE setting: Trial: 64 bytes'), findsOneWidget);
    await tap(tester, 'Disconnect');
    expect(find.text('Conservative (default)'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'widget API shows measured capture, encode and transfer separately',
    (tester) async {
      await tester.runAsync(CapabilityProfile.load);
      final fake = FakeTransport(type: ConnectionType.BLE);
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(MyApp(transport: fake, web: true));
      await tester.pumpAndSettle();
      await tap(tester, 'Scan Bluetooth');
      await tap(tester, 'Connect');
      final confirmation = find.byType(CheckboxListTile);
      await tester.ensureVisible(confirmation);
      await tester.tap(confirmation);
      await tester.pumpAndSettle();
      await tap(tester, 'Separate widget API test');
      expect(fake.widgetSends, 0);
      await tap(tester, 'Send widget test');
      expect(fake.widgetSends, 1);
      expect(fake.sends, 0);
      expect(fake.lastOptions, isNull);
      expect(find.textContaining('1234 bytes · 384 × 80 dots'), findsOneWidget);
      expect(
        find.textContaining('Capture: 12 ms · Encode: 34 ms · Transfer: 56 ms'),
        findsOneWidget,
      );
      expect(
        find.textContaining('BLE setting: Conservative (default)'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Transfer accepted; inspect the paper'),
        findsWidgets,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('native shows TCP and scan choices without starting discovery', (
    tester,
  ) async {
    // The bundled capability JSON is real asset I/O, not fake frame time.
    // Preload it outside the widget test's fake-async zone.
    await tester.runAsync(CapabilityProfile.load);
    final fake = FakeTransport();
    await tester.pumpWidget(MyApp(transport: fake, web: false));
    await tester.pumpAndSettle();
    expect(find.text('Native TCP printer'), findsOneWidget);
    expect(find.text('Scan all'), findsOneWidget);
    expect(find.text('Choose USB'), findsNothing);
    expect(fake.discoveries, 0);
    expect(fake.sends, 0);
  });
}
