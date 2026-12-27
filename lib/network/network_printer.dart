import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;

import 'network_print_result.dart';

/// Optimized network thermal printer with improved connection management
class FlutterThermalPrinterNetwork {
  /// [timeout] bounds connecting. [writeTimeout] bounds handing a ticket to
  /// the network; a printer that stops reading fails the print after it.
  FlutterThermalPrinterNetwork(
    String host, {
    int port = 9100,
    Duration timeout = const Duration(seconds: 5),
    Duration writeTimeout = const Duration(seconds: 30),
  }) : _host = host,
       _port = port,
       _timeout = timeout,
       _writeTimeout = writeTimeout;
  final String _host;
  final int _port;
  final Duration _timeout;
  final Duration _writeTimeout;

  bool _isConnected = false;
  Socket? _socket;

  /// Connect to network printer with improved error handling
  Future<NetworkPrintResult> connect({Duration? timeout}) async {
    if (kIsWeb) {
      return NetworkPrintResult.unsupported;
    }
    if (_isConnected && _socket != null) {
      return NetworkPrintResult.success;
    }

    try {
      _socket = await Socket.connect(
        _host,
        _port,
        timeout: timeout ?? _timeout,
      );
      _isConnected = true;
      return NetworkPrintResult.success;
    } on SocketException catch (e) {
      _isConnected = false;
      // Dart reports a connect timeout without an OS error; refused,
      // unreachable and unknown hosts carry one.
      return e.osError == null
          ? NetworkPrintResult.timeout
          : NetworkPrintResult.printerConnected;
    } catch (e) {
      _isConnected = false;
      return NetworkPrintResult.timeout;
    }
  }

  Future<void> _printQueue = Future<void>.value();

  /// Print data with automatic connection management. Tickets sent to one
  /// instance print one after another, never interleaved.
  Future<NetworkPrintResult> printTicket(
    List<int> data, {
    bool isDisconnect = true,
  }) {
    if (kIsWeb) {
      return Future.value(NetworkPrintResult.unsupported);
    }
    final job = _printQueue.then(
      (_) => _printTicket(data, isDisconnect: isDisconnect),
    );
    _printQueue = job.then<void>((_) {}, onError: (_) {});
    return job;
  }

  Future<NetworkPrintResult> _printTicket(
    List<int> data, {
    required bool isDisconnect,
  }) async {
    try {
      if (!_isConnected || _socket == null) {
        final connectResult = await connect();
        if (connectResult != NetworkPrintResult.success) {
          return connectResult;
        }
      }

      _socket!.add(data);
      await _socket!.flush().timeout(_writeTimeout);

      if (isDisconnect) {
        await disconnect();
      }

      return NetworkPrintResult.success;
    } on TimeoutException {
      _drop();
      return NetworkPrintResult.timeout;
    } catch (e) {
      // The socket is dead, so the next print must reconnect.
      _drop();
      return NetworkPrintResult.printerConnected;
    }
  }

  void _drop() {
    _socket?.destroy();
    _socket = null;
    _isConnected = false;
  }

  /// Disconnect with proper resource cleanup
  Future<NetworkPrintResult> disconnect({Duration? timeout}) async {
    final socket = _socket;
    _socket = null;
    _isConnected = false;
    try {
      if (socket != null) {
        await socket.flush().timeout(_writeTimeout);
        await socket.close().timeout(_writeTimeout);
      }

      if (timeout != null) {
        await Future<void>.delayed(timeout);
      }

      return NetworkPrintResult.success;
    } catch (e) {
      return NetworkPrintResult.success; // Still consider it successful cleanup
    } finally {
      // Socket.close closes only the sending half. A printer may leave its
      // receiving connection open indefinitely. Dispose both halves after the
      // graceful flush/close, even if cleanup timed out. Do not touch a newer
      // socket if the caller connected again while this one was closing.
      socket?.destroy();
    }
  }

  /// Check if currently connected
  bool get isConnected => _isConnected && _socket != null;

  /// Get connection info
  String get connectionInfo => '$_host:$_port';
}
