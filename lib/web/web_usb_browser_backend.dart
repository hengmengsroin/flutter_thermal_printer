import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'web_usb_backend.dart';

// The WebUSB API (WICG IDL) is experimental and may not be in the stable
// package:web surface. Narrow typed JS bindings avoid a dependency on
// generated experimental browser APIs, and compile to JS and WebAssembly.
extension type _Usb(JSObject _) implements JSObject {
  external JSPromise<JSArray<_UsbDevice>> getDevices();
  external JSPromise<_UsbDevice> requestDevice(_UsbRequestOptions options);
  external void addEventListener(String event, JSFunction listener);
  external void removeEventListener(String event, JSFunction listener);
}

extension type _UsbRequestOptions._(JSObject _) implements JSObject {
  external factory _UsbRequestOptions({required JSArray<_UsbFilter> filters});
}

extension type _UsbFilter._(JSObject _) implements JSObject {
  external factory _UsbFilter({
    required int classCode,
    required int subclassCode,
    required int protocolCode,
  });
}

extension type _UsbConnectionEvent(JSObject _) implements JSObject {
  external _UsbDevice get device;
}

extension type _UsbDevice(JSObject _) implements JSObject {
  external int get vendorId;
  external int get productId;
  external String? get serialNumber;
  external String? get productName;
  external bool get opened;
  external _UsbConfiguration? get configuration;
  external JSArray<_UsbConfiguration> get configurations;

  external JSPromise<JSAny?> open();
  external JSPromise<JSAny?> selectConfiguration(int configuration);
  external JSPromise<JSAny?> claimInterface(int interfaceNumber);
  external JSPromise<JSAny?> selectAlternateInterface(
    int interfaceNumber,
    int alternateSetting,
  );
  external JSPromise<_UsbOutResult> transferOut(
    int endpoint,
    JSUint8Array bytes,
  );
  external JSPromise<JSAny?> releaseInterface(int interfaceNumber);
  external JSPromise<JSAny?> close();
}

extension type _UsbConfiguration(JSObject _) implements JSObject {
  external int get configurationValue;
  external JSArray<_UsbInterface> get interfaces;
}

extension type _UsbInterface(JSObject _) implements JSObject {
  external int get interfaceNumber;
  external _UsbAlternate get alternate;
  external JSArray<_UsbAlternate> get alternates;
}

extension type _UsbAlternate(JSObject _) implements JSObject {
  external int get alternateSetting;
  external int get interfaceClass;
  external int get interfaceSubclass;
  external int get interfaceProtocol;
  external JSArray<_UsbEndpoint> get endpoints;
}

extension type _UsbEndpoint(JSObject _) implements JSObject {
  external int get endpointNumber;
  external String get direction;
  external String get type;
}

extension type _UsbOutResult(JSObject _) implements JSObject {
  external String get status;
  external int get bytesWritten;
}

@JS('WeakMap')
extension type _DeviceIdentities._(JSObject _) implements JSObject {
  external factory _DeviceIdentities();
  @JS('get')
  external JSString? lookup(JSObject device);
  @JS('set')
  external void remember(JSObject device, JSString value);
}

/// Browser backend. The only chooser filter is standard USB printer class
/// (7), subclass 1, raw protocols 1/2. Vendor-specific, multiplexed and IPP
/// interfaces remain intentionally unsupported.
class WebUsbBrowserBackend implements WebUsbBackend {
  WebUsbBrowserBackend() {
    final usb = _usb;
    if (usb != null) {
      _identities = _DeviceIdentities();
      _listener = ((_UsbConnectionEvent event) {
        _disconnected.add(_identity(event.device));
      }).toJS;
      _listeningUsb = usb;
      usb.addEventListener('disconnect', _listener!);
    }
    _disconnected.onCancel = () {
      final listener = _listener;
      if (listener != null) {
        _listeningUsb?.removeEventListener('disconnect', listener);
        _listener = null;
      }
    };
  }

  final StreamController<String> _disconnected =
      StreamController<String>.broadcast(sync: true);
  _DeviceIdentities? _identities;
  _Usb? _listeningUsb;
  JSFunction? _listener;
  int _sequence = 0;

  static _Usb? get _usb {
    try {
      final secure = globalContext.getProperty<JSBoolean?>(
        'isSecureContext'.toJS,
      );
      if (secure?.toDart != true) {
        return null;
      }
      final navigator = globalContext.getProperty<JSObject?>('navigator'.toJS);
      final usb = navigator?.getProperty<JSObject?>('usb'.toJS);
      return usb == null ? null : _Usb(usb);
    } catch (_) {
      return null;
    }
  }

