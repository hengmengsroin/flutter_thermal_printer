import 'dart:convert';

import 'package:flutter_thermal_printer/flutter_thermal_printer.dart';

import 'profile_storage.dart';

/// Example-only, origin-local preferences. Synchronous by design: a browser
/// chooser must be invoked directly within the user's gesture.
class ProfileStore {
  ProfileStore({String? Function()? read, void Function(String)? write})
    : _read = read ?? readProfileStorage,
      _write = write ?? writeProfileStorage;

  static const maxProfiles = 16;
  static const maxStorageChars = 16384;

  final String? Function() _read;
  final void Function(String) _write;
  final Map<String, WebBluetoothProfilePreference> _profiles = {};
  bool _loaded = false;
  bool _storageAvailable = true;

  bool get storageAvailable {
    _load();
    return _storageAvailable;
  }

  List<WebBluetoothProfilePreference> get profiles {
    _load();
    return List<WebBluetoothProfilePreference>.unmodifiable(_profiles.values);
  }

  bool contains(String? id) {
    _load();
    return id != null && _profiles.containsKey(id);
  }

  void _load() {
    if (_loaded) return;
    _loaded = true;
    String? raw;
    try {
      raw = _read();
    } catch (_) {
      _storageAvailable = false;
      return;
    }
    if (raw == null || raw.length > maxStorageChars) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List<Object?>) return;
      final duplicates = <String>{};
      for (final item in decoded.take(maxProfiles)) {
        if (item is! Map<String, dynamic>) continue;
        final profile = WebBluetoothProfilePreference.fromJson(item);
        if (profile != null && _validSize(profile)) {
          final id = profile.browserDeviceId;
          if (duplicates.contains(id)) continue;
          if (_profiles.containsKey(id)) {
            _profiles.remove(id);
            duplicates.add(id);
          } else {
            _profiles[id] = profile;
          }
        }
      }
    } catch (_) {
      // Unusable or corrupted browser data is ignored, not trusted.
      _profiles.clear();
    }
  }

  bool _validSize(WebBluetoothProfilePreference profile) =>
      profile.browserDeviceId.isNotEmpty &&
      profile.browserDeviceId.length <= 1024;

  /// Returns whether persistence succeeded, while retaining an in-memory
  /// preference when storage is denied or full.
  bool remember(WebBluetoothProfilePreference profile) {
    _load();
    final validated = WebBluetoothProfilePreference.fromJson(profile.toJson());
    if (validated == null || !_validSize(validated)) return false;
    _profiles.remove(validated.browserDeviceId);
    _profiles[validated.browserDeviceId] = validated;
    while (_profiles.length > maxProfiles) {
      _profiles.remove(_profiles.keys.first);
    }
    return _persist();
  }

  /// Only the exact opaque browser ID is removed. Other device profiles stay.
  bool forget(String? id) {
    _load();
    if (id != null) _profiles.remove(id);
    return _persist();
  }

  bool _persist() {
    if (!_storageAvailable) return false;
    try {
      String encode() => jsonEncode(
        _profiles.values.map((profile) => profile.toJson()).toList(),
      );
      var encoded = encode();
      while (encoded.length > maxStorageChars && _profiles.length > 1) {
        _profiles.remove(_profiles.keys.first);
        encoded = encode();
      }
      if (encoded.length > maxStorageChars) return false;
      _write(encoded);
      return true;
    } catch (_) {
      _storageAvailable = false;
      return false;
    }
  }
}
