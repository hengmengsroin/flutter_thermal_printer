import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter_thermal_printer/flutter_thermal_printer.dart';

import 'lab_job.dart';
import 'profile_store.dart';

enum ProfileSaveResult { saved, sessionOnly, rejected }

/// Experimental, per-test transfer settings, never persisted.
enum LabBleTuning {
  conservative('Conservative (default)', null, null),
  noDelay20('Trial: 20 bytes, no delay', 20, 0),
  chunk64('Trial: 64 bytes, 5 ms delay', 64, 5),
  chunk128('Trial: 128 bytes, 5 ms delay', 128, 5),
  chunk128NoDelay('Trial: 128 bytes, no delay', 128, 0),
  chunk256('Trial: 256 bytes, 5 ms delay', 256, 5);

  const LabBleTuning(this.label, this.chunkSize, this.delayMs);
  final String label;
  final int? chunkSize;
  final int? delayMs;

  WebBleTransferOptions? get options {
    final size = chunkSize;
    final delay = delayMs;
    if (size == null || delay == null) return null;
    return WebBleTransferOptions(
      chunkSize: size,
      interChunkDelay: Duration(milliseconds: delay),
    );
  }
}

class LabWidgetResult {
  const LabWidgetResult({
    required this.accepted,
    required this.byteCount,
    required this.widthDots,
    required this.heightDots,
    required this.captureDuration,
    required this.encodeDuration,
    required this.transferDuration,
    this.transferAttempted = true,
  });
  final bool accepted;
  final int byteCount;
  final int widthDots;
  final int heightDots;
  final Duration captureDuration;
  final Duration encodeDuration;
  final Duration transferDuration;
  final bool transferAttempted;
}

void main() => runApp(const MyApp());

/// Small boundary so the example can be exercised without hardware.
abstract class LabTransport {
  Stream<List<Printer>> get devices;
  bool get usbAvailable;
  Future<Printer?> chooseUsb();
  Future<Printer?> chooseBluetooth();
  Future<Printer?> chooseManual(String service, String? characteristic);
  Future<void> discover(List<ConnectionType> types);
  Future<void> stop();
  Future<bool> connect(Printer printer);
  Future<WebBluetoothConnectionDiagnostic> connectWebBluetooth(Printer printer);
  Future<WebBluetoothConnectionDiagnostic> selectWebBluetoothProfile(
    Printer printer,
    WebBluetoothGattTarget target,
  );
  bool hasRememberedBluetoothProfile(Printer printer);
  ProfileSaveResult rememberBluetoothProfile(Printer printer);
  bool forgetBluetoothProfile(Printer printer);
  Future<void> disconnect(Printer printer);
  Future<bool> send(
    Printer printer,
    LabJob job, {
    WebBleTransferOptions? options,
  });
  Future<LabWidgetResult> sendWidget(
    BuildContext context,
    Printer printer,
    PaperSize paper,
    bool cut, {
    WebBleTransferOptions? options,
    int? maxWidthDots,
    required bool Function() canTransfer,
  });
}

class PluginLabTransport implements LabTransport {
  final _thermal = FlutterThermalPrinter.instance;
  final _profiles = ProfileStore();
  @override
  Stream<List<Printer>> get devices => _thermal.devicesStream;
  @override
  bool get usbAvailable => _thermal.isWebUsbSupported;
  @override
  Future<Printer?> chooseUsb() => _thermal.requestWebUsbPrinter();
  @override
  Future<Printer?> chooseBluetooth() => _thermal.requestWebBluetoothPrinterAuto(
    rememberedProfiles: _profiles.profiles,
  );
  @override
  Future<Printer?> chooseManual(String service, String? characteristic) =>
      _thermal.requestWebBluetoothPrinter(
        serviceUuid: service,
        writeCharacteristicUuid: characteristic,
      );
  @override
  Future<void> discover(List<ConnectionType> types) =>
      _thermal.getPrinters(connectionTypes: types);
  @override
  Future<void> stop() => _thermal.stopScan();
  @override
  Future<bool> connect(Printer printer) => _thermal.connect(printer);
  @override
  Future<WebBluetoothConnectionDiagnostic> connectWebBluetooth(
    Printer printer,
  ) async {
    final result = await _thermal.connectWebBluetoothPrinter(printer);
    if (result.rememberedProfileRejected) {
      _profiles.forget(printer.address);
    }
    return result;
  }

