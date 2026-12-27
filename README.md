# flutter_thermal_printer

<img src="https://res.cloudinary.com/daagzbhsu/image/upload/v1735536729/vxobf0gilq0pixfsnjw1.png" />

Print ESC/POS receipts on thermal printers over Bluetooth Low Energy, USB and
the network, from Android, iOS, macOS and Windows. Experimental Web Bluetooth
support is available in compatible browsers.

## Buy Me A Coffee
If you find this project helpful and want to support its development, you can buy me a coffee:

<a href="https://www.buymeacoffee.com/SunilDevX" target="_blank"><img src="https://cdn.buymeacoffee.com/buttons/v2/default-yellow.png" alt="Buy Me A Coffee" style="height: 60px !important;width: 217px !important;" ></a>

## What works where

| Connection                          | Android | iOS | macOS | Windows | Web |
| ----------------------------------- | :-----: | :-: | :---: | :-----: | :-: |
| Bluetooth Low Energy                | ✅      | ✅  | ✅    | ✅      | Experimental ² |
| USB                                 | ✅      |     | ✅ ¹  | ✅ ¹    | Experimental ³ |
| Network (raw TCP, port 9100)        | ✅      | ✅  | ✅    | ✅      | |
| Installed network print queues      |         |     | ✅ ¹  | ✅ ¹    | |

Each supported native row supports scanning (except raw network, see below),
`connect`, `printData` and `printWidget`. Web uses a user-initiated device chooser.

- **Bluetooth means BLE only.** Many cheap printers speak only Classic
  Bluetooth (SPP); they never appear in a scan.
