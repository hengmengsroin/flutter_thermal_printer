import 'dart:developer';

/// Submits exactly one RAW spooler job. These callbacks run synchronously on
/// the same isolate that owns the handle. A failed or partial write must not
/// finish the document as a successful job, nor automatically send it again.
///
/// The caller allocates native memory before opening the handle and captures
/// any native error at the failing call, before abort/close can change it.
bool runRawPrinterJob({
  required bool Function() open,
  required bool Function() startDocument,
  required bool Function() startPage,
  required bool Function() write,
  required bool Function() endPage,
  required bool Function() endDocument,
  required void Function() abort,
  required void Function() close,
}) {
  if (!open()) {
    return false;
  }

  var documentStarted = false;
  var completed = false;
  try {
    if (!startDocument()) {
      return false;
    }
    documentStarted = true;
    if (!startPage() || !write() || !endPage() || !endDocument()) {
      return false;
    }
    completed = true;
    return true;
  } finally {
    // AbortPrinter is best-effort: direct-print queues may already have sent
    // bytes to the device. Never automatically retry an uncertain job.
    if (documentStarted && !completed) {
      try {
        abort();
      } catch (error) {
        log('Windows RAW print abort failed: $error');
      }
    }
    try {
      close();
    } catch (error) {
      // Cleanup failure must not override successful spooler acceptance,
      // because returning false for an accepted job can cause a duplicate.
      log('Windows RAW printer close failed: $error');
    }
  }
}
