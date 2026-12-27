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
    ConnectionType type = ConnectionType.USB,
  }) : printer = Printer(
         address: 'synthetic',
         name: 'Demo printer',
         connectionType: type,
       );
  final bool accepted;
  final WebBluetoothConnectionStage webBleStage;
  final Printer printer;
  int choices = 0;
  int connections = 0;
  int sends = 0;
  int widgetSends = 0;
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
    return WebBluetoothConnectionDiagnostic(
      webBleStage,
      requestedServices: ['0000ff00-0000-1000-8000-00805f9b34fb'],
      matchedTargets:
          webBleStage == WebBluetoothConnectionStage.ambiguousWritableTarget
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
  Future<void> disconnect(Printer printer) async {}
  @override
  Future<bool> send(Printer printer, LabJob job) async {
    sends++;
    sent = job;
    return accepted;
  }

  @override
  Future<bool> sendWidget(
    BuildContext context,
    Printer printer,
    PaperSize paper,
    bool cut,
  ) async {
    widgetSends++;
    return accepted;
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
