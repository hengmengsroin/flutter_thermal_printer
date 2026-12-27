import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:esc_pos_utils_plus/esc_pos_utils_plus.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/widgets.dart';
import 'package:image/image.dart' as img;
import 'package:screenshot/screenshot.dart';

import 'printer_manager.dart';
import 'utils/ble_config.dart';
import 'utils/prepared_widget_print.dart';
import 'utils/printer.dart';
import 'utils/widget_raster_fit.dart';
import 'web/web_ble_transfer_options.dart';
import 'web/web_bluetooth_diagnostic.dart';

export 'package:esc_pos_utils_plus/esc_pos_utils_plus.dart';
export 'package:flutter_thermal_printer/network/network_printer.dart';
export 'package:flutter_thermal_printer/utils/ble_config.dart';
export 'package:flutter_thermal_printer/utils/printer.dart';
export 'package:universal_ble/universal_ble.dart';

export 'utils/prepared_widget_print.dart';
export 'web/web_ble_transfer_options.dart';
export 'web/web_bluetooth_diagnostic.dart';

/// Main class for thermal printer operations across all platforms
///
/// This class provides a unified interface for printing operations
/// on Windows (USB/BLE) and other platforms (Android/iOS/macOS).
class FlutterThermalPrinter {
  FlutterThermalPrinter._({BleConfig bleConfig = const BleConfig()})
    : _bleConfig = bleConfig;

  // ==========================================================================
  // STATIC VARIABLES AND INSTANCE
  // ==========================================================================

  static FlutterThermalPrinter? _instance;

  // ignore: prefer_constructors_over_static_methods
  static FlutterThermalPrinter get instance {
    _instance ??= FlutterThermalPrinter._();
    return _instance!;
  }

  // ==========================================================================
  // BLE CONFIGURATION
  // ==========================================================================

  BleConfig _bleConfig;

  BleConfig get bleConfig => _bleConfig;

  set bleConfig(BleConfig config) {
    _bleConfig = config;
    PrinterManager.instance.bleConfig = config;
  }

  // ==========================================================================
  // STREAMS AND GETTERS
  // ==========================================================================

  /// Stream of available printers
  Stream<List<Printer>> get devicesStream =>
      PrinterManager.instance.devicesStream;

  /// Stream to monitor Bluetooth state
  Stream<bool> get isBleTurnedOnStream =>
      PrinterManager.instance.isBleTurnedOnStream;

  // ==========================================================================
  // PUBLIC METHODS - CORE PRINTER OPERATIONS
  // ==========================================================================

  /// Connect to a printer device
  ///
  /// [device] The printer device to connect to.
  /// [connectionTimeout] How long to wait for a BLE or network printer to
  /// connect. Defaults to [BleConfig.connectionTimeout] for BLE and 5 seconds
  /// for network.
  Future<bool> connect(
    Printer device, {
    Duration? connectionTimeout,
    @Deprecated('Use connectionTimeout instead.')
    Duration? connectionStabilizationDelay,
  }) async => PrinterManager.instance.connect(
    device,
    connectionTimeout: connectionTimeout ?? connectionStabilizationDelay,
  );

  /// Disconnect from a printer device
  Future<void> disconnect(Printer device) async {
    await PrinterManager.instance.disconnect(device);
  }

  /// Print raw data to printer. Returns whether all bytes reached the printer.
  ///
  /// [device] The printer device to print to.
  /// [bytes] The raw bytes to print.
  /// [longData] Adds a 10 ms pause between BLE writes.
  /// [chunkSize] Bytes per BLE write. Defaults to the negotiated MTU minus 3.
  Future<bool> printData(
    Printer device,
    List<int> bytes, {
    bool longData = false,
    int? chunkSize,
    WebBleTransferOptions? webBleTransferOptions,
  }) async => PrinterManager.instance.printData(
    device,
    bytes,
    longData: longData,
    chunkSize: chunkSize,
    webBleTransferOptions: webBleTransferOptions,
  );

  /// Whether the browser exposes WebUSB in this secure context.
  bool get isWebUsbSupported => PrinterManager.instance.isWebUsbSupported;

  /// Selects one authorized USB printer after an explicit browser user gesture.
  Future<Printer?> requestWebUsbPrinter() =>
      PrinterManager.instance.requestWebUsbPrinter();

  /// Selects one Web Bluetooth printer after an explicit browser user gesture.
  ///
  /// The caller supplies the printer's documented service UUID and, when
  /// necessary, write characteristic UUID. Browser device IDs are session
  /// identities; select the printer again after reloading the application.
  Future<Printer?> requestWebBluetoothPrinter({
    required String serviceUuid,
    String? writeCharacteristicUuid,
  }) => PrinterManager.instance.requestWebBluetoothPrinter(
    serviceUuid: serviceUuid,
    writeCharacteristicUuid: writeCharacteristicUuid,
  );

