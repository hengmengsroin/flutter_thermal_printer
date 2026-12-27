// ignore_for_file: prefer_foreach

import 'dart:async';
import 'dart:developer';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:universal_ble/universal_ble.dart';

import 'Windows/queue_identity.dart';
// dart.library.html is false under wasm, so key on ffi instead.
import 'Windows/windows_stub.dart'
    if (dart.library.ffi) 'Windows/windows_platform.dart';
import 'flutter_thermal_printer_platform_interface.dart';
import 'network/network_print_result.dart';
import 'network/network_printer.dart';
import 'utils/ble_config.dart';
import 'utils/printer.dart';
import 'web/web_ble_transfer_options.dart';
import 'web/web_bluetooth_diagnostic.dart';
import 'web/web_usb_printer.dart';

/// Universal printer manager for all platforms
/// Handles BLE and USB printer discovery and operations using universal_ble for all platforms
/// Removes dependency on win_ble and creates a single manager for all platforms
class PrinterManager {
  PrinterManager._privateConstructor();

  static PrinterManager? _instance;

  // ignore: prefer_constructors_over_static_methods
  static PrinterManager get instance {
    _instance ??= PrinterManager._privateConstructor();
    return _instance!;
  }

  BleConfig bleConfig = const BleConfig();

  final StreamController<List<Printer>> _devicesStream =
      StreamController<List<Printer>>.broadcast();

  Stream<List<Printer>> get devicesStream => _devicesStream.stream;

  StreamSubscription<Object?>? _bleSubscription;
  StreamSubscription<Object?>? _usbSubscription;
  final Map<String, StreamSubscription<bool>> _bleConnectionSubscriptions =
      <String, StreamSubscription<bool>>{};
  Timer? _bleStateSyncTimer;
  // Native scanner ownership is separate from explicitly connected printers.
  int _nativeBleScanGeneration = 0;
  int? _nativeBleSyncInProgress;
  Future<void>? _nativeBleScanTail;

  bool _isNativeBleScanCurrent(int generation) =>
      generation == _nativeBleScanGeneration;

  Future<void> _queueNativeBleScanOperation(Future<void> Function() operation) {
    final previous = _nativeBleScanTail;
    final task = previous == null
        ? Future<void>.sync(operation)
        : previous.then((_) => operation());
    // A failed scan operation must not prevent a later stop or restart.
    final tail = task.then<void>((_) {}, onError: (_) {});
    _nativeBleScanTail = tail;
    unawaited(
      tail.then((_) {
        if (identical(_nativeBleScanTail, tail)) {
          _nativeBleScanTail = null;
        }
      }),
    );
    return task;
  }

  static const Duration _bleStateSyncInterval = Duration(seconds: 3);

  /// A disconnected BLE printer unseen for this many syncs (~30 s) is dropped.
  static const int _bleMaxMissedSyncs = 10;
  final Map<String, int> _bleMissedSyncs = {};

  /// Write characteristic and chunk size per connected BLE printer, so they
  /// are negotiated once per connection instead of on every print.
  final Map<String, ({BleCharacteristic characteristic, int chunkSize})>
  _bleWriteTargets = {};

  final List<Printer> _devices = [];
  Set<ConnectionType> _scanConnectionTypes = ConnectionType.values.toSet();
  int _queueScanGeneration = 0;

  // Browser device IDs are opaque, case-sensitive tokens. A chooser grants
  // access only to the requested GATT service, for this browser session.
  final Map<String, ({String? service, String? characteristic})>
  _webBleSelections = {};
  final Map<String, int> _webBleConnectionGenerations = {};
  final Set<String> _webBleUncertain = {};
  final Set<String> _webBleRecovering = {};
  // Observed printer-module transport pairs. These do not identify a
  // printer's command language; the caller still chooses the print payload.
  static const _webBlePrinterPairs = <String, String>{
    '18f0': '2af1',
    'ff00': 'ff02',
    'e7810a71-73ae-499d-8c15-faa9aef0c3f2':
        'bef8d6c9-9c21-4c9e-b632-bd58c1009f9f',
  };
  final Set<String> _webBleAutoConnecting = {};
  final Map<String, WebBluetoothConnectionDiagnostic> _webBleDiagnostics = {};
  final Map<String, List<WebBluetoothProfilePreference>> _webBlePreferences =
      {};
  final Set<String> _webBleRejectedPreferences = {};
  final Map<String, ({int generation, WebBluetoothGattTarget pair})>
  _webBleAcceptedTransfers = {};
  final Map<String, int> _webBleLatestJobTokens = {};

  bool _knownWebBlePair(String service, String characteristic) =>
      _webBlePrinterPairs.entries.any(
        (pair) =>
            _diagnosticUuid(pair.key) == service &&
            _diagnosticUuid(pair.value) == characteristic,
      );

  WebBluetoothGattTarget? _pairOf(BleCharacteristic characteristic) {
    final serviceId = characteristic.metaData?.serviceId;
    final service = serviceId == null ? null : _diagnosticUuid(serviceId);
    final uuid = _diagnosticUuid(characteristic.uuid);
    return service != null && uuid != null
        ? WebBluetoothGattTarget(service, uuid)
        : null;
  }

  /// Returns a local preference only after a transfer was accepted on this
  /// exact current browser connection and the merchant confirmed paper output.
  WebBluetoothProfilePreference? rememberWebBluetoothPrinterProfile(
    Printer printer, {
    required bool physicalPrintConfirmed,
  }) {
    if (!physicalPrintConfirmed || !kIsWeb || !_isSelectedWebBle(printer)) {
      return null;
    }
    final address = printer.address!;
    final accepted = _webBleAcceptedTransfers[address];
    final target = _bleWriteTargets[address];
    if (accepted == null ||
        target == null ||
        _findBlePrinter(address)?.isConnected != true ||
        _webBleUncertain.contains(address) ||
        accepted.generation != (_webBleConnectionGenerations[address] ?? 0)) {
      return null;
    }
    final current = _pairOf(target.characteristic);
    final pair = accepted.pair;
    if (current == null ||
        current.serviceUuid != pair.serviceUuid ||
        current.characteristicUuid != pair.characteristicUuid ||
        !_knownWebBlePair(pair.serviceUuid, pair.characteristicUuid)) {
      return null;
    }
    final preference = WebBluetoothProfilePreference(
      browserDeviceId: address,
      serviceUuid: pair.serviceUuid,
      characteristicUuid: pair.characteristicUuid,
    );
    _webBlePreferences[address] = [preference];
    _webBleRejectedPreferences.remove(address);
    return preference;
  }

  /// Forgets a previously injected preference without changing an active
  /// connection or printing anything. Caller removes persistent local data.
  void forgetWebBluetoothPrinterProfile(Printer printer) {
    if (!kIsWeb || !_isSelectedWebBle(printer)) {
      return;
    }
    _webBlePreferences.remove(printer.address);
    _webBleRejectedPreferences.remove(printer.address);
    _webBleAcceptedTransfers.remove(printer.address);
  }

  List<String> _requestedWebBleServices(String address) {
    final selection = _webBleSelections[address];
    if (selection == null) {
      return [];
    }
    final service = selection.service;
    final requested = service == null ? _webBlePrinterPairs.keys : [service];
    return requested.map(_diagnosticUuid).whereType<String>().toList();
  }

  void _recordWebBleDiagnostic(
    String address,
    WebBluetoothConnectionStage stage, {
    Iterable<String> observedServices = const [],
    Iterable<String> writableTargets = const [],
    Iterable<WebBluetoothGattTarget> matchedTargets = const [],
    bool rememberedProfileReused = false,
    bool rememberedProfileRejected = false,
    WebBluetoothGattTarget? selectedTarget,
  }) {
    _webBleDiagnostics[address] = WebBluetoothConnectionDiagnostic(
      stage,
      requestedServices: _requestedWebBleServices(address),
      observedServices: observedServices,
      observedWritableTargets: writableTargets,
      matchedTargets: matchedTargets,
      rememberedProfileReused: rememberedProfileReused,
      rememberedProfileRejected: rememberedProfileRejected,
      selectedTarget: selectedTarget,
    );
  }

