import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import '../utils/printer.dart';
import 'web_usb_backend.dart';

typedef _Target = ({
  int configuration,
  int interfaceNumber,
  int alternate,
  int endpoint,
});

class _Session {
  _Session(this.device, this.target);

  final WebUsbDevice device;
  final _Target target;
  bool alive = true;
  bool closing = false;
}

/// WebUSB printer-class transport. Raw bytes are accepted only for a claimed,
/// unambiguous printer-class bulk OUT interface; this is not an OS print spooler.
class WebUsbTransport {
  WebUsbTransport(
    this._backend, {
    Duration operationTimeout = const Duration(seconds: 10),
    Duration jobTimeout = const Duration(seconds: 60),
    int chunkSize = 16 * 1024,
    int maxJobBytes = 8 * 1024 * 1024,
  }) : _operationTimeout = operationTimeout,
       _jobTimeout = jobTimeout,
       _chunkSize = chunkSize,
       _maxJobBytes = maxJobBytes {
    if (operationTimeout <= Duration.zero ||
        jobTimeout <= Duration.zero ||
        chunkSize <= 0 ||
        chunkSize > 64 * 1024 ||
        maxJobBytes < 1) {
      throw ArgumentError('Invalid WebUSB transfer limits.');
    }
    _disconnectSubscription = _backend.disconnectedDevices.listen(
      _onDisconnect,
    );
  }

  final WebUsbBackend _backend;
  final Duration _operationTimeout;
  final Duration _jobTimeout;
  final int _chunkSize;
  final int _maxJobBytes;
  final String _nonce = List.generate(
    4,
    (_) => Random.secure().nextInt(1 << 30).toRadixString(36),
  ).join('-');

  int _sequence = 0;
  bool _disposed = false;
  bool _chooserActive = false;
  Future<void> _tail = Future.value();
  late final StreamSubscription<String> _disconnectSubscription;

  final Map<String, WebUsbDevice> _authorized = {};
  final Map<String, String> _sessionAddresses = {};
  final Set<String> _ambiguousSerials = {};
  final Set<String> _quarantined = {};
  final Set<String> _cleanupUncertain = {};
  final Map<String, _Session> _sessions = {};

  bool get isSupported => !_disposed && _backend.isSupported;