  @override
  Future<WebBluetoothConnectionDiagnostic> selectWebBluetoothProfile(
    Printer printer,
    WebBluetoothGattTarget target,
  ) => _thermal.selectWebBluetoothPrinterProfile(printer, target);
  @override
  bool hasRememberedBluetoothProfile(Printer printer) =>
      _profiles.contains(printer.address);

  @override
  ProfileSaveResult rememberBluetoothProfile(Printer printer) {
    final profile = _thermal.rememberWebBluetoothPrinterProfile(
      printer,
      physicalPrintConfirmed: true,
    );
    if (profile == null) return ProfileSaveResult.rejected;
    return _profiles.remember(profile)
        ? ProfileSaveResult.saved
        : ProfileSaveResult.sessionOnly;
  }

  @override
  bool forgetBluetoothProfile(Printer printer) {
    _thermal.forgetWebBluetoothPrinterProfile(printer);
    return _profiles.forget(printer.address);
  }

  @override
  Future<void> disconnect(Printer printer) => _thermal.disconnect(printer);
  @override
  Future<bool> send(
    Printer printer,
    LabJob job, {
    WebBleTransferOptions? options,
  }) => _thermal.printData(
    printer,
    job.bytes,
    longData: job.longData,
    webBleTransferOptions: options,
  );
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
    final prepared = await _thermal.prepareWidgetPrint(
      context,
      printer: printer,
      widget: const WidgetReceipt(),
      paperSize: paper,
      cutAfterPrinted: cut,
      maxWidthDots: maxWidthDots,
    );
    // The very bytes counted below are the only bytes sent. No recapture,
    // fallback, or resend. Do not transmit after the screen is disposed.
    final watch = Stopwatch()..start();
    var accepted = false;
    final transferAttempted = context.mounted && canTransfer();
    if (transferAttempted) {
      try {
        accepted = await _thermal.printData(
          printer,
          prepared.bytes,
          longData: true,
          webBleTransferOptions: options,
        );
      } catch (_) {
        // Preserve timing and byte count even on an uncertain transfer.
      }
    }
    watch.stop();
    return LabWidgetResult(
      accepted: accepted,
      byteCount: prepared.bytes.length,
      widthDots: prepared.widthDots,
      heightDots: prepared.heightDots,
      captureDuration: prepared.captureDuration,
      encodeDuration: prepared.encodeDuration,
      transferDuration: transferAttempted ? watch.elapsed : Duration.zero,
      transferAttempted: transferAttempted,
    );
  }
}

class MyApp extends StatelessWidget {
  const MyApp({super.key, this.transport, this.web = kIsWeb});
  final LabTransport? transport;
  final bool web;
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Thermal Print Lab',
    theme: ThemeData(
      colorSchemeSeed: const Color(0xFF17684B),
      useMaterial3: true,
      brightness: Brightness.light,
    ),
    darkTheme: ThemeData(
      colorSchemeSeed: const Color(0xFF17684B),
      useMaterial3: true,
      brightness: Brightness.dark,
    ),
    home: PrintLab(transport: transport ?? PluginLabTransport(), web: web),
  );
}

class PrintLab extends StatefulWidget {
  const PrintLab({super.key, required this.transport, required this.web});
  final LabTransport transport;
  final bool web;
  @override
  State<PrintLab> createState() => _PrintLabState();
}

class _PrintLabState extends State<PrintLab> {
  LabTransport get transport => widget.transport;
  final _service = TextEditingController();
  final _characteristic = TextEditingController();
  final _host = TextEditingController();
  final _port = TextEditingController(text: '9100');
  StreamSubscription<List<Printer>>? _subscription;
  List<Printer> _devices = [];
  Printer? _network;
  Printer? _selected;
  LabProtocol _protocol = LabProtocol.escPos;
  LabSample _sample = LabSample.receipt;
  PaperSize _paper = PaperSize.mm58;
  LabJob? _job;
  LabBleTuning _bleTuning = LabBleTuning.conservative;
  bool _cut = false;
  int _widgetWidth = 0;
  bool _ready = false;
  bool _approved = false;
  bool _busy = false;
  bool _profileDialogOpen = false;
  bool _rememberEligible = false;
  bool _preparing = false;
  int _prepareVersion = 0;
  String _status = 'Select a printer. No job is sent automatically.';
  String? _lastResult;
  WebBluetoothConnectionDiagnostic? _bluetoothDiagnostic;

  bool get _selectedIsWebBle =>
      widget.web && _selected?.connectionType == ConnectionType.BLE;

  String _key(Printer p) =>
      '${p.connectionTypeString}:${p.queueName ?? p.address ?? ''}:${p.vendorId ?? ''}:${p.productId ?? ''}';

