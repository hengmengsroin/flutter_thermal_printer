/// The last stage reached by an explicit, read-only browser BLE connection
/// validation. A ready transport does not prove firmware or print success.
enum WebBluetoothConnectionStage {
  notSelected,
  busy,
  gattConnectionFailed,
  gattDiscoveryFailed,
  noWritableTarget,
  ambiguousWritableTarget,
  connectionChanged,
  ready,
}

/// Sanitized result: only UUIDs visible within the browser's permission scope.
/// Never contains a device ID, device name, exception text, or print content.
class WebBluetoothConnectionDiagnostic {
  WebBluetoothConnectionDiagnostic(
    this.stage, {
    Iterable<String> requestedServices = const [],
    Iterable<String> observedServices = const [],
    Iterable<String> observedWritableTargets = const [],
  }) : requestedServices = List.unmodifiable(requestedServices),
       observedServices = List.unmodifiable(observedServices),
       observedWritableTargets = List.unmodifiable(observedWritableTargets);

  final WebBluetoothConnectionStage stage;
  final List<String> requestedServices;
  final List<String> observedServices;
  final List<String> observedWritableTargets;

  bool get ready => stage == WebBluetoothConnectionStage.ready;

  String get message => switch (stage) {
    WebBluetoothConnectionStage.notSelected =>
      'Select the printer using the browser Bluetooth chooser first.',
    WebBluetoothConnectionStage.busy =>
      'A printer connection is already being checked. Wait and try again.',
    WebBluetoothConnectionStage.gattConnectionFailed =>
      'Bluetooth link failed before service discovery. Turn the printer on, move close and close other connected printer apps; try Connect again.',
    WebBluetoothConnectionStage.gattDiscoveryFailed =>
      'Bluetooth linked, but the browser could not read permitted GATT services. Check permission and the documented service UUID.',
    WebBluetoothConnectionStage.noWritableTarget =>
      'Bluetooth linked, but no supported writable printer target was found in permitted GATT services. Use Advanced with verified service and write UUIDs.',
    WebBluetoothConnectionStage.ambiguousWritableTarget =>
      'Multiple supported writable targets are visible. Use Advanced with the exact documented service and write UUIDs.',
    WebBluetoothConnectionStage.connectionChanged =>
      'Bluetooth disconnected or changed while validating. Connect again.',
    WebBluetoothConnectionStage.ready =>
      'Writable Bluetooth transport validated. Select the correct printer language before sending.',
  };
}
