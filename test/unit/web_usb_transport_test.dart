import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_thermal_printer/utils/printer.dart';
import 'package:flutter_thermal_printer/web/web_usb_backend.dart';
import 'package:flutter_thermal_printer/web/web_usb_printer.dart';
import 'package:flutter_thermal_printer/web/web_usb_transport.dart';

const _printerAlternate = WebUsbAlternate(
  configurationValue: 2,
  interfaceNumber: 5,
  alternateSetting: 1,
  interfaceClass: 7,
  interfaceSubclass: 1,
  interfaceProtocol: 2,
  endpoints: [
    WebUsbEndpoint(3, 'in', 'bulk'),
    WebUsbEndpoint(4, 'out', 'bulk'),
  ],
);

class _Device implements WebUsbDevice {
  _Device(
    this.identity, {
    this.serialNumber,
    this.alternates = const [_printerAlternate],
  });

  @override
  final String identity;
  @override
  final String? serialNumber;
  @override
  final List<WebUsbAlternate> alternates;
  @override
  final int vendorId = 123;
  @override
  final int productId = 456;
  @override
  final String productName = 'Printer';
  @override
  bool opened = false;
  @override
  int? configurationValue;
  int? alternateSetting;
  bool failClaim = false;
  final events = <String>[];
  final writes = <List<int>>[];
  final replies = <Future<WebUsbTransferResult>>[];

  @override
  int? activeAlternate(int interfaceNumber) => alternateSetting;
  @override
  Future<void> open() async {
    events.add('open');
    opened = true;
  }

  @override
  Future<void> selectConfiguration(int value) async {
    events.add('config:$value');
    configurationValue = value;
  }

  @override
  Future<void> claimInterface(int number) async {
    events.add('claim:$number');
    if (failClaim) {
      throw StateError('OS interface busy');
    }
    alternateSetting = 0;
  }

  @override
  Future<void> selectAlternateInterface(int number, int alternate) async {
    events.add('alternate:$number:$alternate');
    alternateSetting = alternate;
  }

  @override
  Future<WebUsbTransferResult> transferOut(int endpoint, Uint8List bytes) {
    events.add('out:$endpoint');
    writes.add(List.of(bytes));
    if (replies.isNotEmpty) {
      return replies.removeAt(0);
    }
    return Future.value(WebUsbTransferResult('ok', bytes.length));
  }

  @override
  Future<void> releaseInterface(int number) async {
    events.add('release:$number');
  }

  @override
  Future<void> close() async {
    events.add('close');
    opened = false;
  }
}

class _Backend implements WebUsbBackend {
  @override
  bool isSupported = true;
  final disconnected = StreamController<String>.broadcast(sync: true);
  Future<void> dispose() => disconnected.close();
  @override
  Stream<String> get disconnectedDevices => disconnected.stream;

  List<WebUsbDevice> devices = [];
  WebUsbDevice? selected;
  int chooserCalls = 0;

  @override
  Future<List<WebUsbDevice>> getDevices() async => List.of(devices);
  @override
  Future<WebUsbDevice?> requestPrinter() {
    chooserCalls++;
    return Future.value(selected);
  }
}

