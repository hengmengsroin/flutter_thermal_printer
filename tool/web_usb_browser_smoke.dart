import 'dart:js_interop';
import 'dart:typed_data';
import 'package:flutter_thermal_printer/web/web_usb_browser_backend.dart';

@JS('reportResult')
external void reportResult(String value);

@JS('mockDisconnect')
external void mockDisconnect();

void check(bool ok, String message) {
  if (!ok) {
    throw StateError(message);
  }
}

Future<void> main() async {
  try {
    final backend = WebUsbBrowserBackend();
    check(backend.isSupported, 'supported in mock secure context');
    final d = (await backend.getDevices()).single;
    check(d.vendorId == 123 && d.productId == 456, 'descriptor');
    check(d.serialNumber == 'serial' && !d.opened, 'identity state');
    check(
      (await backend.getDevices()).single.identity == d.identity,
      'WeakMap identity',
    );
    final chosen = await backend.requestPrinter();
    check(chosen?.identity == d.identity, 'explicit chooser');
    check(await backend.requestPrinter() == null, 'cancel chooser');
    check(
      d.alternates.single.interfaceSubclass == 1 &&
          d.alternates.single.interfaceProtocol == 2,
      'raw printer class',
    );
    check(d.alternates.single.endpoints.single.number == 4, 'bulk endpoint');
    await d.open();
    await d.selectConfiguration(2);
    await d.claimInterface(5);
    await d.selectAlternateInterface(5, 1);
    check(
      d.opened && d.configurationValue == 2 && d.activeAlternate(5) == 1,
      'claimed state',
    );
    final transfer = await d.transferOut(4, Uint8List.fromList([0, 13, 255]));
    check(
      transfer.status == 'ok' && transfer.bytesWritten == 3,
      'actual JS transfer result',
    );
    await d.releaseInterface(5);
    await d.close();
    check(!d.opened, 'close');
    final event = backend.disconnectedDevices.first;
    mockDisconnect();
    check(await event == d.identity, 'disconnect notification');
    reportResult(
      'PASS: JS backend mock discovery, identity, chooser/cancel, descriptors, claim/alternate, binary transfer and detach',
    );
  } catch (e) {
    reportResult('FAIL: $e');
  }
}