  Future<T> _serial<T>(Future<T> Function() action) {
    final next = _tail.then((_) => action());
    // A rejected operation must not poison unrelated queued work.
    _tail = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  _Target? _target(WebUsbDevice device) {
    final targets = <_Target>{};
    for (final alternate in device.alternates) {
      // USB-IF printer class 07/subclass 01, protocols 01 and 02 are
      // conventional raw unidirectional/bidirectional printing. Protocol 03
      // (1284.4), 04 (IPP-over-USB) and vendor-specific interfaces are not
      // raw byte destinations and must not receive arbitrary printer jobs.
      if (alternate.interfaceClass != 0x07 ||
          alternate.interfaceSubclass != 1 ||
          (alternate.interfaceProtocol != 1 &&
              alternate.interfaceProtocol != 2)) {
        continue;
      }
      final outputs = alternate.endpoints
          .where((e) => e.direction == 'out' && e.type == 'bulk')
          .toList();
      if (outputs.length != 1) {
        continue;
      }
      final endpoint = outputs.single.number;
      if (alternate.configurationValue < 1 ||
          alternate.configurationValue > 255 ||
          alternate.interfaceNumber < 0 ||
          alternate.interfaceNumber > 255 ||
          alternate.alternateSetting < 0 ||
          alternate.alternateSetting > 255 ||
          endpoint < 1 ||
          endpoint > 15) {
        continue;
      }
      targets.add((
        configuration: alternate.configurationValue,
        interfaceNumber: alternate.interfaceNumber,
        alternate: alternate.alternateSetting,
        endpoint: endpoint,
      ));
    }
    // Prefer the selected configuration. A single printer data interface
    // may expose several standard alternates; preserve the current one or
    // select its unambiguous default (0). Never guess between interfaces.
    final active = targets
        .where((t) => t.configuration == device.configurationValue)
        .toList();
    final candidates = active.isEmpty ? targets.toList() : active;
    if (candidates.length == 1) {
      return candidates.single;
    }
    if (candidates.isEmpty ||
        candidates
                .map((t) => (t.configuration, t.interfaceNumber))
                .toSet()
                .length !=
            1) {
      return null;
    }
    final current = active.isEmpty
        ? null
        : device.activeAlternate(candidates.first.interfaceNumber);
    final preferred = candidates.where((t) => t.alternate == (current ?? 0));
    return preferred.length == 1 ? preferred.single : null;
  }

  String? _serialAddress(WebUsbDevice device) {
    final serial = device.serialNumber;
    if (serial == null || serial.trim().isEmpty) {
      return null;
    }
    return 'webusb:${device.vendorId}:${device.productId}:serial:'
        '${Uri.encodeComponent(serial)}';
  }

  String _address(WebUsbDevice device) {
    final serial = _serialAddress(device);
    if (serial != null && !_ambiguousSerials.contains(serial)) {
      return serial;
    }
    return _sessionAddresses.putIfAbsent(
      device.identity,
      () =>
          'webusb:${device.vendorId}:${device.productId}:session:'
          '$_nonce:${++_sequence}',
    );
  }

  Printer _printer(String address, WebUsbDevice device) => Printer(
    address: address,
    name: device.productName?.trim().isNotEmpty == true
        ? device.productName
        : 'USB printer',
    connectionType: ConnectionType.USB,
    vendorId: device.vendorId.toString(),
    productId: device.productId.toString(),
    isConnected: _connected(_sessions[address]),
  );

  bool _connected(_Session? session) =>
      session != null &&
      session.alive &&
      !session.closing &&
      session.device.opened &&
      !_quarantined.contains(session.device.identity);

  bool _isWebPrinter(Printer printer) =>
      printer.connectionType == ConnectionType.USB &&
      !printer.isSystemPrinter &&
      (printer.address?.startsWith('webusb:') ?? false);

  bool _matches(Printer printer, WebUsbDevice device) =>
      printer.vendorId == device.vendorId.toString() &&
      printer.productId == device.productId.toString();

  /// Reconciles only devices already authorized and currently visible. Serial
  /// collisions permanently disable persistent addresses for those devices in
  /// this session; retrying a stale address never falls back to vendor/product.
  Future<void> _refresh() async {
    final devices = await _backend.getDevices().timeout(_operationTimeout);
    if (_disposed) {
      return;
    }
    final visible = <String, WebUsbDevice>{};
    final counts = <String, Set<String>>{};
    for (final device in devices) {
      final serial = _serialAddress(device);
      if (serial != null) {
        counts.putIfAbsent(serial, () => {}).add(device.identity);
      }
    }
    for (final entry in counts.entries) {
      if (entry.value.length > 1) {
        _ambiguousSerials.add(entry.key);
      }
    }
    for (final device in devices) {
      if (_target(device) != null) {
        visible[_address(device)] = device;
      }
    }

    for (final entry in _sessions.entries.toList()) {
      final session = entry.value;
      if (visible[entry.key]?.identity != session.device.identity ||
          !session.device.opened) {
        _sessions.remove(entry.key);
        session.alive = false;
        await _safeClose(session.device, session.target.interfaceNumber);
      }
    }
    _authorized
      ..clear()
      ..addAll(visible);
    final visibleTokens = visible.values.map((d) => d.identity).toSet();
    _sessionAddresses.removeWhere((token, _) => !visibleTokens.contains(token));
  }

  /// Previously-authorized printer-class devices only. Never shows a chooser.
  Future<List<Printer>> getPrinters() {
    if (!isSupported) {
      return Future.value(const []);
    }
    return _serial(() async {
      await _refresh();
      if (_disposed) {
        return <Printer>[];
      }
      return [
        for (final entry in _authorized.entries)
          _printer(entry.key, entry.value),
      ];
    });
  }

  /// Explicit user-gesture action. No implicit chooser in scan/connect/print.
  Future<Printer?> requestPrinter() async {
    if (!isSupported) {
      throw UnsupportedError(
        'WebUSB requires a supported browser and a secure context.',
      );
    }
    if (_chooserActive) {
      throw StateError('A WebUSB printer chooser is already active.');
    }
    _chooserActive = true;
    try {
      // This expression invokes requestDevice before our first await.
      final selected = await _backend.requestPrinter();
      if (selected == null || _disposed) {
        return null;
      }
      return await _serial(() async {
        await _refresh();
        for (final entry in _authorized.entries) {
          if (entry.value.identity == selected.identity) {
            return _printer(entry.key, entry.value);
          }
        }
        throw UnsupportedError(
          'Selected device has no unambiguous printer-class bulk OUT interface.',
        );
      });
    } finally {
      _chooserActive = false;
    }
  }

  /// Returns false rather than claiming arbitrary USB interfaces or
  /// reopening a device already opened by another application component.
  Future<bool> connect(Printer printer) {
    if (!isSupported || !_isWebPrinter(printer)) {
      return Future.value(false);
    }
    return _serial(() async {
      final address = printer.address!;
      try {
        await _refresh();
      } catch (_) {
        return false;
      }
      if (_disposed) {
        return false;
      }
      final existing = _sessions[address];
      if (_connected(existing) && _matches(printer, existing!.device)) {
        return true;
      }
      if (existing != null) {
        return false;
      }
      final device = _authorized[address];
      if (device == null ||
          !_matches(printer, device) ||
          _quarantined.contains(device.identity) ||
          device.opened) {
        return false;
      }
      final target = _target(device);
      if (target == null) {
        return false;
      }

      int? claimed;
      var owned = false;
      try {
        await _timed(device, device.open(), opening: true);
        owned = true;
        if (device.configurationValue != target.configuration) {
          await _timed(
            device,
            device.selectConfiguration(target.configuration),
          );
        }
        await _timed(device, device.claimInterface(target.interfaceNumber));
        claimed = target.interfaceNumber;
        if (device.activeAlternate(target.interfaceNumber) !=
            target.alternate) {
          await _timed(
            device,
            device.selectAlternateInterface(
              target.interfaceNumber,
              target.alternate,
            ),
            claimed: claimed,
          );
        }
        if (!device.opened ||
            _disposed ||
            _authorized[address]?.identity != device.identity) {
          await _safeClose(device, claimed);
          return false;
        }
        _sessions[address] = _Session(device, target);
        return true;
      } catch (_) {
        if (owned) {
          await _safeClose(device, claimed);
        }
        return false;
      }
    });
  }

  Future<bool> isConnected(Printer printer) async =>
      isSupported &&
      _isWebPrinter(printer) &&
      _connected(_sessions[printer.address]) &&
      _matches(printer, _sessions[printer.address]!.device);

  /// Queues a complete job, not individual interleavable chunks. False means
  /// the job was not fully accepted; partial delivery is uncertain and is
  /// never automatically retried. The caller must explicitly reconnect.
  Future<bool> printData(Printer printer, List<int> bytes) {
    if (!isSupported ||
        !_isWebPrinter(printer) ||
        bytes.isEmpty ||
        bytes.length > _maxJobBytes ||
        bytes.any((b) => b < 0 || b > 255)) {
      return Future.value(false);
    }
    final address = printer.address!;
    final session = _sessions[address];
    if (session == null ||
        !_connected(session) ||
        !_matches(printer, session.device)) {
      return Future.value(false);
    }
    // Freeze caller-owned bytes and the connection before queueing.
    final payload = Uint8List.fromList(bytes);
    return _serial(() async {
      if (!_connected(session) || !identical(_sessions[address], session)) {
        return false;
      }
      final elapsed = Stopwatch()..start();
      try {
        for (var offset = 0; offset < payload.length; offset += _chunkSize) {
          final remaining = _jobTimeout - elapsed.elapsed;
          if (!_connected(session) ||
              !identical(_sessions[address], session) ||
              remaining <= Duration.zero) {
            throw StateError('WebUSB job was interrupted.');
          }
          final end = min(offset + _chunkSize, payload.length);
          final chunk = Uint8List.sublistView(payload, offset, end);
          final transfer = await _timed(
            session.device,
            session.device.transferOut(session.target.endpoint, chunk),
            claimed: session.target.interfaceNumber,
            timeout: remaining < _operationTimeout
                ? remaining
                : _operationTimeout,
          );
          if (transfer.status != 'ok' ||
              transfer.bytesWritten != chunk.length) {
            throw StateError('WebUSB did not accept the complete transfer.');
          }
        }
        if (_connected(session) && identical(_sessions[address], session)) {
          return true;
        }
      } catch (_) {
        // Browser errors can happen after a physical write. No retry, no
        // resend, and no further queued jobs on this session.
      }
      await _invalidate(address, session);
      return false;
    });
  }

  /// A timed-out browser Promise cannot be cancelled by Dart. Fence it
  /// until it settles and the device is closed; no later print can reuse it.
  Future<T> _timed<T>(
    WebUsbDevice device,
    Future<T> pending, {
    int? claimed,
    Duration? timeout,
    bool opening = false,
  }) async {
    try {
      return await pending.timeout(timeout ?? _operationTimeout);
    } on TimeoutException {
      _quarantined.add(device.identity);
      unawaited(
        pending
            .then((_) => true, onError: (Object _, StackTrace _) => false)
            .then(
              (succeeded) => _serial(() async {
                // A rejected open did not establish ownership. Do not close a
                // device opened by another component in that race.
                if ((!opening || succeeded) &&
                    !await _safeClose(device, claimed)) {
                  return;
                }
                if (!_cleanupUncertain.contains(device.identity)) {
                  _quarantined.remove(device.identity);
                }
              }),
            ),
      );
      rethrow;
    }
  }

  Future<bool> _safeClose(WebUsbDevice device, int? claimed) async {
    try {
      if (claimed != null && device.opened) {
        await device.releaseInterface(claimed).timeout(_operationTimeout);
      }
    } on TimeoutException {
      _quarantined.add(device.identity);
      _cleanupUncertain.add(device.identity);
    } catch (_) {
      // Still close an owned device even if release fails.
    }
    try {
      if (device.opened) {
        await device.close().timeout(_operationTimeout);
      }
      return !device.opened;
    } catch (_) {
      _quarantined.add(device.identity);
      _cleanupUncertain.add(device.identity);
      return false;
    }
  }

  Future<void> _invalidate(String address, _Session session) async {
    // A stale queued disconnect must never close a replacement connection.
    if (!identical(_sessions[address], session)) {
      return;
    }
    session.alive = false;
    _sessions.remove(address);
    await _safeClose(session.device, session.target.interfaceNumber);
  }

  Future<void> disconnect(Printer printer) {
    if (!_isWebPrinter(printer)) {
      return Future.value();
    }
    final address = printer.address!;
    final session = _sessions[address];
    if (session == null || !_matches(printer, session.device)) {
      return Future.value();
    }
    session.closing = true;
    return _serial(() => _invalidate(address, session));
  }

  void _onDisconnect(String identity) {
    _authorized.removeWhere((_, d) => d.identity == identity);
    _sessionAddresses.remove(identity);
    for (final entry in _sessions.entries.toList()) {
      if (entry.value.device.identity == identity) {
        entry.value.alive = false;
        _sessions.remove(entry.key);
      }
    }
  }

  /// Releases owned claims and permanently stops this adapter instance.
  Future<void> dispose() {
    _disposed = true;
    for (final session in _sessions.values) {
      session.closing = true;
    }
    return _serial(() async {
      for (final entry in _sessions.entries.toList()) {
        await _invalidate(entry.key, entry.value);
      }
      _authorized.clear();
      _sessionAddresses.clear();
      await _disconnectSubscription.cancel();
    });
  }
}
