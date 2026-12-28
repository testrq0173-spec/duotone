import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import 'player.dart';

/// Android's home screen widget (`MusicWidget.kt`): told what plays, and does what's
/// pressed on it.
class HomeWidget {
  HomeWidget(this._player, {bool? on}) {
    if (!(on ?? Platform.isAndroid)) return;
    _channel.setMethodCallHandler((call) async => _press(call.arguments));
    // Pressed while the app wasn't running, which opened it.
    unawaited(_channel.invokeMethod<String>('pending').then(_press, onError: (_) {}));
    _player.addListener(_show);
    _show();
  }

  static const _channel = MethodChannel('duotone/widget');
  final Player _player;
  (String?, String?, String?, bool)? _shown;

  void _show() {
    final t = _player.current;
    final now = (t?.title, t?.artist, t?.art(300), _player.playing);
    if (now == _shown) return;
    _shown = now;
    final (title, artist, art, playing) = now;
    unawaited(
      _channel
          .invokeMethod<void>('show', {'title': title, 'artist': artist, 'art': art, 'playing': playing})
          .catchError((_) {}),
    );
  }

  Future<void> _press(Object? what) async => switch (what) {
    'play' => _player.playing ? _player.pause() : _player.play(),
    'next' => _player.skipToNext(),
    'prev' => _player.skipToPrevious(),
    _ => null,
  };
}
