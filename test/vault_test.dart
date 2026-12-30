import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_mobile/data/scrobble.dart';
import 'package:music_mobile/data/spotify.dart';
import 'package:music_mobile/data/vault.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  Future<SharedPreferences> had(Map<String, Object> v) {
    SharedPreferences.setMockInitialValues(v);
    return SharedPreferences.getInstance();
  }

  // First, as the package's stand-in for the next one stays.
  test('without a Keystore nothing is lost', () async {
    const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => throw PlatformException(code: 'broken'));
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final prefs = await had({'spDc': 'cookie'});
    final vault = Vault(prefs);
    await vault.load();
    expect(vault.get('spDc'), 'cookie');
    await vault.set('brainzToken', 'new');
    expect(prefs.getString('brainzToken'), 'new');
    await vault.remove('spDc');
    expect(vault.get('spDc'), null);
  });

  test('sign-ins of before move in, and none stays in the settings', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final prefs = await had({'spDc': 'cookie', 'brainzToken': 't', 'brainzUser': 'u', 'saved': '[]'});
    final vault = Vault(prefs);
    await vault.load();
    expect(prefs.getKeys(), {'brainzUser', 'saved'});
    expect(Spotify(prefs, vault: vault).signedIn, true);
    final s = Scrobbler(prefs, vault: vault);
    expect(s.brainzUser, 'u');
    // As the app next opens.
    final again = Vault(prefs);
    await again.load();
    expect(again.get('spDc'), 'cookie');
    await s.disconnectBrainz();
    expect(s.brainzUser, null);
    expect(await const FlutterSecureStorage().read(key: 'brainzToken'), null);
  });
}