  @override
  void initState() {
    super.initState();
    _subscription = transport.devices.listen(
      _onDevices,
      onError: (Object _) {
        if (mounted) setState(() => _status = 'Discovery interrupted.');
      },
    );
    unawaited(_prepare());
  }

  void _onDevices(List<Printer> devices) {
    if (!mounted) return;
    setState(() {
      _devices = List<Printer>.of(devices);
      final selection = _selected;
      if (selection != null && !identical(selection, _network)) {
        final matches = devices.where((p) => _key(p) == _key(selection));
        if (matches.isNotEmpty) {
          _selected = matches.first;
          if (matches.first.isConnected == false && _ready) {
            _ready = false;
            _approved = false;
            _rememberEligible = false;
            _bleTuning = LabBleTuning.conservative;
            _status = 'Printer disconnected. Connect again before sending.';
          }
        }
      }
    });
  }

  @override
  void dispose() {
    unawaited(_subscription?.cancel() ?? Future<void>.value());
    unawaited(transport.stop().catchError((Object _) {}));
    _service.dispose();
    _characteristic.dispose();
    _host.dispose();
    _port.dispose();
    super.dispose();
  }

  Future<void> _prepare() async {
    final generation = ++_prepareVersion;
    final protocol = _protocol;
    final sample = _sample;
    final paper = _paper;
    final cut = _cut;
    setState(() {
      _preparing = true;
      _approved = false;
      _job = null;
    });
    try {
      final job = await buildLabJob(
        protocol,
        sample,
        paperSize: paper,
        cut: cut,
      );
      if (!mounted || generation != _prepareVersion) return;
      setState(() => _job = job);
    } catch (_) {
      if (mounted && generation == _prepareVersion) {
        setState(() => _status = 'Could not prepare the requested test bytes.');
      }
    } finally {
      if (mounted && generation == _prepareVersion) {
        setState(() => _preparing = false);
      }
    }
  }

