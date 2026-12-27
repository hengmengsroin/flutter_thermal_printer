import 'web_usb_backend.dart';
import 'web_usb_transport.dart';

class WebUsbPrinterTransport extends WebUsbTransport {
  WebUsbPrinterTransport._() : super(_UnsupportedBackend());

  static final WebUsbPrinterTransport instance = WebUsbPrinterTransport._();
}

class _UnsupportedBackend implements WebUsbBackend {
  @override
  bool get isSupported => false;

  @override
  Stream<String> get disconnectedDevices => const Stream.empty();

  @override
  Future<List<WebUsbDevice>> getDevices() async => const [];

  @override
  Future<WebUsbDevice?> requestPrinter() async {
    throw UnsupportedError('WebUSB is unavailable on this platform.');
  }
}
