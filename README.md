# Duotone

An Android music player for YouTube Music's catalogue, made with Flutter to look and work
like [ytm-rs](https://github.com/grapedjuice/ytm-rs) on a phone. No sign-in.

- The song's cover, blurred and moving, behind the whole app, which takes its color
- Home page with moods, new releases, charts, moods; artist, album and playlist pages
- Search for songs, videos, albums, artists and playlists, with suggestions
- Plays in the background, with notification, lock-screen and headset controls
- A queue you can reorder, kept over a restart, and similar songs when it runs out
- Downloads that play offline, playlists of your own, liked songs, play history
- Lyrics that follow the song, word by word where a source has them so; equalizer, speed, pitch, evened-out volume, skipped non-music parts
  (SponsorBlock), sleep timer
- Lyrics translated and in Latin letters under each line
- Crossfade and gapless playback, music videos, podcasts
- Listen together: over the relay of ytm-rs's maintainer, or your own (Listen together › Server)
- Casting to Chromecast speakers and TVs, naming the song playing nearby (Shazam)
- Spotify playlists copied into the app; plays sent to Last.fm and ListenBrainz
- ytm-rs's 30 themes, light and dark, and its 22 languages

Not here yet, though ytm-rs has it: Google sign-in and everything that needs the account,
AirPlay, Spotify's sign-in window (its `sp_dc` cookie can be pasted), and animated covers.

Last.fm gives keys to apps, and this one has none: put your own from
https://www.last.fm/api/account/create into Settings › Connections.

## Run

    flutter run --release        # on a connected phone
    flutter build apk --release --target-platform android-arm,android-arm64

## Check

    flutter analyze
    flutter test
    dart run tool/probe.dart     # asks the live service; the first thing to run when songs stop playing
    flutter test --update-goldens test/screens_test.dart   # writes pictures of the screens to test/shots
    flutter test --run-skipped test/live_features_test.dart   # Spotify, Shazam, lyrics, podcasts, video for real
    python tool/from_ytm_rs.py ../SuroorPC   # takes new texts and themes over from the PC app
    flutter test --run-skipped test/live_speed_test.dart   # how long real songs take to start
    python tool/icon.py          # draws the app's icon again
    flutter test --run-skipped --update-goldens test/live_shots_test.dart   # the same with today's music

## When songs load slowly or fail

Settings › About › Song loading log shares the last few hundred steps with their times and
the timeout or error that ended them. With a cable, `adb logcat -s flutter` shows the same
lines, which start with `load:`.

## How it works

`lib/data/music_api.dart` reads YouTube Music's own, undocumented requests, so a change on
YouTube's side can stop playback until that file is updated. `lib/player/player.dart` looks
up each song's audio address when its turn comes, and the next one's ahead of time.

This is an unofficial app, not connected with YouTube or Google, and it isn't within
YouTube's terms of service.

## License and credits

GPL-3.0. The requests in `music_api.dart` follow those of
[ytm-rs](https://github.com/grapedjuice/ytm-rs) by grapedjuice and contributors, also
GPL-3.0. The look follows its own theme, and the moving
background its shader, a port of Kawarp (MIT, (c) 2026 Better Lyrics). Lyrics come from
[Unison](https://unison.betterlyrics.org), [LRCLIB](https://lrclib.net) and YouTube Music.
The texts and themes are ytm-rs's, the themes after the Better Lyrics community's. Song
recognition follows [SongRec](https://github.com/marin-m/SongRec) (c) marin-m, GPL-3.0.
Fonts: Inter, DM Sans, Figtree, Google Sans Flex, Instrument Sans (OFL) and Lucide (ISC), their licenses in `assets/fonts`.
