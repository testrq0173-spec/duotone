import 'package:flutter/foundation.dart';

/// What happened while songs loaded, and how long each step took: the newest lines, for
/// Settings › About to share, and all of them in `adb logcat -s flutter`.
final loadLog = <String>[];

void noteLoad(String line) {
  final now = DateTime.now().toIso8601String();
  loadLog.add('${now.substring(5, 23).replaceFirst('T', ' ')}  $line');
  if (loadLog.length > 400) loadLog.removeRange(0, 100);
  debugPrint('load: $line');
}
