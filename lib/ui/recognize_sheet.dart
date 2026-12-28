import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:record/record.dart';

import '../data/models.dart';
import '../data/music_api.dart';
import '../data/recognize.dart';
import '../data/words.dart';
import 'app.dart';
import 'common.dart';
import 'look.dart';

void showRecognize(BuildContext context) => showModalBottomSheet<void>(
  context: context,
  useRootNavigator: true,
  isScrollControlled: true,
  builder: (_) => const _Recognize(),
);

(String, int, int) _sign(Int16List samples) {
  final s = Signature(samples);
  return (s.uri, s.milliseconds, s.bands.fold(0, (n, b) => n + b.length));
}

/// Listens through the microphone and asks Shazam which song it is. Only a signature of
/// the sound leaves the phone.
class _Recognize extends StatefulWidget {
  const _Recognize();
  @override
  State<_Recognize> createState() => _RecognizeState();
}

class _RecognizeState extends State<_Recognize> {
  final _mic = AudioRecorder();
  final _shazam = Shazam();
  StreamSubscription<Uint8List>? _sound;
  bool _listening = true;
  bool _asking = false;
  String? _failed;
  Heard? _heard;
  Track? _track;
  late final _api = Services.of(context).api;
  late final _player = Services.of(context).player;
  late final _wasPlaying = _player.playing;

  @override
  void initState() {
    super.initState();
    unawaited(_listen());
  }

  Future<void> _listen() async {
    setState(() {
      _listening = true;
      _failed = _heard = _track = null;
    });
    try {
      if (!await _mic.hasPermission()) return _fail(tr('own-mic-needed'));
      // Its own music would be what's heard.
      if (_wasPlaying) await _player.pause();
      final sound = await _mic.startStream(
        const RecordConfig(encoder: AudioEncoder.pcm16bits, sampleRate: shazamRate, numChannels: 1),
      );
      final all = BytesBuilder(copy: false);
      var next = 4;
      _sound = sound.listen((part) {
        all.add(part);
        final seconds = all.length ~/ (shazamRate * 2);
        if (seconds < next || _asking || !_listening) return;
        // Asked with more each time, up to 12 seconds.
        next = seconds + 3;
        unawaited(_ask(Uint8List.fromList(all.toBytes()), last: seconds >= 12));
      });
    } catch (e) {
      debugPrint('recognize: $e');
      _fail(tr('recognize-failed'));
    }
  }

  Future<void> _ask(Uint8List bytes, {required bool last}) async {
    setState(() => _asking = true);
    try {
      final samples = Int16List.sublistView(bytes, 0, bytes.length & ~1);
      final (uri, ms, peaks) = await compute(_sign, samples);
      final heard = peaks == 0 ? null : await _shazam.identifyUri(uri, ms);
      if (!mounted || !_listening) return;
      if (heard != null) {
        await _stop();
        setState(() => _heard = heard);
        final found = await _api.search('${heard.title} ${heard.artist}', SearchKind.songs);
        if (mounted) setState(() => _track = found.tracks.firstOrNull);
      } else if (last) {
        _fail(tr('recognize-no-match-line'));
      }
    } on MusicException catch (e) {
      _fail(e.message);
    } catch (e) {
      debugPrint('recognize: $e');
      if (_heard == null) _fail(tr('recognize-failed'));
    } finally {
      if (mounted) setState(() => _asking = false);
    }
  }

  void _fail(String why) {
    unawaited(_stop());
    if (mounted) setState(() => _failed = why);
  }

  Future<void> _stop() async {
    _listening = false;
    await _sound?.cancel();
    if (await _mic.isRecording()) await _mic.stop();
  }

  @override
  void dispose() {
    unawaited(_stop().whenComplete(_mic.dispose));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final (heard, track) = (_heard, _track);
    final s = Services.of(context);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 4, 24, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (track != null)
              Cover(track.art(400), size: 150, radius: 10)
            else
              SizedBox.square(
                dimension: 110,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (_failed == null) const CircularProgressIndicator(strokeWidth: 3),
                    Icon(_failed == null ? Lucide.micVocal : Lucide.headphones, size: 40),
                  ],
                ),
              ),
            const SizedBox(height: 18),
            Text(
              heard?.title ??
                  (_failed != null
                      ? tr('recognize-no-match')
                      : tr(_asking ? 'recognize-identifying' : 'recognize-listening')),
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 4),
            Text(
              heard?.artist ?? _failed ?? tr(_asking ? 'recognize-identifying-line' : 'recognize-listening-line'),
              textAlign: TextAlign.center,
              style: TextStyle(color: Glass.of(context).dim),
            ),
            const SizedBox(height: 18),
            Wrap(
              spacing: 10,
              children: [
                if (track != null) ...[
                  FilledButton.icon(
                    onPressed: () {
                      Navigator.pop(context);
                      s.player.playWithRadio(track);
                    },
                    icon: const Icon(Icons.play_arrow_rounded),
                    label: Text(tr('recognize-play')),
                  ),
                  LikeButton(track),
                ],
                if (_failed != null) FilledButton(onPressed: _listen, child: Text(tr('ui-try-again'))),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