  @override
  bool get isSupported => _usb != null;

  @override
  Stream<String> get disconnectedDevices => _disconnected.stream;

  String _identity(_UsbDevice device) {
    final identities = _identities ??= _DeviceIdentities();
    final existing = identities.lookup(device);
    if (existing != null) {
      return existing.toDart;
    }
    final value = (++_sequence).toString();
    identities.remember(device, value.toJS);
    return value;
  }

  WebUsbDevice _wrap(_UsbDevice device) =>
      _BrowserDevice(device, _identity(device));

  @override
  Future<List<WebUsbDevice>> getDevices() async {
    final usb = _usb;
    if (usb == null) {
      return const [];
    }
    final devices = await usb.getDevices().toDart;
    return devices.toDart.map(_wrap).toList();
  }

  @override
  Future<WebUsbDevice?> requestPrinter() async {
    final usb = _usb;
    if (usb == null) {
      throw UnsupportedError('WebUSB unavailable in this browser/context.');
    }
    try {
      // requestDevice is the first asynchronous invocation. No previous
      // permission enquiry or queue consumes transient user activation.
      final device = await usb
          .requestDevice(
            _UsbRequestOptions(
              filters: [
                _UsbFilter(classCode: 0x07, subclassCode: 1, protocolCode: 1),
                _UsbFilter(classCode: 0x07, subclassCode: 1, protocolCode: 2),
              ].toJS,
            ),
          )
          .toDart;
      return _wrap(device);
    } catch (error) {
      // The WebUSB specification uses NotFoundError for a cancelled/no device
      // chooser. SecurityError/other errors remain visible to the caller.
      if (RegExp(r'\bNotFoundError\b').hasMatch(error.toString())) {
        return null;
      }
      rethrow;
    }
  }
}

class _BrowserDevice implements WebUsbDevice {
  _BrowserDevice(this._device, this.identity);

  final _UsbDevice _device;

  @override
  final String identity;

  @override
  int get vendorId => _device.vendorId;

  @override
  int get productId => _device.productId;

  @override
  String? get serialNumber => _device.serialNumber;

  @override
  String? get productName => _device.productName;

  @override
  bool get opened => _device.opened;

  @override
  int? get configurationValue => _device.configuration?.configurationValue;

  @override
  List<WebUsbAlternate> get alternates => [
    for (final config in _device.configurations.toDart)
      for (final iface in config.interfaces.toDart)
        for (final alternate in iface.alternates.toDart)
          WebUsbAlternate(
            configurationValue: config.configurationValue,
            interfaceNumber: iface.interfaceNumber,
            alternateSetting: alternate.alternateSetting,
            interfaceClass: alternate.interfaceClass,
            interfaceSubclass: alternate.interfaceSubclass,
            interfaceProtocol: alternate.interfaceProtocol,
            endpoints: [
              for (final endpoint in alternate.endpoints.toDart)
                WebUsbEndpoint(
                  endpoint.endpointNumber,
                  endpoint.direction,
                  endpoint.type,
                ),
            ],
          ),
  ];

  @override
  int? activeAlternate(int interfaceNumber) {
    final config = _device.configuration;
    if (config == null) {
      return null;
    }
    for (final iface in config.interfaces.toDart) {
      if (iface.interfaceNumber == interfaceNumber) {
        return iface.alternate.alternateSetting;
      }
    }
    return null;
  }

  @override
  Future<void> open() async {
    await _device.open().toDart;
  }

  @override
  Future<void> selectConfiguration(int value) async {
    await _device.selectConfiguration(value).toDart;
  }

  @override
  Future<void> claimInterface(int number) async {
    await _device.claimInterface(number).toDart;
  }

  @override
  Future<void> selectAlternateInterface(int number, int alternate) async {
    await _device.selectAlternateInterface(number, alternate).toDart;
  }

  @override
  Future<WebUsbTransferResult> transferOut(
    int endpoint,
    Uint8List bytes,
  ) async {
    final result = await _device.transferOut(endpoint, bytes.toJS).toDart;
    return WebUsbTransferResult(result.status, result.bytesWritten);
  }

  @override
  Future<void> releaseInterface(int number) async {
    await _device.releaseInterface(number).toDart;
  }

  @override
  Future<void> close() async {
    await _device.close().toDart;
  }
}