  /// Opens the browser's Bluetooth chooser for known printer GATT transports.
  /// Call directly from a user click. Choose an actual printer and its
  /// command language; matching UUIDs do not prove firmware compatibility.
  /// Connect validates the unique writable transport, and never prints.
  Future<Printer?> requestWebBluetoothPrinterAuto({
    Iterable<WebBluetoothProfilePreference> rememberedProfiles = const [],
  }) => PrinterManager.instance.requestWebBluetoothPrinterAuto(
    rememberedProfiles: rememberedProfiles,
  );

  /// Returns an origin-local preference only after this current browser
  /// connection accepted a print and the operator confirms physical paper.
  /// Store the returned record locally, never sync its opaque browser ID.
  WebBluetoothProfilePreference? rememberWebBluetoothPrinterProfile(
    Printer printer, {
    required bool physicalPrintConfirmed,
  }) => PrinterManager.instance.rememberWebBluetoothPrinterProfile(
    printer,
    physicalPrintConfirmed: physicalPrintConfirmed,
  );

  /// Clears the session preference; caller removes the local stored record.
  void forgetWebBluetoothPrinterProfile(Printer printer) =>
      PrinterManager.instance.forgetWebBluetoothPrinterProfile(printer);

  /// Connects a browser-selected BLE printer and validates its writable GATT
  /// target without sending bytes. The result distinguishes link failure, GATT
  /// discovery failure, missing/ambiguous match and ready transport.
  Future<WebBluetoothConnectionDiagnostic> connectWebBluetoothPrinter(
    Printer printer, {
    Duration? connectionTimeout,
  }) => PrinterManager.instance.connectWebBluetoothPrinter(
    printer,
    connectionTimeout: connectionTimeout,
  );

  /// Selects an exact previously observed ambiguous GATT pair, using existing
  /// browser permission. Connects and validates without sending print bytes.
  Future<WebBluetoothConnectionDiagnostic> selectWebBluetoothPrinterProfile(
    Printer printer,
    WebBluetoothGattTarget target, {
    Duration? connectionTimeout,
  }) => PrinterManager.instance.selectWebBluetoothPrinterProfile(
    printer,
    target,
    connectionTimeout: connectionTimeout,
  );

  /// Get available printers. On Web this lists selected BLE and authorized USB printers.
  /// NETWORK includes installed macOS and Windows
  /// print queues; it does not scan the LAN for uninstalled printers or imply
  /// ESC/POS support.
  Future<void> getPrinters({
    Duration refreshDuration = const Duration(seconds: 2),
    List<ConnectionType> connectionTypes = const [
      ConnectionType.USB,
      ConnectionType.BLE,
      ConnectionType.NETWORK,
    ],
    bool androidUsesFineLocation = false,
  }) async {
    await PrinterManager.instance.getPrinters(
      refreshDuration: refreshDuration,
      connectionTypes: connectionTypes,
      androidUsesFineLocation: androidUsesFineLocation,
    );
  }

  /// Stop scanning for printers
  Future<void> stopScan() async {
    await PrinterManager.instance.stopScan();
  }

  /// Turn on Bluetooth
  Future<void> turnOnBluetooth() async {
    await PrinterManager.instance.turnOnBluetooth();
  }

  /// Check if Bluetooth is turned on
  Future<bool> isBleTurnedOn() async => PrinterManager.instance.isBleTurnedOn();

  // ==========================================================================
  // ADVANCED PRINTING METHODS
  // ==========================================================================

  /// Optimized screen capture and conversion to printer-ready bytes
  Future<Uint8List> screenShotWidget(
    BuildContext context, {
    required Widget widget,
    Duration delay = const Duration(milliseconds: 100),
    int? customWidth,
    PaperSize paperSize = PaperSize.mm80,
    Generator? generator,
  }) async {
    final controller = ScreenshotController();

    try {
      final image = await controller.captureFromLongWidget(
        widget,
        pixelRatio: View.of(context).devicePixelRatio,
        delay: delay,
      );

      final profile = await CapabilityProfile.load();
      final generator0 = generator ?? Generator(paperSize, profile);

      var imagebytes = img.decodeImage(image);
      if (imagebytes == null) {
        throw Exception('Failed to decode captured image');
      }

      // Apply custom width if specified
      if (customWidth != null) {
        final width = _makeDivisibleBy8(customWidth);
        imagebytes = img.copyResize(imagebytes, width: width);
      }

      // Ensure image width is compatible with thermal printers
      imagebytes = _buildImageRasterAvailable(imagebytes);

      return Uint8List.fromList(_processImageInChunks(imagebytes, generator0));
    } catch (e) {
      throw Exception('Failed to capture widget screenshot: $e');
    }
  }

