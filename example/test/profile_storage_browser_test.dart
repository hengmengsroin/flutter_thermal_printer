@TestOn('browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_thermal_printer/flutter_thermal_printer.dart';
import 'package:flutter_thermal_printer_example/profile_storage.dart';
import 'package:flutter_thermal_printer_example/profile_store.dart';

void main() {
  test('browser localStorage restores and removes a synthetic profile', () {
    // Runs only in an isolated test browser. Restore preexisting fixture data.
    final previous = readProfileStorage();
    addTearDown(() => writeProfileStorage(previous ?? '[]'));
    writeProfileStorage('[]');
    const id = 'synthetic-browser-profile-test';
    final store = ProfileStore();
    expect(
      store.remember(
        const WebBluetoothProfilePreference(
          browserDeviceId: id,
          serviceUuid: '000018f0-0000-1000-8000-00805f9b34fb',
          characteristicUuid: '00002af1-0000-1000-8000-00805f9b34fb',
        ),
      ),
      isTrue,
    );
    final restored = ProfileStore();
    expect(restored.contains(id), isTrue);
    expect(restored.forget(id), isTrue);
    expect(ProfileStore().contains(id), isFalse);
  });
}
