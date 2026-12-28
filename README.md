# Duotone

A music player for Windows (Rust, this branch) and Android (Flutter, the
[`android`](../../tree/android) branch) that plays YouTube Music's catalogue. On the same
Wi-Fi the two control each other.

Installers for both are under [Releases](../../releases): `Duotone-setup-….exe` for the PC,
`Duotone-….apk` for the phone. Each app looks there for new versions itself.

## Build

    cargo build --release                 # target/release/duotone.exe
    iscc installer/duotone.iss            # installer/Output/Duotone-setup-<version>.exe

## Publishing a version

1. The same version in `Cargo.toml` and `installer/duotone.iss`; for the phone in
   `pubspec.yaml` (with a higher number after the `+`) and `lib/data/update.dart`. What's
   new goes in `WHATSNEW.md`, which the apps show.
2. Push: `main` for the PC, `android` for the phone. GitHub tests and builds it
   (`.github/workflows/release.yml` on each branch) and puts `Duotone-setup-<version>.exe`
   or `Duotone-<version>.apk` in the release `v<version>`. A version that's out already is
   only tested. The apps go by those names, pass over a release without theirs, and check
   the file's SHA-256 as GitHub gives it.
3. The APK is signed with the key in the repository's secret `ANDROID_KEYSTORE`. It has to
   be the same each time, or phones refuse the update.

## Phone and PC control each other

`src/connect.rs` (the network) and `src/ui/connect.rs` (what the app does with it) here,
`lib/player/connect.dart` on the phone.

- Each says it's there by UDP broadcast on port 26542 every 5 seconds, and they share one
  WebSocket (TCP 26543, or any free port), opened by whichever can reach the other.
- Everything on it is encrypted (`src/seal.rs`, `lib/player/seal.dart`): X25519 for a key
  of its own for each connection, then ChaCha20-Poly1305.
- A device is let in once, by a click on the other, after comparing the number both show.
  Then both hold a key (`connect.json`) and prove it on each connection (HMAC-SHA256).
- Messages are JSON: `state` (what plays, where, the volume, and the queue when it
  changed) and `cmd` (`play`, `queue`, `pause`, `resume`, `seek`, `next`, `prev`,
  `volume`, `repeat`). Requests are numbered; a state names the last one it allows for.
- Two devices of the same person keep their liked songs and playlists the same
  (`src/shared.rs`, `lib/data/library.dart`), if it's on at both: `have` says in short what
  a library has, `library` gives what that lacks, and then every change. The later change
  stands. A Google account's own likes and playlists aren't changed by it.

## License

GPL-3.0, see [LICENSE](LICENSE) and [NOTICE.txt](NOTICE.txt). An unofficial app, not
connected with YouTube or Google.
