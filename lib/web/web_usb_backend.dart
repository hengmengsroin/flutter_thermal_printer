import 'dart:typed_data';

/// A flattened descriptor; a WebUSB printer interface must have a single
/// bulk OUT endpoint. The browser still decides whether it can be claimed.
class WebUsbAlternate {
  const WebUsbAlternate({
    required this.configurationValue,
    required this.interfaceNumber,
    required this.alternateSetting,
    required this.interfaceClass,
    required this.interfaceSubclass,
    required this.interfaceProtocol,
    required this.endpoints,
  });

  final int configurationValue;
  final int interfaceNumber;
  final int alternateSetting;
  final int interfaceClass;
  final int interfaceSubclass;
  final int interfaceProtocol;
  final List<WebUsbEndpoint> endpoints;
}

class WebUsbEndpoint {
  const WebUsbEndpoint(this.number, this.direction, this.type);

  final int number;
  final String direction;
  final String type;
}

class WebUsbTransferResult {
  const WebUsbTransferResult(this.status, this.bytesWritten);

  final String status;
  final int bytesWritten;
}

/// Internal browser boundary, injectable for deterministic transport tests.
abstract interface class WebUsbDevice {
  /// Unique only for this browser object/session, not a device serial number.
  String get identity;
  int get vendorId;
  int get productId;
  String? get serialNumber;
  String? get productName;
  bool get opened;
  int? get configurationValue;
  List<WebUsbAlternate> get alternates;
  int? activeAlternate(int interfaceNumber);

  Future<void> open();
  Future<void> selectConfiguration(int value);
  Future<void> claimInterface(int number);
  Future<void> selectAlternateInterface(int number, int alternate);
  Future<WebUsbTransferResult> transferOut(int endpoint, Uint8List bytes);
  Future<void> releaseInterface(int number);
  Future<void> close();
}

abstract interface class WebUsbBackend {
  bool get isSupported;
  Stream<String> get disconnectedDevices;
  Future<List<WebUsbDevice>> getDevices();

  /// Must invoke the actual browser chooser immediately, not after a queue,
  /// timer or another asynchronous platform operation. Null means cancellation.
  Future<WebUsbDevice?> requestPrinter();
}
