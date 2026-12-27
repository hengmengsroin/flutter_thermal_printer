@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_thermal_printer/flutter_thermal_printer.dart';

@JS('Reflect.deleteProperty')
external JSBoolean _deleteProperty(JSObject object, JSString key);

@JS('Object.defineProperty')
external JSObject _defineProperty(
  JSObject object,
  JSString key,
  JSObject descriptor,
);

JSObject _object(Map<String, Object?> properties) =>
    properties.jsify()! as JSObject;

JSPromise<JSAny?> _done([JSAny? value]) => Future<JSAny?>.value(value).toJS;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'public API selects, connects, prints and disconnects approved USB only',
    () async {
      final navigator = globalContext.getProperty<JSObject>('navigator'.toJS);
      final endpoint = _object({
        'endpointNumber': 4,
        'direction': 'out',
        'type': 'bulk',
      });
      final alternate = _object({
        'alternateSetting': 0,
        'interfaceClass': 7,
        'interfaceSubclass': 1,
        'interfaceProtocol': 2,
        'endpoints': [endpoint].toJS,
      });
      final interface = _object({
        'interfaceNumber': 5,
        'alternate': alternate,
        'alternates': [alternate].toJS,
      });
      final configuration = _object({
        'configurationValue': 2,
        'interfaces': [interface].toJS,
      });
      final device = _object({
        'vendorId': 123,
        'productId': 456,
        'serialNumber': 'browser-test',
        'productName': 'Browser test printer',
        'opened': false,
        'configurations': [configuration].toJS,
        'configuration': null,
      });
      var chooserCalls = 0;
      var authorized = false;
      var claims = 0;
      var releases = 0;
      final writes = <List<int>>[];

      device
        ..setProperty(
          'open'.toJS,
          (() {
            device.setProperty('opened'.toJS, true.toJS);
            return _done();
          }).toJS,
        )
        ..setProperty(
          'selectConfiguration'.toJS,
          ((JSNumber number) {
            expect(number.toDartInt, 2);
            device.setProperty('configuration'.toJS, configuration);
            return _done();
          }).toJS,
        )
        ..setProperty(
          'claimInterface'.toJS,
          ((JSNumber number) {
            expect(number.toDartInt, 5);
            claims++;
            return _done();
          }).toJS,
        )
        ..setProperty(
          'selectAlternateInterface'.toJS,
          ((JSNumber number, JSNumber setting) {
            expect(number.toDartInt, 5);
            expect(setting.toDartInt, 0);
            return _done();
          }).toJS,
        )
        ..setProperty(
          'transferOut'.toJS,
          ((JSNumber endpoint, JSUint8Array data) {
            expect(endpoint.toDartInt, 4);
            writes.add(data.toDart.toList());
            return _done(
              _object({'status': 'ok', 'bytesWritten': data.toDart.length}),
            );
          }).toJS,
        )
        ..setProperty(
          'releaseInterface'.toJS,
          ((JSNumber number) {
            expect(number.toDartInt, 5);
            releases++;
            return _done();
          }).toJS,
        )
        ..setProperty(
          'close'.toJS,
          (() {
            device.setProperty('opened'.toJS, false.toJS);
            return _done();
          }).toJS,
        );
      final usb = _object({
        'getDevices': (() => _done(
          (authorized ? <JSObject>[device] : <JSObject>[]).toJS,
        )).toJS,
        'requestDevice': ((JSObject options) {
          chooserCalls++;
          authorized = true;
          return _done(device);
        }).toJS,
        'addEventListener': ((JSString _, JSFunction _) {}).toJS,
        'removeEventListener': ((JSString _, JSFunction _) {}).toJS,
      });
      _defineProperty(
        navigator,
        'usb'.toJS,
        _object({'value': usb, 'configurable': true}),
      );
      final thermal = FlutterThermalPrinter.instance;
      try {
        expect(thermal.isWebUsbSupported, isTrue);
        await thermal.getPrinters(connectionTypes: [ConnectionType.USB]);
        expect(chooserCalls, 0);
        final printer = (await thermal.requestWebUsbPrinter())!;
        expect(chooserCalls, 1);
        expect(printer.address, startsWith('webusb:'));
        expect(printer.isConnected, isFalse);
        expect(await thermal.printData(printer, [99]), isFalse);
        expect(writes, isEmpty);
        expect(await thermal.connect(printer), isTrue);
        expect(claims, 1);
        expect(await thermal.printData(printer, [0, 13, 255]), isTrue);
        expect(writes, [
          [0, 13, 255],
        ]);
        await thermal.disconnect(printer);
        expect(releases, 1);
        expect(await thermal.printData(printer, [1]), isFalse);
        expect(writes, hasLength(1));
        await thermal.getPrinters(connectionTypes: [ConnectionType.USB]);
        expect(chooserCalls, 1);
      } finally {
        await thermal.stopScan();
        _deleteProperty(navigator, 'usb'.toJS);
      }
    },
  );
}