  // The chooser/connection API may contain opaque browser IDs in exceptions.
  // Diagnostics expose only canonical UUIDs, never those strings or payloads.
  String? _diagnosticUuid(String uuid) {
    String normalized;
    try {
      normalized = BleUuidParser.string(uuid);
    } catch (_) {
      return null;
    }
    return RegExp(
          r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
        ).hasMatch(normalized)
        ? normalized.toLowerCase()
        : null;
  }

  bool _isAutoWebBle(String? address) =>
      kIsWeb &&
      _webBleSelections.containsKey(address) &&
      _webBleSelections[address]!.service == null;

  bool _webBleChooserPending = false;
  int _webBleChooserGeneration = 0;
  int _webUsbChooserGeneration = 0;

  bool get isWebUsbSupported =>
      kIsWeb && WebUsbPrinterTransport.instance.isSupported;

  bool _isWebUsb(Printer printer) =>
      kIsWeb &&
      !printer.isSystemPrinter &&
      printer.connectionType == ConnectionType.USB;

  /// Opens the browser's USB printer chooser on an explicit user gesture.
  Future<Printer?> requestWebUsbPrinter() async {
    if (!isWebUsbSupported) {
      throw UnsupportedError(
        'WebUSB requires a supported browser and secure context',
      );
    }
    final generation = _webUsbChooserGeneration;
    final printer = await WebUsbPrinterTransport.instance.requestPrinter();
    if (generation != _webUsbChooserGeneration || printer == null) {
      return null;
    }
    _updateOrAddPrinter(printer);
    return printer;
  }

  void _updateWebUsbState(Printer printer, bool connected) {
    final index = _devices.indexWhere(
      (candidate) =>
          candidate.connectionType == ConnectionType.USB &&
          candidate.address == printer.address &&
          candidate.vendorId == printer.vendorId &&
          candidate.productId == printer.productId,
    );
    if (index >= 0) {
      _updateOrAddPrinter(_devices[index].copyWith(isConnected: connected));
    }
  }

  /// Must be invoked directly from a user gesture on a secure browser origin.
  /// Pass the printer's documented GATT service and (if not unique) writable
  /// characteristic. No scan or chooser runs automatically.
  Future<Printer?> requestWebBluetoothPrinter({
    required String serviceUuid,
    String? writeCharacteristicUuid,
  }) => _requestWebBluetoothPrinter(
    service: BleUuidParser.string(serviceUuid),
    characteristic: writeCharacteristicUuid == null
        ? null
        : BleUuidParser.string(writeCharacteristicUuid),
  );

  /// Opens the browser picker with a limited set of known printer transports.
  /// No bytes are sent. Connection validates the granted GATT target.
  Future<Printer?> requestWebBluetoothPrinterAuto({
    Iterable<WebBluetoothProfilePreference> rememberedProfiles = const [],
  }) => _requestWebBluetoothPrinter(
    service: null,
    characteristic: null,
    rememberedProfiles: rememberedProfiles.take(64).toList(growable: false),
  );

  Future<Printer?> _requestWebBluetoothPrinter({
    required String? service,
    required String? characteristic,
    List<WebBluetoothProfilePreference> rememberedProfiles = const [],
  }) async {
    if (!kIsWeb) {
      throw UnsupportedError('Web Bluetooth requires a browser');
    }
    if (_webBleChooserPending) {
      throw StateError('A browser printer chooser is already open');
    }
    _webBleChooserPending = true;
    final generation = ++_webBleChooserGeneration;
    try {
      // No asynchronous work before the chooser: the user gesture is required.
      final device = await UniversalBle.requestDevice(
        // Some printers do not advertise their GATT service UUID. Grant
        // the exact service without filtering advertisements.

        platformConfig: PickerPlatformConfig(
          web: WebOptions(
            optionalServices: service == null
                ? _webBlePrinterPairs.keys.map(BleUuidParser.string).toList()
                : [service],
          ),
        ),
      );
      if (generation != _webBleChooserGeneration) {
        return null;
      }
      if (device.deviceId.isEmpty) {
        return null;
      }
      final address = device.deviceId;
      final connected = await _isBleDeviceConnected(address);
      if (generation != _webBleChooserGeneration) {
        return null;
      }
      if (_webBleAutoConnecting.contains(address)) {
        throw StateError('Wait for this printer connection to finish');
      }
      final previous = _webBleSelections[address];
      final preferences = service == null
          ? rememberedProfiles
                .where((p) => p.browserDeviceId == address)
                .toList(growable: false)
          : <WebBluetoothProfilePreference>[];
      if (connected && preferences.isNotEmpty) {
        // Never retarget a live or queued print session.
        throw StateError(
          'Disconnect this printer before applying a saved profile',
        );
      }
      if (connected &&
          previous != null &&
          (previous.service != service ||
              previous.characteristic != characteristic)) {
        throw StateError(
          'Disconnect this printer before changing its GATT target',
        );
      }
      _webBleDiagnostics.remove(address);
      _webBleAcceptedTransfers.remove(address);
      _webBleRejectedPreferences.remove(address);
      if (preferences.isEmpty) {
        _webBlePreferences.remove(address);
      } else {
        _webBlePreferences[address] = preferences;
      }
      _webBleSelections[address] = (
        service: service,
        characteristic: characteristic,
      );
      if (!connected || previous != _webBleSelections[address]) {
        // Even if the platform has not delivered its disconnect event yet,
        // an old queued job must never cross a newly selected target.
        _webBleConnectionGenerations[address] =
            (_webBleConnectionGenerations[address] ?? 0) + 1;
        _bleWriteTargets.remove(address);
      }
      final printer = Printer(
        address: address,
        name: _normalizeDeviceName(device.name) ?? 'Bluetooth printer',
        connectionType: ConnectionType.BLE,
        isConnected:
            connected &&
            (service != null || _bleWriteTargets.containsKey(address)),
        services: device.services,
        serviceData: device.serviceData,
        manufacturerDataList: device.manufacturerDataList,
      );
      _updateOrAddPrinter(printer);
      return printer;
    } finally {
      _webBleChooserPending = false;
    }
  }

  bool _isSelectedWebBle(Printer printer) =>
      !printer.isSystemPrinter &&
      printer.connectionType == ConnectionType.BLE &&
      _webBleSelections.containsKey(printer.address);

  bool _isSupportedWebPrinter(Printer printer) => _isSelectedWebBle(printer);

  /// macOS and Windows print queues go through the OS spooler, whatever
  /// their connection type.
  bool _usesSystemQueue(Printer printer) =>
      !kIsWeb &&
      (Platform.isMacOS || Platform.isWindows) &&
      printer.isSystemPrinter;

  /// One client per raw network printer address.
  final Map<String, FlutterThermalPrinterNetwork> _networkClients = {};

  /// The client for a raw network printer whose address is `host` or
  /// `host:port`; port 9100 when none is given.
  FlutterThermalPrinterNetwork? _networkClient(Printer printer) {
    if (kIsWeb) {
      return null;
    }
    final address = printer.address ?? '';
    if (_networkClients[address] case final client?) {
      return client;
    }
    // A bare IPv6 address has colons but no port.
    final uri = InternetAddress.tryParse(address) == null
        ? Uri.tryParse('tcp://$address')
        : null;
    final host = uri == null ? address : uri.host;
    if (host.isEmpty) {
      return null;
    }
    return _networkClients[address] = FlutterThermalPrinterNetwork(
      host,
      port: uri?.hasPort ?? false ? uri!.port : 9100,
    );
  }

  /// Whether the Windows queue named like [printer] exists and is not
  /// paused or offline.
  bool _windowsQueueReady(Printer printer) {
    try {
      final destination = windowsQueueDestination(printer);
      if (destination == null) {
        return false;
      }
      return PrinterNames(PRINTER_ENUM_LOCAL).all().any(
        (queue) =>
            windowsQueueDestination(queue) == destination &&
            (queue.isConnected ?? false),
      );
    } catch (e) {
      log('Failed to read Windows printer state: $e');
      return false;
    }
  }

