import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_thermal_printer/flutter_thermal_printer.dart';
import 'package:flutter_thermal_printer_example/profile_store.dart';

WebBluetoothProfilePreference profile(String id) =>
    WebBluetoothProfilePreference(
      browserDeviceId: id,
      serviceUuid: '000018f0-0000-1000-8000-00805f9b34fb',
      characteristicUuid: '00002af1-0000-1000-8000-00805f9b34fb',
    );

void main() {
  test('restore is synchronous, exact ID and only profile fields persist', () {
    String? raw;
    ProfileStore makeStore() =>
        ProfileStore(read: () => raw, write: (value) => raw = value);
    final first = makeStore();
    expect(first.remember(profile('opaque-id-a')), isTrue);
    expect(first.remember(profile('opaque-id-b')), isTrue);
    final restored = makeStore();
    expect(restored.profiles.length, 2);
    expect(restored.contains('opaque-id-a'), isTrue);
    expect(restored.contains('OPAQUE-ID-A'), isFalse);
    expect(restored.forget('opaque-id-a'), isTrue);
    expect(makeStore().contains('opaque-id-a'), isFalse);
    expect(makeStore().contains('opaque-id-b'), isTrue);
    final record = (jsonDecode(raw!) as List).single as Map;
    expect(record.keys.toSet(), {
      'browserDeviceId',
      'serviceUuid',
      'characteristicUuid',
    });
  });

  test('invalid and oversized stored data are ignored', () {
    for (final bad in ['{', '{}', '["bad"]', 'x' * 17000]) {
      final store = ProfileStore(read: () => bad, write: (_) {});
      expect(store.profiles, isEmpty);
    }
    final raw = jsonEncode([
      {
        'browserDeviceId': 'invalid',
        'serviceUuid': 'oops',
        'characteristicUuid': 'oops',
      },
      profile('valid').toJson(),
    ]);
    final store = ProfileStore(read: () => raw, write: (_) {});
    expect(store.profiles.map((p) => p.browserDeviceId), ['valid']);
  });

  test(
    'duplicate stored browser IDs are rejected instead of choosing a pair',
    () {
      final raw = jsonEncode([
        profile('duplicate').toJson(),
        const WebBluetoothProfilePreference(
          browserDeviceId: 'duplicate',
          serviceUuid: 'e7810a71-73ae-499d-8c15-faa9aef0c3f2',
          characteristicUuid: 'bef8d6c9-9c21-4c9e-b632-bd58c1009f9f',
        ).toJson(),
        profile('valid').toJson(),
      ]);
      final store = ProfileStore(read: () => raw, write: (_) {});
      expect(store.profiles.map((p) => p.browserDeviceId), ['valid']);
    },
  );

  test('denied storage reads retain in-memory preferences without writing', () {
    var writes = 0;
    final store = ProfileStore(
      read: () => throw StateError('denied'),
      write: (_) {
        writes++;
      },
    );
    expect(store.remember(profile('temp')), isFalse);
    expect(store.storageAvailable, isFalse);
    expect(store.contains('temp'), isTrue);
    expect(store.forget('temp'), isFalse);
    expect(store.contains('temp'), isFalse);
    expect(writes, 0);
  });

  test('write failure keeps session state but never reports persistence', () {
    final store = ProfileStore(
      read: () => null,
      write: (_) => throw StateError('quota'),
    );
    expect(store.remember(profile('temporary')), isFalse);
    expect(store.contains('temporary'), isTrue);
    expect(store.storageAvailable, isFalse);
    expect(store.forget('temporary'), isFalse);
    expect(store.profiles, isEmpty);
  });

  test(
    'bounded store evicts oldest; exact same ID is replaced not duplicated',
    () {
      String? raw;
      final store = ProfileStore(
        read: () => raw,
        write: (value) => raw = value,
      );
      for (var i = 0; i < ProfileStore.maxProfiles + 1; i++) {
        expect(store.remember(profile('device-$i')), isTrue);
      }
      expect(store.profiles.length, ProfileStore.maxProfiles);
      expect(store.contains('device-0'), isFalse);
      expect(store.remember(profile('device-1')), isTrue);
      expect(store.profiles.length, ProfileStore.maxProfiles);
      expect(store.profiles.last.browserDeviceId, 'device-1');
      expect(raw!.length, lessThanOrEqualTo(ProfileStore.maxStorageChars));
    },
  );
}
