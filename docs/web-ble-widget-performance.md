# Browser BLE widget printing: measurement and opt-in tuning

## Why widget printing is slower
Raw text/barcode commands may be a few hundred bytes. An ESC/POS widget raster contains one-bit pixel rows (approximately width/8 × height bytes plus raster command overhead). The existing browser transport sends 20-byte chunks, waits for the GATT acknowledgment when advertised, and adds 10ms per chunk on longData (including printWidget). Its fixed delay alone limits throughput to ~2,000 bytes/sec, before acknowledgment time. Native BLE negotiates MTU independently and is unchanged. Device physical print speed and buffers differ.

`prepareWidgetPrint` returns immutable exact same raster bytes (same capture scale, divisible-by-eight width, 30-row bands or native spooler raster, and optional cut), width/height dots and separate capture/encode durations. No data is sent during preparation; `printWidget` delegates to the same preparation and queued transfer, preserving defaults. Applications can inspect bytes and explicitly print a prepared job using `printData(printer, prepared.bytes, longData: true)`. The capture still follows the current Flutter view pixel ratio, so a high-DPI view may produce a larger raster than the physical printhead. Review `widthDots` against the documented printer width; this change intentionally does not silently reduce pixel resolution or change alignment. An optional calibrated `maxWidthDots` (positive multiple of eight) fits oversized widget rasters proportionally without cropping. Defaults preserve the prior raster. Use only verified printable width and check the printed text/barcodes.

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


## Physical observation (one XP-P326B, not a universal default)

Founder reported 128-byte writes with 5ms pacing were fastest so far but still
stuttered: 720×298 dots, 26,931 bytes, 90ms capture, 92ms encoding,
8,107ms transfer accepted. This is approximately 211 writes, 3.32 kB/s
effective BLE throughput. Fixed pacing accounts for about 1.05s of transfer;
the rest includes GATT acknowledgments and software/OS overhead. The report
is not a physical print-completion measurement.

The Print Lab offers deliberate 128/0ms and 256/5ms trials; these have not
been physically qualified. If the verified printhead is 576 dots, the
720-dot raster fits proportionally to approximately 576×238 dots,
reducing packed raster bytes by about 36%. This is a geometry calculation,
not measured paper quality or a measured transfer improvement. 30-row bands
and all existing defaults remain untouched. Native ESC/POS text/barcode
commands may be a much smaller alternative when supported and language/font
requirements permit; widget printing remains available.

Founder subsequently tested the same 26,931-byte, 720×298-dot sample at
128 bytes / 0ms: 96ms capture, 89ms encode, 8,991ms transfer accepted.
Removing pacing was slower in that particular trial; there is no measured
no-delay speed advantage. Try 128/5 first at the calibrated width and only
increase chunk size in an explicitly approved physical trial.

Verification: Flutter 3.50.4 / Dart 3.14.4; 263 native VM tests passed
(4 existing skips), 52 example VM tests, 36 Chrome BLE/USB tests and one
Chrome storage test; full strict analysis clean. Example Wasm and JS
fallback release build completed in 73.2 seconds. The offscreen browser
widget screenshot benchmark did not complete and is not claimed as evidence.
