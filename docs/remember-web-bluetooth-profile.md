# Remember a merchant-confirmed Web Bluetooth printer profile

Use the typed SDK APIs to reuse a profile for the same opaque browser-selected device ID. This is local browser/origin state only; do not sync browser IDs into server settings or identify printers by name or model.

Example Flutter web integration:

```dart
final sdk = FlutterThermalPrinter.instance;
// Load validated records synchronously from your own origin-local store.
// Call from the user's Scan Bluetooth click, before any async storage lookup.
final printer = await sdk.requestWebBluetoothPrinterAuto(
  rememberedProfiles: localPreferences,
);
if (printer == null) return;
var report = await sdk.connectWebBluetoothPrinter(printer);
if (report.rememberedProfileRejected) {
  // Remove only the stored record for this printer.address; the SDK retains
  // the rejection fence until an operator explicitly chooses a current pair.
  removeLocalPreference(printer.address);
}
if (!report.ready && report.matchedTargets.isNotEmpty) {
  // Present report.matchedTargets and confirm the exact operator choice.
  report = await sdk.selectWebBluetoothPrinterProfile(printer, confirmedPair);
}
if (!report.ready) return;
// Select the command language and confirm the prepared job separately.
// connect/selection/validation never sends print bytes.
final accepted = await sdk.printData(printer, preparedBytes);
if (accepted && merchantConfirmedPhysicalPaper) {
  final preference = sdk.rememberWebBluetoothPrinterProfile(
    printer, physicalPrintConfirmed: true,
  );
  if (preference != null) saveOriginLocalPreference(preference.toJson());
}
```

The SDK only creates a preference after a successful transfer on the current connection generation and explicit physical-paper confirmation. Reuse matches the exact opaque browser device ID and requires the remembered service/characteristic to still be a single writable recognized pair in the current permitted GATT discovery. If absent, conflicting, changed, or invalid, no other pair is automatically chosen: the merchant must explicitly select again. Temporary link or discovery errors do not by themselves discard a confirmed preference. Only the existing curated auto-chooser services are eligible; no arbitrary new service grants or print probes.

To forget, call `forgetWebBluetoothPrinterProfile(printer)` and remove the local record. Forget does not cancel an active link or alter already-admitted jobs. A page reload, origin change, cleared browser data or changed browser identity may require a new chooser and confirmation; no automatic popup, hidden device discovery, printing, or resend. Applications should store preferences in per-origin local browser storage, with in-memory fallback if unavailable, and not log UUID preference IDs. Manual Advanced and USB/native paths remain independent.

A physical founder test confirmed the XP-P326B unit printed a CPCL product-label sample over E7810A71/BEF8D6C9 after explicit selection (159 bytes, transfer accepted in 606 ms and paper output confirmed). This is a single verified hardware/firmware instance, not a default for all printers or evidence for automatic language detection.
