@Skip('downloads the published version from GitHub')
library;

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_mobile/data/update.dart';

/// flutter test --run-skipped test/live_update_test.dart
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('an older copy finds, downloads and checks what is published', () async {
    HttpOverrides.global = null;
    final folder = Directory.systemTemp.createTempSync('duotone_live');
    addTearDown(() => folder.deleteSync(recursive: true));
    String? handed;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('duotone/update'),
      (call) async => handed = call.arguments as String,
    );
    final u = Updater(() async => folder, version: '1.0.0');
    await u.check();
    expect(u.state, UpdateState.found, reason: u.error);
    await u.install();
    expect(u.state, UpdateState.found, reason: u.error);
    // ignore: avoid_print
    print('${u.release!.version}: ${File(handed!).lengthSync()} bytes, sha256 ${u.release!.sha256}');
    final now = Updater(() async => folder);
    await now.check();
    expect(now.state, UpdateState.latest);
  }, timeout: const Timeout(Duration(minutes: 2)));
}