  // Invokes the operation synchronously up to its first await. This is
  // important: the browser chooser must remain in the button's user gesture.
  Future<void> _perform(Future<void> Function() operation) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await operation();
    } catch (_) {
      if (mounted) {
        setState(
          () => _status =
              'Operation failed or was canceled. Check permissions and connection, then try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _select(Printer printer) {
    _selected = printer;
    _ready = false;
    _approved = false;
    _bluetoothDiagnostic = null;
    _rememberEligible = false;
    _bleTuning = LabBleTuning.conservative;
    _lastResult = null;
    _status = 'Selected ${printer.name ?? 'printer'}. Connect explicitly.';
  }

  Future<void> _choose(Future<Printer?> Function() chooser) =>
      _perform(() async {
        final printer = await chooser();
        if (!mounted) return;
        setState(() {
          if (printer == null) {
            _status = 'No device selected.';
          } else {
            if (!_devices.any((p) => _key(p) == _key(printer))) {
              _devices = [..._devices, printer];
            }
            _select(printer);
          }
        });
      });

  Future<void> _discover(List<ConnectionType> types) => _perform(() async {
    await transport.discover(types);
    if (mounted) setState(() => _status = 'Discovery requested.');
  });

  void _addNetwork() {
    final host = _host.text.trim();
    final port = int.tryParse(_port.text.trim());
    final uri = Uri.tryParse('tcp://$host');
    if (host.isEmpty ||
        host.contains(RegExp(r'\s')) ||
        uri == null ||
        uri.host.isEmpty ||
        uri.hasPort ||
        uri.userInfo.isNotEmpty ||
        uri.path.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        port == null ||
        port < 1 ||
        port > 65535) {
      setState(
        () => _status = 'Enter a host or IPv4 address and port 1–65535.',
      );
      return;
    }
    final printer = Printer(
      name: 'TCP printer',
      address: '$host:$port',
      connectionType: ConnectionType.NETWORK,
    );
    setState(() {
      _network = printer;
      _select(printer);
    });
  }

  Future<void> _connect() => _perform(() async {
    final selected = _selected;
    if (selected == null) return;
    setState(() => _rememberEligible = false);
    final watch = Stopwatch()..start();
    final webBle = widget.web && selected.connectionType == ConnectionType.BLE;
    final diagnostic = webBle
        ? await transport.connectWebBluetooth(selected)
        : null;
    final ready = diagnostic?.ready ?? await transport.connect(selected);
    if (!mounted) return;
    setState(() {
      _ready = ready;
      _approved = false;
      _bluetoothDiagnostic = diagnostic;
      _status = diagnostic?.rememberedProfileRejected == true
          ? '${diagnostic!.message}\nSaved profile rejected; it was removed from this session. Choose a verified profile again.'
          : diagnostic?.rememberedProfileReused == true
          ? '${diagnostic!.message}\nRemembered profile revalidated.'
          : diagnostic?.message ??
                (ready
                    ? 'Connection ready (${watch.elapsedMilliseconds} ms).'
                    : 'Connection failed. Check the printer and try again.');
    });
  });

  Future<void> _chooseBluetoothProfile(WebBluetoothGattTarget target) async {
    final selected = _selected;
    if (_busy || _profileDialogOpen || selected == null || !widget.web) {
      return;
    }
    _profileDialogOpen = true;
    bool? confirmed;
    try {
      // Confirmation is not a connection operation. Avoid a loading indicator
      // or any GATT action until the operator deliberately approves the pair.
      confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Use this Bluetooth print profile?'),
          content: Text(
            'Service: ${target.serviceUuid}\nWrite: ${target.characteristicUuid}\nThis validates the connection only. No print bytes are sent.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Use profile'),
            ),
          ],
        ),
      );
    } finally {
      _profileDialogOpen = false;
    }
    if (!mounted ||
        confirmed != true ||
        _selected == null ||
        _key(_selected!) != _key(selected)) {
      return;
    }
    await _perform(() async {
      final diagnostic = await transport.selectWebBluetoothProfile(
        selected,
        target,
      );
      if (!mounted) return;
      setState(() {
        _ready = diagnostic.ready;
        _approved = false;
        _rememberEligible = false;
        _status = diagnostic.message;
        _bluetoothDiagnostic = diagnostic;
      });
    });
  }

  Future<void> _disconnect() => _perform(() async {
    final selected = _selected;
    if (selected == null) return;
    // Even if the native queue cannot close, require a new explicit connect.
    setState(() {
      _ready = false;
      _approved = false;
      _rememberEligible = false;
      _bleTuning = LabBleTuning.conservative;
    });
    await transport.disconnect(selected);
    if (mounted) {
      setState(
        () => _status = 'Session closed in this lab. Reconnect before sending.',
      );
    }
  });

  Future<void> _send({bool widgetApi = false}) async {
    final printer = _selected;
    final job = _job;
    if (_busy ||
        !_ready ||
        !_approved ||
        printer == null ||
        job == null ||
        (widgetApi && job.protocol != LabProtocol.escPos)) {
      return;
    }
    final tuning = _selectedIsWebBle ? _bleTuning : LabBleTuning.conservative;
    final options = tuning.options;
    final maxWidthDots = _widgetWidth == 0 ? null : _widgetWidth;
    final paper = _paper;
    final cut = _cut;
    await _perform(() async {
      // Admission is consumed *before* invoking a print API. No repeats,
      // background retries, implicit connect, or overlapping lab operations.
      setState(() {
        _approved = false;
        _rememberEligible = false;
        _lastResult = null;
      });
      final watch = Stopwatch()..start();
      bool accepted = false;
      LabWidgetResult? widgetResult;
      try {
        if (widgetApi) {
          widgetResult = await transport.sendWidget(
            context,
            printer,
            paper,
            cut,
            options: options,
            maxWidthDots: maxWidthDots,
            canTransfer: () =>
                mounted &&
                _ready &&
                _selected != null &&
                _key(_selected!) == _key(printer),
          );
          accepted = widgetResult.accepted;
        } else {
          accepted = await transport.send(printer, job, options: options);
        }
      } catch (_) {
        // Once admitted, an exception is also an uncertain delivery.
      }
      if (!mounted) return;
      final outcome = accepted
          ? 'Transfer accepted; inspect the paper to confirm printing.'
          : widgetResult?.transferAttempted == false
          ? 'Connection changed during preparation; no transfer was attempted. Reconnect before sending.'
          : 'Transfer incomplete or uncertain. Inspect the paper before reconnecting. No automatic retry.';
      final report = widgetResult;
      final timing = report != null
          ? 'Widget API · ${report.byteCount} bytes · ${report.widthDots} × ${report.heightDots} dots\n'
                'Capture: ${report.captureDuration.inMilliseconds} ms · '
                'Encode: ${report.encodeDuration.inMilliseconds} ms · '
                'Transfer: ${report.transferDuration.inMilliseconds} ms'
          : widgetApi
          ? 'Widget API · preparation did not complete · ${watch.elapsedMilliseconds} ms'
          : '${job.protocol.label} · ${job.bytes.length} bytes · Transfer: ${watch.elapsedMilliseconds} ms';
      setState(() {
        _lastResult =
            '$timing\n${widget.web && printer.connectionType == ConnectionType.BLE ? 'BLE setting: ${tuning.label}\n' : ''}$outcome';
        _status = outcome;
        if (!accepted) {
          _ready = false;
          _bleTuning = LabBleTuning.conservative;
        }
        _rememberEligible =
            accepted &&
            _ready &&
            _selectedIsWebBle &&
            _selected != null &&
            _key(_selected!) == _key(printer);
      });
    });
  }

  Future<void> _rememberProfile() async {
    final selected = _selected;
    if (_busy ||
        _profileDialogOpen ||
        selected == null ||
        !_selectedIsWebBle ||
        !_ready ||
        !_rememberEligible) {
      return;
    }
    _profileDialogOpen = true;
    bool? confirmed;
    try {
      confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Did the printer print correctly?'),
          content: const Text(
            'Inspect the physical paper and scan any barcode or QR. Save this working Bluetooth profile in this browser only if the test printed correctly. No bytes will be sent.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Yes, remember profile'),
            ),
          ],
        ),
      );
    } finally {
      _profileDialogOpen = false;
    }
    if (!mounted ||
        confirmed != true ||
        _busy ||
        !_ready ||
        !_rememberEligible ||
        _selected == null ||
        _key(_selected!) != _key(selected)) {
      return;
    }
    // The plugin independently verifies the last successful transmission and
    // current GATT generation; the UI checkbox alone cannot grant a profile.
    await _perform(() async {
      final result = transport.rememberBluetoothProfile(selected);
      if (!mounted) return;
      setState(() {
        _rememberEligible = false;
        _status = switch (result) {
          ProfileSaveResult.saved =>
            'Working profile remembered in this browser. Select the device again and connect to revalidate it.',
          ProfileSaveResult.sessionOnly =>
            'Working profile remembered for this session only. Browser storage is unavailable.',
          ProfileSaveResult.rejected =>
            'No current supported Bluetooth profile to remember. Custom manual UUIDs are not remembered; connect and run a physical test for a recognized pair.',
        };
      });
    });
  }

  void _forgetProfile() {
    final selected = _selected;
    if (_busy || !_selectedIsWebBle || selected == null) return;
    final persisted = transport.forgetBluetoothProfile(selected);
    setState(() {
      _rememberEligible = false;
      _status = persisted
          ? 'Remembered Bluetooth profile removed.'
          : 'Removed for this session. Browser storage is unavailable; clear this site’s data to remove any previously saved profile.';
    });
  }

  Widget _section(String title, List<Widget> children) => Card(
    margin: const EdgeInsets.only(bottom: 16),
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 12),
          ...children,
        ],
      ),
    ),
  );

  Widget _action(String label, VoidCallback? onPressed) =>
      OutlinedButton(onPressed: _busy ? null : onPressed, child: Text(label));

  Widget _devicesPanel() {
    final devices = [..._devices, if (_network != null) _network!];
    return _section('1. Choose a printer', [
      if (widget.web) ...[
        const Text(
          'Requires a secure origin (HTTPS or localhost) and a supported browser. Only explicitly selected Bluetooth or authorized raw USB printers; no browser TCP or OS queue discovery.',
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _action(
              'Scan Bluetooth',
              () => unawaited(_choose(transport.chooseBluetooth)),
            ),
            _action(
              'Choose USB',
              transport.usbAvailable
                  ? () => unawaited(_choose(transport.chooseUsb))
                  : null,
            ),
            _action(
              'Refresh authorized devices',
              () => unawaited(
                _discover(const [ConnectionType.USB, ConnectionType.BLE]),
              ),
            ),
          ],
        ),
        if (!transport.usbAvailable)
          const Text('WebUSB unavailable in this browser/context.'),
        ExpansionTile(
          title: const Text('Advanced: documented Bluetooth UUIDs'),
          subtitle: const Text(
            'For supported printers not recognized by automatic selection.',
          ),
          children: [
            TextField(
              controller: _service,
              enabled: !_busy,
              decoration: const InputDecoration(labelText: 'Service UUID'),
            ),
            TextField(
              controller: _characteristic,
              enabled: !_busy,
              decoration: const InputDecoration(
                labelText: 'Write characteristic (optional)',
              ),
            ),
            _action('Choose with UUIDs', () {
              final service = _service.text.trim();
              final characteristic = _characteristic.text.trim();
              if (service.isEmpty) {
                setState(() => _status = 'Enter the documented service UUID.');
                return;
              }
              unawaited(
                _choose(
                  () => transport.chooseManual(
                    service,
                    characteristic.isEmpty ? null : characteristic,
                  ),
                ),
              );
            }),
          ],
        ),
      ] else ...[
        const Text(
          'Scan Bluetooth LE, USB or installed system queues. Raw network printing uses a manually entered host and port.',
        ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _action(
              'Scan all',
              () => unawaited(_discover(ConnectionType.values)),
            ),
            _action(
              'Bluetooth only',
              () => unawaited(_discover(const [ConnectionType.BLE])),
            ),
            _action(
              'USB / queues',
              () => unawaited(
                _discover(const [ConnectionType.USB, ConnectionType.NETWORK]),
              ),
            ),
          ],
        ),
        ExpansionTile(
          title: const Text('Native TCP printer'),
          children: [
            TextField(
              controller: _host,
              enabled: !_busy,
              decoration: const InputDecoration(labelText: 'Host / IP'),
            ),
            TextField(
              controller: _port,
              enabled: !_busy,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Port'),
            ),
            _action('Select TCP printer', _addNetwork),
          ],
        ),
      ],
      Align(
        alignment: Alignment.centerLeft,
        child: _action(
          'Stop discovery',
          () => unawaited(
            _perform(() async {
              await transport.stop();
              if (mounted) setState(() => _status = 'Discovery stopped.');
            }),
          ),
        ),
      ),
      const Divider(),
      if (devices.isEmpty) const Text('No devices yet. Choose or scan above.'),
      for (final printer in devices)
        ListTile(
          selected: _selected != null && _key(printer) == _key(_selected!),
          title: Text(
            printer.name?.isNotEmpty == true
                ? printer.name!
                : 'Unnamed printer',
          ),
          subtitle: Text(
            printer.isSystemPrinter
                ? 'Installed queue · ${printer.connectionTypeString}'
                : printer.connectionTypeString,
          ),
          leading: Icon(
            printer.connectionType == ConnectionType.BLE
                ? Icons.bluetooth
                : Icons.print_outlined,
          ),
          onTap: _busy ? null : () => setState(() => _select(printer)),
        ),
      const SizedBox(height: 8),
      Text(
        _selected == null
            ? 'No printer selected'
            : '${_selected!.name ?? 'Printer'} · ${_ready ? 'Ready' : 'Not connected'}',
        style: Theme.of(context).textTheme.titleMedium,
      ),
      Wrap(
        spacing: 8,
        children: [
          FilledButton(
            onPressed: _busy || _selected == null || _ready
                ? null
                : () => unawaited(_connect()),
            child: const Text('Connect'),
          ),
          _action(
            'Disconnect',
            _selected == null ? null : () => unawaited(_disconnect()),
          ),
        ],
      ),
      if (_busy) const LinearProgressIndicator(),
      Text(_status),
      if (_selectedIsWebBle &&
          transport.hasRememberedBluetoothProfile(_selected!))
        Row(
          children: [
            const Expanded(child: Text('Remembered Bluetooth profile')),
            TextButton(
              onPressed: _busy ? null : _forgetProfile,
              child: const Text('Forget profile'),
            ),
          ],
        ),
      if (_bluetoothDiagnostic case final diagnostic?)
        ExpansionTile(
          initiallyExpanded: !diagnostic.ready,
          title: const Text('Last Bluetooth GATT diagnostics'),
          subtitle: const Text('UUIDs only; no print bytes or device ID'),
          children: [
            if ((diagnostic.stage ==
                        WebBluetoothConnectionStage.ambiguousWritableTarget ||
                    diagnostic.rememberedProfileRejected) &&
                diagnostic.matchedTargets.isNotEmpty) ...[
              const Text('Choose Bluetooth print profile'),
              const Text(
                'Select the physical printer’s intended GATT transport. No replacement profile is selected automatically.',
              ),
              for (final target in diagnostic.matchedTargets)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: OutlinedButton(
                    onPressed: _busy
                        ? null
                        : () => unawaited(_chooseBluetoothProfile(target)),
                    child: Text(target.label),
                  ),
                ),
            ],
            const Text('Requested / configured service scope'),
            SelectableText(diagnostic.requestedServices.join('\n')),
            const Text('Observed permitted services'),
            SelectableText(
              diagnostic.observedServices.isEmpty
                  ? 'None observed'
                  : diagnostic.observedServices.join('\n'),
            ),
            const Text(
              'Observable writable targets (service / characteristic)',
            ),
            SelectableText(
              diagnostic.observedWritableTargets.isEmpty
                  ? 'None observed'
                  : diagnostic.observedWritableTargets.join('\n'),
            ),
            const Text(
              'The browser cannot enumerate ungranted services. Inspect UUIDs with chrome://bluetooth-internals, a native BLE inspector, or vendor documentation; do not write from the inspector.',
            ),
          ],
        ),
    ]);
  }

  Widget _jobPanel() {
    final job = _job;
    return _section('2. Prepare a test', [
      DropdownButtonFormField<LabProtocol>(
        isExpanded: true,
        initialValue: _protocol,
        decoration: const InputDecoration(labelText: 'Printer language'),
        items: [
          for (final protocol in LabProtocol.values)
            DropdownMenuItem(value: protocol, child: Text(protocol.label)),
        ],
        onChanged: _busy
            ? null
            : (protocol) {
                if (protocol == null) return;
                setState(() => _protocol = protocol);
                unawaited(_prepare());
              },
      ),
      const SizedBox(height: 12),
      DropdownButtonFormField<LabSample>(
        isExpanded: true,
        initialValue: _sample,
        decoration: const InputDecoration(labelText: 'Sample'),
        items: [
          for (final sample in LabSample.values)
            DropdownMenuItem(value: sample, child: Text(sample.label)),
        ],
        onChanged: _busy
            ? null
            : (sample) {
                if (sample == null) return;
                setState(() => _sample = sample);
                unawaited(_prepare());
              },
      ),
      if (_protocol == LabProtocol.escPos) ...[
        DropdownButtonFormField<int>(
          isExpanded: true,
          initialValue: _widgetWidth,
          decoration: const InputDecoration(
            labelText: 'Widget raster maximum printhead width',
          ),
          items: const [
            DropdownMenuItem(
              value: 0,
              child: Text('Original raster (default)'),
            ),
            DropdownMenuItem(
              value: 384,
              child: Text('384 dots (48 mm at 8 dots/mm)'),
            ),
            DropdownMenuItem(
              value: 576,
              child: Text('576 dots (72 mm at 8 dots/mm)'),
            ),
          ],
          onChanged: _busy
              ? null
              : (width) {
                  if (width == null) return;
                  setState(() {
                    _widgetWidth = width;
                    _approved = false;
                  });
                },
        ),
        const SizedBox(height: 8),
        const Text(
          'Choose only your verified printable width, not roll width. Widget raster only; inspect text and barcode readability after resizing.',
        ),
        const SizedBox(height: 8),
        DropdownButtonFormField<PaperSize>(
          isExpanded: true,
          initialValue: _paper,
          decoration: const InputDecoration(labelText: 'Receipt width'),
          items: const [
            DropdownMenuItem(value: PaperSize.mm58, child: Text('58 mm')),
            DropdownMenuItem(value: PaperSize.mm80, child: Text('80 mm')),
          ],
          onChanged: _busy
              ? null
              : (paper) {
                  if (paper == null) return;
                  setState(() => _paper = paper);
                  unawaited(_prepare());
                },
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Cut after printing (if supported)'),
          value: _cut,
          onChanged: _busy
              ? null
              : (cut) {
                  setState(() => _cut = cut);
                  unawaited(_prepare());
                },
        ),
      ],
      if (_preparing) const LinearProgressIndicator(),
      if (job != null) ...[
        Text('${job.media} · ${job.bytes.length} exact bytes'),
        const SizedBox(height: 12),
        const Text('Content preview (not a firmware-rendered image)'),
        Container(
          padding: const EdgeInsets.all(12),
          color: Colors.white,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final line in job.lines)
                Text(
                  line,
                  style: const TextStyle(
                    color: Colors.black,
                    fontFamily: 'monospace',
                  ),
                ),
              if (job.sample == LabSample.delivery ||
                  job.sample == LabSample.qr)
                const Text(
                  'QR payload: $labQr',
                  style: TextStyle(color: Colors.black),
                ),
              if (job.sample == LabSample.product ||
                  job.sample == LabSample.barcode)
                const Text(
                  'Code 128 payload: $labBarcode',
                  style: TextStyle(color: Colors.black),
                ),
            ],
          ),
        ),
        ExpansionTile(
          title: const Text('Exact byte stream (hex)'),
          children: [
            SelectableText(
              job.hex,
              style: const TextStyle(fontFamily: 'monospace'),
            ),
            TextButton(
              onPressed: () =>
                  unawaited(Clipboard.setData(ClipboardData(text: job.hex))),
              child: const Text('Copy all bytes'),
            ),
          ],
        ),
      ],
      const Text(
        'Select the language documented for your printer. Native barcode, QR, fonts, media and cutter features vary by firmware. Labels require matching media and dot pitch; do not use an unknown protocol.',
      ),
      if (_protocol != LabProtocol.escPos)
        const Text(
          'Label fixtures are 48 mm wide at nominal 203 dpi; TSPL uses a 2 mm gap, CPCL/ZPL use configured stock. Long sample needs 120 mm stock.',
        ),
    ]);
  }

  Widget _resultPanel() => _section('3. Send one test job', [
    if (_selectedIsWebBle) ...[
      DropdownButtonFormField<LabBleTuning>(
        key: ValueKey(_bleTuning),
        isExpanded: true,
        initialValue: _bleTuning,
        decoration: const InputDecoration(
          labelText: 'Browser BLE transfer tuning',
        ),
        items: [
          for (final tuning in LabBleTuning.values)
            DropdownMenuItem(value: tuning, child: Text(tuning.label)),
        ],
        onChanged: _busy || !_ready
            ? null
            : (tuning) {
                if (tuning == null || tuning == _bleTuning) return;
                setState(() {
                  _bleTuning = tuning;
                  _approved = false;
                });
              },
      ),
      const Text(
        'Trials are explicit and require a writable characteristic with acknowledged writes. Larger chunks may fail on some printers. Test the paper after each job. The conservative default is restored for a new selection, disconnect or failed transfer; tuning is not saved or retried.',
      ),
      const SizedBox(height: 8),
    ],
    CheckboxListTile(
      contentPadding: EdgeInsets.zero,
      title: const Text(
        'I have checked the selected printer, language, media and transfer setting.',
      ),
      value: _approved,
      onChanged: _busy || _preparing || _job == null || !_ready
          ? null
          : (value) => setState(() => _approved = value ?? false),
    ),
    FilledButton.icon(
      icon: const Icon(Icons.print),
      onPressed: _busy || !_ready || !_approved || _job == null
          ? null
          : () => unawaited(_send()),
      label: const Text('Send prepared bytes'),
    ),
    if (_protocol == LabProtocol.escPos)
      ExpansionTile(
        title: const Text('Separate widget API test'),
        subtitle: const Text(
          'Uses the sample receipt below, not the prepared raw bytes. Captures once, encodes once, sends those exact bytes, and reports each phase separately.',
        ),
        children: [
          const WidgetReceipt(),
          _action(
            'Send widget test',
            _ready && _approved && _job != null
                ? () => unawaited(_send(widgetApi: true))
                : null,
          ),
        ],
      ),
    if (_lastResult != null)
      SelectableText(
        _lastResult!,
        style: Theme.of(context).textTheme.bodyLarge,
      ),
    if (_selectedIsWebBle && _rememberEligible && _ready)
      _action('Remember working profile', () => unawaited(_rememberProfile())),
    const Text(
      'An accepted transfer is not proof that paper printed. Check the physical result and scan the printed barcode / QR. A failed or uncertain transfer never retries automatically.',
    ),
  ]);

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Thermal Print Lab')),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1080),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= 820;
              return SingleChildScrollView(
                padding: const EdgeInsets.all(12),
                child: wide
                    ? Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(child: _devicesPanel()),
                          const SizedBox(width: 16),
                          Expanded(
                            child: Column(
                              children: [_jobPanel(), _resultPanel()],
                            ),
                          ),
                        ],
                      )
                    : Column(
                        children: [
                          _devicesPanel(),
                          _jobPanel(),
                          _resultPanel(),
                        ],
                      ),
              );
            },
          ),
        ),
      ),
    ),
  );
}

class WidgetReceipt extends StatelessWidget {
  const WidgetReceipt({super.key});
  @override
  Widget build(BuildContext context) => Material(
    color: Colors.white,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 360),
      child: const Padding(
        padding: EdgeInsets.all(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'WIDGET TEST',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Colors.black,
                fontSize: 20,
                fontWeight: FontWeight.bold,
              ),
            ),
            Divider(color: Colors.black),
            Text(
              'Apple              1.00\nBanana             0.50\nTOTAL              1.50',
              style: TextStyle(color: Colors.black, fontFamily: 'monospace'),
            ),
            Text(
              'DEMO - NOT A SALE',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.black),
            ),
          ],
        ),
      ),
    ),
  );
}