- ¹ On macOS and Windows, USB and network printers are the print queues
  installed in the OS, so the printer needs a driver (on Windows, for example
  the [XPrinter driver](https://www.xprintertech.com/drivers-2.html)). The
  plugin sends raw ESC/POS bytes through the spooler.

## Install this fork's release candidate (Git only)

This is the 3.1.0-rc.1 pre-release from the maintained fork. It retains
the original package/import name and upstream license. It is **not** a new
pub.dev package release. Do not use `flutter pub add flutter_thermal_printer`
to install this fork: that resolves the separately published upstream package.

```yaml
dependencies:
  flutter_thermal_printer:
    git:
      url: https://github.com/hengmengsroin/flutter_thermal_printer.git
      ref: rc/3.1.0-rc.1
```

For reproducible merchant-app testing replace the branch ref with the exact
40-character RC commit SHA from GitHub and commit your app's updated lockfile.
Run `flutter pub get` without upgrading unrelated dependencies. See
[RC acceptance and limitations](docs/RC-3.1.0-rc.1.md).

Requires Flutter 3.38 or later.

## Platform setup

### Android

Bluetooth permissions in `android/app/src/main/AndroidManifest.xml`:

```xml
<uses-permission android:name="android.permission.BLUETOOTH_SCAN" android:usesPermissionFlags="neverForLocation" />
<uses-permission android:name="android.permission.BLUETOOTH_CONNECT" />
<uses-permission android:name="android.permission.BLUETOOTH" android:maxSdkVersion="30" />
<uses-permission android:name="android.permission.BLUETOOTH_ADMIN" android:maxSdkVersion="30" />
<uses-permission android:name="android.permission.ACCESS_FINE_LOCATION" android:maxSdkVersion="30" />
<uses-permission android:name="android.permission.ACCESS_COARSE_LOCATION" android:maxSdkVersion="28" />
```

The runtime permission prompt appears when a scan starts. USB needs no
manifest entry: `connect()` asks the user for access to the printer and
returns `false` until it is granted. To open your app when a printer is
plugged in, add a `USB_DEVICE_ATTACHED` intent filter with a
`device_filter.xml`, as the [example app](example/android/app/src/main)
does.

### iOS

Add to `ios/Runner/Info.plist`:

```xml
<key>NSBluetoothAlwaysUsageDescription</key>
<string>Finds and connects to Bluetooth printers.</string>
```

### macOS

Add the same `NSBluetoothAlwaysUsageDescription` key to
`macos/Runner/Info.plist`, and these entitlements to both
`DebugProfile.entitlements` and `Release.entitlements`:

```xml
<key>com.apple.security.device.bluetooth</key>
<true/>
<key>com.apple.security.network.client</key>
<true/>
<key>com.apple.security.print</key>
<true/>
```

### Windows

Install the printer in Windows with its driver. Nothing else is needed.

### Web (²/³ experimental)

- Use HTTPS or a secure localhost origin, with the browser's Web Bluetooth
  API available (for example supported Chrome/Edge platforms). Safari on iOS
  and Firefox do not generally expose this API; Classic Bluetooth SPP is not
  Web Bluetooth. No raw TCP sockets or OS print-queue discovery in browsers.
- Select a printer by calling the new chooser directly from a user click,
  not during app initialization or after waiting on another operation. Supply
  its documented BLE GATT service UUID. When the service exposes multiple
  writable characteristics, supply the exact print characteristic UUID.
- Browser IDs are opaque and case-sensitive, not MAC addresses. Select the
  printer again after page reload; `getPrinters()` refreshes selected devices,
  does not open a chooser, and does not discover unapproved nearby devices.
- The standard `connect`, `disconnect`, `printData` and `printWidget` API
  applies to a selected BLE printer. Default chunks are 20 bytes because Web
  Bluetooth does not expose MTU negotiation; override only with a tested
  value (maximum 512). A failed or uncertain transfer is not retried. After an uncertain write,
  explicitly reconnect before submitting a new job.

```dart
// In the onPressed of an Add Bluetooth Printer button:
final printer = await thermal.requestWebBluetoothPrinter(
  serviceUuid: documentedPrinterServiceUuid,
  writeCharacteristicUuid: documentedPrinterWriteUuid,
);
if (printer != null && await thermal.connect(printer)) {
  final complete = await thermal.printData(printer, preparedBytes);
  // A completed transfer does not prove that paper was printed.
}
```

Handle picker cancellation and unsupported browser errors in your UI. The
browser controls permission delegation in embedded contexts. See the
[Chrome Web Bluetooth guide](https://developer.chrome.com/docs/capabilities/bluetooth).
Physical browser/printer interoperability is not implied by virtual tests.

#### WebUSB (³ experimental)

- In compatible Chromium-based browsers on secure origins, use
  `thermal.isWebUsbSupported` before showing a USB chooser button.
- From that button's onPressed, call `thermal.requestWebUsbPrinter()`.
  The browser grants access only to the selected device. The plugin accepts
  an unambiguous standard USB Printer Class (0x07) bulk OUT interface; vendor
  specific devices or an interface already claimed by an OS driver may be
  unavailable. Do not change OS drivers automatically.
- `getPrinters()` lists authorized USB printer devices without prompting.
  Call `connect(printer)`, `printData(printer, preparedBytes)`, and
  `disconnect(printer)` as on native platforms. USB write chunks are managed
  by the transport; BLE chunk options do not affect USB.
- A serial-number-backed address may persist with browser consent; a device
  without a unique serial has a temporary session address. Re-select and
  connect if necessary after reload or unplugging.
- Failed, partial, or timed-out transfers can be physically uncertain.
  Never auto-retry a print. Check output, explicitly reconnect and submit a
  new job only when needed.

See the [Chrome WebUSB guide](https://developer.chrome.com/docs/capabilities/usb).
The OS system print dialog or native app remains the fallback for incompatible
devices/browsers. Raw TCP/9100 is unsupported directly from browser JavaScript.

## Quick start

```dart
final thermal = FlutterThermalPrinter.instance;

// Listen first: the list is re-sent whenever a printer appears, leaves or
// changes connection state.
final subscription = thermal.devicesStream.listen((printers) {
  setState(() => _printers = printers);
});

try {
  await thermal.getPrinters(
    connectionTypes: [ConnectionType.BLE, ConnectionType.USB],
  );
} catch (e) {
  // Bluetooth is off, not permitted, or not supported on this device.
}

// Later, with the printer the user picked:
if (await thermal.connect(printer)) {
  final profile = await CapabilityProfile.load();
  final generator = Generator(PaperSize.mm58, profile);
  final printed = await thermal.printData(printer, [
    ...generator.text('Hello printer', styles: const PosStyles(bold: true)),
    ...generator.feed(2),
    ...generator.cut(),
  ]);

  // Or capture a widget and print it as an image:
  await thermal.printWidget(context, printer: printer, widget: receipt);
}

// When you are done scanning:
await thermal.stopScan();
await subscription.cancel();
```

`printData` and `printWidget` return whether every byte reached the printer.
Jobs sent to one printer at the same time print one after another, never
mixed. The [example app](example/lib/main.dart) shows a complete screen.

## Network printers

There is no LAN scan, so create network printers from their IP address, as
`host` or `host:port` (port 9100 by default):

```dart
final printer = Printer(
  name: 'Kitchen',
  address: '192.168.1.50:9100',
  connectionType: ConnectionType.NETWORK,
);
await FlutterThermalPrinter.instance.connect(printer); // optional
await FlutterThermalPrinter.instance.printData(printer, bytes);
```

Without `connect()`, each print opens and closes its own connection.
`FlutterThermalPrinterNetwork` is still available if you want the socket
client on its own.

## macOS and Windows print queues

Installed queues are typed by where they send jobs:

- **macOS**, by device URI: `usb://` is USB; `dnssd://`, `ipp://`,
  `ipps://`, `http://`, `https://`, `socket://`, `lpd://` and `smb://` are
  NETWORK.
- **Windows**, by port: `USB001` is USB; `IP_…`, `WSD…` and shared queues
  are NETWORK.

Anything else (PDF, fax, file, serial) has no `connectionType` and appears
only when a scan asks for both USB and NETWORK. `Printer.queueName` holds the
queue, `Printer.deviceUri` the URI or port, and paused or offline queues
report `isConnected: false`. Queues always print through the OS spooler, even
when typed NETWORK; this does not discover uninstalled LAN printers.

## Bluetooth connection timeout

```dart
// For every BLE connection
FlutterThermalPrinter.instance.bleConfig =
    const BleConfig(connectionTimeout: Duration(seconds: 3));

// For one call (also used for network printers)
await FlutterThermalPrinter.instance.connect(
  printer,
  connectionTimeout: const Duration(seconds: 2),
);
```

The default is 10 seconds for BLE and 5 seconds for network printers.
`isBleTurnedOnStream` emits the current Bluetooth state and then every change.

## Migrating to 3.0.0

- `printData` and `printWidget` return `bool`; check it instead of assuming
  success.
- `chunkSize` is now the number of bytes per Bluetooth write, not the MTU.
- `connectionStabilizationDelay` is now `connectionTimeout` (the old name
  still works, deprecated).
- `printWidget` no longer takes `printOnBle`.
- `getPrinters()` throws when Bluetooth is off, not permitted or not
  supported. Wrap it in `try`.
- Bluetooth device IDs are lower-case (from `universal_ble` 3.4.2). Compare
  saved addresses case-insensitively or save them again.
- Android USB printers use their device path as `address`. Printers saved
  with the old vendor-ID address still connect and print.
- Windows queues report their real type, so a USB-only scan no longer lists
  PDF, fax or network queues.
- NETWORK printers now work through `connect()`, `printData()` and
  `printWidget()`.
- `PrinterManager.initialize()` and the unused platform-interface methods
  (`convertImageToGrayscale`, `disconnect`, `stopScan`, `getPrinters`) are
  gone.

See the [changelog](CHANGELOG.md) for every change.

## Printer model

```dart
String? address;          // BLE id, USB device path, host[:port] or queue name
String? name;
ConnectionType? connectionType; // BLE, USB, NETWORK, or null for other queues
bool? isConnected;
String? vendorId;
String? productId;
String? deviceUri;        // macOS device URI or Windows port of a queue
String? queueName;        // macOS or Windows print queue
bool get isSystemPrinter; // true for macOS and Windows queues
```

## Contributing

Contributions are welcome: fork the repository, make your change and open a
pull request. For bugs or feature requests, open an issue.

## Contributors

![Contributors](https://contrib.rocks/image?repo=SunilDevX/flutter_thermal_printer)