  /// Optimized stop scanning with better resource cleanup
  Future<void> stopScan({bool stopBle = true, bool stopUsb = true}) async {
    if (kIsWeb) {
      if (stopBle) {
        _webBleChooserGeneration++;
      }
      if (stopUsb) {
        _webUsbChooserGeneration++;
        _queueScanGeneration++;
        final pending = _usbSubscription;
        _usbSubscription = null;
        await pending?.cancel();
      }
      return;
    }
    try {
      if (stopBle) {
        _nativeBleScanGeneration++;
        final subscription = _bleSubscription;
        _bleSubscription = null;
        // Queue the native stop immediately, behind any in-flight start.
        // A new scan requested while cleanup awaits must run after this stop.
        await Future.wait<void>([
          _queueNativeBleScanOperation(UniversalBle.stopScan),
          _stopBleStateSync(),
          if (subscription != null) subscription.cancel(),
        ]);
      }
      if (stopUsb) {
        _queueScanGeneration++;
        await _usbSubscription?.cancel();
        _usbSubscription = null;
      }
    } catch (e) {
      log('Failed to stop scanning for devices: $e');
    }
  }

  /// Stops scanning. The manager is a singleton, so it stays usable and
  /// [devicesStream] stays open.
  Future<void> dispose() async {
    await stopScan();
    if (kIsWeb) {
      // Keep browser-selected identities; stop observers until next use.
      await _stopBleStateSync();
      _bleWriteTargets.clear();
      _webBleDiagnostics.clear();
      _webBleAcceptedTransfers.clear();
      _webBleLatestJobTokens.clear();
      _webBlePreferences.clear();
      _webBleRejectedPreferences.clear();
      for (final address in _webBleSelections.keys) {
        _webBleConnectionGenerations[address] =
            (_webBleConnectionGenerations[address] ?? 0) + 1;
      }
    }
  }

  /// Connect to a printer device
  ///
  /// [device] The printer device to connect to.
  /// [connectionTimeout] How long to wait for a BLE or network printer to
  /// connect. Defaults to [BleConfig.connectionTimeout] for BLE and 5 seconds
  /// for network.
  Future<bool> connect(
    Printer device, {
    Duration? connectionTimeout,
    @Deprecated('Use connectionTimeout instead.')
    Duration? connectionStabilizationDelay,
  }) async {
    if (!kIsWeb || !_isSupportedWebPrinter(device)) {
      return _connect(
        device,
        connectionTimeout: connectionTimeout ?? connectionStabilizationDelay,
      );
    }
    final address = device.address!;
    if (!_webBleAutoConnecting.add(address)) {
      return false;
    }
    try {
      return await _connect(
        device,
        connectionTimeout: connectionTimeout ?? connectionStabilizationDelay,
      );
    } finally {
      _webBleAutoConnecting.remove(address);
    }
  }

  /// Validates a browser-selected (automatic or manual) writable GATT target.
  /// No probes or print writes are performed; legacy connect() is unchanged.
  Future<WebBluetoothConnectionDiagnostic> connectWebBluetoothPrinter(
    Printer device, {
    Duration? connectionTimeout,
  }) async {
    if (!kIsWeb || !_isSupportedWebPrinter(device)) {
      return WebBluetoothConnectionDiagnostic(
        WebBluetoothConnectionStage.notSelected,
      );
    }
    final address = device.address!;
    if (!_webBleAutoConnecting.add(address)) {
      return WebBluetoothConnectionDiagnostic(
        WebBluetoothConnectionStage.busy,
        requestedServices: _requestedWebBleServices(address),
      );
    }
    try {
      final previous = _webBleDiagnostics[address];
      final priorTarget = _bleWriteTargets[address];
      _recordWebBleDiagnostic(
        address,
        WebBluetoothConnectionStage.gattConnectionFailed,
      );
      final success = await _connect(
        device,
        connectionTimeout: connectionTimeout,
        validateWebTarget: true,
      );
      final diagnostic =
          _webBleDiagnostics[address] ??
          WebBluetoothConnectionDiagnostic(
            WebBluetoothConnectionStage.connectionChanged,
          );
      if (!_webBleDiagnostics.containsKey(address)) {
        return diagnostic;
      }
      if (!success && diagnostic.ready) {
        _recordWebBleDiagnostic(
          address,
          WebBluetoothConnectionStage.connectionChanged,
        );
      } else if (success &&
          diagnostic.ready &&
          diagnostic.observedServices.isEmpty &&
          previous != null &&
          previous.ready &&
          priorTarget != null &&
          identical(
            priorTarget.characteristic,
            _bleWriteTargets[address]?.characteristic,
          )) {
        // An already-validated target can be reused within the same session.
        // Retain its observed UUIDs, never observations from a new target.
        _recordWebBleDiagnostic(
          address,
          WebBluetoothConnectionStage.ready,
          observedServices: previous.observedServices,
          writableTargets: previous.observedWritableTargets,
          matchedTargets: previous.matchedTargets,
          rememberedProfileReused: previous.rememberedProfileReused,
          rememberedProfileRejected: previous.rememberedProfileRejected,
          selectedTarget: previous.selectedTarget,
        );
      }
      return _webBleDiagnostics[address]!;
    } finally {
      _webBleAutoConnecting.remove(address);
    }
  }

  /// Reuses the current browser permission to choose one previously observed
  /// ambiguous supported pair. No picker, probes, or printer writes occur.
  Future<WebBluetoothConnectionDiagnostic> selectWebBluetoothPrinterProfile(
    Printer device,
    WebBluetoothGattTarget target, {
    Duration? connectionTimeout,
  }) async {
    if (!kIsWeb || !_isSupportedWebPrinter(device)) {
      return WebBluetoothConnectionDiagnostic(
        WebBluetoothConnectionStage.notSelected,
      );
    }
    final address = device.address!;
    if (!_webBleAutoConnecting.add(address)) {
      return WebBluetoothConnectionDiagnostic(WebBluetoothConnectionStage.busy);
    }
    try {
      final diagnostic = _webBleDiagnostics[address];
      final previous = _webBleSelections[address];
      if (previous?.service != null ||
          (diagnostic?.stage !=
                  WebBluetoothConnectionStage.ambiguousWritableTarget &&
              diagnostic?.stage !=
                  WebBluetoothConnectionStage.profileNotAvailable) ||
          !diagnostic!.matchedTargets.any(
            (pair) =>
                pair.serviceUuid == target.serviceUuid &&
                pair.characteristicUuid == target.characteristicUuid,
          )) {
        return WebBluetoothConnectionDiagnostic(
          WebBluetoothConnectionStage.profileNotAvailable,
        );
      }
      final generation = _webBleConnectionGenerations[address] ?? 0;
      // An ambiguous validation closes its connection. Do not retarget an
      // active or uncertain GATT link, or a newer connection/chooser result.
      final state = await UniversalBle.getConnectionState(address);
      if (state != BleConnectionState.disconnected ||
          generation != (_webBleConnectionGenerations[address] ?? 0) ||
          previous != _webBleSelections[address] ||
          !identical(diagnostic, _webBleDiagnostics[address])) {
        return WebBluetoothConnectionDiagnostic(
          WebBluetoothConnectionStage.connectionChanged,
        );
      }
      _webBleConnectionGenerations[address] = generation + 1;
      _bleWriteTargets.remove(address);
      _webBleAcceptedTransfers.remove(address);
      _webBlePreferences.remove(address);
      _webBleRejectedPreferences.remove(address);
      _webBleSelections[address] = (
        service: target.serviceUuid,
        characteristic: target.characteristicUuid,
      );
      _recordWebBleDiagnostic(
        address,
        WebBluetoothConnectionStage.gattConnectionFailed,
      );
      final success = await _connect(
        device,
        connectionTimeout: connectionTimeout,
        validateWebTarget: true,
      );
      final report =
          _webBleDiagnostics[address] ??
          WebBluetoothConnectionDiagnostic(
            WebBluetoothConnectionStage.connectionChanged,
          );
      if (!_webBleDiagnostics.containsKey(address)) {
        return report;
      }
      if (!success && report.ready) {
        _recordWebBleDiagnostic(
          address,
          WebBluetoothConnectionStage.connectionChanged,
        );
      }
      return _webBleDiagnostics[address]!;
    } catch (_) {
      return WebBluetoothConnectionDiagnostic(
        WebBluetoothConnectionStage.gattConnectionFailed,
      );
    } finally {
      _webBleAutoConnecting.remove(address);
    }
  }

