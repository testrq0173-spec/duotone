import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:music_mobile/data/downloads.dart';
import 'package:music_mobile/data/library.dart';
import 'package:music_mobile/data/lyrics.dart';
import 'package:music_mobile/data/models.dart';
import 'package:music_mobile/data/music_api.dart';
import 'package:music_mobile/data/preset.dart';
import 'package:music_mobile/data/scrobble.dart';
import 'package:music_mobile/data/settings.dart';
import 'package:music_mobile/data/spotify.dart';
import 'package:music_mobile/data/song_cache.dart';
import 'package:music_mobile/data/sponsorblock.dart';
import 'package:music_mobile/data/taste.dart';
import 'package:music_mobile/data/translate.dart';
import 'package:music_mobile/data/update.dart';
import 'package:music_mobile/data/words.dart';
import 'package:music_mobile/player/connect.dart';
import 'package:music_mobile/player/jam.dart';
import 'package:music_mobile/player/player.dart';
import 'package:music_mobile/ui/app.dart';
import 'package:music_mobile/ui/transfer_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

Track song(String id, [String title = '']) => Track(
  id: id,
  title: title.isEmpty ? id : title,
  artist: 'Artist of $id',
  duration: const Duration(minutes: 3, seconds: 20),
);

class FakeApi extends MusicApi {
  final asked = <String>[];
  final failing = <String, Object>{};
  List<Track> more = [];
  final radios = <String, List<Track>>{};
  final near = <String, List<Shelf>>{};
  List<Shelf> shelves = [];
  int? size;
  bool hls = false;
  double? loudness;
  Track? video;

  @override
  Future<Track?> videoOf(Track t) async => video;
  @override
  Future<({Uri url, String userAgent, bool hls})?> picture(String id, int lines) async => null;

  @override
  Future<AudioStream> stream(String id, {bool sure = false}) async {
    asked.add(id);
    final e = failing[id];
    if (e != null) throw e;
    return AudioStream(
      url: Uri.parse('https://audio.test/$id'),
      userAgent: 'ua',
      hls: hls,
      expires: DateTime.now().add(const Duration(hours: 1)),
      size: size,
      loudnessDb: loudness,
    );
  }

  @override
  Future<List<Track>> radio(String id) async => radios[id] ?? more;
  @override
  Future<List<Shelf>> related(String id) async => near[id] ?? const [];
  @override
  Future<HomeFeed> home([String? params]) async =>
      HomeFeed(const [HomeChip('Energize', 'e'), HomeChip('Workout', 'w'), HomeChip('Relax', 'r')], shelves);
  @override
  Future<Shelf> search(String query, SearchKind kind) async => switch (kind) {
    SearchKind.songs || SearchKind.videos => Shelf(title: '', tracks: more),
    _ => const Shelf(
      title: '',
      collections: [Collection(browseId: 'UC1', title: 'Found artist', subtitle: 'Artist')],
    ),
  };
  @override
  Future<List<String>> suggestions(String input) async => ['$input suggested'];
  @override
  Future<List<Shelf>> page(PageLink link) async => shelves;
  @override
  Future<List<Shelf>> charts() async => shelves;
  @override
  Future<List<MoodGroup>> moods() async => [
    const MoodGroup('Genres', [Mood('Bollywood', 'p', 0xFFFF0000), Mood('Lofi', 'q', 0xFF00FF00)]),
  ];
  @override
  Future<ArtistPage> artist(String id) async => ArtistPage(
    name: 'Found artist',
    about: 'Words about them',
    shelves: [
      Shelf(title: 'Top songs', tracks: more, more: const PageLink('VLx')),
      ...shelves,
    ],
  );
  @override
  Future<List<Track>> collection(Collection c) async => more;
}

class FakeLyrics extends LyricsApi {
  @override
  Future<Lyrics?> of(Track t, {String? source}) async => Lyrics(
    [
      // Sung word by word, halfway through its second word at the start.
      const LyricLine(Duration.zero, 'Sung word by word', [
        LyricWord(Duration.zero, Duration(milliseconds: 50), 0, 4),
        LyricWord(Duration(milliseconds: 50), Duration(milliseconds: 250), 5, 9),
        LyricWord(Duration(seconds: 1), Duration(seconds: 2), 10, 12),
      ]),
      for (var i = 1; i < 12; i++) LyricLine(Duration(seconds: i * 5), 'Line number $i of the song'),
    ],
    'LRCLIB',
    link: 'https://lrclib.net',
  );
}

class FakeSponsor extends SponsorBlock {
  List<Segment> found = [];
  @override
  Future<List<Segment>> of(String id) async => found;
}

