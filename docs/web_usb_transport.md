# WebUSB thermal printer transport

This is a **raw USB printer-class transport**, not a browser operating system
print dialog, spooler, USB serial driver, or capability claim for every thermal
printer. Browser support is limited; use HTTPS or localhost and a browser with
WebUSB enabled, subject to its permissions policy and OS driver ownership.

The standalone adapter is conditional on Dart's JS interop platform
(`dart.library.js_interop`, including Wasm). Native targets use a stub without
JS dependencies. PrinterManager integration is a separately reviewable change.

## Permission and identity

- Call `WebUsbPrinterTransport.instance.requestPrinter()` directly from the
  user's tap/click. No timer, scan, asynchronous permission check, or automatic
  printer connection may open the browser chooser.
- The chooser only includes standard printer interfaces (class 7, subclass 1,
  raw protocols 1 or 2). USB vendor-specific interfaces, CDC/serial, IEEE
  1284.4 multiplexing and IPP-over-USB are intentionally out of scope, even
  though some thermal printer models use those interfaces.
- `getPrinters()` enumerates already-authorized devices without prompting;
  unsupported devices are not returned. The caller can inspect `isSupported`.
- A nonblank unique serial number gives a stable address scoped to vendor and
  product. Serial-less devices are represented by session-only addresses;
  reselect after page reload or detachment. Duplicate serials observed within
  the current session are quarantined from the persistent identity space.
  Never reconnect by vendor/product alone. Duplicate cloned serials that are
  never simultaneously visible cannot be detected, so persistent IDs require
  genuinely unique device serials.
- Browser permission is not persistent on every device/browser combination;
  the user must select the printer again if authorization is absent.
- The transport does not log serial numbers or payload bytes.

## Connect and send

Select a standard raw printer data interface and exactly one bulk OUT endpoint.
Prefer a selected configuration and, for a single interface with supported
alternates, the active/default alternate; reject ambiguity across interfaces
or configurations. Open the device, select the configuration if necessary,
claim the interface, and select the alternate when needed. If a kernel driver
or another application owns the device, fail rather than detach it or change
permissions. Release our interface and close the owned device on disconnect
or failed transmission.

The adapter expects caller-provided printer-language bytes, not rendered
PDF/HTML; the selected compatible printer must support the payload's actual
protocol (ESC/POS, TSPL, CPCL, etc.). The adapter cannot infer that protocol
from USB descriptors. It accepts jobs up to 8 MiB by default, snapshots bytes
before queueing, and serializes entire jobs. USB transfers use bounded 16 KiB
chunks and check both status `ok` and the exact reported byte count. A successful
return means the browser accepted every byte, not that physical printing has
been verified.

A short write, stall, error, unplug, or timeout invalidates the connection and
returns false. It must **not** trigger an automatic resend or next queued print
on the failed connection. A browser Promise may settle after Dart times out;
the affected browser object is fenced until the pending operation settles and
safe closure is confirmed. If closure remains uncertain, unplug/reselect the
device or reload the page. Other printer operations remain available after
bounded cleanup. The adapter does not change installed drivers or OS settings.

## Verification checklist

Automated VM tests use deterministic fake descriptors, devices, transfer
results and disconnects; they do not grant browser permissions or prove
physical printing. A separate SDK-only smoke test compiles the actual JS
interop backend and executes it against a synthetic browser USB API in Node:

```sh
dart compile js tool/web_usb_browser_smoke.dart -o /tmp/web-usb-smoke.js
node tool/web_usb_browser_smoke.cjs /tmp/web-usb-smoke.js
```

This tests the interop boundary, including exact bytes and chooser cancellation,
without DOM permissions or hardware. On an actual HTTPS Chromium-based deployment:

1. Verify unsupported browser/context reports unsupported without a chooser.
2. On a click, cancel the chooser; check discovery/print do not prompt.
3. Select a compatible printer; confirm previously authorized discovery,
   identity, exact interface/alternate/endpoint and connection status.
4. Connect and print a small synthetic invoice, then an actual raster label.
   Verify QR/barcode, Khmer text rendered by the caller, complete physical output,
   no duplicate jobs, and normal operation after reconnect.
5. Open two serial-less same-model devices and ensure selecting one does not
   select the other. Test duplicate serials, separate physical devices, and
   page reload. Confirm device permissions remain browser-controlled.
6. Unplug during a multi-transfer print and test a blocked OS printer driver.
   Verify no automatic retransmission, clear uncertain failure and safe
   subsequent explicit reconnect. Confirm native printing still works.

Sources: [WebUSB specification](https://wicg.github.io/webusb/),
[Chrome's WebUSB user-gesture guidance](https://developer.chrome.com/docs/capabilities/usb),
[USB-IF printer class specification](https://www.usb.org/sites/default/files/usbprint11a021811.pdf).