  /// Captures [widget] and prepares the exact ESC/POS raster without changing
  /// pixels, banding or cutter behavior by default. No print data is sent.
  /// [maxWidthDots] optionally fits an image to a calibrated printhead; it
  /// must be a positive multiple of eight. Images are never enlarged to fit.
  /// The result can be previewed or reused for a separately confirmed job.
  Future<PreparedWidgetPrint> prepareWidgetPrint(
    BuildContext context, {
    required Printer printer,
    required Widget widget,
    Duration delay = const Duration(milliseconds: 10),
    PaperSize paperSize = PaperSize.mm80,
    CapabilityProfile? profile,
    bool cutAfterPrinted = true,
    int? maxWidthDots,
  }) async {
    validateRasterWidth(maxWidthDots);
    final controller = ScreenshotController();
    final captureWatch = Stopwatch()..start();
    final image = await controller.captureFromLongWidget(
      widget,
      pixelRatio: View.of(context).devicePixelRatio,
      delay: delay,
    );
    captureWatch.stop();
    final encodeWatch = Stopwatch()..start();
    final profile0 = profile ?? await CapabilityProfile.load();
    final ticket = Generator(paperSize, profile0);
    var imagebytes = img.decodeImage(image);
    if (imagebytes == null) {
      throw Exception('Failed to decode image for chunked printing');
    }
    imagebytes = fitWidgetRaster(imagebytes, maxWidthDots: maxWidthDots);
    // Keep precisely the same spooler and 30-row band behavior.
    final raster =
        !kIsWeb &&
            (Platform.isMacOS || Platform.isWindows) &&
            (printer.isSystemPrinter ||
                printer.connectionType == ConnectionType.USB)
        ? ticket.imageRaster(imagebytes)
        : _processImageInChunks(imagebytes, ticket);
    final bytes = [...raster, if (cutAfterPrinted) ...ticket.cut()];
    encodeWatch.stop();
    return PreparedWidgetPrint(
      bytes: bytes,
      widthDots: imagebytes.width,
      heightDots: imagebytes.height,
      captureDuration: captureWatch.elapsed,
      encodeDuration: encodeWatch.elapsed,
    );
  }

  /// Captures [widget] as an image and prints it. Returns whether the image
  /// (and cut, if requested) reached the transport, not physical printing.
  /// The default pacing and bytes are unchanged. Browser BLE tuning is opt-in;
  /// it requires acknowledged writes and a separately confirmed physical test.
  Future<bool> printWidget(
    BuildContext context, {
    required Printer printer,
    required Widget widget,
    Duration delay = const Duration(milliseconds: 10),
    PaperSize paperSize = PaperSize.mm80,
    CapabilityProfile? profile,
    bool cutAfterPrinted = true,
    int? maxWidthDots,
    int? chunkSize,
    WebBleTransferOptions? webBleTransferOptions,
  }) async {
    try {
      final prepared = await prepareWidgetPrint(
        context,
        printer: printer,
        widget: widget,
        delay: delay,
        paperSize: paperSize,
        profile: profile,
        cutAfterPrinted: cutAfterPrinted,
        maxWidthDots: maxWidthDots,
      );
      // One immutable job so another print cannot split the image and cut.
      return await printData(
        printer,
        prepared.bytes,
        longData: true,
        chunkSize: chunkSize,
        webBleTransferOptions: webBleTransferOptions,
      );
    } catch (e) {
      throw Exception('Failed to print widget: $e');
    }
  }

  // ==========================================================================
  // PRIVATE HELPER METHODS
  // ==========================================================================

  /// Raster bytes for [image] in 30-row bands, so printers with small
  /// buffers never receive one huge image command. `imageRaster` converts to
  /// grayscale itself.
  List<int> _processImageInChunks(img.Image image, Generator generator) {
    const chunkHeight = 30;
    final totalHeight = image.height;
    final totalWidth = image.width;
    final chunksCount = (totalHeight / chunkHeight).ceil();

    final bytes = <int>[];

    for (var i = 0; i < chunksCount; i++) {
      final startY = i * chunkHeight;
      final endY = (startY + chunkHeight > totalHeight)
          ? totalHeight
          : startY + chunkHeight;
      final actualHeight = endY - startY;

      final croppedImage = img.copyCrop(
        image,
        x: 0,
        y: startY,
        width: totalWidth,
        height: actualHeight,
      );

      final raster = generator.imageRaster(croppedImage);
      bytes.addAll(raster);
    }

    return bytes;
  }

  /// Ensure image width is compatible with thermal printers (divisible by 8)
  img.Image _buildImageRasterAvailable(img.Image image) {
    if (image.width % 8 == 0) {
      return image;
    }
    final newWidth = _makeDivisibleBy8(image.width);
    return img.copyResize(image, width: newWidth);
  }

  /// Make number divisible by 8 for printer compatibility
  int _makeDivisibleBy8(int number) {
    if (number % 8 == 0) {
      return number;
    }
    return number + (8 - (number % 8));
  }
}
