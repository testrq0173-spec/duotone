import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

/// This app's version, the same as in pubspec.yaml (a test holds them together).
const appVersion = '1.3.2';

const _releases = 'https://api.github.com/repos/testrq0173-spec/duotone/releases?per_page=30';
const _channel = MethodChannel('duotone/update');

/// A version newer than this one, as published on GitHub.
class Release {
  const Release({required this.version, required this.notes, required this.url, required this.size, this.sha256});
  final String version;
  final String notes;
  final Uri url;
  final int size;
  final String? sha256;
}

enum UpdateState { idle, checking, latest, found, downloading, failed }

/// Looks for a newer version, downloads it and hands it to Android to install. The PC's
/// versions are published in the same place, so a release counts only with an APK in it.
class Updater extends ChangeNotifier {
  Updater(this._folder, {http.Client? client, this.version = appVersion}) : _http = client ?? http.Client();

  final Future<Directory> Function() _folder;
  final http.Client _http;
  final String version;

  UpdateState state = UpdateState.idle;
  Release? release;
  int percent = 0;
  String error = '';
  DateTime? _checked;

  static bool newer(String a, String b) {
    List<int> parts(String v) => v.replaceFirst('v', '').split('.').map((p) => int.tryParse(p) ?? 0).toList();
    final (x, y) = (parts(a), parts(b));
    for (var i = 0; i < 4; i++) {
      final d = (x.elementAtOrNull(i) ?? 0) - (y.elementAtOrNull(i) ?? 0);
      if (d != 0) return d > 0;
    }
    return false;
  }

  /// The newest of GitHub's list with an APK, if it's newer than [version].
  static Release? pick(List<dynamic> feed, String version) {
    Release? best;
    for (final r in feed.whereType<Map<String, dynamic>>()) {
      if (r['draft'] == true || r['prerelease'] == true) continue;
      final tag = '${r['tag_name']}'.replaceFirst('v', '');
      if (!newer(tag, best?.version ?? version)) continue;
      for (final a in (r['assets'] as List? ?? []).whereType<Map<String, dynamic>>()) {
        if (a['name'] != 'Duotone-$tag.apk') continue;
        final sum = '${a['digest']}';
        best = Release(
          version: tag,
          notes: '${r['body'] ?? ''}'.trim(),
          url: Uri.parse('${a['browser_download_url']}'),
          size: a['size'] as int? ?? 0,
          sha256: sum.startsWith('sha256:') ? sum.substring(7).toLowerCase() : null,
        );
      }
    }
    return best;
  }

  /// As [check], but not more than every six hours.
  Future<void> checkNowAndThen() async {
    final last = _checked;
    if (last != null && DateTime.now().difference(last) < const Duration(hours: 6)) return;
    await check();
  }

  Future<void> check() async {
    if (state == UpdateState.checking || state == UpdateState.downloading) return;
    _checked = DateTime.now();
    _to(UpdateState.checking);
    try {
      final r = await _http
          .get(
            Uri.parse(_releases),
            headers: {'Accept': 'application/vnd.github+json', 'User-Agent': 'Duotone/$version'},
          )
          .timeout(const Duration(seconds: 15));
      if (r.statusCode != 200) throw HttpException('GitHub ${r.statusCode}');
      release = pick(jsonDecode(utf8.decode(r.bodyBytes)) as List, version);
      _to(release == null ? UpdateState.latest : UpdateState.found);
    } catch (e) {
      _fail(e);
    }
  }

  /// Downloads [release], unless it's here from before, and opens Android's installer.
  Future<void> install() async {
    final r = release;
    if (r == null || state == UpdateState.downloading) return;
    percent = 0;
    _to(UpdateState.downloading);
    try {
      final folder = Directory('${(await _folder()).path}/updates')..createSync(recursive: true);
      final file = File('${folder.path}/Duotone-${r.version}.apk');
      if (!await _right(file, r)) {
        for (final old in folder.listSync()) {
          old.deleteSync(recursive: true);
        }
        await _download(r, file);
        if (!await _right(file, r)) {
          file.deleteSync();
          throw const FormatException('the download is damaged');
        }
      }
      await _channel.invokeMethod<void>('install', file.path);
      _to(UpdateState.found);
    } catch (e) {
      _fail(e);
    }
  }

  Future<void> _download(Release r, File file) async {
    final resp = await _http.send(http.Request('GET', r.url)).timeout(const Duration(seconds: 15));
    if (resp.statusCode != 200) throw HttpException('GitHub ${resp.statusCode}');
    final part = File('${file.path}.part');
    final out = part.openWrite();
    var got = 0;
    try {
      await for (final chunk in resp.stream.timeout(const Duration(seconds: 30))) {
        out.add(chunk);
        got += chunk.length;
        final now = r.size == 0 ? 0 : (got * 100 ~/ r.size).clamp(0, 100);
        if (now != percent) {
          percent = now;
          notifyListeners();
        }
      }
    } finally {
      await out.close();
    }
    part.renameSync(file.path);
  }

  static Future<bool> _right(File file, Release r) async {
    if (!file.existsSync() || file.lengthSync() != r.size) return false;
    // What can't be checked isn't installed.
    return r.sha256 != null && (await sha256.bind(file.openRead()).first).toString() == r.sha256;
  }

  void _to(UpdateState s) {
    state = s;
    notifyListeners();
  }

  void _fail(Object e) {
    debugPrint('update: $e');
    error = e is PlatformException ? e.message ?? e.code : '$e';
    _to(UpdateState.failed);
  }
}
