/// The last stage reached by an explicit, read-only browser BLE connection
/// validation. A ready transport does not prove firmware or print success.
enum WebBluetoothConnectionStage {
  notSelected,
  busy,
  gattConnectionFailed,
  gattDiscoveryFailed,
  noWritableTarget,
  ambiguousWritableTarget,
  profileNotAvailable,
  connectionChanged,
  ready,
}

/// A normalized service/characteristic pair observed as a supported writable
/// transport. This identifies GATT routing, not a printer command language.
class WebBluetoothGattTarget {
  const WebBluetoothGattTarget(this.serviceUuid, this.characteristicUuid);
  final String serviceUuid;
  final String characteristicUuid;

  String get label =>
      '${serviceUuid.split('-').first} / ${characteristicUuid.split('-').first}';
}

/// A merchant-confirmed working transport for one opaque browser device ID.
/// Keep only in local, origin-scoped storage; do not sync it to a server.
class WebBluetoothProfilePreference {
  const WebBluetoothProfilePreference({
    required this.browserDeviceId,
    required this.serviceUuid,
    required this.characteristicUuid,
  });

  final String browserDeviceId;
  final String serviceUuid;
  final String characteristicUuid;

  Map<String, dynamic> toJson() => {
    'browserDeviceId': browserDeviceId,
    'serviceUuid': serviceUuid,
    'characteristicUuid': characteristicUuid,
  };

  static WebBluetoothProfilePreference? fromJson(Map<String, dynamic> json) {
    final id = json['browserDeviceId'];
    final service = json['serviceUuid'];
    final characteristic = json['characteristicUuid'];
    if (id is! String ||
        id.isEmpty ||
        id.length > 1024 ||
        service is! String ||
        characteristic is! String) {
      return null;
    }
    final uuid = RegExp(
      r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
    );
    if (!uuid.hasMatch(service) || !uuid.hasMatch(characteristic)) {
      return null;
    }
    return WebBluetoothProfilePreference(
      browserDeviceId: id,
      serviceUuid: service.toLowerCase(),
      characteristicUuid: characteristic.toLowerCase(),
    );
  }
}

/// Sanitized result: only UUIDs visible within the browser's permission scope.
/// Never contains a device ID, device name, exception text, or print content.
class WebBluetoothConnectionDiagnostic {
  WebBluetoothConnectionDiagnostic(
    this.stage, {
    Iterable<String> requestedServices = const [],
    Iterable<String> observedServices = const [],
    Iterable<String> observedWritableTargets = const [],
    Iterable<WebBluetoothGattTarget> matchedTargets = const [],
    this.rememberedProfileReused = false,
    this.rememberedProfileRejected = false,
    this.selectedTarget,
  }) : requestedServices = List.unmodifiable(requestedServices),
       observedServices = List.unmodifiable(observedServices),
       observedWritableTargets = List.unmodifiable(observedWritableTargets),
       matchedTargets = List.unmodifiable(matchedTargets);

  final WebBluetoothConnectionStage stage;
  final List<String> requestedServices;
  final List<String> observedServices;
  final List<String> observedWritableTargets;
  final List<WebBluetoothGattTarget> matchedTargets;
  final bool rememberedProfileReused;
  final bool rememberedProfileRejected;
  final WebBluetoothGattTarget? selectedTarget;

  bool get ready => stage == WebBluetoothConnectionStage.ready;

  String get message {
    if (rememberedProfileRejected) {
      return 'Saved Bluetooth profile is no longer an exact writable match. Choose a verified profile again or use Advanced UUIDs.';
    }
    if (ready && rememberedProfileReused) {
      return 'Remembered Bluetooth profile revalidated. Check printer language and approve a new job before printing.';
    }
    return switch (stage) {
      WebBluetoothConnectionStage.notSelected =>
        'Select the printer using the browser Bluetooth chooser first.',
      WebBluetoothConnectionStage.busy =>
        'A printer connection is already being checked. Wait and try again.',
      WebBluetoothConnectionStage.gattConnectionFailed => 'Bluetooth link failed before service discovery. Turn the printer on, move close and close other connected printer apps; try Connect again.',
      WebBluetoothConnectionStage.gattDiscoveryFailed => 'Bluetooth linked, but the browser could not read permitted GATT services. Check permission and the documented service UUID.',
      WebBluetoothConnectionStage.noWritableTarget => 'Bluetooth linked, but no supported writable printer target was found in permitted GATT services. Use Advanced with verified service and write UUIDs.',
      WebBluetoothConnectionStage.ambiguousWritableTarget => 'Multiple supported writable targets are visible. Choose the intended print profile, or use Advanced UUIDs.',
      WebBluetoothConnectionStage.profileNotAvailable => 'This profile is no longer available in the current selection. Choose the printer again or use Advanced UUIDs.',
      WebBluetoothConnectionStage.connectionChanged =>
        'Bluetooth disconnected or changed while validating. Connect again.',
      WebBluetoothConnectionStage.ready => 'Writable Bluetooth transport validated. Select the correct printer language before sending.',
    };
  }
}
