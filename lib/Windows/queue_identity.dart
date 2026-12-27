import '../utils/printer.dart';

/// The explicit native spooler queue is authoritative, even when the caller
/// changes the display name. Older Windows USB records used name only.
String? windowsQueueDestination(Printer printer) {
  if (printer.isSystemPrinter) {
    return printer.queueName;
  }
  final name = printer.name;
  return name == null || name.isEmpty ? null : name;
}