  Future<bool> _connect(
    Printer device, {
    Duration? connectionTimeout,
    bool validateWebTarget = false,
  }) async {
    if (_isWebUsb(device)) {
      final connected = await WebUsbPrinterTransport.instance.connect(device);
      _updateWebUsbState(
        device,
        await WebUsbPrinterTransport.instance.isConnected(device),
      );
      return connected;
    }
    if (kIsWeb && !_isSupportedWebPrinter(device)) {
      return false;
    }
    if (_usesSystemQueue(device) ||
        device.connectionType == ConnectionType.USB) {
      if (Platform.isWindows) {
        // The spooler opens the port per job; there is nothing to connect.
        return _windowsQueueReady(device);
      } else {
        return FlutterThermalPrinterPlatform.instance.connect(device);
      }
    } else if (device.connectionType == ConnectionType.NETWORK) {
      final result = await _networkClient(device)
          ?.connect(timeout: connectionTimeout);
      return result == NetworkPrintResult.success;
    } else if (device.connectionType == ConnectionType.BLE) {
      try {
        if (device.address == null) {
          log('Device address is null');
          return false;
        }
        final address = device.address!;
        _ensureBleConnectionListener(address, fallbackName: device.name);

        if (kIsWeb && _webBleUncertain.contains(address)) {
          // A failed write may have reached the printer. Only an explicit
          // connection action may tear down the uncertain old session.
          if (!_webBleRecovering.add(address)) {
            return false;
          }
          try {
            await device.disconnect(
              timeout: connectionTimeout ?? bleConfig.connectionTimeout,
            );
            if (await UniversalBle.getConnectionState(address) !=
                BleConnectionState.disconnected) {
              return false;
            }
            _webBleUncertain.remove(address);
          } finally {
            _webBleRecovering.remove(address);
          }
        }

        final needsValidation = _isAutoWebBle(address) || validateWebTarget;
        final autoGeneration = needsValidation
            ? _webBleConnectionGenerations[address] ?? 0
            : null;
        final isConnected = await _isBleDeviceConnected(address);
        if (autoGeneration != null &&
            autoGeneration != (_webBleConnectionGenerations[address] ?? 0)) {
          _recordWebBleDiagnostic(
            address,
            WebBluetoothConnectionStage.connectionChanged,
          );
          return false;
        }
        if (isConnected) {
          if (needsValidation && !await _validateWebBleConnection(device)) {
            return false;
          }
          _updateBleConnectionState(address, true, fallbackName: device.name);
          log('Device ${device.name} is already connected');
          return true;
        }
        log('Connecting to BLE device ${device.name} at $address');
        // stopScan() cancels the listener that would have cleared this.
        _bleWriteTargets.remove(address);
        // Completes once connected; throws on failure or timeout.
        await device.connect(
          timeout: connectionTimeout ?? bleConfig.connectionTimeout,
        );
        if (autoGeneration != null &&
            autoGeneration != (_webBleConnectionGenerations[address] ?? 0)) {
          _recordWebBleDiagnostic(
            address,
            WebBluetoothConnectionStage.connectionChanged,
          );
          return false;
        }
        if (needsValidation && !await _validateWebBleConnection(device)) {
          return false;
        }
        _updateBleConnectionState(address, true, fallbackName: device.name);
        return true;
      } catch (e) {
        log('Failed to connect to BLE device: $e');
        return false;
      }
    }
    return false;
  }

  Future<bool> _validateWebBleConnection(Printer device) async {
    final address = device.address!;
    final generation = _webBleConnectionGenerations[address] ?? 0;
    try {
      final target = await _bleWriteTarget(device);
      if (target != null &&
          await _isBleDeviceConnected(address) &&
          generation == (_webBleConnectionGenerations[address] ?? 0)) {
        final previous = _webBleDiagnostics[address];
        _recordWebBleDiagnostic(
          address,
          WebBluetoothConnectionStage.ready,
          observedServices: previous?.observedServices ?? const [],
          writableTargets: previous?.observedWritableTargets ?? const [],
          matchedTargets: previous?.matchedTargets ?? const [],
          rememberedProfileReused: previous?.rememberedProfileReused ?? false,
          rememberedProfileRejected:
              previous?.rememberedProfileRejected ?? false,
          selectedTarget: _pairOf(target.characteristic),
        );
        return true;
      }
      if (target != null ||
          generation != (_webBleConnectionGenerations[address] ?? 0)) {
        _recordWebBleDiagnostic(
          address,
          WebBluetoothConnectionStage.connectionChanged,
        );
      }
    } catch (_) {
      if (generation == (_webBleConnectionGenerations[address] ?? 0)) {
        _recordWebBleDiagnostic(
          address,
          WebBluetoothConnectionStage.gattDiscoveryFailed,
        );
      } else {
        _recordWebBleDiagnostic(
          address,
          WebBluetoothConnectionStage.connectionChanged,
        );
      }
    }
    // Do not tear down a newer connection after a stale discovery result.
    if (generation == (_webBleConnectionGenerations[address] ?? 0)) {
      await disconnect(device);
    }
    return false;
  }

  /// Check if a device is connected
  Future<bool> isConnected(Printer device) async {
    if (_isWebUsb(device)) {
      return WebUsbPrinterTransport.instance.isConnected(device);
    }
    if (kIsWeb && !_isSupportedWebPrinter(device)) {
      return false;
    }
    if (_usesSystemQueue(device) ||
        device.connectionType == ConnectionType.USB) {
      if (Platform.isWindows) {
        return _windowsQueueReady(device);
      } else {
        return FlutterThermalPrinterPlatform.instance.isConnected(device);
      }
    } else if (device.connectionType == ConnectionType.NETWORK) {
      return _networkClients[device.address]?.isConnected ?? false;
    } else if (device.connectionType == ConnectionType.BLE) {
      try {
        if (device.address == null) {
          return false;
        }
        return (!_isAutoWebBle(device.address) ||
                _bleWriteTargets.containsKey(device.address)) &&
            await _isBleDeviceConnected(device.address!);
      } catch (e) {
        log('Failed to check connection status: $e');
        return false;
      }
    }
    return false;
  }

  /// Disconnect from a printer device
  Future<void> disconnect(Printer device) async {
    if (_isWebUsb(device)) {
      await WebUsbPrinterTransport.instance.disconnect(device);
      _updateWebUsbState(
        device,
        await WebUsbPrinterTransport.instance.isConnected(device),
      );
      return;
    }
    if (kIsWeb) {
      if (!_isSupportedWebPrinter(device)) {
        return;
      }
      final address = device.address!;
      _webBleConnectionGenerations[address] =
          (_webBleConnectionGenerations[address] ?? 0) + 1;
    }
    if (device.connectionType == ConnectionType.BLE) {
      try {
        if (device.address != null) {
          _bleWriteTargets.remove(device.address);
          if (kIsWeb) {
            await device.disconnect(timeout: bleConfig.connectionTimeout);
            if (await UniversalBle.getConnectionState(device.address!) ==
                BleConnectionState.disconnected) {
              _webBleUncertain.remove(device.address);
            }
          } else {
            await device.disconnect();
          }
          _updateBleConnectionState(
            device.address!,
            false,
            fallbackName: device.name,
          );
          log('Disconnected from device ${device.name}');
        }
      } catch (e) {
        log('Failed to disconnect device: $e');
      }
    }
    if (device.connectionType == ConnectionType.NETWORK &&
        !_usesSystemQueue(device)) {
      await _networkClients[device.address]?.disconnect();
    }
    // USB devices don't need explicit disconnection
  }

