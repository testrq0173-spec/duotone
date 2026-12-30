import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The sign-ins and keys, encrypted with a key that Android's Keystore never gives out.
/// A backup of the app to another phone has them without that key, so they're of no use there.
///
/// Where the Keystore doesn't work, they stay in the app's own settings as before 1.3.1:
/// better that than to lose a sign-in.
class Vault {
  Vault(this._prefs);
  final SharedPreferences _prefs;
  static const _store = FlutterSecureStorage();
  static const _names = ['lastfmSecret', 'lastfmSession', 'brainzToken', 'spDc', 'connectSealedKeys'];
  final _open = <String, String>{};
  bool _works = false;

  /// Reads all of it, so that [get] needn't wait, and moves in what's still in the settings.
  Future<void> load() async {
    try {
      const wait = Duration(seconds: 5);
      for (final k in _names) {
        if (await _store.read(key: k).timeout(wait) case final String v) _open[k] = v;
      }
      _works = true;
      for (final k in _names) {
        // What's there was written while the Keystore didn't work, so it's the newer one.
        if (_prefs.getString(k) case final String v) await set(k, v).timeout(wait);
      }
    } catch (e) {
      debugPrint('vault: $e');
    }
  }

  String? get(String name) => _prefs.getString(name) ?? _open[name];

  Future<void> set(String name, String value) async {
    if (_works) {
      try {
        await _store.write(key: name, value: value);
        // The plain one goes only once the other can be read.
        if (await _store.read(key: name) == value) {
          _open[name] = value;
          await _prefs.remove(name);
          return;
        }
      } catch (e) {
        debugPrint('vault: $e');
      }
    }
    await _prefs.setString(name, value);
  }

  Future<void> remove(String name) async {
    _open.remove(name);
    await _prefs.remove(name);
    if (!_works) return;
    try {
      await _store.delete(key: name);
    } catch (e) {
      debugPrint('vault: $e');
    }
  }
}