class FakeTranslator extends Translator {
  @override
  Future<LineWords> of(String id, List<String> lines, String to) async => LineWords(
    [for (final (i, _) in lines.indexed) 'Translated line $i'],
    [for (final (i, _) in lines.indexed) i == 1 ? 'Latin letters' : null],
  );
}

/// The app's services around [made].
Services services(
  ({Player player, FakeApi api, Settings settings, Downloads downloads, FakeSponsor sponsor, Taste taste}) made,
  SharedPreferences prefs,
  Library library, {
  LyricsApi? words,
  Connect? connect,
}) => Services(
  api: made.api,
  library: library,
  taste: made.taste,
  player: made.player,
  lyrics: words ?? FakeLyrics(),
  settings: made.settings,
  downloads: made.downloads,
  scrobbler: Scrobbler(prefs),
  spotify: SpotifyImport(Transfer(Spotify(prefs), made.api, library)),
  translator: FakeTranslator(),
  jam: Jam(made.player, made.settings),
  updater: Updater(() async => Directory.systemTemp, client: MockClient((_) async => http.Response('[]', 200))),
  connect: connect ?? Connect(made.player, made.settings, prefs, findPort: 0),
);

/// Everything the player needs, on what's in [prefs].
Future<({Player player, FakeApi api, Settings settings, Downloads downloads, FakeSponsor sponsor, Taste taste})> makePlayer(
  SharedPreferences prefs, {
  FakeApi? api,
  void Function(Track)? onPlayed,
  SongCache? kept,
}) async {
  api ??= FakeApi();
  final settings = Settings(prefs);
  final downloads = Downloads(prefs, api, Directory('${Directory.systemTemp.path}/duotone_none'));
  final sponsor = FakeSponsor();
  final taste = Taste(prefs);
  final player = Player(api, settings, downloads, sponsor, prefs, onPlayed: onPlayed, taste: taste, kept: kept);
  return (taste: taste, player: player, api: api, settings: settings, downloads: downloads, sponsor: sponsor);
}

/// The phone's audio, without sound: loads at once, unless told that an address fails.
class FakeAudio extends JustAudioPlatform {
  FakePlayer? last;
  final loaded = <String>[];
  final brokenOnce = <String>{};
  Map<String, String>? headers;

  @override
  Future<AudioPlayerPlatform> init(InitRequest r) async => last = FakePlayer(r.id, this);
  @override
  Future<DisposePlayerResponse> disposePlayer(DisposePlayerRequest r) async => DisposePlayerResponse();
  @override
  Future<DisposeAllPlayersResponse> disposeAllPlayers(DisposeAllPlayersRequest r) async => DisposeAllPlayersResponse();
}

class FakePlayer extends AudioPlayerPlatform {
  FakePlayer(super.id, this.audio);
  final FakeAudio audio;
  final _events = StreamController<PlaybackEventMessage>.broadcast();
  final _data = StreamController<PlayerDataMessage>.broadcast();
  Duration at = Duration.zero;
  double volume = 1;
  final seeks = <Duration>[];

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream => _events.stream;
  @override
  Stream<PlayerDataMessage> get playerDataMessageStream => _data.stream;

  void emit(ProcessingStateMessage s) => _events.add(
    PlaybackEventMessage(
      processingState: s,
      updateTime: DateTime.now(),
      updatePosition: at,
      bufferedPosition: const Duration(minutes: 2),
      duration: const Duration(minutes: 3, seconds: 20),
      icyMetadata: null,
      currentIndex: 0,
      androidAudioSessionId: null,
    ),
  );

  /// Paused from outside, as a phone call does.
  void outside({required bool playing}) => _data.add(PlayerDataMessage(playing: playing));

  @override
  Future<LoadResponse> load(LoadRequest r) async {
    final list = r.audioSourceMessage as ConcatenatingAudioSourceMessage;
    final source = list.children.first as UriAudioSourceMessage;
    audio.headers = source.headers;
    final uri = source.uri;
    final id = uri.split('/').last;
    audio.loaded.add(id);
    if (audio.brokenOnce.remove(id)) throw PlatformException(code: '0', message: 'Source error');
    at = r.initialPosition ?? Duration.zero;
    emit(ProcessingStateMessage.ready);
    return LoadResponse(duration: const Duration(minutes: 3, seconds: 20));
  }

