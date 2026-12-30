import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'data/downloads.dart';
import 'data/library.dart';
import 'data/lyrics.dart';
import 'data/music_api.dart';
import 'data/preset.dart';
import 'data/scrobble.dart';
import 'data/settings.dart';
import 'data/spotify.dart';
import 'data/sponsorblock.dart';
import 'data/taste.dart';
import 'data/translate.dart';
import 'data/update.dart';
import 'data/vault.dart';
import 'data/words.dart';
import 'player/connect.dart';
import 'player/home_widget.dart';
import 'player/jam.dart';
import 'player/player.dart';
import 'ui/app.dart';
import 'ui/transfer_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  final vault = Vault(prefs);
  await vault.load();
  final phone = PlatformDispatcher.instance.locale;
  final settings = Settings(prefs, region: phone.countryCode ?? 'IN');
  await loadThemes();
  await useLanguage(languages.containsKey(settings.language) ? settings.language : closestLanguage(phone));
  final api = MusicApi(region: settings.region, prefs: prefs);
  final library = Library(prefs);
  final taste = Taste(prefs, liked: () => library.liked, recent: library.recent);
  final folder = Directory('${(await getApplicationSupportDirectory()).path}/downloads');
  final downloads = Downloads(prefs, api, folder);
  final scrobbler = Scrobbler(prefs, vault: vault);
  final player = await AudioService.init(
    builder: () => Player(
      api,
      settings,
      downloads,
      SponsorBlock(),
      prefs,
      taste: taste,
      onPlayed: (t) {
        library.played(t);
        scrobbler.started(t);
      },
    ),
    config: const AudioServiceConfig(
      androidNotificationChannelId: 'dev.joshdev07.music_mobile.playback',
      androidNotificationChannelName: 'Playback',
      androidNotificationOngoing: true,
      androidNotificationIcon: 'drawable/ic_note',
    ),
  );
  library.onLike = (t, on) {
    taste.likesChanged();
    if (on) player.liked(t);
  };
  // Counts what's really heard, for what's sent to Last.fm and ListenBrainz.
  Timer.periodic(const Duration(seconds: 1), (_) {
    if (player.playing && !player.away) scrobbler.at(player.current, player.position, player.duration);
  });
  final jam = Jam(player, settings);
  player.onSeek = jam.seeked;
  final connect = Connect(player, settings, prefs, name: await deviceName(), library: library, vault: vault);
  HomeWidget(player);
  final lyrics = LyricsApi(plain: api.lyrics)..uses = settings.lyricsFrom;
  settings.resumeOnOpen ? unawaited(player.play()) : player.warmUp();
  runApp(
    DuotoneApp(
      services: Services(
        api: api,
        library: library,
        taste: taste,
        player: player,
        lyrics: lyrics,
        settings: settings,
        downloads: downloads,
        scrobbler: scrobbler,
        spotify: SpotifyImport(Transfer(Spotify(prefs, vault: vault), api, library)),
        translator: Translator(),
        jam: jam,
        connect: connect,
        updater: Updater(getApplicationCacheDirectory),
      ),
    ),
  );
}
