# Browser BLE widget printing: measurement and opt-in tuning

## Why widget printing is slower
Raw text/barcode commands may be a few hundred bytes. An ESC/POS widget raster contains one-bit pixel rows (approximately width/8 × height bytes plus raster command overhead). The existing browser transport sends 20-byte chunks, waits for the GATT acknowledgment when advertised, and adds 10ms per chunk on longData (including printWidget). Its fixed delay alone limits throughput to ~2,000 bytes/sec, before acknowledgment time. Native BLE negotiates MTU independently and is unchanged. Device physical print speed and buffers differ.

`prepareWidgetPrint` returns immutable exact same raster bytes (same capture scale, divisible-by-eight width, 30-row bands or native spooler raster, and optional cut), width/height dots and separate capture/encode durations. No data is sent during preparation; `printWidget` delegates to the same preparation and queued transfer, preserving defaults. Applications can inspect bytes and explicitly print a prepared job using `printData(printer, prepared.bytes, longData: true)`.

## Browser-only experimental pacing
```dart
final options = const WebBleTransferOptions(
  chunkSize: 64,
  interChunkDelay: Duration(milliseconds: 5),
);
final prepared = await thermal.prepareWidgetPrint(
  context, printer: printer, widget: receipt, cutAfterPrinted: false,
);
// After inspecting media and explicitly choosing the experimental setting:
final accepted = await thermal.printData(
  printer, prepared.bytes, longData: true, webBleTransferOptions: options,
);
```

The default remains unchanged (20 bytes / 10ms for longData). Start with 20-byte / zero extra delay on a device with acknowledged Write; then cautiously try 64-byte / 5ms, then 128-byte / 5ms only if the preceding printed sample is correct. Tuned jobs require Write with response. No-response-only devices reject tuning without sending bytes. Explicit tuning is not persisted or automatically activated from model names/remembered profiles; it is a per-job choice. Browser and device-specific MTU/buffer limits apply: the [Web Bluetooth specification](https://webbluetoothcg.github.io/web-bluetooth/) limits characteristic write attribute values to 512 bytes, not a guarantee that a given peripheral accepts them. [Chrome guidance](https://developer.chrome.com/docs/capabilities/bluetooth) recommends queuing GATT operations. Writes remain sequential and acknowledged. USB/native ignore browser-only tuning options and preserve previous behavior.

A failed/uncertain transfer quarantines that connection: no retry, automatic size fallback, repeat, or next queued send may cross the old session. Inspect paper before reconnecting and deliberately approving another job. A successful transfer is still not physical print completion. Do not promote tuning to merchant defaults until the exact printer/firmware/media combination passes full, long and consecutive print samples without missing/clipped bytes, corruption or partial output.

A 64-byte/5ms setting reduces the theoretical delay-only ceiling by 6.4x versus 20/10ms. Actual GATT acknowledgment latency and mechanical speed are additional constraints. Use the Print Lab capture/encode/transfer timings and physical output to calibrate.
