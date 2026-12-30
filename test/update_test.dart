import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:music_mobile/data/update.dart';

Map<String, Object?> _release(String v, List<int> apk, {bool phone = true, bool draft = false}) => {
  'tag_name': 'v$v',
  'draft': draft,
  'prerelease': false,
  'body': 'Notes of $v',
  'assets': [
    {'name': 'Duotone-setup-$v.exe', 'size': 1, 'browser_download_url': 'https://x/pc'},
    if (phone)
      {
        'name': 'Duotone-$v.apk',
        'size': apk.length,
        'digest': 'sha256:${sha256.convert(apk)}',
        'browser_download_url': 'https://x/$v.apk',
      },
  ],
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final apk = List.generate(5000, (i) => i % 251);
  late Directory folder;
  late List<String> installed;
  late int downloads;

  setUp(() {
    folder = Directory.systemTemp.createTempSync('duotone_update');
    installed = [];
    downloads = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('duotone/update'),
      (call) async {
        installed.add(call.arguments as String);
        return null;
      },
    );
  });
  tearDown(() => folder.deleteSync(recursive: true));

  Updater updater(List<Object> feed, {List<int>? sent, int status = 200}) => Updater(
    () async => folder,
    version: '1.1.0',
    client: MockClient((r) async {
      if (r.url.host == 'api.github.com') return http.Response(jsonEncode(feed), status);
      downloads++;
      return http.Response.bytes(sent ?? apk, 200);
    }),
  );

  test('the version said is the one built', () {
    expect(File('pubspec.yaml').readAsStringSync(), contains('\nversion: $appVersion+'));
  });

  test('versions go by number', () {
    expect(Updater.newer('1.10.0', '1.9.9'), isTrue);
    expect(Updater.newer('v1.1.1', '1.1'), isTrue);
    expect(Updater.newer('1.1.0', '1.1.0'), isFalse);
    expect(Updater.newer('1.0.9', '1.1.0'), isFalse);
  });

  test('finds the newest version for the phone, downloads it once and installs it', () async {
    final u = updater([
      _release('1.4.0', apk, draft: true),
      _release('1.3.0', apk, phone: false),
      _release('1.2.0', apk),
      _release('1.1.0', apk),
    ]);
    await u.check();
    expect((u.state, u.release?.version, u.release?.notes), (UpdateState.found, '1.2.0', 'Notes of 1.2.0'));
    await u.install();
    expect((u.state, u.percent), (UpdateState.found, 100));
    expect(File(installed.single).readAsBytesSync(), apk);
    // Turned down in Android's own question, then wanted after all.
    await u.install();
    expect((installed.length, downloads), (2, 1));
  });

  test('a download is never installed that GitHub gives no hash of', () async {
    final r = _release('1.2.0', apk);
    ((r['assets'] as List).last as Map).remove('digest');
    final u = updater([r]);
    await u.check();
    await u.install();
    expect(u.state, UpdateState.failed);
    expect(installed, isEmpty);
  });

  test('a damaged download is never installed', () async {
    final u = updater([_release('1.2.0', apk)], sent: List.filled(apk.length, 7));
    await u.check();
    await u.install();
    expect(u.state, UpdateState.failed);
    expect(installed, isEmpty);
    expect(Directory('${folder.path}/updates').listSync(), isEmpty);
  });

  test('nothing newer, and GitHub out of reach', () async {
    final u = updater([_release('1.1.0', apk)]);
    await u.check();
    expect((u.state, u.release), (UpdateState.latest, null));
    final v = updater([], status: 403);
    await v.check();
    expect(v.state, UpdateState.failed);
  });
}