  /// Sends [bytes] to [printer] and returns whether all of them were handed
  /// to the printer. Failures are logged, not thrown.
  ///
  /// Jobs for the same printer run one after another, so two calls made at
  /// once cannot interleave their bytes.
  ///
  /// [longData] adds a 10 ms pause between BLE writes.
  /// [chunkSize] is the number of bytes per BLE write; it defaults to the
  /// negotiated MTU minus 3. Values below 1 throw an [ArgumentError].
  Future<bool> printData(
    Printer printer,
    List<int> bytes, {
    bool longData = false,
    int? chunkSize,
    WebBleTransferOptions? webBleTransferOptions,
  }) async {
    if (chunkSize != null && chunkSize < 1) {
      throw ArgumentError.value(chunkSize, 'chunkSize', 'must be at least 1');
    }
    if (_isWebUsb(printer)) {
      // The USB transport owns immutable job bytes, admission and its
      // serial queue. Do not wrap it in a second queue or retry failures.
      final transport = WebUsbPrinterTransport.instance;
      final success = await transport.printData(printer, bytes);
      if (!success) {
        _updateWebUsbState(printer, await transport.isConnected(printer));
      }
      return success;
    }
    if (kIsWeb &&
        (!_isSupportedWebPrinter(printer) ||
            _findBlePrinter(printer.address!)?.isConnected != true ||
            _webBleUncertain.contains(printer.address) ||
            (_isAutoWebBle(printer.address) &&
                !_bleWriteTargets.containsKey(printer.address)) ||
            bytes.isEmpty)) {
      return false;
    }
    if (kIsWeb && chunkSize != null && chunkSize > 512) {
      throw ArgumentError.value(
        chunkSize,
        'chunkSize',
        'maximum Web BLE write is 512 bytes',
      );
    }

    // Explicit browser tuning is bound to this admitted job, never saved or
    // automatically applied to a printer. USB and native paths ignore it.
    final tuning = kIsWeb && _isSelectedWebBle(printer)
        ? webBleTransferOptions
        : null;
    if (tuning != null) {
      tuning.validate();
      if (chunkSize != null) {
        throw ArgumentError(
          'Use either chunkSize or webBleTransferOptions, not both',
        );
      }
    }
    // A queued web job belongs to the connection that admitted it. Never
    // silently send it on a later reconnection.
    final generation = kIsWeb
        ? _webBleConnectionGenerations[printer.address] ?? 0
        : null;
    final data = kIsWeb ? List<int>.unmodifiable(bytes) : bytes;
    if (kIsWeb && data.any((value) => value < 0 || value > 255)) {
      throw ArgumentError('Print bytes must be in the range 0..255');
    }
    int? webJobToken;
    if (kIsWeb) {
      final address = printer.address!;
      webJobToken = (_webBleLatestJobTokens[address] ?? 0) + 1;
      _webBleLatestJobTokens[address] = webJobToken;
      _webBleAcceptedTransfers.remove(address);
    }
    final windowsQueue =
        !kIsWeb &&
            Platform.isWindows &&
            (_usesSystemQueue(printer) ||
                printer.connectionType == ConnectionType.USB)
        ? windowsQueueDestination(printer)
        : null;
    final key = windowsQueue == null
        ? '${printer.connectionType?.name}|${printer.address}'
        : 'windows-queue|$windowsQueue';
    final job = (_printQueues[key] ?? Future<void>.value()).then<bool>((_) {
      if (kIsWeb &&
          generation != (_webBleConnectionGenerations[printer.address] ?? 0)) {
        return false;
      }
      return _sendData(
        printer,
        data,
        longData: longData,
        chunkSize: chunkSize,
        webBleTransferOptions: tuning,
        webGeneration: generation,
        webJobToken: webJobToken,
      );
    });
    // The tail never fails, so one broken job cannot stall the queue.
    final tail = job.then<void>((_) {}, onError: (_) {});
    _printQueues[key] = tail;
    unawaited(
      tail.then((_) {
        if (identical(_printQueues[key], tail)) {
          _printQueues.remove(key);
        }
      }),
    );
    return job;
  }

  final Map<String, Future<void>> _printQueues = {};

  Future<bool> _sendData(
    Printer printer,
    List<int> bytes, {
    required bool longData,
    int? chunkSize,
    WebBleTransferOptions? webBleTransferOptions,
    int? webGeneration,
    int? webJobToken,
  }) async {
    if (kIsWeb && !_isSupportedWebPrinter(printer)) {
      return false;
    }
    if (_usesSystemQueue(printer) ||
        printer.connectionType == ConnectionType.USB) {
      try {
        if (Platform.isWindows) {
          final destination = windowsQueueDestination(printer);
          if (destination == null) {
            return false;
          }
          return await printRawWin32(destination, bytes);
        }
        return await FlutterThermalPrinterPlatform.instance.printText(
          printer,
          Uint8List.fromList(bytes),
          path: printer.address,
        );
      } catch (e) {
        log('FlutterThermalPrinter: Unable to Print Data $e');
        return false;
      }
    } else if (printer.connectionType == ConnectionType.BLE) {
      var attemptedWrite = false;
      if (kIsWeb &&
          webGeneration ==
              (_webBleConnectionGenerations[printer.address] ?? 0)) {
        _webBleAcceptedTransfers.remove(printer.address);
      }
      try {
        if (kIsWeb && !await _isBleDeviceConnected(printer.address!)) {
          return false;
        }
        final target = await _bleWriteTarget(printer);
        if (target == null) {
          log('No write characteristic found');
          return false;
        }
        final withResponse =
            !kIsWeb ||
            target.characteristic.properties.contains(
              CharacteristicProperty.write,
            );
        if (webBleTransferOptions != null && !withResponse) {
          // A no-response-only characteristic cannot safely use the optional
          // acknowledged tuning path. Fail before the first write.
          return false;
        }
        final maxChunkSize =
            webBleTransferOptions?.chunkSize ?? chunkSize ?? target.chunkSize;
        final interChunkDelay =
            webBleTransferOptions?.interChunkDelay ??
            (longData ? const Duration(milliseconds: 10) : Duration.zero);

        for (var i = 0; i < bytes.length; i += maxChunkSize) {
          final chunk = bytes.sublist(
            i,
            i + maxChunkSize > bytes.length ? bytes.length : i + maxChunkSize,
          );

          if (kIsWeb &&
              webGeneration !=
                  (_webBleConnectionGenerations[printer.address] ?? 0)) {
            return false;
          }
          attemptedWrite = true;
          await target.characteristic.write(
            Uint8List.fromList(chunk),
            withResponse: withResponse,
          );

          // Small delay between chunks to avoid overwhelming the device
          if (interChunkDelay > Duration.zero) {
            await Future<void>.delayed(interChunkDelay);
          }
        }
        final accepted =
            !kIsWeb ||
            webGeneration ==
                (_webBleConnectionGenerations[printer.address] ?? 0);
        if (kIsWeb &&
            accepted &&
            bytes.isNotEmpty &&
            webJobToken == _webBleLatestJobTokens[printer.address]) {
          final pair = _pairOf(target.characteristic);
          if (pair != null &&
              _knownWebBlePair(pair.serviceUuid, pair.characteristicUuid)) {
            _webBleAcceptedTransfers[printer.address!] = (
              generation: webGeneration!,
              pair: pair,
            );
          }
        }
        return accepted;
      } catch (e) {
        // An uncertain browser write invalidates its session, not other
        // printers or newer connections. No automatic retransmission.
        if (kIsWeb &&
            attemptedWrite &&
            webGeneration ==
                (_webBleConnectionGenerations[printer.address] ?? 0)) {
          final address = printer.address!;
          _webBleUncertain.add(address);
          _updateBleConnectionState(address, false, fallbackName: printer.name);
        }
        // A stale failed write must not erase the target of a newer session.
        // Negotiate again only for the connection that attempted this job.
        if (!kIsWeb ||
            webGeneration ==
                (_webBleConnectionGenerations[printer.address] ?? 0)) {
          _bleWriteTargets.remove(printer.address);
        }
        log('Failed to print data to device $e');
        return false;
      }
    } else if (printer.connectionType == ConnectionType.NETWORK) {
      final client = _networkClient(printer);
      if (client == null) {
        log('Invalid network printer address ${printer.address}');
        return false;
      }
      // Keep a connection the app opened; otherwise connect for this job only.
      final result = await client.printTicket(
        bytes,
        isDisconnect: !client.isConnected,
      );
      if (result != NetworkPrintResult.success) {
        log('Network print to ${client.connectionInfo} failed: ${result.msg}');
      }
      return result == NetworkPrintResult.success;
    }
    log('printData does not support ${printer.connectionTypeString} printers');
    return false;
  }

