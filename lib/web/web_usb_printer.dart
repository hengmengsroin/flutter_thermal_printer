/// WebUSB transport is available only on the browser; importing the package
/// on a native Dart/Flutter target never loads JS interop.
library;

export 'web_usb_printer_stub.dart'
    if (dart.library.js_interop) 'web_usb_printer_web.dart';
