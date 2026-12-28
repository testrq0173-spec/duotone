import 'package:flutter/material.dart';

import '../data/spotify.dart';
import '../data/words.dart';
import 'app.dart';
import 'common.dart';
import 'library_page.dart';
import 'look.dart';
import 'settings_page.dart';

/// Copies a Spotify playlist into one here: ytm-rs's transfer, into this phone's library.
class TransferPage extends StatefulWidget {
  const TransferPage({super.key});
  @override
  State<TransferPage> createState() => _TransferPageState();
}

class _TransferPageState extends State<TransferPage> {
  final _link = TextEditingController();
  final _cookie = TextEditingController();

  @override
  void dispose() {
    _link.dispose();
    _cookie.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final spotify = Services.of(context).spotify;
    final g = Glass.of(context);
    return SettingsSheet(
      title: tr('transfer-title'),
      inside: true,
      child: ListenableBuilder(
        listenable: spotify,
        builder: (context, _) {
          final t = spotify.transfer;
          final signedIn = t.spotify.signedIn;
          return ListView(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 28),
            children: [
              if (!t.running)
                SettingCard(
                  SettingGroup(title: tr('transfer-step-what'), [
                    SettingRow(
                      tr('transfer-playlist'),
                      under: Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _link,
                                keyboardType: TextInputType.url,
                                autocorrect: false,
                                style: const TextStyle(fontSize: 14),
                                decoration: fieldLook(
                                  context,
                                  'https://open.spotify.com/playlist/…',
                                  icon: Lucide.link,
                                ),
                                onSubmitted: t.start,
                              ),
                            ),
                            const SizedBox(width: 10),
                            FilledButton(onPressed: () => t.start(_link.text), child: Text(tr('transfer-import'))),
                          ],
                        ),
                      ),
                    ),
                    if (signedIn)
                      SettingRow(
                        tr('transfer-liked-songs'),
                        control: FilledButton(
                          style: g.button,
                          onPressed: () => t.start('https://open.spotify.com/collection/tracks'),
                          child: Text(tr('transfer-import')),
                        ),
                      ),
                  ]),
                ),
              if (t.running) _progress(context, t),
              if (t.error != null && !t.running)
                SettingCard(SettingGroup([SettingRow(tr('transfer-stopped'), about: t.error!)])),
              if (t.step == TransferStep.done) ..._done(context, t),
              if (!t.running)
                SettingCard(
                  SettingGroup(title: tr('transfer-spotify-account'), [
                    SettingRow(
                      signedIn ? tr('status-signed-in') : tr('transfer-paste-sp-dc'),
                      about: signedIn ? '' : '${tr('transfer-private-sign-in')} ${tr('transfer-sp-dc-instructions')}',
                      control: signedIn
                          ? FilledButton(
                              style: g.button,
                              onPressed: () => spotify.setCookie(''),
                              child: Text(tr('settings-disconnect')),
                            )
                          : null,
                      under: signedIn
                          ? null
                          : Padding(
                              padding: const EdgeInsets.only(top: 12),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: TextField(
                                      controller: _cookie,
                                      obscureText: true,
                                      autocorrect: false,
                                      enableSuggestions: false,
                                      style: const TextStyle(fontSize: 14),
                                      decoration: fieldLook(context, tr('transfer-sp-dc-hint')),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  FilledButton(
                                    style: g.button,
                                    onPressed: () {
                                      spotify.setCookie(_cookie.text);
                                      _cookie.clear();
                                    },
                                    child: Text(tr('settings-connect')),
                                  ),
                                ],
                              ),
                            ),
                    ),
                  ]),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _progress(BuildContext context, Transfer t) => SettingCard(
    SettingGroup([
      SettingRow(
        t.step == TransferStep.reading ? tr('transfer-reading-spotify') : tr('transfer-copying-name', {'name': t.name}),
        about: tr('ui-download-count-progress', {'done': t.done, 'total': t.total}),
        control: FilledButton(style: Glass.of(context).button, onPressed: t.cancel, child: Text(tr('ui-cancel'))),
        under: Padding(
          padding: const EdgeInsets.only(top: 12),
          child: LinearProgressIndicator(value: t.total == 0 ? null : t.done / t.total),
        ),
      ),
    ]),
  );

  List<Widget> _done(BuildContext context, Transfer t) => [
    SettingCard(
      SettingGroup(title: tr('transfer-complete'), [
        SettingRow(
          t.name,
          about:
              '${tr('transfer-matched')}: ${t.found} • ${tr('transfer-needs-review')}: ${t.doubtful.length} • '
              '${tr('transfer-not-found')}: ${t.missing.length}',
          control: FilledButton(
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute<void>(builder: (_) => OwnPlaylistPage(playlist: t.playlist!)),
            ),
            child: Text(tr('settings-open')),
          ),
        ),
      ]),
    ),
    if (t.doubtful.isNotEmpty)
      SettingCard(
        SettingGroup(title: tr('transfer-needs-review'), [
          for (final m in t.doubtful)
            SettingRow(
              '${m.wanted.name} • ${m.wanted.artists.join(', ')}',
              about: '→ ${m.found!.title} • ${m.found!.artist}',
              leading: Cover(m.found!.art(120), size: 40),
              control: IconButton(
                tooltip: tr('transfer-leave-out'),
                icon: const Icon(Lucide.x, size: 17),
                onPressed: () {
                  Services.of(context).library.removeFrom(t.playlist!, m.found!);
                  t.matches.remove(m);
                  t.onChange();
                },
              ),
              onTap: () => Services.of(context).player.playWithRadio(m.found!),
            ),
        ]),
      ),
    if (t.missing.isNotEmpty)
      SettingCard(
        SettingGroup(title: tr('transfer-not-found'), [
          for (final m in t.missing) SettingRow(m.wanted.name, about: m.wanted.artists.join(', ')),
        ]),
      ),
  ];
}

/// The transfer that runs, for the pages that show it.
class SpotifyImport extends ChangeNotifier {
  SpotifyImport(this.transfer) {
    transfer.onChange = notifyListeners;
  }
  final Transfer transfer;

  Future<void> setCookie(String v) async {
    await transfer.spotify.setCookie(v);
    notifyListeners();
  }
}