  @override
  Future<PlayResponse> play(PlayRequest r) async => PlayResponse();
  @override
  Future<PauseResponse> pause(PauseRequest r) async => PauseResponse();
  @override
  Future<SeekResponse> seek(SeekRequest r) async {
    at = r.position ?? Duration.zero;
    seeks.add(at);
    emit(ProcessingStateMessage.ready);
    return SeekResponse();
  }

  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest r) async {
    volume = r.volume;
    return SetVolumeResponse();
  }

  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest r) async => SetSpeedResponse();
  @override
  Future<SetPitchResponse> setPitch(SetPitchRequest r) async => SetPitchResponse();
  @override
  Future<SetSkipSilenceResponse> setSkipSilence(SetSkipSilenceRequest r) async => SetSkipSilenceResponse();
  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest r) async => SetLoopModeResponse();
  @override
  Future<SetShuffleModeResponse> setShuffleMode(SetShuffleModeRequest r) async => SetShuffleModeResponse();
  @override
  Future<SetShuffleOrderResponse> setShuffleOrder(SetShuffleOrderRequest r) async => SetShuffleOrderResponse();
  @override
  Future<SetAndroidAudioAttributesResponse> setAndroidAudioAttributes(SetAndroidAudioAttributesRequest r) async =>
      SetAndroidAudioAttributesResponse();
  final gains = <int, double>{};
  @override
  Future<AudioEffectSetEnabledResponse> audioEffectSetEnabled(AudioEffectSetEnabledRequest r) async =>
      AudioEffectSetEnabledResponse();
  @override
  Future<AndroidEqualizerGetParametersResponse> androidEqualizerGetParameters(
    AndroidEqualizerGetParametersRequest r,
  ) async => AndroidEqualizerGetParametersResponse(
    parameters: AndroidEqualizerParametersMessage(
      minDecibels: -15,
      maxDecibels: 15,
      bands: [
        for (final (i, hz) in const [60.0, 230.0, 910.0, 3600.0, 14000.0].indexed)
          AndroidEqualizerBandMessage(index: i, lowerFrequency: hz, upperFrequency: hz, centerFrequency: hz, gain: 0),
      ],
    ),
  );
  @override
  Future<AndroidEqualizerBandSetGainResponse> androidEqualizerBandSetGain(AndroidEqualizerBandSetGainRequest r) async {
    gains[r.bandIndex] = r.gain;
    return AndroidEqualizerBandSetGainResponse();
  }

  @override
  Future<DisposeResponse> dispose(DisposeRequest r) async => DisposeResponse();
}

FakeAudio useFakeAudio() {
  final audio = FakeAudio();
  JustAudioPlatform.instance = audio;
  for (final name in const ['com.ryanheise.audio_session', 'com.ryanheise.android_audio_manager']) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      MethodChannel(name),
      (_) async => null,
    );
  }
  return audio;
}

Future<void> loadFonts() async {
  await useLanguage('en-US');
  await loadThemes();
  // flutter test runs with the SDK's fonts beside its engine.
  final root = Platform.environment['FLUTTER_ROOT'];
  if (root == null) return;
  final dir = '$root/bin/cache/artifacts/material_fonts';
  for (final (family, files) in [
    ('Roboto', ['Roboto-Regular.ttf', 'Roboto-Medium.ttf', 'Roboto-Bold.ttf']),
    ('MaterialIcons', ['MaterialIcons-Regular.otf']),
  ]) {
    final loader = FontLoader(family);
    for (final f in files) {
      final file = File('$dir/$f');
      if (file.existsSync()) loader.addFont(Future.value(ByteData.sublistView(file.readAsBytesSync())));
    }
    await loader.load();
  }
  for (final (family, files) in [
    ('Inter', ['Inter-Regular.ttf', 'Inter-Medium.ttf', 'Inter-SemiBold.ttf', 'Inter-ExtraBold.ttf']),
    ('Lucide', ['lucide.ttf']),
    for (final (family, file, last) in const [
      ('DM Sans', 'DMSans', 'Bold'),
      ('Figtree', 'Figtree', 'ExtraBold'),
      ('Google Sans Flex', 'GoogleSansFlex', 'Bold'),
      ('Instrument Sans', 'InstrumentSans', 'SemiBold'),
    ])
      (
        family,
        [
          for (final w in {'Regular', 'Medium', 'SemiBold', last}) '$file-$w.ttf',
        ],
      ),
  ]) {
    final loader = FontLoader(family);
    for (final f in files) {
      loader.addFont(rootBundle.load('assets/fonts/$f'));
    }
    await loader.load();
  }
}

/// Frames and waiting work, without waiting for animations that never end. The audio
/// library waits on the real clock, which a widget test's own clock would hold up.
Future<void> step(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 4)));
    await tester.pump(const Duration(milliseconds: 90));
  }
}
