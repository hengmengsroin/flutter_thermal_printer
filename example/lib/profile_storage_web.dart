import 'dart:js_interop';

const _storageKey = 'thermal_print_lab.bluetooth_profiles.v1';

@JS('localStorage')
external _BrowserStorage get _browserStorage;

extension type _BrowserStorage(JSObject _) implements JSObject {
  external JSString? getItem(JSString key);
  external void setItem(JSString key, JSString value);
}

String? readProfileStorage() =>
    _browserStorage.getItem(_storageKey.toJS)?.toDart;

void writeProfileStorage(String value) =>
    _browserStorage.setItem(_storageKey.toJS, value.toJS);
