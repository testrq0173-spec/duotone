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
   `pubspec.yaml` (with a higher number after the `+`) and `lib/data/update.dart`.
2. A release tagged `v<version>` with `Duotone-setup-<version>.exe`, `Duotone-<version>.apk`
   or both. The apps go by those names, pass over a release without theirs, check the
   file's SHA-256 as GitHub gives it, and show the release's text as what's new.
3. The APK has to be signed with the same key each time, or phones refuse it.

## Phone and PC control each other

`src/connect.rs` (the network) and `src/ui/connect.rs` (what the app does with it) here,
`lib/player/connect.dart` on the phone.

- Each says it's there by UDP broadcast on port 26542 every 5 seconds, and they share one
  WebSocket (TCP 26543, or any free port), opened by whichever can reach the other.
- A device is let in once, by a click on the other. Then both hold a key
  (`connect.json`) and prove it on each connection (HMAC-SHA256).
- Messages are JSON: `state` (what plays, where, the volume, and the queue when it
  changed) and `cmd` (`play`, `queue`, `pause`, `resume`, `seek`, `next`, `prev`,
  `volume`, `repeat`). Requests are numbered; a state names the last one it allows for.

## License

GPL-3.0, see [LICENSE](LICENSE) and [NOTICE.txt](NOTICE.txt). An unofficial app, not
connected with YouTube or Google.
