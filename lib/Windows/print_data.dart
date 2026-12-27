// Sends RAW data directly to an installed Windows printer queue.
// https://learn.microsoft.com/windows/win32/printdocs/sending-data-directly-to-a-printer

import 'dart:developer';
import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart';

import 'raw_print_job.dart';

/// Prints on a background isolate, since the spooler calls block until the
/// job is queued. Returns whether the spooler accepted every byte (not whether
/// the physical printer has printed it). Failed jobs are never retried here.
Future<bool> printRawWin32(String printerName, List<int> data) => Isolate.run(
  () => using((alloc) => RawPrinter(printerName, alloc).printEscPosWin32(data)),
);

class RawPrinter {
  RawPrinter(this.printerName, this.alloc);
  final String printerName;
  final Arena alloc;

  /// Returns whether the spooler accepted every byte.
  bool printEscPosWin32(List<int> data) {
    final hPrinter = alloc<Pointer>();
    final docInfo = alloc<DOC_INFO_1>();

    final printerNamePtr = printerName.toNativeUtf16(allocator: alloc);
    final docNamePtr = 'ESC/POS Print Job'.toNativeUtf16(allocator: alloc);
    final rawDatatypePtr = 'RAW'.toNativeUtf16(allocator: alloc);

    docInfo.ref.pDocName = PWSTR(docNamePtr);
    docInfo.ref.pOutputFile = PWSTR(nullptr.cast());
    docInfo.ref.pDatatype = PWSTR(rawDatatypePtr);

    // Prepare all native buffers before acquiring a spooler handle.
    final buffer = alloc<Uint8>(data.length);
    buffer.asTypedList(data.length).setAll(0, data);
    final bytesWritten = alloc<Uint32>();
    late PRINTER_HANDLE printerHandle;

    bool check(bool ok, String operation) {
      if (!ok) {
        // Capture immediately, before cleanup calls can alter last-error.
        // For Win32 APIs without a Win32Result this is diagnostic only.
        final error = GetLastError();
        log('Windows RAW print $operation failed: $error');
      }
      return ok;
    }

    return runRawPrinterJob(
      open: () {
        final opened = OpenPrinter(PCWSTR(printerNamePtr), hPrinter, null);
        if (!opened.value) {
          log('Windows RAW print OpenPrinter failed: ${opened.error}');
          return false;
        }
        printerHandle = PRINTER_HANDLE(hPrinter.value);
        return true;
      },
      startDocument: () => check(
        StartDocPrinter(printerHandle, 1, docInfo.cast()) != 0,
        'StartDocPrinter',
      ),
      startPage: () =>
          check(StartPagePrinter(printerHandle), 'StartPagePrinter'),
      write: () {
        if (!check(
          WritePrinter(printerHandle, buffer, data.length, bytesWritten),
          'WritePrinter',
        )) {
          return false;
        }
        if (bytesWritten.value != data.length) {
          log(
            'Windows RAW print wrote ${bytesWritten.value} of ${data.length} bytes',
          );
          return false;
        }
        return true;
      },
      endPage: () => check(EndPagePrinter(printerHandle), 'EndPagePrinter'),
      endDocument: () => check(EndDocPrinter(printerHandle), 'EndDocPrinter'),
      abort: () {
        check(AbortPrinter(printerHandle), 'AbortPrinter');
      },
      close: () {
        final closed = ClosePrinter(printerHandle);
        if (!closed.value) {
          log('Windows RAW print ClosePrinter failed: ${closed.error}');
        }
      },
    );
  }
}
