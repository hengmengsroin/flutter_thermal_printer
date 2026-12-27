# XP-P326B Web Bluetooth connection audit

The [manufacturer product specification](https://www.xprinter.net/product/772.html) lists Bluetooth/USB and TSPL, EPL, ZPL, DPL, CPCL and ESC/POS. It does not identify the BLE GATT service and write characteristic. The printer language dropdown is not involved in connection validation, and no bytes are sent while diagnosing.

Selecting XP-P326B in the browser chooser only proves selection, not a working GATT link. The auto chooser requests three observed printer-module services. The browser returns only permitted services, so an empty result does not prove that the printer has no other services. We do not infer a model-specific UUID or print language from its name.

1. Close other printer apps, power the printer on, and bring it close to the browser. Select it with Scan Bluetooth; then tap Connect.
2. The Bluetooth GATT diagnostics panel distinguishes link failure, permission/discovery failure, no exact writable transport match, ambiguity, or a validated writable target. Requested UUIDs are not necessarily observed grants. The panel never shows a browser device ID, exception text or customer data.
3. If no matching writable target is observed, inspect the device using [Chrome Bluetooth Internals](https://developer.chrome.com/docs/capabilities/bluetooth) (`chrome://bluetooth-internals`, Devices/Inspect where available), a native BLE inspector, or request the exact UUIDs from the vendor. Record only service UUID, characteristic UUID and Write/Write Without Response properties; do not write or probe the characteristic. Close/disconnect the inspector before retrying. Enter its documented service and characteristic under Advanced, open chooser and select the same printer, then Connect. The explicit diagnostic connection path verifies the writable target before Ready. A visible writable characteristic alone does not establish printer semantics.
4. Select the correct printer language/media and send a synthetic sample only after deliberately approving the prepared bytes. If a transfer fails, inspect paper before retrying. Web Bluetooth cannot use Bluetooth Classic SPP.

Native and USB transport behavior and legacy connect() signatures are preserved. No automatic probe/write or service guessing.

## Physical observation from founder (read-only)

XP-P326B browser diagnosis showed 18F0/2AF1 and E7810A71-73AE-499D-8C15-FAA9AEF0C3F2/BEF8D6C9-9C21-4C9E-B632-BD58C1009F9F together, each writable. This explains the fail-closed ambiguity, not a missing Bluetooth link. Choose one explicitly in the diagnostic panel and confirm; the same browser grant is reused, exact target is revalidated on a fresh connection, and no print data is sent. Physical print compatibility remains user-tested. Service-only observations from an unconfirmed device are not sufficient to add presets.
