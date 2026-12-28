import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../data/words.dart';
import '../player/jam.dart';
import 'app.dart';
import 'common.dart';
import 'look.dart';
import 'settings_page.dart';

/// ytm-rs's Listen together page.
class JamPage extends StatefulWidget {
  const JamPage({super.key});
  @override
  State<JamPage> createState() => _JamPageState();
}

class _JamPageState extends State<JamPage> {
  late final _settings = Services.of(context).settings;
  late final _name = TextEditingController(text: _settings.jamName);
  late final _server = TextEditingController(text: _settings.jamServer);
  final _code = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    _server.dispose();
    _code.dispose();
    super.dispose();
  }

  void _keep() {
    if (_name.text != _settings.jamName) _settings.jamName = _name.text.trim();
    if (_server.text != _settings.jamServer) _settings.jamServer = _server.text.trim();
  }

  @override
  Widget build(BuildContext context) {
    final jam = Services.of(context).jam;
    return Scaffold(
      appBar: AppBar(),
      body: ListenableBuilder(
        listenable: jam,
        builder: (context, _) => ListView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 28),
          children: [
            Text(tr('nav-listen-together'), style: Theme.of(context).textTheme.headlineMedium),
            const SizedBox(height: 6),
            Text(tr('jam-intro'), style: TextStyle(fontSize: 13.5, height: 1.35, color: Glass.of(context).dim)),
            if (jam.active) ..._room(jam) else if (jam.connecting) _connecting(jam) else ..._start(jam),
          ],
        ),
      ),
    );
  }

  Widget _connecting(Jam jam) => SettingCard(
    SettingGroup([
      SettingRow(
        tr('jam-connecting'),
        about: jam.code ?? '',
        control: FilledButton(style: Glass.of(context).button, onPressed: jam.leave, child: Text(tr('ui-cancel'))),
      ),
    ]),
  );

  List<Widget> _start(Jam jam) => [
    SettingCard(
      SettingGroup(title: tr('jam-start'), [
        SettingRow(
          tr('jam-name'),
          about: tr('jam-name-desc'),
          under: Padding(
            padding: const EdgeInsets.only(top: 10),
            child: TextField(
              controller: _name,
              maxLength: 24,
              style: const TextStyle(fontSize: 14),
              decoration: fieldLook(context, tr('jam-guest')).copyWith(counterText: ''),
              onChanged: (_) => _keep(),
            ),
          ),
        ),
        SettingRow(
          tr('jam-host-session'),
          about: tr('jam-host-desc'),
          control: FilledButton.icon(
            onPressed: () {
              _keep();
              jam.start();
            },
            icon: const Icon(Lucide.users, size: 17),
            label: Text(tr('jam-start-button')),
          ),
        ),
      ]),
    ),
    SettingCard(
      SettingGroup(title: tr('jam-join-session'), [
        SettingRow(
          tr('jam-join-button'),
          about: tr('jam-join-desc'),
          under: Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _code,
                    autocorrect: false,
                    textCapitalization: TextCapitalization.characters,
                    style: const TextStyle(fontSize: 14, letterSpacing: 1.5),
                    decoration: fieldLook(context, 'ABC234'),
                    onSubmitted: jam.join,
                  ),
                ),
                const SizedBox(width: 10),
                FilledButton(
                  onPressed: () {
                    _keep();
                    jam.join(_code.text);
                  },
                  child: Text(tr('jam-join-button')),
                ),
              ],
            ),
          ),
        ),
      ]),
    ),
    SettingCard(
      SettingGroup([
        SettingRow(
          tr('settings-listenbrainz-server'),
          about: tr('own-jam-server'),
          under: Padding(
            padding: const EdgeInsets.only(top: 10),
            child: TextField(
              controller: _server,
              keyboardType: TextInputType.url,
              autocorrect: false,
              style: const TextStyle(fontSize: 14),
              decoration: fieldLook(context, Jam.server),
              onChanged: (_) => _keep(),
            ),
          ),
        ),
      ]),
    ),
  ];

  List<Widget> _room(Jam jam) {
    final g = Glass.of(context);
    return [
      SettingCard(
        SettingGroup([
          SettingRow(
            tr('jam-share-code'),
            under: Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                children: [
                  Expanded(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: AlignmentDirectional.centerStart,
                      child: SelectableText(
                        jam.code!,
                        style: const TextStyle(fontSize: 34, fontWeight: FontWeight.w800, letterSpacing: 5),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: tr('jam-copy-code'),
                    icon: const Icon(Lucide.copy, size: 18),
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: jam.code!));
                      say(context, tr('jam-code-copied'));
                    },
                  ),
                  IconButton(
                    tooltip: tr('ui-share'),
                    icon: const Icon(Icons.share_outlined, size: 19),
                    onPressed: () => SharePlus.instance.share(ShareParams(text: jam.code)),
                  ),
                ],
              ),
            ),
          ),
          if (jam.hosting) ...[
            SettingRow(
              tr('jam-allow-add'),
              about: tr('jam-allow-add-desc'),
              control: GlassSwitch(jam.guestsAdd, (v) => jam.setGuests(add: v)),
            ),
            SettingRow(
              tr('jam-allow-control'),
              about: tr('jam-allow-control-desc'),
              control: GlassSwitch(jam.guestsControl, (v) => jam.setGuests(control: v)),
            ),
          ] else
            SettingRow(
              tr('jam-you-joined'),
              about: tr(switch ((jam.guestsAdd, jam.guestsControl)) {
                (true, true) => 'jam-guest-can-do-both',
                (true, false) => 'jam-guest-can-add',
                (false, true) => 'jam-guest-can-control',
                _ => 'jam-host-controls',
              }),
            ),
        ]),
      ),
      SettingCard(
        SettingGroup(title: '${tr('jam-people')} • ${jam.members.length}', [
          for (final m in jam.members)
            SettingRow(
              m.name,
              leading: CircleAvatar(
                radius: 17,
                backgroundColor: g.glass(0.12),
                child: Text(m.name.isEmpty ? '?' : m.name.characters.first.toUpperCase()),
              ),
              control: jam.isHost(m.id)
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Lucide.crown, size: 15, color: g.dim),
                        const SizedBox(width: 6),
                        Text(tr('jam-host'), style: TextStyle(fontSize: 13, color: g.dim)),
                      ],
                    )
                  : null,
            ),
        ]),
      ),
      const SizedBox(height: 20),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: FilledButton(
          style: g.button,
          onPressed: jam.leave,
          child: Text(tr(jam.hosting ? 'jam-end-button' : 'jam-leave-button')),
        ),
      ),
      const SizedBox(height: 8),
      Text(tr(jam.hosting ? 'jam-end-desc' : 'jam-leave-desc'), style: TextStyle(fontSize: 12.5, color: g.faint)),
    ];
  }
}