  Future<({BleCharacteristic characteristic, int chunkSize})?> _bleWriteTarget(
    Printer printer,
  ) async {
    final address = printer.address!;
    final cached = _bleWriteTargets[address];
    if (cached != null) {
      return cached;
    }
    final generation = kIsWeb
        ? _webBleConnectionGenerations[address] ?? 0
        : null;
    final services = await printer.discoverServices();

    if (kIsWeb) {
      if (generation != (_webBleConnectionGenerations[address] ?? 0)) {
        return null;
      }
      final selection = _webBleSelections[address];
      if (selection == null) {
        return null;
      }
      final candidates = <BleCharacteristic>[
        for (final service in services)
          if (selection.service == null ||
              BleUuidParser.compareStrings(service.uuid, selection.service!))
            for (final characteristic in service.characteristics)
              if ((selection.service == null
                      ? _webBlePrinterPairs.entries.any(
                          (pair) =>
                              BleUuidParser.compareStrings(
                                service.uuid,
                                BleUuidParser.string(pair.key),
                              ) &&
                              BleUuidParser.compareStrings(
                                characteristic.uuid,
                                BleUuidParser.string(pair.value),
                              ),
                        )
                      : selection.characteristic == null ||
                            BleUuidParser.compareStrings(
                              characteristic.uuid,
                              selection.characteristic!,
                            )) &&
                  (characteristic.properties.contains(
                        CharacteristicProperty.write,
                      ) ||
                      characteristic.properties.contains(
                        CharacteristicProperty.writeWithoutResponse,
                      )))
                characteristic,
      ];
      final observedServices = <String>[];
      final writableTargets = <String>[];
      final matchedTargets = <WebBluetoothGattTarget>[];
      for (final service in services) {
        final serviceUuid = _diagnosticUuid(service.uuid);
        if (serviceUuid == null) {
          continue;
        }
        observedServices.add(serviceUuid);
        for (final characteristic in service.characteristics) {
          final uuid = _diagnosticUuid(characteristic.uuid);
          if (uuid == null) {
            continue;
          }
          if (characteristic.properties.contains(
                CharacteristicProperty.write,
              ) ||
              characteristic.properties.contains(
                CharacteristicProperty.writeWithoutResponse,
              )) {
            writableTargets.add('$serviceUuid / $uuid');
            if (candidates.contains(characteristic)) {
              matchedTargets.add(WebBluetoothGattTarget(serviceUuid, uuid));
            }
          }
        }
      }
      // A saved preference never grants another service, guesses a target,
      // or overrides a manual selection. Match the exact current writable pair.
      BleCharacteristic? selected;
      var reused = false;
      var rejected = false;
      final preferences = selection.service == null
          ? _webBlePreferences[address]
          : null;
      if (preferences != null) {
        if (preferences.length == 1) {
          final preference = preferences.single;
          if (_knownWebBlePair(
            preference.serviceUuid,
            preference.characteristicUuid,
          )) {
            final exact = candidates
                .where((characteristic) {
                  final pair = _pairOf(characteristic);
                  return pair?.serviceUuid == preference.serviceUuid &&
                      pair?.characteristicUuid == preference.characteristicUuid;
                })
                .toList(growable: false);
            if (exact.length == 1) {
              selected = exact.single;
              reused = true;
            }
          }
        }
        if (!reused) {
          // Stay fail-closed even if a different single candidate is visible.
          _webBlePreferences.remove(address);
          _webBleRejectedPreferences.add(address);
          rejected = true;
        }
      } else if (selection.service == null &&
          _webBleRejectedPreferences.contains(address)) {
        rejected = true;
      } else if (candidates.length == 1) {
        selected = candidates.single;
      }
      // Do not send to an arbitrary writable characteristic of a device.
      _recordWebBleDiagnostic(
        address,
        rejected
            ? WebBluetoothConnectionStage.profileNotAvailable
            : candidates.isEmpty
            ? WebBluetoothConnectionStage.noWritableTarget
            : selected == null
            ? WebBluetoothConnectionStage.ambiguousWritableTarget
            : WebBluetoothConnectionStage.ready,
        observedServices: observedServices,
        writableTargets: writableTargets,
        matchedTargets: matchedTargets,
        rememberedProfileReused: reused,
        rememberedProfileRejected: rejected,
        selectedTarget: selected == null ? null : _pairOf(selected),
      );
      if (selected == null) {
        return null;
      }
      _ensureBleConnectionListener(address, fallbackName: printer.name);
      return _bleWriteTargets[address] = (
        characteristic: selected,
        chunkSize: 20,
      );
    }

    BleCharacteristic? writeCharacteristic;
    for (final service in services) {
      for (final characteristic in service.characteristics) {
        if (characteristic.properties.contains(CharacteristicProperty.write)) {
          writeCharacteristic = characteristic;
          break;
        }
      }
    }
    if (writeCharacteristic == null) {
      return null;
    }

    // An ATT write carries at most MTU - 3 bytes; 23 is the BLE minimum MTU.
    var mtu = 23;
    if (Platform.isWindows) {
      mtu = 53;
    } else {
      try {
        mtu = await printer.requestMtu(Platform.isMacOS ? 150 : 500);
      } catch (e) {
        log('MTU request failed, using 20-byte writes: $e');
      }
    }
    // The connection listener drops this entry when the printer disconnects.
    _ensureBleConnectionListener(address, fallbackName: printer.name);
    return _bleWriteTargets[address] = (
      characteristic: writeCharacteristic,
      chunkSize: mtu - 3,
    );
  }

  /// Discover BLE and USB printers, plus installed network queues on macOS
  /// and Windows. Network discovery elsewhere still needs an explicit IP.
  Future<void> getPrinters({
    Duration refreshDuration = const Duration(seconds: 2),
    List<ConnectionType> connectionTypes = const [
      ConnectionType.BLE,
      ConnectionType.USB,
      ConnectionType.NETWORK,
    ],
    bool androidUsesFineLocation = false,
  }) async {
    if (connectionTypes.isEmpty) {
      throw Exception('No connection type provided');
    }
    _scanConnectionTypes = connectionTypes.toSet();
    if (kIsWeb) {
      final generation = ++_queueScanGeneration;
      final previous = _usbSubscription;
      _usbSubscription = null;
      await previous?.cancel();
      if (generation != _queueScanGeneration) {
        return;
      }
      if (connectionTypes.contains(ConnectionType.USB) && isWebUsbSupported) {
        // USB enumeration returns only already-authorized printer devices.
        // A refresh never invokes a chooser or connects/prints automatically.
        await _pollPrinters(
          refreshDuration,
          WebUsbPrinterTransport.instance.getPrinters,
        );
      } else if (!isWebUsbSupported) {
        _devices.removeWhere(
          (printer) => printer.connectionType == ConnectionType.USB,
        );
      }
      if (generation != _queueScanGeneration) {
        return;
      }
      // BLE has no background scan or system-device enumeration on web.
      if (connectionTypes.contains(ConnectionType.BLE)) {
        await _syncKnownBleConnectionStates();
      }
      if (generation == _queueScanGeneration) {
        sortDevices();
      }
      return;
    }
    final bleGeneration = connectionTypes.contains(ConnectionType.BLE)
        ? ++_nativeBleScanGeneration
        : null;
    _queueScanGeneration++;
    await _usbSubscription?.cancel();
    _usbSubscription = null;
    sortDevices();

    final wantsQueues =
        connectionTypes.contains(ConnectionType.USB) ||
        connectionTypes.contains(ConnectionType.NETWORK);
    if (Platform.isMacOS && wantsQueues) {
      await _pollPrinters(refreshDuration, _macOSQueues);
    } else if (Platform.isWindows && wantsQueues) {
      await _pollPrinters(
        refreshDuration,
        () async => PrinterNames(PRINTER_ENUM_LOCAL).all(),
      );
    } else if (Platform.isAndroid &&
        connectionTypes.contains(ConnectionType.USB)) {
      await _pollPrinters(refreshDuration, _androidUsbPrinters);
    }

    if (bleGeneration != null && _isNativeBleScanCurrent(bleGeneration)) {
      await _getBLEPrinters(androidUsesFineLocation, bleGeneration);
    }
  }

