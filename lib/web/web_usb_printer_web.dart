import 'web_usb_browser_backend.dart';
import 'web_usb_transport.dart';

class WebUsbPrinterTransport extends WebUsbTransport {
  WebUsbPrinterTransport._() : super(WebUsbBrowserBackend());

  static final WebUsbPrinterTransport instance = WebUsbPrinterTransport._();
}
