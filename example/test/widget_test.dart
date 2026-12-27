// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_thermal_printer/flutter_thermal_printer.dart';
import 'package:flutter_thermal_printer_example/main.dart';
import 'package:flutter_thermal_printer_example/lab_job.dart';

class FakeTransport implements LabTransport {
  FakeTransport({this.accepted = true});
  final bool accepted;
  final printer = Printer(
    address: 'synthetic',
    name: 'Demo printer',
    connectionType: ConnectionType.USB,
  );
  int choices = 0;
  int connections = 0;
  int sends = 0;
  int widgetSends = 0;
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