  /// Fetches now and then every [refreshDuration], replacing the USB and
  /// print-queue entries each time so unplugged or deleted printers leave the
  /// list. [devicesStream] only hears about real changes.
  Future<void> _pollPrinters(
    Duration refreshDuration,
    Future<List<Printer>> Function() fetch,
  ) async {
    final generation = _queueScanGeneration;
    String? last;
    Future<void> refresh() async {
      final printers = await fetch();
      final snapshot = printers.map((p) => p.toJson()).toList().toString();
      if (generation != _queueScanGeneration || snapshot == last) {
        return;
      }
      last = snapshot;
      _devices
        ..removeWhere(
          (p) => p.isSystemPrinter || p.connectionType == ConnectionType.USB,
        )
        ..addAll(printers);
      sortDevices();
    }

    var refreshing = false;
    Future<void> guardedRefresh() async {
      if (refreshing) {
        return;
      }
      refreshing = true;
      try {
        await refresh();
      } catch (e) {
        log('Failed to refresh printers: $e');
      } finally {
        refreshing = false;
      }
    }

    await guardedRefresh();
    if (generation != _queueScanGeneration) {
      return;
    }
    _usbSubscription = Stream<void>.periodic(refreshDuration)
        .listen((_) => unawaited(guardedRefresh()));
  }

  /// The native macOS API enumerates installed queues of every transport.
  Future<List<Printer>> _macOSQueues() async {
    final records = await FlutterThermalPrinterPlatform.instance.startUsbScan();
    final printers = <Printer>[];
    for (final record in records as List) {
      final printer = Printer.fromJson(
        Map<String, dynamic>.from(record as Map),
      );
      final isConnected = await FlutterThermalPrinterPlatform.instance
          .isConnected(printer);
      printers.add(printer.copyWith(isConnected: isConnected));
    }
    return printers;
  }

  Future<List<Printer>> _androidUsbPrinters() async {
    final records = await FlutterThermalPrinterPlatform.instance.startUsbScan();
    final printers = <Printer>[];
    for (final record in records as List) {
      final map = record as Map;
      printers.add(
        Printer(
          vendorId: map['vendorId'].toString(),
          productId: map['productId'].toString(),
          name: map['name'] as String?,
          connectionType: ConnectionType.USB,
          // The device path tells two printers of the same model apart.
          address: (map['address'] ?? map['vendorId']).toString(),
          isConnected: map['connected'] as bool? ?? false,
        ),
      );
    }
    return printers;
  }

  /// Universal BLE scanner implementation for all platforms
  Future<void> _getBLEPrinters(
    bool androidUsesFineLocation,
    int generation,
  ) async {
    if (!_isNativeBleScanCurrent(generation)) {
      return;
    }
    final previous = _bleSubscription;
    _bleSubscription = null;
    _bleStateSyncTimer?.cancel();
    _bleStateSyncTimer = null;
    try {
      await previous?.cancel();
      if (!_isNativeBleScanCurrent(generation)) {
        return;
      }

      final availability = await UniversalBle.getBluetoothAvailabilityState();
      if (!_isNativeBleScanCurrent(generation)) {
        return;
      }
      switch (availability) {
        case AvailabilityState.poweredOff:
          throw Exception('Bluetooth is turned off. Please enable Bluetooth.');
        case AvailabilityState.unauthorized:
          throw Exception('Bluetooth permission is not granted.');
        case AvailabilityState.unsupported:
          throw Exception('Bluetooth LE is not supported on this device.');
        case AvailabilityState.poweredOn:
          break;
        case AvailabilityState.unknown:
        case AvailabilityState.resetting:
          log('Bluetooth state is $availability; scanning anyway');
      }

      // A new scan gives every listed printer a fresh ~30 s to be seen.
      _bleMissedSyncs.clear();
      await _syncBleDevicesAndConnectionState(generation);
      if (!_isNativeBleScanCurrent(generation)) {
        return;
      }

      await _queueNativeBleScanOperation(() async {
        if (!_isNativeBleScanCurrent(generation)) {
          return;
        }
        await UniversalBle.stopScan();
        if (!_isNativeBleScanCurrent(generation)) {
          return;
        }

        // Subscribe before startScan: some native stacks report the first
        // advertisement before their start operation completes.
        final subscription = UniversalBle.scanStream.listen(
          (scanResult) async {
            if (!_isNativeBleScanCurrent(generation) ||
                !(scanResult.name?.isNotEmpty ?? false)) {
              return;
            }
            // Printers already listed get state from the connection listener;
            // only ask the platform about new ones.
            final isConnected =
                _findBlePrinter(scanResult.deviceId)?.isConnected ??
                await _isBleDeviceConnected(scanResult.deviceId);
            if (!_isNativeBleScanCurrent(generation)) {
              return;
            }
            _bleMissedSyncs.remove(scanResult.deviceId);
            _updateOrAddPrinter(
              Printer(
                address: scanResult.deviceId,
                name: scanResult.name,
                connectionType: ConnectionType.BLE,
                isConnected: isConnected,
                services: scanResult.services,
                serviceData: scanResult.serviceData,
                manufacturerDataList: scanResult.manufacturerDataList,
              ),
            );
          },
          onError: (Object error) {
            if (_isNativeBleScanCurrent(generation)) {
              log('BLE scan error: $error');
            }
          },
        );
        _bleSubscription = subscription;
        try {
          await UniversalBle.startScan(
            platformConfig: PlatformConfig(
              android: AndroidOptions(
                requestLocationPermission: androidUsesFineLocation,
              ),
            ),
          );
        } catch (_) {
          // A failed old start never cancels the replacement's subscription.
          if (identical(_bleSubscription, subscription)) {
            _bleSubscription = null;
            await subscription.cancel();
          }
          rethrow;
        }
        if (_isNativeBleScanCurrent(generation)) {
          log('Started BLE scan');
          _startBleStateSync(generation);
          sortDevices();
        }
      });
    } catch (e) {
      if (!_isNativeBleScanCurrent(generation)) {
        return;
      }
      log('Failed to start BLE scan: $e');
      rethrow;
    }
  }

  /// Update or add printer to the devices list
  void _updateOrAddPrinter(Printer printer) {
    final index = _devices.indexWhere(
      (device) =>
          device.connectionType == printer.connectionType &&
          device.address == printer.address,
    );
    var changed = true;
    if (index == -1) {
      _devices.add(printer);
    } else {
      final previous = _devices[index];
      changed =
          previous.name != printer.name ||
          previous.isConnected != printer.isConnected ||
          previous.vendorId != printer.vendorId ||
          previous.productId != printer.productId;
      // System-device and connection-state records carry no advertisement
      // payload, so keep the one the scan already resolved for this device.
      _devices[index] = Printer.mergeAdvertisementData(
        previous: previous,
        incoming: printer,
      );
    }
    if (printer.connectionType == ConnectionType.BLE &&
        (printer.address?.isNotEmpty ?? false)) {
      _ensureBleConnectionListener(
        printer.address!,
        fallbackName: printer.name,
      );
    }
    // Repeated advertisements would otherwise re-emit the list many times a
    // second per printer.
    if (changed) {
      sortDevices();
    }
  }

  Printer? _findBlePrinter(String deviceId) {
    for (final device in _devices) {
      if (device.connectionType == ConnectionType.BLE &&
          device.address == deviceId) {
        return device;
      }
    }
    return null;
  }

  Future<bool> _isBleDeviceConnected(String deviceId) async {
    if (kIsWeb && _webBleUncertain.contains(deviceId)) {
      return false;
    }
    try {
      return await UniversalBle.getConnectionState(deviceId) ==
          BleConnectionState.connected;
    } catch (e) {
      log('Failed to fetch BLE state for $deviceId: $e');
      return false;
    }
  }

  Future<void> _syncBleDevicesAndConnectionState(
    int generation, {
    bool prune = false,
  }) async {
    if (!_isNativeBleScanCurrent(generation) ||
        _nativeBleSyncInProgress == generation) {
      return;
    }
    _nativeBleSyncInProgress = generation;
    try {
      await _syncSystemBleDevices(generation);
      if (!_isNativeBleScanCurrent(generation)) {
        return;
      }
      await _syncKnownBleConnectionStates(nativeGeneration: generation);
      if (prune && _isNativeBleScanCurrent(generation)) {
        _pruneUnseenBlePrinters();
      }
    } finally {
      if (_nativeBleSyncInProgress == generation) {
        _nativeBleSyncInProgress = null;
      }
    }
  }