void main() {
  late _Backend backend;
  late WebUsbTransport transport;
  late _Device device;

  setUp(() {
    device = _Device('object-1', serialNumber: 'serial-1');
    backend = _Backend()
      ..devices = [device]
      ..selected = device;
    transport = WebUsbTransport(backend, chunkSize: 2);
  });

  tearDown(() async {
    await transport.dispose();
    await backend.dispose();
  });

  Future<Printer> paired() async => (await transport.getPrinters()).single;

  test(
    'discovery/connect never open chooser; explicit request is immediate',
    () async {
      final discovered = await paired();
      expect(discovered.connectionType, ConnectionType.USB);
      expect(discovered.address, contains('webusb:123:456:serial:serial-1'));
      expect(await transport.connect(discovered), isTrue);
      expect(backend.chooserCalls, 0);

      final selection = transport.requestPrinter();
      expect(backend.chooserCalls, 1);
      expect((await selection)?.address, discovered.address);
      backend.selected = null;
      expect(await transport.requestPrinter(), isNull);
    },
  );

  test(
    'selects exact configuration, printer interface, alternate and bulk OUT',
    () async {
      final printer = await paired();
      expect(await transport.connect(printer), isTrue);
      expect(await transport.isConnected(printer), isTrue);
      expect(await transport.printData(printer, [1, 2, 3]), isTrue);
      expect(device.writes, [
        [1, 2],
        [3],
      ]);
      await transport.disconnect(printer);
      expect(await transport.isConnected(printer), isFalse);
      expect(device.events, [
        'open',
        'config:2',
        'claim:5',
        'alternate:5:1',
        'out:4',
        'out:4',
        'release:5',
        'close',
      ]);
      expect(device.opened, isFalse);
    },
  );

  test('non-printer and ambiguous interfaces are never claimed', () async {
    const unrelated = WebUsbAlternate(
      configurationValue: 1,
      interfaceNumber: 0,
      alternateSetting: 0,
      interfaceClass: 255,
      interfaceSubclass: 1,
      interfaceProtocol: 2,
      endpoints: [WebUsbEndpoint(1, 'out', 'bulk')],
    );
    final unknown = _Device('vendor', alternates: const [unrelated]);
    final ambiguous = _Device(
      'ambiguous',
      alternates: const [
        _printerAlternate,
        WebUsbAlternate(
          configurationValue: 2,
          interfaceNumber: 6,
          alternateSetting: 0,
          interfaceClass: 7,
          interfaceSubclass: 1,
          interfaceProtocol: 2,
          endpoints: [WebUsbEndpoint(2, 'out', 'bulk')],
        ),
      ],
    );
    final ipp = _Device(
      'ipp',
      alternates: const [
        WebUsbAlternate(
          configurationValue: 1,
          interfaceNumber: 1,
          alternateSetting: 0,
          interfaceClass: 7,
          interfaceSubclass: 1,
          interfaceProtocol: 4,
          endpoints: [WebUsbEndpoint(2, 'out', 'bulk')],
        ),
      ],
    );
    backend
      ..devices = [unknown, ambiguous, ipp]
      ..selected = unknown;
    expect(await transport.getPrinters(), isEmpty);
    await expectLater(transport.requestPrinter(), throwsUnsupportedError);
    expect(unknown.events, isEmpty);
    expect(ambiguous.events, isEmpty);
    expect(ipp.events, isEmpty);
  });

  test('printer with multiple bulk OUT endpoints is rejected', () async {
    final bad = _Device(
      'multiple-outputs',
      alternates: const [
        WebUsbAlternate(
          configurationValue: 1,
          interfaceNumber: 1,
          alternateSetting: 0,
          interfaceClass: 7,
          interfaceSubclass: 1,
          interfaceProtocol: 2,
          endpoints: [
            WebUsbEndpoint(2, 'out', 'bulk'),
            WebUsbEndpoint(4, 'out', 'bulk'),
          ],
        ),
      ],
    );
    backend.devices = [bad];
    expect(await transport.getPrinters(), isEmpty);
    expect(bad.events, isEmpty);
  });

  test(
    'session-only identity never aliases another serial-less printer',
    () async {
      final first = _Device('first');
      final second = _Device('second');
      backend.devices = [first, second];
      final printers = await transport.getPrinters();
      expect(printers[0].address, isNot(printers[1].address));
      expect(printers[0].address, contains(':session:'));
      backend.devices = [second, first];
      final refreshed = await transport.getPrinters();
      expect(refreshed[1].address, printers[0].address);
      expect(refreshed[0].address, printers[1].address);

      backend.devices = [second];
      expect(await transport.connect(printers[0]), isFalse);
      expect(second.events, isEmpty);
    },
  );

  test(
    'duplicate serials permanently invalidate ambiguous persistent address',
    () async {
      final original = await paired();
      final duplicate = _Device('duplicate', serialNumber: 'serial-1');
      backend.devices = [device, duplicate];
      final printers = await transport.getPrinters();
      expect(printers.map((p) => p.address).toSet().length, 2);
      expect(printers.every((p) => p.address!.contains(':session:')), isTrue);
      expect(await transport.connect(original), isFalse);
      backend.devices = [duplicate];
      expect((await paired()).address, contains(':session:'));
      expect(await transport.connect(original), isFalse);
      expect(duplicate.events, isEmpty);
    },
  );

  test(
    'stable serial reconnect uses only matching authorized device',
    () async {
      final printer = await paired();
      final replacement = _Device('new-object', serialNumber: 'serial-1');
      backend.devices = [replacement];
      expect((await paired()).address, printer.address);
      expect(await transport.connect(printer), isTrue);
      expect(replacement.events.first, 'open');
      expect(device.events, isEmpty);
    },
  );

  test('claim failure closes only the device opened by this adapter', () async {
    final printer = await paired();
    device.failClaim = true;
    expect(await transport.connect(printer), isFalse);
    expect(device.events, ['open', 'config:2', 'claim:5', 'close']);
    expect(await transport.isConnected(printer), isFalse);

    device.events.clear();
    device.opened = true; // another component owns it
    expect(await transport.connect(printer), isFalse);
    expect(device.events, isEmpty);
  });

  test(
    'partial transfer fails and never sends later chunks or retries',
    () async {
      final printer = await paired();
      expect(await transport.connect(printer), isTrue);
      device.replies.add(Future.value(const WebUsbTransferResult('ok', 1)));
      final first = transport.printData(printer, [1, 2, 3, 4]);
      final queued = transport.printData(printer, [5, 6]);
      expect(await first, isFalse);
      expect(await queued, isFalse);
      expect(device.writes, [
        [1, 2],
      ]);
      expect(await transport.isConnected(printer), isFalse);
      expect(device.events.last, 'close');
    },
  );

  test(
    'bad transfer status rejects even if bytesWritten matches length',
    () async {
      final printer = await paired();
      expect(await transport.connect(printer), isTrue);
      device.replies.add(Future.value(const WebUsbTransferResult('stall', 2)));
      expect(await transport.printData(printer, [1, 2, 3, 4]), isFalse);
      expect(device.writes, [
        [1, 2],
      ]);
    },
  );

  test('jobs are serialized and queued data is snapshotted', () async {
    final printer = await paired();
    expect(await transport.connect(printer), isTrue);
    final hold = Completer<WebUsbTransferResult>();
    device.replies.add(hold.future);
    final first = transport.printData(printer, [1, 2, 3, 4]);
    final mutable = [5, 6, 7, 8];
    final second = transport.printData(printer, mutable);
    mutable[0] = 99;
    await Future<void>.delayed(Duration.zero);
    expect(device.writes, [
      [1, 2],
    ]);
    hold.complete(const WebUsbTransferResult('ok', 2));
    expect(await first, isTrue);
    expect(await second, isTrue);
    expect(device.writes, [
      [1, 2],
      [3, 4],
      [5, 6],
      [7, 8],
    ]);
  });

  test(
    'unplug while awaiting transfer invalidates session and later chunks',
    () async {
      final printer = await paired();
      expect(await transport.connect(printer), isTrue);
      final hold = Completer<WebUsbTransferResult>();
      device.replies.add(hold.future);
      final pending = transport.printData(printer, [1, 2, 3, 4]);
      await Future<void>.delayed(Duration.zero);
      device.opened = false;
      backend.devices.clear();
      backend.disconnected.add(device.identity);
      hold.complete(const WebUsbTransferResult('ok', 2));
      expect(await pending, isFalse);
      expect(device.writes, [
        [1, 2],
      ]);
      expect(await transport.isConnected(printer), isFalse);
      expect(await transport.getPrinters(), isEmpty);
    },
  );

  test('bad bytes and non-web USB addresses never transmit', () async {
    final printer = await paired();
    expect(await transport.connect(printer), isTrue);
    expect(await transport.printData(printer, []), isFalse);
    expect(await transport.printData(printer, [256]), isFalse);
    expect(await transport.printData(printer, [-1]), isFalse);
    final wrong = printer.copyWith(address: '123');
    expect(await transport.connect(wrong), isFalse);
    expect(await transport.printData(wrong, [1]), isFalse);
    expect(device.writes, isEmpty);
  });

  test('late browser acknowledgement after timeout does not resend', () async {
    await transport.dispose();
    transport = WebUsbTransport(
      backend,
      operationTimeout: const Duration(milliseconds: 20),
      chunkSize: 2,
    );
    final printer = await paired();
    expect(await transport.connect(printer), isTrue);
    final late = Completer<WebUsbTransferResult>();
    device.replies.add(late.future);
    expect(await transport.printData(printer, [1, 2, 3]), isFalse);
    expect(await transport.connect(printer), isFalse);
    late.complete(const WebUsbTransferResult('ok', 2));
    await Future<void>.delayed(Duration.zero);
    expect(await transport.connect(printer), isTrue);
    expect(device.writes, [
      [1, 2],
    ]);
  });

  test(
    'native stub is safe and never attempts permissions or transmission',
    () async {
      final stub = WebUsbPrinterTransport.instance;
      expect(stub.isSupported, isFalse);
      expect(await stub.getPrinters(), isEmpty);
      await expectLater(stub.requestPrinter(), throwsUnsupportedError);
      final printer = Printer(
        address: 'webusb:fake',
        connectionType: ConnectionType.USB,
      );
      expect(await stub.connect(printer), isFalse);
      expect(await stub.isConnected(printer), isFalse);
      expect(await stub.printData(printer, [1]), isFalse);
      await stub.disconnect(printer);
    },
  );
}
