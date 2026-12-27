# Flutter Thermal Printer fork — 3.1.0-rc.1

## Scope and safe consumption

This branch freezes the verified alpha at `ab3022e49fa375fb274b680a3e38072bde564edb` with RC metadata and documentation only. No runtime code, API, platform plugin, test, dependency constraint, or hosted dependency version changes. The example path dependency's lockfile version alone is updated to match the package.

The original package/import name and BSD license are retained. The RC has `publish_to: none` to prevent accidental publication using the upstream package name; it is intended for Git dependencies only. No production/merchant-app dependency is changed by creating this branch.

Use the Git ref below while testing, then pin to the full RC commit SHA from the branch and commit your application's lockfile:

```yaml
dependencies:
  flutter_thermal_printer:
    git:
      url: https://github.com/hengmengsroin/flutter_thermal_printer.git
      ref: rc/3.1.0-rc.1
```

Use `flutter pub get`. Revert by restoring the previous dependency and lockfile. Avoid unrelated dependency upgrades or merging generated files from other branches.

## Verification record

Actual verification of the exact runtime code included in this RC (Flutter 3.50.4 / Dart 3.14.4):

- Native VM: 263 passed, four existing platform skips.
- Print Lab example VM: 52 passed.
- Chrome BLE and WebUSB runtime mocks: 36 passed.
- Chrome browser storage: one passed.
- `dart analyze --fatal-infos .`: no issues.
- Example `flutter build web --wasm --no-pub`: passed (73.2s), JS fallback emitted.
- No new native iOS, Android, macOS or Windows physical-device assertions; earlier platform CI evidence is separate from this frozen RC.

The RC metadata was created after the cloud SDK reset. There is no fresh full runtime run claimed for this metadata-only commit. Before promoting it, run the commands below from an SDK-ready checkout whose RC commit is pinned:

```sh
flutter pub get
flutter analyze --fatal-infos
flutter test test/unit test/flutter_thermal_printer_test.dart test/flutter_thermal_printer_method_channel_test.dart
flutter test --platform chrome test/browser
cd example
flutter pub get --enforce-lockfile
flutter test test/widget_test.dart test/lab_job_test.dart test/profile_store_test.dart
flutter test --platform chrome test/profile_storage_browser_test.dart
flutter build web --wasm --no-pub
```

## Physical evidence and boundaries

Founder reported successful browser BLE and USB, remembered reconnect, consecutive jobs and reconnect/interruption tests on earlier integrated alpha. For XP-P326B, E781/BEF8 was an explicitly chosen and physically tested BLE target; not a blanket manufacturer/firmware guarantee. Acknowledged transfer is not physical paper completion. Browser support requires secure origin and appropriate browser capabilities, device consent and permitted interfaces. No Safari/iOS Web Bluetooth promise; no Classic Bluetooth SPP or browser raw TCP. WebUSB requires an unambiguous standard USB Printer Class bulk OUT interface. Native platform drivers and printer command languages remain device-specific. QR/barcode/text readability requires physical acceptance.

Keep browser 20-byte/10ms conservative long-data default; 128/5, 128/0 and 256/5 are explicit per-test candidates, not universal defaults. The founder's reported 720×298-dot, 26,931-byte widget trials:

| Trial | Transfer accepted time |
|---|---:|
| 128 B / 5ms | 8,107ms; 8,582ms |
| 128 B / 0ms | 8,991ms; 7,067ms |
| 256 B / 5ms | 11,690ms |

These measurements vary and do not establish a universal faster setting. Capture and encode together took about 182–185ms in reported screenshots. A logical 360-dot sample at devicePixelRatio 2 becomes 720 dots wide. The current SDK does not double-print pixels; the pinned esc_pos_utils_plus 2.0.4 (archive SHA-256 from the example lockfile verified) uses GS v 0 mode 0, byte-aligned rows, and the SDK emits non-overlapping 30-row bands. A deterministic reference replay of this framing decoded all 298 unique synthetic rows from ten bands (9×30 plus 28); calculated 26,820 raster bytes +111 headers/commands/cut = 26,931, matching the reported byte count. This was a reference replay, not a capture of the physical printer's actual payload or firmware-rendered output.

Select `maxWidthDots` from the verified **printable** width, not roll width. A 576-dot cap on the 720×298 sample fits approximately 576×238 dots, ~36% fewer packed raster bytes, not measured speed or paper quality. Test complete long labels, Khmer/mixed text, QR/barcodes, cutter/media, five deliberate consecutive jobs, device switching, interrupted transfer (no automatic resend), and reconnect. Native commands may be faster when fonts and printer languages allow. If uncertain inspect paper before reconnecting and submitting another deliberate job.

## Release gate

- Test this pinned Git candidate in a disposable app/dev environment before changing merchant-app dependencies.
- Verify all intended native platforms and representative physical printers, complete long/short receipts, connected/disconnected and failure behavior, no same-job duplicates or stale cross-device transfers.
- Do not promote to main or pub.dev until the owner explicitly approves; publication rights for the upstream package name are not established.