  /// Drops disconnected BLE printers that stopped advertising, such as ones
  /// that went out of range or were switched off.
  void _pruneUnseenBlePrinters() {
    final stale = <String>{};
    for (final device in _devices) {
      final address = device.address;
      if (device.connectionType != ConnectionType.BLE || address == null) {
        continue;
      }
      // A connected printer stops advertising, so it is never stale.
      final missed = device.isConnected == true
          ? 0
          : (_bleMissedSyncs[address] ?? 0) + 1;
      _bleMissedSyncs[address] = missed;
      if (missed > _bleMaxMissedSyncs) {
        stale.add(address);
      }
    }
    if (stale.isEmpty) {
      return;
    }
    _devices.removeWhere(
      (device) =>
          device.connectionType == ConnectionType.BLE &&
          stale.contains(device.address),
    );
    for (final address in stale) {
      _bleMissedSyncs.remove(address);
      unawaited(_bleConnectionSubscriptions.remove(address)?.cancel());
    }
    sortDevices();
  }

  Future<void> _syncSystemBleDevices(int generation) async {
    try {
      final systemDevices = await UniversalBle.getSystemDevices();
      for (final device in systemDevices) {
        if (!_isNativeBleScanCurrent(generation)) {
          return;
        }
        final deviceId = device.deviceId;
        if (deviceId.isEmpty) {
          continue;
        }
        final deviceName = _normalizeDeviceName(device.name);
        final isConnected = await _isBleDeviceConnected(deviceId);
        if (!_isNativeBleScanCurrent(generation)) {
          return;
        }
        _bleMissedSyncs.remove(deviceId);
        _updateOrAddPrinter(
          Printer(
            address: deviceId,
            name: deviceName,
            connectionType: ConnectionType.BLE,
            isConnected: isConnected,
          ),
        );
      }
    } catch (e) {
      log('Failed to synchronize system BLE devices: $e');
    }
  }

  Future<void> _syncKnownBleConnectionStates({int? nativeGeneration}) async {
    final bleDevices = _devices
        .where(
          (device) =>
              device.connectionType == ConnectionType.BLE &&
              (device.address?.isNotEmpty ?? false),
        )
        .toList(growable: false);

    for (final device in bleDevices) {
      if (nativeGeneration != null &&
          !_isNativeBleScanCurrent(nativeGeneration)) {
        return;
      }
      final isConnected =
          (!_isAutoWebBle(device.address) ||
              _bleWriteTargets.containsKey(device.address)) &&
          await _isBleDeviceConnected(device.address!);
      if (nativeGeneration != null &&
          !_isNativeBleScanCurrent(nativeGeneration)) {
        return;
      }
      if (device.isConnected != isConnected) {
        _updateOrAddPrinter(device.copyWith(isConnected: isConnected));
      }
    }
  }

  void _startBleStateSync(int generation) {
    _bleStateSyncTimer?.cancel();
    _bleStateSyncTimer = Timer.periodic(_bleStateSyncInterval, (_) {
      unawaited(_syncBleDevicesAndConnectionState(generation, prune: true));
    });
  }

  Future<void> _stopBleStateSync() async {
    _bleStateSyncTimer?.cancel();
    _bleStateSyncTimer = null;

    final subscriptions = _bleConnectionSubscriptions.values.toList();
    _bleConnectionSubscriptions.clear();
    for (final subscription in subscriptions) {
      await subscription.cancel();
    }
  }

  void _ensureBleConnectionListener(String deviceId, {String? fallbackName}) {
    if (_bleConnectionSubscriptions.containsKey(deviceId)) {
      return;
    }
    _bleConnectionSubscriptions[deviceId] =
        UniversalBle.connectionStream(deviceId).listen(
          (isConnected) {
            _updateBleConnectionState(
              deviceId,
              isConnected,
              fallbackName: fallbackName,
            );
          },
          onError: (Object error) {
            log('BLE connection stream error for $deviceId: $error');
          },
        );
  }

  void _updateBleConnectionState(
    String deviceId,
    bool isConnected, {
    String? fallbackName,
  }) {
    if (kIsWeb &&
        isConnected &&
        (_webBleUncertain.contains(deviceId) ||
            (_isAutoWebBle(deviceId) &&
                !_bleWriteTargets.containsKey(deviceId)))) {
      return;
    }
    if (!isConnected) {
      if (kIsWeb) {
        _webBleConnectionGenerations[deviceId] =
            (_webBleConnectionGenerations[deviceId] ?? 0) + 1;
      }
      // MTU and services must be negotiated again on the next connection.
      _bleWriteTargets.remove(deviceId);
      if (kIsWeb) {
        _webBleAcceptedTransfers.remove(deviceId);
      }
    }
    final index = _devices.indexWhere(
      (device) =>
          device.connectionType == ConnectionType.BLE &&
          device.address == deviceId,
    );

    if (index == -1) {
      _updateOrAddPrinter(
        Printer(
          address: deviceId,
          name: _normalizeDeviceName(fallbackName),
          connectionType: ConnectionType.BLE,
          isConnected: isConnected,
        ),
      );
      return;
    }

    final current = _devices[index];
    final normalizedFallbackName = _normalizeDeviceName(fallbackName);
    final resolvedName =
        _normalizeDeviceName(current.name) ??
        normalizedFallbackName ??
        current.name;

    if (current.isConnected == isConnected && current.name == resolvedName) {
      return;
    }

    _devices[index] = current.copyWith(
      isConnected: isConnected,
      name: resolvedName,
    );
    sortDevices();
  }

  String? _normalizeDeviceName(String? name) {
    final normalized = name?.trim();
    if (normalized == null || normalized.isEmpty) {
      return null;
    }
    return normalized;
  }

  /// Sort and filter devices
  void sortDevices() {
    _devices.removeWhere(
      (element) => element.name == null || element.name == '',
    );
    // remove items having same vendorId
    final seen = <String>{};
    _devices.retainWhere((element) {
      final uniqueKey = '${element.vendorId}_${element.address}';
      if (seen.contains(uniqueKey)) {
        return false; // Remove duplicate
      } else {
        seen.add(uniqueKey); // Mark as seen
        return true; // Keep
      }
    });
    _devicesStream.add(
      _devices.where((printer) {
        final type = printer.connectionType;
        if (type != null) {
          return _scanConnectionTypes.contains(type);
        }
        // Unknown system queues appear only when both queue transports are
        // requested; a USB-only or network-only scan never guesses their type.
        return printer.isSystemPrinter &&
            _scanConnectionTypes.contains(ConnectionType.USB) &&
            _scanConnectionTypes.contains(ConnectionType.NETWORK);
      }).toList(),
    );
  }

  /// Turn on Bluetooth (universal approach)
  Future<void> turnOnBluetooth() async {
    if (kIsWeb) {
      return;
    }
    try {
      // On some platforms, we might need to request user to enable Bluetooth
      final availability = await UniversalBle.getBluetoothAvailabilityState();
      if (availability == AvailabilityState.poweredOff) {
        await UniversalBle.enableBluetooth();
      }
    } catch (e) {
      log('Failed to turn on Bluetooth: $e');
    }
  }

  /// Whether Bluetooth is on: the current state first, then every change.
  Stream<bool> get isBleTurnedOnStream => _bleTurnedOnStates().distinct();

  Stream<bool> _bleTurnedOnStates() async* {
    yield await isBleTurnedOn();
    yield* UniversalBle.availabilityStream
        .map((state) => state == AvailabilityState.poweredOn)
        .handleError((Object e) => log('Bluetooth state stream error: $e'));
  }

  /// Check if Bluetooth is turned on
  Future<bool> isBleTurnedOn() async {
    try {
      final state = await UniversalBle.getBluetoothAvailabilityState();
      return state == AvailabilityState.poweredOn;
    } catch (e) {
      log('Failed to check Bluetooth state: $e');
      return false;
    }
  }
}
